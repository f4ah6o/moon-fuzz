import { runProtocolV1Oracle } from "../adapters/protocol-v1.mjs";
import { loadBridge } from "./bridge.mjs";
import { resolveOracleCommand } from "./config.mjs";
import { SCHEMA_VERSION, TargetStore } from "./store.mjs";

const EXIT_PRIORITY = { 2: 3, 1: 2, 3: 1, 0: 0 };

function mergeExitCode(current, candidate) {
  return EXIT_PRIORITY[candidate] > EXIT_PRIORITY[current] ? candidate : current;
}

export function formatOutcomeValue(resp) {
  if (!resp) return null;
  if (resp.tag === "value") {
    if (resp.type === "unit") return "unit";
    if (resp.type === "f64_bits") return `f64_bits:${resp.value}`;
    return String(resp.value);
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

export async function evaluateDifferentialCase({
  bridge,
  target,
  baseDir,
  caseId,
  inputHex,
  timeoutMs,
  comparatorConfig = null,
  protocol = 1,
}) {
  const refCmd = resolveOracleCommand(target.reference, baseDir);
  const candCmd = resolveOracleCommand(target.candidate, baseDir);

  const [refRes, candRes] = await Promise.all([
    runProtocolV1Oracle({
      ...refCmd,
      caseId,
      inputHex,
      timeoutMs,
      protocol,
    }),
    runProtocolV1Oracle({
      ...candCmd,
      caseId,
      inputHex,
      timeoutMs,
      protocol,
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

  const cmp = comparatorConfig
    ? bridge.compareOutcomesWithConfig(r, c, comparatorConfig)
    : bridge.compareOutcomes(r, c);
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

function generateWireOnce(bridge, resolved, choicesHex) {
  if (!resolved.generator_id || resolved.generator_id === "bytes-v1") {
    return {
      structured: false,
      choices_hex: choicesHex,
      choices_sha256: null,
      wire_hex: choicesHex,
      wire_sha256: null,
      generator_id: "bytes-v1",
      generator_version: 1,
      codec: "identity",
      grammar_digest: resolved.generator_digest || null,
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

async function shrinkExprAst({
  bridge,
  target,
  resolved,
  baseDir,
  initialWireHex,
  expectedFindingId,
  roles,
  budget,
}) {
  let bestWireHex = initialWireHex;
  let bestObs = null;
  let steps = 0;
  let evals = 0;
  while (evals < budget) {
    let cands;
    try {
      cands = bridge.exprShrinkCandidates(bestWireHex);
    } catch {
      break;
    }
    let improved = false;
    for (const cand of cands) {
      if (evals >= budget) break;
      evals += 1;
      const obs = await evaluateDifferentialCase({
        bridge,
        target,
        baseDir,
        caseId: `ast-shrink-${evals}`,
        inputHex: cand.wire_hex,
        timeoutMs: resolved.timeout_ms,
        comparatorConfig: resolved.comparator_config || null,
        protocol: resolved.protocol || 1,
      });
      if (obs.verdict === "mismatch") {
        const key = bridge.findingId({
          target_id: resolved.target_id,
          property_id: obs.caseResult.property_id,
          kind: obs.caseResult.kind,
          rule_id: obs.caseResult.rule_id,
          roles,
        });
        if (key.finding_id === expectedFindingId) {
          bestWireHex = cand.wire_hex;
          bestObs = obs;
          steps += 1;
          improved = true;
          break;
        }
      }
    }
    if (!improved) break;
  }
  return { bestWireHex, bestObs, steps, evals };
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
  const isStructured =
    Boolean(resolved.generator_id) && resolved.generator_id !== "bytes-v1";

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
  const lastObservedByWireHex = new Map();
  let stepsSinceCheckpoint = 0;
  let initialIterationsThisSession = 0;

  try {
    while (true) {
      const step = bridge.campaignNext(handle);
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

          const origWireHex = origGen.wire_hex;
          let minWireHex = minGen.wire_hex;
          let extraShrinkSteps = 0;

          // Verify original observation
          let origObs = lastObservedByWireHex.get(origWireHex);
          if (!origObs) {
            origObs = await evaluateDifferentialCase({
              bridge,
              target,
              baseDir,
              caseId: `finalize-orig-${f.finding_id.slice(0, 8)}`,
              inputHex: origWireHex,
              timeoutMs: resolved.timeout_ms,
              comparatorConfig: resolved.comparator_config || null,
              protocol: resolved.protocol || 1,
            });
          }

          if (origObs.verdict === "infra_error") {
            finalizeInfraError =
              finalizeInfraError ||
              `finalization infra error on original input: ${origObs.caseResult.message}`;
            stopReason = "infra_error";
            continue;
          }

          // For int-expr-v1, run AST shrinking on the wire AST so minimized output is a minimal valid expression
          let minObs = null;
          if (
            resolved.generator_id === "int-expr-v1" &&
            f.status === "confirmed"
          ) {
            const astRes = await shrinkExprAst({
              bridge,
              target,
              resolved,
              baseDir,
              initialWireHex: minWireHex,
              expectedFindingId: f.finding_id,
              roles: f.roles,
              budget: resolved.campaign_options.shrink_budget || 256,
            });
            minWireHex = astRes.bestWireHex;
            extraShrinkSteps = astRes.steps;
          }

          // Re-verify minimized wire input in fresh process and strictly check verdict & finding_id (R5)
          minObs =
            minWireHex === origWireHex
              ? origObs
              : await evaluateDifferentialCase({
                  bridge,
                  target,
                  baseDir,
                  caseId: `finalize-min-${f.finding_id.slice(0, 8)}`,
                  inputHex: minWireHex,
                  timeoutMs: resolved.timeout_ms,
                  comparatorConfig: resolved.comparator_config || null,
                  protocol: resolved.protocol || 1,
                });

          const origWireSha = isStructured
            ? origGen.wire_sha256
            : f.original_sha256;
          const minWireSha = isStructured
            ? bridge.sha256HexFromHex(minWireHex)
            : f.minimized_sha256;

          const structuredFields = isStructured
            ? {
                choices_hex: f.original_hex,
                choices_sha256: origGen.choices_sha256,
                original_choices_hex: f.original_hex,
                minimized_choices_hex: f.minimized_hex,
                wire_sha256: minWireSha,
                generator_id: resolved.generator_id,
                generator_version: resolved.generator_version,
                codec: resolved.generator_codec,
                grammar_digest: resolved.generator_digest,
              }
            : {};

          if (isStructured) {
            store.putObjectHex(origWireHex);
            store.putObjectHex(minWireHex);
          }

          if (minObs.verdict === "infra_error") {
            finalizeInfraError =
              finalizeInfraError ||
              `finalization infra error on minimized input: ${minObs.caseResult.message}`;
            stopReason = "infra_error";
            const preservedRecord = {
              schema_version: SCHEMA_VERSION,
              finding_id: f.finding_id,
              property_id: f.property_id,
              kind: f.kind,
              rule_id: f.rule_id,
              roles: f.roles,
              iteration: f.iteration,
              original_sha256: origWireSha,
              minimized_sha256: origWireSha,
              original_hex: origWireHex,
              minimized_hex: origWireHex,
              status: "unconfirmed",
              shrink_steps: f.shrink_steps + extraShrinkSteps,
              duplicates: f.duplicates,
              ...structuredFields,
              original: {
                reference: formatOutcomeValue(origObs.refResponse),
                candidate: formatOutcomeValue(origObs.candResponse),
              },
              minimized: {
                reference: formatOutcomeValue(origObs.refResponse),
                candidate: formatOutcomeValue(origObs.candResponse),
              },
            };
            store.writeFinding(effectiveRunId, preservedRecord);
            findingRefs.push({
              finding_id: f.finding_id,
              status: "unconfirmed",
              property_id: f.property_id,
              kind: f.kind,
              rule_id: f.rule_id,
              original_sha256: origWireSha,
              minimized_sha256: origWireSha,
            });
            continue;
          }

          let sameKey = false;
          if (minObs.verdict === "mismatch") {
            const actualKey = bridge.findingId({
              target_id: resolved.target_id,
              property_id: minObs.caseResult.property_id,
              kind: minObs.caseResult.kind,
              rule_id: minObs.caseResult.rule_id,
              roles: f.roles,
            });
            sameKey = actualKey.finding_id === f.finding_id;
          }

          if (f.status === "confirmed" && !sameKey) {
            const flakyRecord = {
              schema_version: SCHEMA_VERSION,
              finding_id: f.finding_id,
              property_id: f.property_id,
              kind: f.kind,
              rule_id: f.rule_id,
              roles: f.roles,
              iteration: f.iteration,
              original_sha256: origWireSha,
              minimized_sha256: origWireSha,
              original_hex: origWireHex,
              minimized_hex: origWireHex,
              status: "flaky",
              shrink_steps: f.shrink_steps + extraShrinkSteps,
              duplicates: f.duplicates,
              ...structuredFields,
              original: {
                reference: formatOutcomeValue(origObs.refResponse),
                candidate: formatOutcomeValue(origObs.candResponse),
              },
              minimized: {
                reference: formatOutcomeValue(origObs.refResponse),
                candidate: formatOutcomeValue(origObs.candResponse),
              },
            };
            store.writeFinding(effectiveRunId, flakyRecord);
            finalFlakyFindings.push(flakyRecord);
            continue;
          }

          const findingRecord = {
            schema_version: SCHEMA_VERSION,
            finding_id: f.finding_id,
            property_id: f.property_id,
            kind: f.kind,
            rule_id: f.rule_id,
            roles: f.roles,
            iteration: f.iteration,
            original_sha256: origWireSha,
            minimized_sha256: minWireSha,
            original_hex: origWireHex,
            minimized_hex: minWireHex,
            status: f.status,
            shrink_steps: f.shrink_steps + extraShrinkSteps,
            duplicates: f.duplicates,
            ...structuredFields,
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
            original_sha256: origWireSha,
            minimized_sha256: minWireSha,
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
          schema_version: SCHEMA_VERSION,
          run_id: effectiveRunId,
          manifest_identity: resolved.identity,
          target_id: resolved.target_id,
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

      // Evaluate step: generate wire ONCE on host from choices
      const { case_id: caseId, phase, input_hex: choicesHex } = step;
      let genOut;
      try {
        genOut = generateWireOnce(bridge, resolved, choicesHex);
      } catch (err) {
        bridge.campaignSubmit(handle, caseId, {
          tag: "reject",
          code: `generator_failed:${err.message}`,
        });
        continue;
      }
      const wireHex = genOut.wire_hex;

      if (recordInputs && (phase === "seed" || phase === "explore")) {
        executedInputs.push(wireHex);
      }

      const evalRes = await evaluateDifferentialCase({
        bridge,
        target,
        baseDir,
        caseId,
        inputHex: wireHex,
        timeoutMs: resolved.timeout_ms,
        comparatorConfig: resolved.comparator_config || null,
        protocol: resolved.protocol || 1,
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

      if (evalRes.caseResult.tag === "fail") {
        store.putObjectHex(wireHex);
        lastObservedByWireHex.set(wireHex, evalRes);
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
  allowComparatorChange = false,
}) {
  const bridge = await loadBridge();
  const store = new TargetStore(storeBaseDir, resolved.target_id);
  const finding = store.readFinding(runId, findingId);

  const expectedRuleId = finding.rule_id || "exact-v1";
  const actualRuleId = resolved.comparator_rule_id || "exact-v1";
  const comparatorChanged = expectedRuleId !== actualRuleId;
  const comparatorDiff = comparatorChanged
    ? {
        expected_rule_id: expectedRuleId,
        actual_rule_id: actualRuleId,
      }
    : null;

  if (comparatorChanged && !allowComparatorChange) {
    return {
      finding_id: finding.finding_id,
      run_id: runId,
      input_mode: inputMode,
      status: "comparator_mismatch",
      comparator_diff: comparatorDiff,
      error: `Comparator rule_id changed from ${expectedRuleId} to ${actualRuleId}. Pass --allow-comparator-change to override.`,
      results: [],
      exitCode: 2,
    };
  }

  const targetsToRun = [];
  if (inputMode === "original" || inputMode === "both") {
    targetsToRun.push({ label: "original", hex: finding.original_hex });
  }
  if (inputMode === "minimized" || inputMode === "both") {
    targetsToRun.push({ label: "minimized", hex: finding.minimized_hex });
  }
  if (targetsToRun.length === 0) {
    throw new Error(
      `Invalid --input mode "${inputMode}" (expected original|minimized|both)`,
    );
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
      comparatorConfig: resolved.comparator_config || null,
      protocol: resolved.protocol || 1,
    });

    if (evalRes.verdict === "infra_error") {
      results.push({
        input: item.label,
        input_hex: item.hex,
        status: "infra_error",
        error: evalRes.caseResult.message,
      });
      exitCode = mergeExitCode(exitCode, 2);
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
        rule_id: evalRes.ruleId,
        reference: formatOutcomeValue(evalRes.refResponse),
        candidate: formatOutcomeValue(evalRes.candResponse),
      });
      exitCode = mergeExitCode(exitCode, 1);
    } else if (
      evalRes.verdict === "matched_value" ||
      evalRes.verdict === "matched_error"
    ) {
      results.push({
        input: item.label,
        input_hex: item.hex,
        status: "resolved",
        verdict: evalRes.verdict,
        reference: formatOutcomeValue(evalRes.refResponse),
        candidate: formatOutcomeValue(evalRes.candResponse),
      });
      exitCode = mergeExitCode(exitCode, 0);
    } else {
      results.push({
        input: item.label,
        input_hex: item.hex,
        status: "inconclusive",
        verdict: evalRes.verdict,
        reason: evalRes.skipReason || evalRes.caseResult.code || evalRes.verdict,
        reference: formatOutcomeValue(evalRes.refResponse),
        candidate: formatOutcomeValue(evalRes.candResponse),
      });
      exitCode = mergeExitCode(exitCode, 3);
    }
  }

  return {
    finding_id: finding.finding_id,
    run_id: runId,
    input_mode: inputMode,
    comparator_diff: comparatorDiff,
    results,
    exitCode,
  };
}
