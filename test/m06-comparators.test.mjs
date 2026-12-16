import assert from "node:assert/strict";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { decodeF64Bits, encodeF64Bits } from "../adapters/protocol-v1.mjs";
import { loadBridge } from "../cli/bridge.mjs";
import { normalizeComparatorConfig, resolveRunOptions } from "../cli/config.mjs";
import { runMultiCampaign } from "../cli/multi.mjs";
import { generateRegression } from "../cli/regression.mjs";
import { replayFinding, runCampaign } from "../cli/runner.mjs";

function mkTempDir(prefix) {
  return mkdtempSync(path.join(os.tmpdir(), prefix));
}

function writeOracle(dir, name, code) {
  const p = path.join(dir, name);
  writeFileSync(p, code, "utf8");
  return p;
}

test("M06A: float-v1 config validation, canonical digest parity with MoonBit, and Protocol v2 f64_bits", async () => {
  const bridge = await loadBridge();

  // Digest parity between Node normalizeComparatorConfig and Pure MoonBit comparatorDigest
  const configs = [
    "exact-v1",
    { id: "float-v1" },
    { id: "float-v1", abs_tol: 1e-12, rel_tol: 1e-9, nan: "unequal", signed_zero: "equal" },
    { id: "float-v1", abs_tol: 1e-11, rel_tol: 1e-9, nan: "equal", signed_zero: "distinct" },
    { id: "json-v1" },
    { id: "json-v1", numbers: "decimal", max_depth: 16, max_bytes: 4096, max_digits: 128, max_exponent: 500 },
  ];
  for (const cfg of configs) {
    const nodeNorm = normalizeComparatorConfig(cfg);
    const mbtNorm = bridge.comparatorDigest(cfg);
    assert.equal(nodeNorm.rule_id, mbtNorm.rule_id);
    assert.equal(nodeNorm.digest, mbtNorm.digest);
    assert.equal(nodeNorm.canonical_json, mbtNorm.canonical_json);
  }

  // Different tolerances produce distinct digests and distinct identities
  const n1 = normalizeComparatorConfig({ id: "float-v1", abs_tol: 1e-12, rel_tol: 1e-9 });
  const n2 = normalizeComparatorConfig({ id: "float-v1", abs_tol: 1e-11, rel_tol: 1e-9 });
  assert.notEqual(n1.digest, n2.digest);
  assert.notEqual(n1.rule_id, n2.rule_id);

  // Invalid float-v1 configs rejected
  assert.throws(() => normalizeComparatorConfig({ id: "float-v1", abs_tol: -1e-6 }), /abs_tol/);
  assert.throws(() => normalizeComparatorConfig({ id: "float-v1", rel_tol: 1.5 }), /rel_tol/);
  assert.throws(() => normalizeComparatorConfig({ id: "float-v1", abs_tol: Number.NaN }), /abs_tol/);
  assert.throws(() => normalizeComparatorConfig({ id: "float-v1", rel_tol: Number.POSITIVE_INFINITY }), /rel_tol/);
  assert.throws(() => normalizeComparatorConfig({ id: "float-v1", nan: "maybe" }), /nan/);
  assert.throws(() => normalizeComparatorConfig({ id: "float-v1", unknown_key: 1 }), /unknown option/);

  // Protocol v2 f64_bits exact bit round-trip (+0.0, -0.0, NaN, Infinity, subnormal)
  const posZeroHex = encodeF64Bits(0.0);
  const negZeroHex = encodeF64Bits(-0.0);
  const posInfHex = encodeF64Bits(Number.POSITIVE_INFINITY);
  const negInfHex = encodeF64Bits(Number.NEGATIVE_INFINITY);
  const nanHex = encodeF64Bits(Number.NaN);
  const subHex = encodeF64Bits(Number.MIN_VALUE);

  assert.equal(posZeroHex, "0000000000000000");
  assert.equal(negZeroHex, "8000000000000000");
  assert.equal(Object.is(decodeF64Bits(negZeroHex), -0), true);
  assert.equal(Number.isNaN(decodeF64Bits(nanHex)), true);
  assert.equal(decodeF64Bits(posInfHex), Number.POSITIVE_INFINITY);
  assert.equal(decodeF64Bits(negInfHex), Number.NEGATIVE_INFINITY);
  assert.equal(decodeF64Bits(subHex), Number.MIN_VALUE);

  // Compare via MoonBit bridge using f64_bits
  const cmpDefault = { id: "float-v1", abs_tol: 0, rel_tol: 0, nan: "unequal", signed_zero: "equal" };
  const cmpStrict = { id: "float-v1", abs_tol: 0, rel_tol: 0, nan: "equal", signed_zero: "distinct" };

  assert.equal(
    bridge.compareOutcomesWithConfig(
      { tag: "value", type: "f64_bits", value: posZeroHex },
      { tag: "value", type: "f64_bits", value: negZeroHex },
      cmpDefault,
    ).verdict,
    "matched_value",
  );
  assert.equal(
    bridge.compareOutcomesWithConfig(
      { tag: "value", type: "f64_bits", value: posZeroHex },
      { tag: "value", type: "f64_bits", value: negZeroHex },
      cmpStrict,
    ).verdict,
    "mismatch",
  );
  assert.equal(
    bridge.compareOutcomesWithConfig(
      { tag: "value", type: "f64_bits", value: nanHex },
      { tag: "value", type: "f64_bits", value: nanHex },
      cmpDefault,
    ).verdict,
    "mismatch",
  );
  assert.equal(
    bridge.compareOutcomesWithConfig(
      { tag: "value", type: "f64_bits", value: nanHex },
      { tag: "value", type: "f64_bits", value: nanHex },
      cmpStrict,
    ).verdict,
    "matched_value",
  );
});

