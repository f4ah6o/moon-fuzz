import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { loadBridge } from "../cli/bridge.mjs";
import { resolveRunOptions } from "../cli/config.mjs";
import { MULTI_CHECKPOINT_SCHEMA_VERSION, runMultiCampaign } from "../cli/multi.mjs";

function mkTempDir(prefix) {
  return mkdtempSync(path.join(os.tmpdir(), prefix));
}

function writeScript(dir, name, code) {
  const p = path.join(dir, name);
  writeFileSync(p, code, "utf8");
  return p;
}

test("M08A: real JS V8 coverage + synthetic target, independent feature IDs, and reversed response order invariance", async () => {
  const dir = mkTempDir("mf-m08a-");
  try {
    // Target A: uses real Node inspector V8 precise coverage on a pure JS function
    const realJsCovTarget = writeScript(
      dir,
      "target-js-v8.mjs",
      `import { readFileSync } from "node:fs";
import inspector from "node:inspector";

function branchy(bytes) {
  let acc = 0;
  if (bytes.length === 0) return 0;
  if (bytes[0] > 128) acc += 10;
  else acc += 1;
  if (bytes.length > 1 && bytes[1] % 2 === 0) acc += 20;
  return acc;
}

const req = JSON.parse(readFileSync(0, "utf8"));
const b = Buffer.from(req.input_hex, "hex");

const session = new inspector.Session();
session.connect();
const post = (m, p = {}) => new Promise((res, rej) => session.post(m, p, (e, r) => (e ? rej(e) : res(r))));
await post("Profiler.enable");
await post("Profiler.startPreciseCoverage", { callCount: true, detailed: true });
const out = branchy(b);
const { result } = await post("Profiler.takePreciseCoverage");
await post("Profiler.stopPreciseCoverage");
session.disconnect();

const featureIds = [];
for (const script of result) {
  if (!script.url || !script.url.endsWith("target-js-v8.mjs")) continue;
  for (const fn of script.functions) {
    if (fn.functionName !== "branchy") continue;
    for (const r of fn.ranges) {
      if (r.count > 0) featureIds.push(r.startOffset * 1000 + r.endOffset);
    }
  }
}
process.stdout.write(JSON.stringify({
  v: 2,
  case_id: req.case_id,
  tag: "value",
  type: "i32",
  value: out,
  target_id: "js_real",
  layout_id: "v8-branchy-v1",
  feature_ids: featureIds,
}) + "\\n");
`,
    );

    // Target B: synthetic coverage emitting identical value and overlapping local feature IDs
    const synthTarget = writeScript(
      dir,
      "target-synth.mjs",
      `import { readFileSync } from "node:fs";
const req = JSON.parse(readFileSync(0, "utf8"));
const b = Buffer.from(req.input_hex, "hex");
let acc = 0;
if (b.length > 0) {
  acc += b[0] > 128 ? 10 : 1;
  if (b.length > 1 && b[1] % 2 === 0) acc += 20;
}
const feats = [1];
if (b.length > 0 && b[0] < 64) feats.push(2);
if (b.length > 0 && b[0] >= 64) feats.push(3);
process.stdout.write(JSON.stringify({
  v: 2,
  case_id: req.case_id,
  tag: "value",
  type: "i32",
  value: acc,
  target_id: "synth_b",
  layout_id: "synth-layout-v1",
  feature_ids: feats,
}) + "\\n");
`,
    );

    const multiTarget = {
      id: "m08a-cov",
      version: "0.1.0",
      mode: "multi",
      protocol: 2,
      scheduler: "balanced-v1",
      property_id: "branchy.eq",
      comparator: "exact-v1",
      seeds: ["0102", "9004"],
      targets: [
        { id: "js_real", command: "node", args: [realJsCovTarget], coverage_required: true },
        { id: "synth_b", command: "node", args: [synthTarget], coverage_required: true },
      ],
    };

    const resolved = resolveRunOptions(multiTarget, { seed: "2026", iterations: 12 }, dir);
    const store1 = path.join(dir, "s1");
    const store2 = path.join(dir, "s2");

    const runNormal = await runMultiCampaign({
      target: multiTarget,
      resolved,
      baseDir: dir,
      storeBaseDir: store1,
      runId: "r-normal",
      recordInputs: true,
      reverseResponseOrder: false,
    });
    const runReversed = await runMultiCampaign({
      target: multiTarget,
      resolved,
      baseDir: dir,
      storeBaseDir: store2,
      runId: "r-reversed",
      recordInputs: true,
      reverseResponseOrder: true,
    });

    assert.equal(runNormal.exitCode, 0);
    assert.equal(runReversed.exitCode, 0);
    // Real JS V8 coverage collected non-zero features
    assert.ok(runNormal.report.target_stats[0].unique_features > 0);
    assert.ok(runNormal.report.target_stats[1].unique_features > 0);
    // Order invariance: identical executed inputs and identical target_stats
    assert.deepEqual(runNormal.executedInputs, runReversed.executedInputs);
    assert.deepEqual(runNormal.report.target_stats, runReversed.report.target_stats);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("M08A: missing required coverage and mid-run layout_id change fail closed with exit 2", async () => {
  const dir = mkTempDir("mf-m08a-fail-");
  try {
    const okTarget = writeScript(
      dir,
      "ok.mjs",
      `import { readFileSync } from "node:fs";
const req = JSON.parse(readFileSync(0, "utf8"));
process.stdout.write(JSON.stringify({ v: 2, case_id: req.case_id, tag: "value", type: "i32", value: 1, target_id: "A", layout_id: "lay-a", feature_ids: [1] }) + "\\n");
`,
    );
    const missingCovTarget = writeScript(
      dir,
      "nocov.mjs",
      `import { readFileSync } from "node:fs";
const req = JSON.parse(readFileSync(0, "utf8"));
process.stdout.write(JSON.stringify({ v: 2, case_id: req.case_id, tag: "value", type: "i32", value: 1 }) + "\\n");
`,
    );
    const driftCovTarget = writeScript(
      dir,
      "drift.mjs",
      `import { readFileSync } from "node:fs";
const req = JSON.parse(readFileSync(0, "utf8"));
const lay = req.case_id.startsWith("1-") ? "lay-1" : "lay-2";
process.stdout.write(JSON.stringify({ v: 2, case_id: req.case_id, tag: "value", type: "i32", value: 1, target_id: "B", layout_id: lay, feature_ids: [1] }) + "\\n");
`,
    );

    // Missing required coverage -> exit 2
    const tMissing = {
      id: "m-missing",
      version: "0.1.0",
      mode: "multi",
      protocol: 2,
      seeds: ["01"],
      targets: [
        { id: "A", command: "node", args: [okTarget], coverage_required: true },
        { id: "B", command: "node", args: [missingCovTarget], coverage_required: true },
      ],
    };
    const rMissing = await runMultiCampaign({
      target: tMissing,
      resolved: resolveRunOptions(tMissing, { iterations: 5 }, dir),
      baseDir: dir,
      storeBaseDir: path.join(dir, "s-miss"),
      runId: "r-miss",
    });
    assert.equal(rMissing.exitCode, 2);
    assert.match(rMissing.report.infra_error, /missing required coverage/);

    // Layout ID drift mid-run -> exit 2
    const tDrift = {
      id: "m-drift",
      version: "0.1.0",
      mode: "multi",
      protocol: 2,
      seeds: ["01", "02"],
      targets: [
        { id: "A", command: "node", args: [okTarget], coverage_required: true },
        { id: "B", command: "node", args: [driftCovTarget], coverage_required: true },
      ],
    };
    const rDrift = await runMultiCampaign({
      target: tDrift,
      resolved: resolveRunOptions(tDrift, { iterations: 5 }, dir),
      baseDir: dir,
      storeBaseDir: path.join(dir, "s-drift"),
      runId: "r-drift",
    });
    assert.equal(rDrift.exitCode, 2);
    assert.match(rDrift.report.infra_error, /layout_id changed/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("M08B: Checkpoint v2 400+600 resume equivalence, balanced-v1 quota, and uniform-v1 vs balanced-v1 benchmark", async () => {
  const bridge = await loadBridge();

  // Synthetic 2-target oracle model:
  // Target A ("noisy"): discovers many easy features on almost every byte0 value (floods a shared uniform queue)
  // Target B ("rare"): discovers a rare chain of features only when byte0 == 0xaa, then byte1 == 0xbb, etc.
  function evalSynthetic(inputHex) {
    const b = Buffer.from(inputHex, "hex");
    const b0 = b.length > 0 ? b[0] : 0;
    const b1 = b.length > 1 ? b[1] : 0;
    const b2 = b.length > 2 ? b[2] : 0;
    const featsA = [1000 + b0, 2000 + (b0 ^ b1)];
    const featsB = [];
    if (b0 === 0xaa) {
      featsB.push(1);
      if (b1 === 0xbb) {
        featsB.push(2);
        if (b2 === 0xcc) {
          featsB.push(3);
        }
      }
    }
    return [
      { target_id: "A", layout_id: "lay-a", feature_ids: featsA },
      { target_id: "B", layout_id: "lay-b", feature_ids: featsB },
    ];
  }

  function runPure(scheduler, totalIters, splitAt = null) {
    const baseOpts = {
      seed: "20260808",
      max_iterations: totalIters,
      max_input_len: 16,
      max_mutations_per_step: 4,
      shrink_budget: 32,
      max_findings: 1,
      confirm_runs: 1,
      target_id: `bench-${scheduler}`,
      target_version: "0.1.0",
      roles: ["A", "B"],
    };
    const cfg = {
      options: baseOpts,
      scheduler,
      targets: [
        { id: "A", coverage_required: true },
        { id: "B", coverage_required: true },
      ],
      seeds_hex: ["aa0000", "010203"],
      identity: `id-${scheduler}`,
    };

    const inputs = [];
    let handle = bridge.multiCampaignNew(cfg);
    let snap = null;
    for (let i = 0; i < totalIters; i++) {
      if (splitAt !== null && i === splitAt) {
        snap = bridge.multiCampaignSnapshot(handle);
        assert.equal(snap.schema_version, MULTI_CHECKPOINT_SCHEMA_VERSION);
        bridge.multiCampaignDrop(handle);
        handle = bridge.multiCampaignRestore(snap, cfg.identity);
      }
      const step = bridge.multiCampaignNext(handle);
      if (step.kind === "done") break;
      inputs.push(step.input_hex);
      bridge.multiCampaignSubmit(handle, step.case_id, {
        tag: "all_matched",
        coverage: evalSynthetic(step.input_hex),
      });
    }
    const finalStep = bridge.multiCampaignNext(handle);
    assert.equal(finalStep.kind, "done");
    bridge.multiCampaignDrop(handle);
    return { inputs, summary: finalStep.summary, snap };
  }

  // 1. Continuous 1000 == 400 + Checkpoint v2 + 600 resume for balanced-v1
  const fullBal = runPure("balanced-v1", 1000, null);
  const splitBal = runPure("balanced-v1", 1000, 400);
  assert.deepEqual(splitBal.inputs, fullBal.inputs);
  assert.deepEqual(splitBal.summary, fullBal.summary);
  assert.equal(splitBal.snap.schema_version, 2);

  // 2. Selection quota balance on balanced-v1: |selections(A) - selections(B)| <= 1
  const selA = fullBal.summary.target_stats[0].selections;
  const selB = fullBal.summary.target_stats[1].selections;
  assert.ok(selA > 0 && selB > 0);
  assert.ok(Math.abs(selA - selB) <= 1, `expected |${selA} - ${selB}| <= 1`);

  // 3. Benchmark comparison: uniform-v1 vs balanced-v1
  const fullUni = runPure("uniform-v1", 1000, null);
  assert.equal(fullUni.summary.scheduler, "uniform-v1");
  assert.equal(fullBal.summary.scheduler, "balanced-v1");
  // Under balanced-v1, target B receives balanced parent selections (not starved by A's noisy queue)
  const balBFeats = fullBal.summary.target_stats[1].unique_features;
  const uniBFeats = fullUni.summary.target_stats[1].unique_features;
  assert.ok(
    balBFeats >= uniBFeats,
    `expected balanced-v1 target B features (${balBFeats}) >= uniform-v1 (${uniBFeats})`,
  );
  // Also verify balanced-v1 gave B far more dedicated selections than 0 (uniform-v1 doesn't use target queues)
  assert.ok(selB >= 300, `expected balanced-v1 target B selections >= 300, got ${selB}`);
});
