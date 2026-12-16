import test from "node:test";
import assert from "node:assert/strict";
import {
  chmodSync,
  existsSync,
  mkdtempSync,
  mkdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { loadBridge } from "../cli/bridge.mjs";
import { resolveRunOptions } from "../cli/config.mjs";
import { runCrossTarget } from "../cli/cross.mjs";
import { generateRegression } from "../cli/regression.mjs";
import { replayFinding, runCampaign } from "../cli/runner.mjs";
import { SCHEMA_VERSION, TargetStore } from "../cli/store.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");

function makeTmpDir(prefix) {
  return mkdtempSync(path.join(os.tmpdir(), prefix));
}

function writeOracleScript(dir, name, body) {
  const p = path.join(dir, name);
  writeFileSync(p, body, "utf8");
  return p;
}

async function seedConfirmedFinding(store, runId, targetId, origHex, minHex) {
  const bridge = await loadBridge();
  const keyInfo = bridge.findingId({
    target_id: targetId,
    property_id: "prop.test",
    kind: "value_mismatch",
    rule_id: "exact-v1",
    roles: ["reference", "candidate"],
  });
  store.initRun(runId, { schema_version: SCHEMA_VERSION, identity: "id-1" });
  store.writeFinding(runId, {
    finding_id: keyInfo.finding_id,
    property_id: "prop.test",
    kind: "value_mismatch",
    rule_id: "exact-v1",
    roles: ["reference", "candidate"],
    iteration: 1,
    original_hex: origHex,
    minimized_hex: minHex,
    status: "confirmed",
    shrink_steps: 1,
    duplicates: 0,
  });
  return keyInfo.finding_id;
}

