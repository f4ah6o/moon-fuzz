import { runProtocolV1Oracle } from "../adapters/protocol-v1.mjs";
import { loadBridge } from "./bridge.mjs";
import { resolveOracleCommand } from "./config.mjs";
import { formatOutcomeValue } from "./runner.mjs";
import { SCHEMA_VERSION, TargetStore } from "./store.mjs";

export const MULTI_CHECKPOINT_SCHEMA_VERSION = 2;

function generateWireOnce(bridge, resolved, choicesHex) {
  if (!resolved.generator_id || resolved.generator_id === "bytes-v1") {
    return {
      structured: false,
      choices_hex: choicesHex,
      wire_hex: choicesHex,
    };
  }
  const out = bridge.generateWire(resolved.generator_config, choicesHex);
  return {
    structured: true,
    choices_hex: choicesHex,
    choices_sha256: out.choices_sha256,
    wire_hex: out.wire_hex,
    wire_sha256: out.wire_sha256,
    generator_id: out.generator_id,
    generator_version: out.generator_version,
    codec: out.codec,
    grammar_digest: out.grammar_digest,
  };
}

/**
 * Evaluates a single case across all configured targets in parallel,
 * separates comparison verdicts from coverage attribution, and returns
 * a `MultiCaseResult` suitable for `MultiCampaign::submit`.
 */
export async function evaluateMultiTargetCase({
  bridge,
  target,
  resolved,
  baseDir,
  caseId,
  inputHex,
  reverseResponseOrder = false,
}) {
  const targetDefs = target.targets;
  const executions = await Promise.all(
    targetDefs.map(async (mt) => {
      const cmd = resolveOracleCommand(mt, baseDir);
      const res = await runProtocolV1Oracle({
        ...cmd,
        caseId: `${caseId}-${mt.id}`,
        inputHex,
        timeoutMs: resolved.timeout_ms,
        protocol: 2,
      });
      return { def: mt, res };
    }),
  );

  // Check infrastructure errors first
  for (const ex of executions) {
    if (!ex.res.ok) {
      return {
        multiResult: {
          tag: "infra_error",
          message: `target ${ex.def.id} oracle error: ${ex.res.infraError}`,
        },
        responsesByTarget: {},
        verdict: "infra_error",
      };
    }
  }

  const responsesByTarget = {};
  for (const ex of executions) {
    responsesByTarget[ex.def.id] = ex.res.response;
  }

  // Check rejects
  const rejectCount = executions.filter(
    (ex) => ex.res.response.tag === "reject",
  ).length;
  if (rejectCount === executions.length) {
    return {
      multiResult: {
        tag: "rejected",
        reason: executions[0].res.response.code || "invalid_input",
      },
      responsesByTarget,
      verdict: "reject",
    };
  }
  if (rejectCount > 0) {
    const summary = executions
      .map((ex) => `${ex.def.id}=${ex.res.response.tag}`)
      .join(", ");
    return {
      multiResult: {
        tag: "infra_error",
        message: `asymmetric reject across targets: ${summary}`,
      },
      responsesByTarget,
      verdict: "infra_error",
    };
  }

  // All-pairs comparison in fixed config order (i < j), strictly independent of coverage
  const pairMismatches = [];
  let primaryFailure = null;
  let sawSkipped = null;
  let allErrors = true;

  for (let i = 0; i < executions.length; i++) {
    for (let j = i + 1; j < executions.length; j++) {
      const left = executions[i];
      const right = executions[j];
      const cmp = bridge.compareOutcomesWithConfig(
        left.res.response,
        right.res.response,
        resolved.comparator_config || { id: "exact-v1" },
      );
      if (cmp.verdict === "skipped") {
        sawSkipped = sawSkipped || cmp.reason || "unsupported";
        allErrors = false;
      } else if (cmp.verdict === "mismatch") {
        allErrors = false;
        const pairDetail = `${left.def.id} vs ${right.def.id}: ${cmp.detail}`;
        pairMismatches.push(pairDetail);
        if (!primaryFailure) {
          primaryFailure = {
            property_id: target.property_id || `${target.id}.default`,
            kind: cmp.kind,
            rule_id: cmp.rule_id,
            detail: pairDetail,
          };
        }
      } else if (cmp.verdict === "matched_value") {
        allErrors = false;
      }
    }
  }

  if (primaryFailure) {
    return {
      multiResult: {
        tag: "diverged",
        property_id: primaryFailure.property_id,
        kind: primaryFailure.kind,
        rule_id: primaryFailure.rule_id,
        detail: primaryFailure.detail,
        pair_details: pairMismatches,
      },
      responsesByTarget,
      verdict: "mismatch",
      pairMismatches,
    };
  }

  if (sawSkipped !== null) {
    return {
      multiResult: {
        tag: "rejected",
        reason: `skipped:${sawSkipped}`,
      },
      responsesByTarget,
      verdict: "skipped",
      skipReason: sawSkipped,
    };
  }

  // Collect per-target coverage reports (optionally in reversed order for invariance testing)
  const ordered = reverseResponseOrder ? [...executions].reverse() : executions;
  const coverage = [];
  for (const ex of ordered) {
    const resp = ex.res.response;
    const hasTopLevelCov =
      resp.layout_id !== undefined ||
      resp.feature_ids !== undefined ||
      resp.target_id !== undefined;
    const cov = hasTopLevelCov
      ? {
          target_id: resp.target_id,
          layout_id: resp.layout_id,
          feature_ids: resp.feature_ids,
        }
      : resp.coverage && typeof resp.coverage === "object"
        ? resp.coverage
        : null;
    if (cov && (cov.layout_id != null || Array.isArray(cov.feature_ids))) {
      if (cov.target_id && cov.target_id !== ex.def.id) {
        return {
          multiResult: {
            tag: "infra_error",
            message: `coverage target_id mismatch: expected ${ex.def.id}, got ${cov.target_id}`,
          },
          responsesByTarget,
          verdict: "infra_error",
        };
      }
      coverage.push({
        target_id: ex.def.id,
        layout_id: cov.layout_id ?? null,
        feature_ids: Array.isArray(cov.feature_ids) ? cov.feature_ids : null,
      });
    } else if (ex.def.coverage_required) {
      return {
        multiResult: {
          tag: "infra_error",
          message: `missing required coverage from target ${ex.def.id}`,
        },
        responsesByTarget,
        verdict: "infra_error",
      };
    } else {
      coverage.push({
        target_id: ex.def.id,
        layout_id: null,
        feature_ids: null,
      });
    }
  }

  return {
    multiResult: {
      tag: "all_matched",
      coverage,
    },
    responsesByTarget,
    verdict: allErrors ? "matched_error" : "matched_value",
  };
}

