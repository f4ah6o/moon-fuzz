import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import { loadBridge } from "../cli/bridge.mjs";
import { resolveRunOptions } from "../cli/config.mjs";
import { replayFinding, runCampaign } from "../cli/runner.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");

function mkTempDir(prefix) {
  return mkdtempSync(path.join(os.tmpdir(), prefix));
}

test("M07A: sum-pair-v1 connected to examples/diff-sum finds bug, stores structured metadata, and replays from wire", async () => {
  const dir = mkTempDir("mf-m07a-");
  try {
    const target = {
      id: "sum-structured",
      version: "0.1.0",
      mode: "diff",
      property_id: "sum.u8.structured",
      comparator: "exact-v1",
      generator: "sum-pair-v1",
      choice_seeds: ["0102", "ff01"],
      reference: {
        command: "node",
        args: [path.join(REPO_ROOT, "examples/diff-sum/oracle-ref.mjs")],
      },
      candidate: {
        command: "node",
        args: [path.join(REPO_ROOT, "examples/diff-sum/oracle-cand.mjs")],
      },
    };
    const storeDir = path.join(dir, ".moon-fuzz");
    const resolved = resolveRunOptions(
      target,
      { seed: "2026", iterations: 50, maxFindings: 1, confirmRuns: 1 },
      REPO_ROOT,
    );
    const res = await runCampaign({
      target,
      resolved,
      baseDir: REPO_ROOT,
      storeBaseDir: storeDir,
      runId: "r-sum-struct",
    });
    assert.equal(res.exitCode, 1);
    assert.equal(res.report.findings.length, 1);
    const fid = res.report.findings[0].finding_id;
    const finding = res.store.readFinding("r-sum-struct", fid);

    // Structured metadata present and wire bytes are 2 bytes
    assert.equal(finding.generator_id, "sum-pair-v1");
    assert.equal(finding.generator_version, 1);
    assert.equal(typeof finding.choices_sha256, "string");
    assert.equal(finding.choices_sha256.length, 64);
    assert.equal(typeof finding.wire_sha256, "string");
    assert.equal(finding.wire_sha256.length, 64);
    assert.equal(typeof finding.grammar_digest, "string");
    assert.equal(finding.grammar_digest.length, 64);
    assert.equal(finding.minimized_hex.length, 4); // 2 wire bytes

    // Replay directly from wire bytes reproduces the exact same finding
    const replay = await replayFinding({
      target,
      resolved,
      baseDir: REPO_ROOT,
      storeBaseDir: storeDir,
      runId: "r-sum-struct",
      findingId: fid,
      inputMode: "both",
    });
    assert.equal(replay.exitCode, 1);
    assert.equal(replay.results[0].status, "reproduced_same");
    assert.equal(replay.results[1].status, "reproduced_same");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("M07A: 1000-case sum-pair-v1 wire hash sequence is deterministic across continuous run and 400+600 resume", async () => {
  const bridge = await loadBridge();
  const opts = {
    seed: "20260701",
    max_iterations: 1000,
    max_input_len: 16,
    max_mutations_per_step: 4,
    shrink_budget: 64,
    max_findings: 1,
    confirm_runs: 1,
    target_id: "sum-det",
    target_version: "0.1.0",
    roles: ["reference", "candidate"],
  };
  const seedsHex = ["0102", "0304"];
  const identity = "m07a-1000-det-id";

  // Continuous 1000
  const hFull = bridge.campaignNew({ options: opts, seeds_hex: seedsHex, identity });
  const fullWires = [];
  while (true) {
    const step = bridge.campaignNext(hFull);
    if (step.kind === "done") break;
    const out = bridge.generateWire("sum-pair-v1", step.input_hex);
    fullWires.push(out.wire_sha256);
    bridge.campaignSubmit(hFull, step.case_id, { tag: "pass", features: [] });
  }
  bridge.campaignDrop(hFull);
  assert.equal(fullWires.length, 1000);

  // Split 400 + snapshot + restore + 600
  const h1 = bridge.campaignNew({ options: opts, seeds_hex: seedsHex, identity });
  const splitWires = [];
  for (let i = 0; i < 400; i++) {
    const step = bridge.campaignNext(h1);
    const out = bridge.generateWire("sum-pair-v1", step.input_hex);
    splitWires.push(out.wire_sha256);
    bridge.campaignSubmit(h1, step.case_id, { tag: "pass", features: [] });
  }
  const snap = bridge.campaignSnapshot(h1);
  bridge.campaignDrop(h1);

  const h2 = bridge.campaignRestore(snap, identity);
  while (true) {
    const step = bridge.campaignNext(h2);
    if (step.kind === "done") break;
    const out = bridge.generateWire("sum-pair-v1", step.input_hex);
    splitWires.push(out.wire_sha256);
    bridge.campaignSubmit(h2, step.case_id, { tag: "pass", features: [] });
  }
  bridge.campaignDrop(h2);

  assert.deepEqual(splitWires, fullWires);
});

test("M07B: int-expr-v1 1000-case grammar validation, (255+1) differential bug discovery, and AST shrinking", async () => {
  const bridge = await loadBridge();

  // 1000 generated wire strings parse cleanly and stay within default limits (depth<=8, nodes<=127, wire<=4096)
  for (let i = 0; i < 1000; i++) {
    const bytes = Buffer.alloc(16);
    for (let k = 0; k < 16; k++) {
      bytes[k] = (i * 31 + k * 17 + 7) & 0xff;
    }
    const gen = bridge.generateWire({ id: "int-expr-v1" }, bytes.toString("hex"));
    const wireBuf = Buffer.from(gen.wire_hex, "hex");
    assert.ok(wireBuf.length <= 4096);
    const parsed = bridge.exprParseAndEval(gen.wire_hex);
    assert.ok(parsed.depth <= 8);
    assert.ok(parsed.node_count <= 127);
    assert.equal(parsed.wire_text, wireBuf.toString("ascii"));
  }

  // Differential campaign: reference (mod 65536) vs candidate (buggy 8-bit truncation)
  const dir = mkTempDir("mf-m07b-");
  try {
    const evalHelper = `
function parseExpr(str) {
  let i = 0;
  function parseNode() {
    if (str[i] === "(") {
      i++;
      const l = parseNode();
      const op = str[i++];
      const r = parseNode();
      if (str[i++] !== ")") throw new Error("expected )");
      return { kind: "bin", l, op, r };
    }
    let start = i;
    while (i < str.length && str[i] >= "0" && str[i] <= "9") i++;
    if (i === start) throw new Error("expected int");
    return { kind: "int", v: Number(str.slice(start, i)) };
  }
  const ast = parseNode();
  if (i !== str.length) throw new Error("trailing");
  return ast;
}
function evalMod(ast, mod) {
  if (ast.kind === "int") return ((ast.v % mod) + mod) % mod;
  const l = evalMod(ast.l, mod);
  const r = evalMod(ast.r, mod);
  let raw = ast.op === "+" ? l + r : ast.op === "-" ? l - r : l * r;
  return ((raw % mod) + mod) % mod;
}
`;
    const refScript = path.join(dir, "expr-ref.mjs");
    const candScript = path.join(dir, "expr-cand.mjs");
    writeFileSync(
      refScript,
      `import { readFileSync } from "node:fs";
${evalHelper}
const req = JSON.parse(readFileSync(0, "utf8"));
const text = Buffer.from(req.input_hex, "hex").toString("ascii");
const ast = parseExpr(text);
process.stdout.write(JSON.stringify({ v: 1, case_id: req.case_id, tag: "value", type: "i32", value: evalMod(ast, 65536) }) + "\\n");
`,
      "utf8",
    );
    writeFileSync(
      candScript,
      `import { readFileSync } from "node:fs";
${evalHelper}
const req = JSON.parse(readFileSync(0, "utf8"));
const text = Buffer.from(req.input_hex, "hex").toString("ascii");
const ast = parseExpr(text);
process.stdout.write(JSON.stringify({ v: 1, case_id: req.case_id, tag: "value", type: "i32", value: evalMod(ast, 256) }) + "\\n");
`,
      "utf8",
    );

    const target = {
      id: "int-expr",
      version: "0.1.0",
      mode: "diff",
      property_id: "expr.mod65536",
      comparator: "exact-v1",
      generator: { id: "int-expr-v1", max_depth: 8, max_nodes: 127, max_wire_bytes: 4096 },
      choice_seeds: ["01000100ff000100010000"],
      reference: { command: "node", args: [refScript] },
      candidate: { command: "node", args: [candScript] },
    };
    const storeDir = path.join(dir, ".moon-fuzz");
    const resolved = resolveRunOptions(
      target,
      { seed: "2026", iterations: 40, maxFindings: 1, confirmRuns: 1, shrinkBudget: 128 },
      dir,
    );
    const res = await runCampaign({
      target,
      resolved,
      baseDir: dir,
      storeBaseDir: storeDir,
      runId: "r-expr",
    });
    assert.equal(res.exitCode, 1);
    assert.equal(res.report.findings.length, 1);
    const fid = res.report.findings[0].finding_id;
    const finding = res.store.readFinding("r-expr", fid);

    // Minimized wire must be a valid expression, smaller or equal in node_count, and reproduce
    const origParsed = bridge.exprParseAndEval(finding.original_hex);
    const minParsed = bridge.exprParseAndEval(finding.minimized_hex);
    assert.ok(minParsed.node_count <= origParsed.node_count);
    assert.ok(minParsed.node_count <= 3, `expected minimal 3-node AST, got ${minParsed.wire_text}`);
    assert.notEqual(minParsed.value_mod65536, minParsed.value_buggy_u8);

    // Replay directly from minimized wire reproduces
    const replay = await replayFinding({
      target,
      resolved,
      baseDir: dir,
      storeBaseDir: storeDir,
      runId: "r-expr",
      findingId: fid,
      inputMode: "minimized",
    });
    assert.equal(replay.exitCode, 1);
    assert.equal(replay.results[0].status, "reproduced_same");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
