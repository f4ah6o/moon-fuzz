import path from "node:path";
import { runProtocolV1Oracle } from "../adapters/protocol-v1.mjs";
import { loadBridge } from "./bridge.mjs";
import { SCHEMA_VERSION, TargetStore } from "./store.mjs";

function formatOutcomeValue(resp) {
  if (!resp) return null;
  if (resp.tag === "value") {
    return resp.type === "unit" ? "unit" : String(resp.value);
  }
  if (resp.tag === "domain_error") {
    return `error(${resp.code})`;
  }
  if (resp.tag === "unsupported") {
    return `unsupported(${resp.reason})`;
  }
  if (resp.tag === "reject") {
    return `reject(${resp.code || "invalid_input"})`;
  }
  return null;
}

function resolveOracleCommand(oracleSpec, baseDir) {
  const args = (oracleSpec.args || []).map((a) => {
    if (typeof a === "string" && (a.endsWith(".mjs") || a.endsWith(".cjs") || a.endsWith(".js"))) {
      return path.resolve(baseDir, a);
    }
    return a;
  });
  return {
    command: oracleSpec.command,
    args,
    cwd: oracleSpec.cwd ? path.resolve(baseDir, oracleSpec.cwd) : baseDir,
  };
}

export async function evaluateDifferentialCase({
  bridge,
  target,
  baseDir,
  caseId,
  inputHex,
  timeoutMs,
}) {
  const refCmd = resolveOracleCommand(target.reference, baseDir);
  const candCmd = resolveOracleCommand(target.candidate, baseDir);

  const [refRes, candRes] = await Promise.all([
    runProtocolV1Oracle({
      ...refCmd,
      caseId,
      inputHex,
      timeoutMs,
    }),
    runProtocolV1Oracle({
      ...candCmd,
      caseId,
      inputHex,
      timeoutMs,
    }),
  ]);

  if (!refRes.ok) {
    return {
      caseResult: {
        tag: "infra_error",
        message: `reference oracle error: ${refRes.infraError}`,
      },
      refResponse: null,
      candResponse: candRes.ok ? candRes.response : null,
      verdict: "infra_error",
    };
  }
  if (!candRes.ok) {
    return {
      caseResult: {
        tag: "infra_error",
        message: `candidate oracle error: ${candRes.infraError}`,
      },
      refResponse: refRes.response,
      candResponse: null,
      verdict: "infra_error",
    };
  }

  const r = refRes.response;
  const c = candRes.response;

  // Common input validation Reject
  if (r.tag === "reject" && c.tag === "reject") {
    return {
      caseResult: { tag: "reject", code: r.code || "invalid_input" },
      refResponse: r,
      candResponse: c,
      verdict: "reject",
    };
  }
  if (r.tag === "reject" || c.tag === "reject") {
    return {
      caseResult: {
        tag: "infra_error",
        message: `asymmetric reject: reference=${r.tag}, candidate=${c.tag}`,
      },
      refResponse: r,
      candResponse: c,
      verdict: "infra_error",
    };
  }

  const cmp = bridge.compareOutcomes(r, c);
  if (cmp.verdict === "matched_value") {
    return {
      caseResult: { tag: "pass", features: [] },
      refResponse: r,
      candResponse: c,
      verdict: "matched_value",
    };
  }
  if (cmp.verdict === "matched_error") {
    return {
      caseResult: { tag: "pass", features: [] },
      refResponse: r,
      candResponse: c,
      verdict: "matched_error",
    };
  }
  if (cmp.verdict === "skipped") {
    return {
      caseResult: { tag: "reject", code: `skipped:${cmp.reason}` },
      refResponse: r,
      candResponse: c,
      verdict: "skipped",
      skipReason: cmp.reason,
    };
  }
  return {
    caseResult: {
      tag: "fail",
      property_id: target.property_id || `${target.id}.default`,
      kind: cmp.kind,
      rule_id: cmp.rule_id,
      detail: cmp.detail,
      features: [],
    },
    refResponse: r,
    candResponse: c,
    verdict: "mismatch",
    mismatchKind: cmp.kind,
    ruleId: cmp.rule_id,
    detail: cmp.detail,
  };
}