// ============================================================================
// R1: replayFinding reject/skipped must be inconclusive (exit 3), priority 2>1>3>0
// ============================================================================
test("R1: replayFinding marks reject and skipped as inconclusive (exit 3) and preserves priority 2 > 1 > 3 > 0 regardless of order", async () => {
  const tmp = makeTmpDir("mf-r1-");
  try {
    const store = new TargetStore(tmp, "r1target");
    const fid = await seedConfirmedFinding(store, "run1", "r1target", "aa", "bb");

    const script = writeOracleScript(
      tmp,
      "oracle.mjs",
      `import { readFileSync } from "node:fs";
const req = JSON.parse(readFileSync(0, "utf8").trim());
const mode = process.argv[2];
const role = process.argv[3];
const hex = req.input_hex;
function out(obj) { process.stdout.write(JSON.stringify({ v: 1, case_id: req.case_id, ...obj }) + "\\n"); }
if (mode === "all_reject") {
  out({ tag: "reject", code: "bad_input" });
} else if (mode === "all_unsupported") {
  out({ tag: "unsupported", reason: "not_impl" });
} else if (mode === "match_and_reject") {
  if (hex === "aa") out({ tag: "value", type: "i64", value: "10" });
  else out({ tag: "reject", code: "bad" });
} else if (mode === "reject_and_match") {
  if (hex === "bb") out({ tag: "value", type: "i64", value: "10" });
  else out({ tag: "reject", code: "bad" });
} else if (mode === "mismatch_and_reject") {
  if (hex === "aa") out({ tag: "value", type: "i64", value: role === "ref" ? "1" : "2" });
  else out({ tag: "reject", code: "bad" });
} else if (mode === "reject_and_mismatch") {
  if (hex === "bb") out({ tag: "value", type: "i64", value: role === "ref" ? "1" : "2" });
  else out({ tag: "reject", code: "bad" });
} else if (mode === "infra_and_mismatch") {
  if (hex === "aa") process.exit(5);
  else out({ tag: "value", type: "i64", value: role === "ref" ? "1" : "2" });
} else if (mode === "mismatch_and_infra") {
  if (hex === "bb") process.exit(5);
  else out({ tag: "value", type: "i64", value: role === "ref" ? "1" : "2" });
}
`,
    );

    const runMode = async (mode) => {
      const target = {
        id: "r1target",
        property_id: "prop.test",
        reference: { command: process.execPath, args: [script, mode, "ref"] },
        candidate: { command: process.execPath, args: [script, mode, "cand"] },
      };
      const resolved = resolveRunOptions(target, {}, tmp);
      return replayFinding({
        target,
        resolved,
        baseDir: tmp,
        storeBaseDir: tmp,
        runId: "run1",
        findingId: fid,
        inputMode: "both",
      });
    };

    const allReject = await runMode("all_reject");
    assert.equal(allReject.exitCode, 3);
    assert.equal(allReject.results[0].status, "inconclusive");
    assert.equal(allReject.results[1].status, "inconclusive");

    const allUnsup = await runMode("all_unsupported");
    assert.equal(allUnsup.exitCode, 3);
    assert.equal(allUnsup.results[0].status, "inconclusive");
    assert.equal(allUnsup.results[1].status, "inconclusive");

    const mr = await runMode("match_and_reject");
    const rm = await runMode("reject_and_match");
    assert.equal(mr.exitCode, 3);
    assert.equal(rm.exitCode, 3);

    const mmr = await runMode("mismatch_and_reject");
    const rmm = await runMode("reject_and_mismatch");
    assert.equal(mmr.exitCode, 1);
    assert.equal(rmm.exitCode, 1);

    const im = await runMode("infra_and_mismatch");
    const mi = await runMode("mismatch_and_infra");
    assert.equal(im.exitCode, 2);
    assert.equal(mi.exitCode, 2);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

// ============================================================================
// R2: cross.mjs per-pair stats, comparable==0 -> consistent=false & exit 3,
//     duplicate targets / <2 distinct targets -> config error, empty input set
// ============================================================================
test("R2: runCrossTarget tracks per-pair stats, flags 0 comparable pairs as inconsistent (exit 3), and rejects duplicate/insufficient targets", async () => {
  const tmp = makeTmpDir("mf-r2-");
  const fakeBinDir = path.join(tmp, "bin");
  mkdirSync(fakeBinDir, { recursive: true });
  const modDir = path.join(tmp, "mod");
  mkdirSync(path.join(modDir, "cross_driver"), { recursive: true });

  // Fake `moon` executable (CJS so it works without package.json)
  const fakeMoon = path.join(fakeBinDir, "moon");
  writeFileSync(
    fakeMoon,
    `#!${process.execPath}
const { readFileSync } = require("node:fs");
const path = require("node:path");
const args = process.argv.slice(2);
const targetIdx = args.indexOf("--target");
const backend = targetIdx >= 0 ? args[targetIdx + 1] : "js";
const mode = process.env.MOON_FAKE_MODE || "all_reject";
const src = readFileSync(path.join(process.cwd(), "cross_driver/inputs.mbt"), "utf8");
const re = /\\((\\d+),\\s*"([0-9a-f]{64})"/g;
let m;
while ((m = re.exec(src)) !== null) {
  const case_id = Number(m[1]);
  const input_sha256 = m[2];
  if (mode === "all_reject") {
    console.log(JSON.stringify({ case_id, input_sha256, tag: "reject", code: "bad" }));
  } else if (mode === "all_unsupported") {
    console.log(JSON.stringify({ case_id, input_sha256, tag: "unsupported", reason: "no_op" }));
  } else if (mode === "partial_inconclusive") {
    if (backend === "wasm-gc") {
      console.log(JSON.stringify({ case_id, input_sha256, tag: "unsupported", reason: "no_gc" }));
    } else {
      console.log(JSON.stringify({ case_id, input_sha256, tag: "value", type: "i64", value: "42" }));
    }
  }
}
`,
    "utf8",
  );
  chmodSync(fakeMoon, 0o755);

  const origPath = process.env.PATH;
  const origMode = process.env.MOON_FAKE_MODE;
  process.env.PATH = `${fakeBinDir}:${origPath}`;

  try {
    const target = {
      id: "r2target",
      seeds: ["0102"],
      cross_driver: {
        module_dir: "mod",
        package: "cross_driver",
        generated_inputs_file: "cross_driver/inputs.mbt",
      },
    };
    const resolved = resolveRunOptions(target, {}, tmp);

    // 1. All reject -> consistent: false, exit_code: 3
    process.env.MOON_FAKE_MODE = "all_reject";
    const rReject = await runCrossTarget({
      target,
      resolved,
      baseDir: tmp,
      storeBaseDir: tmp,
      targets: ["js", "wasm", "wasm-gc"],
      inputsHex: ["0102"],
    });
    assert.equal(rReject.consistent, false);
    assert.equal(rReject.exit_code, 3);
    assert.ok(Array.isArray(rReject.pair_stats));
    assert.equal(rReject.pair_stats.length, 3);
    assert.equal(rReject.pair_stats[0].rejected, 1);

    // 2. All unsupported -> consistent: false, exit_code: 3
    process.env.MOON_FAKE_MODE = "all_unsupported";
    const rUnsup = await runCrossTarget({
      target,
      resolved,
      baseDir: tmp,
      storeBaseDir: tmp,
      targets: ["js", "wasm", "wasm-gc"],
      inputsHex: ["0102"],
    });
    assert.equal(rUnsup.consistent, false);
    assert.equal(rUnsup.exit_code, 3);
    assert.equal(rUnsup.pair_stats[0].skipped, 1);

    // 3. Partial inconclusive (js vs wasm matches, pairs with wasm-gc have 0 comparable) -> consistent: false, exit_code: 3
    process.env.MOON_FAKE_MODE = "partial_inconclusive";
    const rPartial = await runCrossTarget({
      target,
      resolved,
      baseDir: tmp,
      storeBaseDir: tmp,
      targets: ["js", "wasm", "wasm-gc"],
      inputsHex: ["0102"],
    });
    assert.equal(rPartial.consistent, false);
    assert.equal(rPartial.exit_code, 3);

    // 4. Duplicate target names -> config error
    await assert.rejects(
      () =>
        runCrossTarget({
          target,
          resolved,
          baseDir: tmp,
          storeBaseDir: tmp,
          targets: ["js", "js"],
          inputsHex: ["0102"],
        }),
      /duplicate|distinct/i,
    );

    // 5. Empty input set -> consistent: false, exit_code: 3
    const rEmpty = await runCrossTarget({
      target,
      resolved,
      baseDir: tmp,
      storeBaseDir: tmp,
      targets: ["js", "wasm"],
      inputsHex: [],
    });
    assert.equal(rEmpty.cases_evaluated, 0);
    assert.equal(rEmpty.consistent, false);
    assert.equal(rEmpty.exit_code, 3);
  } finally {
    process.env.PATH = origPath;
    if (origMode === undefined) delete process.env.MOON_FAKE_MODE;
    else process.env.MOON_FAKE_MODE = origMode;
    rmSync(tmp, { recursive: true, force: true });
  }
});

// ============================================================================
// R3: store.readFinding detects tampered hex/finding_id BEFORE oracle/regression
// ============================================================================
test("R3: TargetStore.readFinding verifies binary-to-hex consistency and recomputed finding_id before oracle or regression runs", async () => {
  const tmp = makeTmpDir("mf-r3-");
  try {
    const store = new TargetStore(tmp, "r3target");
    const fid = await seedConfirmedFinding(store, "run1", "r3target", "01", "01");

    const findingPath = path.join(
      store.runDir("run1"),
      "findings",
      `${fid}.json`,
    );
    const markerFile = path.join(tmp, "oracle-ran.txt");
    const spyOracle = writeOracleScript(
      tmp,
      "spy-oracle.mjs",
      `import { writeFileSync } from "node:fs";
writeFileSync(${JSON.stringify(markerFile)}, "ran");
process.stdout.write(JSON.stringify({ v: 1, case_id: "1", tag: "value", type: "i64", value: "1" }) + "\\n");
`,
    );

    // Tamper minimized_hex from "01" to "02" while keeping object store binary ("01") intact
    const rec = JSON.parse(readFileSync(findingPath, "utf8"));
    rec.minimized_hex = "02";
    writeFileSync(findingPath, JSON.stringify(rec, null, 2));

    assert.throws(() => store.readFinding("run1", fid), /hex.*mismatch|tamper|corrupt/i);

    const target = {
      id: "r3target",
      reference: { command: process.execPath, args: [spyOracle] },
      candidate: { command: process.execPath, args: [spyOracle] },
    };
    const resolved = resolveRunOptions(target, {}, tmp);

    // replay must fail BEFORE spawning oracle
    await assert.rejects(() =>
      replayFinding({
        target,
        resolved,
        baseDir: tmp,
        storeBaseDir: tmp,
        runId: "run1",
        findingId: fid,
      }),
    );
    assert.equal(existsSync(markerFile), false, "oracle must not run on corrupt finding");

    // regression generate must fail BEFORE spawning oracle or writing files
    const outDir = path.join(tmp, "reg-out");
    await assert.rejects(() =>
      generateRegression({
        target,
        resolved,
        baseDir: tmp,
        storeBaseDir: tmp,
        runId: "run1",
        findingId: fid,
        outDir,
      }),
    );
    assert.equal(existsSync(markerFile), false, "oracle must not run on corrupt finding");
    assert.equal(existsSync(outDir), false, "no regression output dir should be created on corrupt finding");

    // Restore hex, tamper property_id so recomputed finding_id mismatches
    rec.minimized_hex = "01";
    rec.property_id = "prop.tampered";
    writeFileSync(findingPath, JSON.stringify(rec, null, 2));
    assert.throws(() => store.readFinding("run1", fid), /finding_id.*mismatch/i);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

// ============================================================================
// R4: config identity includes cwd, timeout, dependencies, build_id, runtime, bridge
// ============================================================================
test("R4: resolveRunOptions identity reflects candidate.cwd, timeout_ms, explicit dependencies, and build_id", () => {
  const tmp = makeTmpDir("mf-r4-");
  try {
    mkdirSync(path.join(tmp, "dirA"), { recursive: true });
    mkdirSync(path.join(tmp, "dirB"), { recursive: true });
    const depFile = path.join(tmp, "weights.dat");
    writeFileSync(depFile, "v1");
    const oraclePath = path.join(tmp, "oracle.mjs");
    writeFileSync(oraclePath, "// oracle");

    const baseTarget = {
      id: "r4target",
      reference: { command: process.execPath, args: ["oracle.mjs"], cwd: "dirA" },
      candidate: {
        command: process.execPath,
        args: ["oracle.mjs"],
        cwd: "dirA",
        dependencies: ["weights.dat"],
        build_id: "build-1",
      },
      timeout_ms: 1000,
    };

    const rBase = resolveRunOptions(baseTarget, {}, tmp);

    // Changing candidate.cwd MUST change identity
    const rCwd = resolveRunOptions(
      { ...baseTarget, candidate: { ...baseTarget.candidate, cwd: "dirB" } },
      {},
      tmp,
    );
    assert.notEqual(rBase.identity, rCwd.identity);

    // Changing timeout_ms MUST change identity
    const rTimeout = resolveRunOptions(
      { ...baseTarget, timeout_ms: 2500 },
      {},
      tmp,
    );
    assert.notEqual(rBase.identity, rTimeout.identity);

    // Changing build_id MUST change identity
    const rBuildId = resolveRunOptions(
      { ...baseTarget, candidate: { ...baseTarget.candidate, build_id: "build-2" } },
      {},
      tmp,
    );
    assert.notEqual(rBase.identity, rBuildId.identity);

    // Changing explicit dependency file content MUST change identity
    writeFileSync(depFile, "v2");
    const rDepChanged = resolveRunOptions(baseTarget, {}, tmp);
    assert.notEqual(rBase.identity, rDepChanged.identity);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

// ============================================================================
// R5: runCampaign finalization must not save confirmed+null on timeout or match
// ============================================================================
test("R5: runCampaign handles finalization timeout (exit 2) and non-reproducing finalization (flaky quarantine) without saving null confirmed findings", async () => {
  const tmp = makeTmpDir("mf-r5-");
  try {
    // Oracle that fails on explore/confirm/shrink/verify, but times out on finalize-min-*
    const timeoutOracle = writeOracleScript(
      tmp,
      "cand-timeout.mjs",
      `import { readFileSync } from "node:fs";
const req = JSON.parse(readFileSync(0, "utf8").trim());
if (String(req.case_id).startsWith("finalize-")) {
  setTimeout(() => {}, 5000);
} else {
  const buf = Buffer.from(req.input_hex, "hex");
  const val = buf.length >= 1 && buf[0] === 0xff ? "0" : "1";
  process.stdout.write(JSON.stringify({ v: 1, case_id: req.case_id, tag: "value", type: "i64", value: val }) + "\\n");
}
`,
    );
    const refOracle = writeOracleScript(
      tmp,
      "ref.mjs",
      `import { readFileSync } from "node:fs";
const req = JSON.parse(readFileSync(0, "utf8").trim());
process.stdout.write(JSON.stringify({ v: 1, case_id: req.case_id, tag: "value", type: "i64", value: "1" }) + "\\n");
`,
    );

    // Shrink changes "ffff" -> "ff", then finalize-min-* times out
    const target1 = {
      id: "r5timeout",
      property_id: "p5",
      seeds: ["ffff"],
      max_iterations: 5,
      confirm_runs: 0,
      shrink_budget: 16,
      timeout_ms: 150,
      reference: { command: process.execPath, args: [refOracle] },
      candidate: { command: process.execPath, args: [timeoutOracle] },
    };
    const resolved1 = resolveRunOptions(target1, {}, tmp);
    const res1 = await runCampaign({
      target: target1,
      resolved: resolved1,
      baseDir: tmp,
      storeBaseDir: tmp,
      runId: "r5-run-1",
    });
    assert.equal(res1.exitCode, 2);
    assert.ok(res1.report.infra_error);
    for (const fRef of res1.report.findings) {
      assert.notEqual(fRef.status, "confirmed", "timed-out finalization must not save confirmed finding");
      const f = res1.store.readFinding("r5-run-1", fRef.finding_id);
      assert.notEqual(f.minimized.candidate, null);
      assert.notEqual(f.original.candidate, null);
    }

    // Finalize mismatch turning into a match -> quarantined as flaky (exitCode 3), NOT confirmed!
    const flakeOracle = writeOracleScript(
      tmp,
      "cand-flake.mjs",
      `import { readFileSync } from "node:fs";
const req = JSON.parse(readFileSync(0, "utf8").trim());
if (String(req.case_id).startsWith("finalize-")) {
  process.stdout.write(JSON.stringify({ v: 1, case_id: req.case_id, tag: "value", type: "i64", value: "1" }) + "\\n");
} else {
  const buf = Buffer.from(req.input_hex, "hex");
  const val = buf.length >= 1 && buf[0] === 0xff ? "0" : "1";
  process.stdout.write(JSON.stringify({ v: 1, case_id: req.case_id, tag: "value", type: "i64", value: val }) + "\\n");
}
`,
    );
    const target2 = {
      id: "r5flake",
      property_id: "p5",
      seeds: ["ffff"],
      max_iterations: 5,
      confirm_runs: 0,
      shrink_budget: 16,
      timeout_ms: 500,
      reference: { command: process.execPath, args: [refOracle] },
      candidate: { command: process.execPath, args: [flakeOracle] },
    };
    const resolved2 = resolveRunOptions(target2, {}, tmp);
    const res2 = await runCampaign({
      target: target2,
      resolved: resolved2,
      baseDir: tmp,
      storeBaseDir: tmp,
      runId: "r5-run-2",
    });
    assert.equal(res2.exitCode, 3);
    assert.equal(res2.report.findings.length, 0);
    assert.equal(res2.report.flaky_findings.length, 1);
    assert.equal(res2.report.flaky_findings[0].status, "flaky");
    assert.equal(res2.report.flaky_findings[0].original_hex, "ffff");
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});