test("M06A: float-v1 campaign, strict resume rejection on tol change, replay comparator diff, and regression fixture fallback", async () => {
  const dir = mkTempDir("mf-m06a-");
  try {
    const refScript = writeOracle(
      dir,
      "ref.mjs",
      `import { readFileSync } from "node:fs";
const req = JSON.parse(readFileSync(0, "utf8"));
const b = Buffer.from(req.input_hex, "hex");
const val = b.length > 0 ? b[0] * 1.0 : 0.0;
const buf = Buffer.allocUnsafe(8); buf.writeDoubleBE(val, 0);
process.stdout.write(JSON.stringify({ v: 2, case_id: req.case_id, tag: "value", type: "f64_bits", value: buf.toString("hex") }) + "\\n");
`,
    );
    const candScript = writeOracle(
      dir,
      "cand.mjs",
      `import { readFileSync } from "node:fs";
const req = JSON.parse(readFileSync(0, "utf8"));
const b = Buffer.from(req.input_hex, "hex");
const val = b.length > 0 ? (b[0] >= 200 ? b[0] + 0.05 : b[0] + 1e-13) : 0.0;
const buf = Buffer.allocUnsafe(8); buf.writeDoubleBE(val, 0);
process.stdout.write(JSON.stringify({ v: 2, case_id: req.case_id, tag: "value", type: "f64_bits", value: buf.toString("hex") }) + "\\n");
`,
    );
    const tmpl = path.join(dir, "dummy.mbt.tmpl");
    writeFileSync(tmpl, 'test "{{TEST_NAME}}" { assert_eq(1, {{EXPECTED_VALUE}}) }\n', "utf8");

    const baseTarget = {
      id: "float-diff",
      version: "0.1.0",
      mode: "diff",
      protocol: 2,
      property_id: "float.diff",
      comparator: { id: "float-v1", abs_tol: 1e-12, rel_tol: 1e-9 },
      seeds: ["01", "c8"],
      reference: { command: "node", args: [refScript] },
      candidate: { command: "node", args: [candScript] },
      regression_template: tmpl,
    };

    const storeDir = path.join(dir, ".moon-fuzz");
    const resolved1 = resolveRunOptions(baseTarget, { iterations: 20, maxFindings: 1 }, dir);
    const run1 = await runCampaign({
      target: baseTarget,
      resolved: resolved1,
      baseDir: dir,
      storeBaseDir: storeDir,
      runId: "r-float",
      checkpointEvery: 1,
    });
    assert.equal(run1.exitCode, 1);
    assert.equal(run1.report.findings.length, 1);
    const fid = run1.report.findings[0].finding_id;

    // Changing abs_tol changes identity -> strict resume fails
    const looseTarget = {
      ...baseTarget,
      comparator: { id: "float-v1", abs_tol: 0.1, rel_tol: 1e-9 },
    };
    const resolvedLoose = resolveRunOptions(looseTarget, { iterations: 20, maxFindings: 1 }, dir);
    assert.notEqual(resolved1.identity, resolvedLoose.identity);

    // Replay with changed comparator fails closed without --allow-comparator-change
    const replayBlocked = await replayFinding({
      target: looseTarget,
      resolved: resolvedLoose,
      baseDir: dir,
      storeBaseDir: storeDir,
      runId: "r-float",
      findingId: fid,
      inputMode: "minimized",
      allowComparatorChange: false,
    });
    assert.equal(replayBlocked.exitCode, 2);
    assert.equal(replayBlocked.status, "comparator_mismatch");
    assert.equal(replayBlocked.comparator_diff.expected_rule_id, resolved1.comparator_rule_id);
    assert.equal(replayBlocked.comparator_diff.actual_rule_id, resolvedLoose.comparator_rule_id);

    // Replay with --allow-comparator-change succeeds and reports comparator_diff + resolved under loose tol
    const replayAllowed = await replayFinding({
      target: looseTarget,
      resolved: resolvedLoose,
      baseDir: dir,
      storeBaseDir: storeDir,
      runId: "r-float",
      findingId: fid,
      inputMode: "minimized",
      allowComparatorChange: true,
    });
    assert.equal(replayAllowed.exitCode, 0);
    assert.ok(replayAllowed.comparator_diff);
    assert.equal(replayAllowed.results[0].status, "resolved");

    // Regression generation falls back to fixture for float-v1 even when template is set
    const regOut = path.join(dir, "reg");
    const reg = await generateRegression({
      target: baseTarget,
      resolved: resolved1,
      baseDir: dir,
      storeBaseDir: storeDir,
      runId: "r-float",
      findingId: fid,
      outDir: regOut,
    });
    assert.equal(reg.generated_test, false);
    assert.match(reg.reason, /does not support comparator "float-v1"/);
    assert.equal(existsSync(reg.fixture_path), true);
    assert.equal(existsSync(reg.instructions_path), true);
    const meta = JSON.parse(readFileSync(reg.instructions_path, "utf8"));
    assert.equal(meta.comparator.id, "float-v1");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("M06A: 3-target pairwise float-v1 comparison detects non-transitivity (0.0 vs 0.7 vs 1.4)", async () => {
  const dir = mkTempDir("mf-m06a-3t-");
  try {
    const mkTarget = (name, val) =>
      writeOracle(
        dir,
        name,
        `import { readFileSync } from "node:fs";
const req = JSON.parse(readFileSync(0, "utf8"));
const buf = Buffer.allocUnsafe(8); buf.writeDoubleBE(${val}, 0);
process.stdout.write(JSON.stringify({ v: 2, case_id: req.case_id, tag: "value", type: "f64_bits", value: buf.toString("hex") }) + "\\n");
`,
      );
    const tA = mkTarget("a.mjs", "0.0");
    const tB = mkTarget("b.mjs", "0.7");
    const tC = mkTarget("c.mjs", "1.4");

    const multiTarget = {
      id: "float-3t",
      version: "0.1.0",
      mode: "multi",
      protocol: 2,
      property_id: "float.3t",
      comparator: { id: "float-v1", abs_tol: 1.0, rel_tol: 0.0 },
      seeds: ["01"],
      targets: [
        { id: "A", command: "node", args: [tA] },
        { id: "B", command: "node", args: [tB] },
        { id: "C", command: "node", args: [tC] },
      ],
    };
    const resolved = resolveRunOptions(multiTarget, { iterations: 5, maxFindings: 1, confirmRuns: 1, shrinkBudget: 4 }, dir);
    const res = await runMultiCampaign({
      target: multiTarget,
      resolved,
      baseDir: dir,
      storeBaseDir: path.join(dir, ".moon-fuzz"),
      runId: "r-3t",
    });
    assert.equal(res.exitCode, 1);
    assert.equal(res.report.findings.length, 1);
    const finding = res.store.readFinding("r-3t", res.report.findings[0].finding_id);
    assert.equal(finding.kind, "value_mismatch");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("M06B: json-v1 normalized comparison, exact decimal, lone surrogate, duplicate key, and JSON Pointer diff", async () => {
  const bridge = await loadBridge();
  const cfg = { id: "json-v1" };

  // Equivalent objects (whitespace, key order, decimal normalization, unicode escapes)
  assert.equal(
    bridge.compareOutcomesWithConfig(
      { tag: "value", type: "str", value: '{"b": 1.00, "a": "\\u0041", "z": -0.0}' },
      { tag: "value", type: "str", value: '{"a":"A","b":1e0,"z":0}' },
      cfg,
    ).verdict,
    "matched_value",
  );

  // Large exact decimal precision (1e100 != 1e100 + 1)
  const big1 = "1" + "0".repeat(100);
  const big2 = "1" + "0".repeat(99) + "1";
  const bigRes = bridge.compareOutcomesWithConfig(
    { tag: "value", type: "str", value: `{"n":${big1}}` },
    { tag: "value", type: "str", value: `{"n":${big2}}` },
    cfg,
  );
  assert.equal(bigRes.verdict, "mismatch");
  assert.equal(bigRes.kind, "value_mismatch");
  assert.match(bigRes.detail, /path=\/n /);

  // RFC 6901 JSON Pointer escaping (~ and /)
  const ptrRes = bridge.compareOutcomesWithConfig(
    { tag: "value", type: "str", value: '{"a/b":{"c~d":[1,2]}}' },
    { tag: "value", type: "str", value: '{"a/b":{"c~d":[1,3]}}' },
    cfg,
  );
  assert.equal(ptrRes.verdict, "mismatch");
  assert.match(ptrRes.detail, /path=\/a~1b\/c~0d\/1 /);

  // Duplicate key -> invalid_output
  const dupRes = bridge.compareOutcomesWithConfig(
    { tag: "value", type: "str", value: '{"a":1,"a":2}' },
    { tag: "value", type: "str", value: '{"a":1}' },
    cfg,
  );
  assert.equal(dupRes.verdict, "mismatch");
  assert.equal(dupRes.kind, "invalid_output");

  // Lone surrogate -> invalid_output
  const surRes = bridge.compareOutcomesWithConfig(
    { tag: "value", type: "str", value: '"\\uD800"' },
    { tag: "value", type: "str", value: '"a"' },
    cfg,
  );
  assert.equal(surRes.verdict, "mismatch");
  assert.equal(surRes.kind, "invalid_output");

  // Depth limit exceeded -> skipped (limit_exceeded)
  const depthRes = bridge.compareOutcomesWithConfig(
    { tag: "value", type: "str", value: "[[[[[1]]]]]" },
    { tag: "value", type: "str", value: "[[[[[1]]]]]" },
    { id: "json-v1", max_depth: 3 },
  );
  assert.equal(depthRes.verdict, "skipped");
  assert.match(depthRes.reason, /json_max_depth_exceeded/);
});