export async function runCampaign({
  target,
  resolved,
  baseDir,
  storeBaseDir,
  runId,
  resumeRunId = null,
  checkpointEvery = 50,
  stopAfterIterations = null,
  faultHook = null,
  recordInputs = false,
}) {
  const startTime = Date.now();
  const bridge = await loadBridge();
  const store = new TargetStore(storeBaseDir, resolved.target_id);

  const effectiveRunId =
    resumeRunId ||
    runId ||
    `run-${Date.now()}-${Math.random().toString(16).slice(2, 8)}`;

  let handle;
  let diffStats = {
    matched_values: 0,
    matched_errors: 0,
    mismatched: 0,
    skipped: 0,
    skipped_by_reason: {},
  };

  if (resumeRunId) {
    const { snapshot } = store.readCheckpointVerified(
      resumeRunId,
      resolved.identity,
    );
    if (snapshot._host_diff_stats) {
      diffStats = snapshot._host_diff_stats;
    }
    handle = bridge.campaignRestore(snapshot, resolved.identity);
  } else {
    store.initRun(effectiveRunId, resolved.manifest);
    handle = bridge.campaignNew({
      options: resolved.campaign_options,
      seeds_hex: resolved.seeds_hex,
      identity: resolved.identity,
    });
  }

  const executedInputs = [];
  const lastObservedByHex = new Map();
  let stepsSinceCheckpoint = 0;
  let initialIterationsThisSession = 0;

  try {
    while (true) {
      const step = bridge.campaignNext(handle);
      if (step.kind === "done") {
        const summary = step.summary;
        const durationMs = Date.now() - startTime;

        // Recompute and save each confirmed/flaky finding
        const findingRefs = [];
        for (const f of summary.findings) {
          // Re-verify minimized input in fresh process to capture exact original & minimized values
          const origObs =
            lastObservedByHex.get(f.original_hex) ||
            (await evaluateDifferentialCase({
              bridge,
              target,
              baseDir,
              caseId: `finalize-orig-${f.finding_id.slice(0, 8)}`,
              inputHex: f.original_hex,
              timeoutMs: resolved.timeout_ms,
            }));
          const minObs =
            f.minimized_hex === f.original_hex
              ? origObs
              : await evaluateDifferentialCase({
                  bridge,
                  target,
                  baseDir,
                  caseId: `finalize-min-${f.finding_id.slice(0, 8)}`,
                  inputHex: f.minimized_hex,
                  timeoutMs: resolved.timeout_ms,
                });

          const findingRecord = {
            schema_version: SCHEMA_VERSION,
            finding_id: f.finding_id,
            property_id: f.property_id,
            kind: f.kind,
            rule_id: f.rule_id,
            roles: f.roles,
            iteration: f.iteration,
            original_sha256: f.original_sha256,
            minimized_sha256: f.minimized_sha256,
            original_hex: f.original_hex,
            minimized_hex: f.minimized_hex,
            status: f.status,
            shrink_steps: f.shrink_steps,
            duplicates: f.duplicates,
            original: {
              reference: formatOutcomeValue(origObs.refResponse),
              candidate: formatOutcomeValue(origObs.candResponse),
            },
            minimized: {
              reference: formatOutcomeValue(minObs.refResponse),
              candidate: formatOutcomeValue(minObs.candResponse),
            },
          };
          store.writeFinding(effectiveRunId, findingRecord);
          findingRefs.push({
            finding_id: f.finding_id,
            status: f.status,
            property_id: f.property_id,
            kind: f.kind,
            rule_id: f.rule_id,
            original_sha256: f.original_sha256,
            minimized_sha256: f.minimized_sha256,
          });
        }

        const matchedTotal = diffStats.matched_values + diffStats.matched_errors;
        const comparableTotal = matchedTotal + diffStats.mismatched;
        const matchRate =
          comparableTotal === 0 ? null : matchedTotal / comparableTotal;

        // Compute exit code with priority 2 > 1 > 3 > 0
        let exitCode = 0;
        if (summary.stop_reason === "infra_error" || summary.infra_error) {
          exitCode = 2;
        } else if (
          summary.findings.some((f) => f.status === "confirmed")
        ) {
          exitCode = 1;
        } else if (
          summary.flaky_findings.length > 0 ||
          comparableTotal === 0
        ) {
          exitCode = 3;
        }

        const report = {
          schema_version: SCHEMA_VERSION,
          run_id: effectiveRunId,
          manifest_identity: resolved.identity,
          target_id: resolved.target_id,
          stop_reason: summary.stop_reason,
          exit_code: exitCode,
          iterations: summary.iterations,
          passes: summary.passes,
          rejects: summary.rejects,
          failures: summary.failures,
          confirm_evals: summary.confirm_evals,
          shrink_evals: summary.shrink_evals,
          verify_evals: summary.verify_evals,
          duplicate_failures: summary.duplicate_failures,
          corpus_size: summary.corpus_size,
          unique_features: summary.unique_features,
          differential: {
            matched_values: diffStats.matched_values,
            matched_errors: diffStats.matched_errors,
            mismatched: diffStats.mismatched,
            skipped: diffStats.skipped,
            skipped_by_reason: diffStats.skipped_by_reason,
            comparable_total: comparableTotal,
            match_rate: matchRate,
          },
          findings: findingRefs,
          flaky_findings: summary.flaky_findings,
          infra_error: summary.infra_error,
          duration_ms: durationMs,
        };

        store.writeReport(effectiveRunId, report);
        return {
          runId: effectiveRunId,
          store,
          report,
          summary,
          exitCode,
          executedInputs,
        };
      }

      // Evaluate step
      const { case_id: caseId, phase, input_hex: inputHex } = step;
      if (recordInputs && (phase === "seed" || phase === "explore")) {
        executedInputs.push(inputHex);
      }

      const evalRes = await evaluateDifferentialCase({
        bridge,
        target,
        baseDir,
        caseId,
        inputHex,
        timeoutMs: resolved.timeout_ms,
      });

      if (phase === "seed" || phase === "explore") {
        if (evalRes.verdict === "matched_value") diffStats.matched_values += 1;
        else if (evalRes.verdict === "matched_error")
          diffStats.matched_errors += 1;
        else if (evalRes.verdict === "mismatch") diffStats.mismatched += 1;
        else if (evalRes.verdict === "skipped") {
          diffStats.skipped += 1;
          const r = evalRes.skipReason || "unknown";
          diffStats.skipped_by_reason[r] =
            (diffStats.skipped_by_reason[r] || 0) + 1;
        }
      }

      // Persist original failing input immediately to object store on failure
      if (evalRes.caseResult.tag === "fail") {
        store.putObjectHex(inputHex);
        lastObservedByHex.set(inputHex, evalRes);
      }

      bridge.campaignSubmit(handle, caseId, evalRes.caseResult);

      if (phase === "seed" || phase === "explore") {
        stepsSinceCheckpoint += 1;
        initialIterationsThisSession += 1;

        const shouldStopEarly =
          stopAfterIterations !== null &&
          initialIterationsThisSession >= stopAfterIterations;

        if (
          shouldStopEarly ||
          (checkpointEvery > 0 && stepsSinceCheckpoint >= checkpointEvery)
        ) {
          // Only snapshot when at a clean exploration boundary (not inside confirm/shrink/verify)
          try {
            const snap = bridge.campaignSnapshot(handle);
            snap._host_diff_stats = diffStats;
            store.writeCheckpoint(effectiveRunId, snap, { faultHook });
            stepsSinceCheckpoint = 0;
          } catch (err) {
            if (err.code !== "snapshot_error") {
              throw err;
            }
          }
          if (shouldStopEarly) {
            return {
              runId: effectiveRunId,
              store,
              report: null,
              summary: bridge.campaignSummary(handle),
              exitCode: 0,
              paused: true,
              executedInputs,
            };
          }
        }
      }
    }
  } finally {
    bridge.campaignDrop(handle);
  }
}