export async function runMultiCampaign({
  target,
  resolved,
  baseDir,
  storeBaseDir,
  runId = null,
  resumeRunId = null,
  checkpointEvery = 50,
  stopAfterIterations = null,
  faultHook = null,
  recordInputs = false,
  reverseResponseOrder = false,
}) {
  if (!Array.isArray(target.targets) || target.targets.length < 2) {
    throw new Error(
      `Multi-target campaign "${target.id}" requires at least 2 entries in target.targets`,
    );
  }
  const startTime = Date.now();
  const bridge = await loadBridge();
  const store = new TargetStore(storeBaseDir, resolved.target_id);

  const effectiveRunId =
    resumeRunId ||
    runId ||
    `multi-${Date.now()}-${Math.random().toString(16).slice(2, 8)}`;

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
      [MULTI_CHECKPOINT_SCHEMA_VERSION],
    );
    if (snapshot._host_diff_stats) {
      diffStats = snapshot._host_diff_stats;
    }
    handle = bridge.multiCampaignRestore(snapshot, resolved.identity);
  } else {
    store.initRun(effectiveRunId, resolved.manifest);
    handle = bridge.multiCampaignNew({
      options: resolved.campaign_options,
      scheduler: resolved.scheduler,
      targets: target.targets.map((mt) => ({
        id: mt.id,
        coverage_required: Boolean(mt.coverage_required),
      })),
      generator_digest: resolved.generator_digest,
      comparator_digest: resolved.comparator_digest,
      seeds_hex: resolved.seeds_hex,
      identity: resolved.identity,
    });
  }

  const executedInputs = [];
  const lastObservedByWireHex = new Map();
  let stepsSinceCheckpoint = 0;
  let initialIterationsThisSession = 0;

  try {
    while (true) {
      const step = bridge.multiCampaignNext(handle);
      if (step.kind === "done") {
        const summary = step.summary;
        const durationMs = Date.now() - startTime;
        const findingRefs = [];
        const finalFlakyFindings = [...(summary.flaky_findings || [])];
        let finalizeInfraError = summary.infra_error || null;
        let stopReason = summary.stop_reason;

        for (const f of summary.findings) {
          const origGen = generateWireOnce(bridge, resolved, f.original_hex);
          const minGen = generateWireOnce(bridge, resolved, f.minimized_hex);
          const origObs =
            lastObservedByWireHex.get(origGen.wire_hex) ||
            (await evaluateMultiTargetCase({
              bridge,
              target,
              resolved,
              baseDir,
              caseId: `multi-fin-orig-${f.finding_id.slice(0, 8)}`,
              inputHex: origGen.wire_hex,
            }));
          const minObs =
            minGen.wire_hex === origGen.wire_hex
              ? origObs
              : await evaluateMultiTargetCase({
                  bridge,
                  target,
                  resolved,
                  baseDir,
                  caseId: `multi-fin-min-${f.finding_id.slice(0, 8)}`,
                  inputHex: minGen.wire_hex,
                });

          const formatAll = (obs) => {
            const m = {};
            for (const [k, v] of Object.entries(obs.responsesByTarget || {})) {
              m[k] = formatOutcomeValue(v);
            }
            return m;
          };

          const record = {
            schema_version: SCHEMA_VERSION,
            finding_id: f.finding_id,
            property_id: f.property_id,
            kind: f.kind,
            rule_id: f.rule_id,
            roles: f.roles,
            iteration: f.iteration,
            original_sha256: f.original_sha256,
            minimized_sha256: f.minimized_sha256,
            original_hex: origGen.wire_hex,
            minimized_hex: minGen.wire_hex,
            status: f.status,
            shrink_steps: f.shrink_steps,
            duplicates: f.duplicates,
            original: formatAll(origObs),
            minimized: formatAll(minObs),
          };
          store.writeFinding(effectiveRunId, record);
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

        let exitCode = 0;
        if (stopReason === "infra_error" || finalizeInfraError) {
          exitCode = 2;
        } else if (findingRefs.some((f) => f.status === "confirmed")) {
          exitCode = 1;
        } else if (finalFlakyFindings.length > 0 || comparableTotal === 0) {
          exitCode = 3;
        }

        const report = {
          schema_version: MULTI_CHECKPOINT_SCHEMA_VERSION,
          run_id: effectiveRunId,
          manifest_identity: resolved.identity,
          target_id: resolved.target_id,
          mode: "multi",
          scheduler: summary.scheduler,
          stop_reason: stopReason,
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
          target_stats: summary.target_stats,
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
          flaky_findings: finalFlakyFindings,
          infra_error: finalizeInfraError,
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

      const { case_id: caseId, phase, input_hex: choicesHex } = step;
      const genOut = generateWireOnce(bridge, resolved, choicesHex);
      const wireHex = genOut.wire_hex;

      if (recordInputs && (phase === "seed" || phase === "explore")) {
        executedInputs.push(wireHex);
      }

      const evalRes = await evaluateMultiTargetCase({
        bridge,
        target,
        resolved,
        baseDir,
        caseId,
        inputHex: wireHex,
        reverseResponseOrder,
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

      if (evalRes.multiResult.tag === "diverged") {
        store.putObjectHex(wireHex);
        lastObservedByWireHex.set(wireHex, evalRes);
      }

      bridge.multiCampaignSubmit(handle, caseId, evalRes.multiResult);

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
          try {
            const snap = bridge.multiCampaignSnapshot(handle);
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
              summary: bridge.multiCampaignSummary(handle),
              exitCode: 0,
              paused: true,
              executedInputs,
            };
          }
        }
      }
    }
  } finally {
    bridge.multiCampaignDrop(handle);
  }
}