export async function replayFinding({
  target,
  resolved,
  baseDir,
  storeBaseDir,
  runId,
  findingId,
  inputMode = "both",
}) {
  const bridge = await loadBridge();
  const store = new TargetStore(storeBaseDir, resolved.target_id);
  const finding = store.readFinding(runId, findingId);

  const targetsToRun = [];
  if (inputMode === "original" || inputMode === "both") {
    targetsToRun.push({ label: "original", hex: finding.original_hex });
  }
  if (inputMode === "minimized" || inputMode === "both") {
    targetsToRun.push({ label: "minimized", hex: finding.minimized_hex });
  }
  if (targetsToRun.length === 0) {
    throw new Error(`Invalid --input mode "${inputMode}" (expected original|minimized|both)`);
  }

  const results = [];
  let exitCode = 0;

  for (const item of targetsToRun) {
    const evalRes = await evaluateDifferentialCase({
      bridge,
      target,
      baseDir,
      caseId: `replay-${item.label}`,
      inputHex: item.hex,
      timeoutMs: resolved.timeout_ms,
    });

    if (evalRes.verdict === "infra_error") {
      results.push({
        input: item.label,
        input_hex: item.hex,
        status: "infra_error",
        error: evalRes.caseResult.message,
      });
      exitCode = 2;
      continue;
    }

    if (evalRes.verdict === "mismatch") {
      const actualKey = bridge.findingId({
        target_id: resolved.target_id,
        property_id: evalRes.caseResult.property_id,
        kind: evalRes.caseResult.kind,
        rule_id: evalRes.caseResult.rule_id,
        roles: resolved.roles,
      });
      const sameFinding = actualKey.finding_id === finding.finding_id;
      results.push({
        input: item.label,
        input_hex: item.hex,
        status: sameFinding ? "reproduced_same" : "reproduced_different",
        expected_finding_id: finding.finding_id,
        actual_finding_id: actualKey.finding_id,
        kind: evalRes.mismatchKind,
        reference: formatOutcomeValue(evalRes.refResponse),
        candidate: formatOutcomeValue(evalRes.candResponse),
      });
      if (exitCode !== 2) exitCode = 1;
    } else {
      results.push({
        input: item.label,
        input_hex: item.hex,
        status: "resolved",
        verdict: evalRes.verdict,
        reference: formatOutcomeValue(evalRes.refResponse),
        candidate: formatOutcomeValue(evalRes.candResponse),
      });
    }
  }

  return {
    finding_id: finding.finding_id,
    run_id: runId,
    input_mode: inputMode,
    results,
    exitCode,
  };
}
