import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import {
  cpSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");
const CLI = process.env.MOON_FUZZ_BIN
  ? [process.env.MOON_FUZZ_BIN]
  : [process.execPath, path.join(REPO_ROOT, "cli/main.mjs")];
const DIFF_SUM_DIR = path.join(REPO_ROOT, "examples/diff-sum");
const DIFF_SUM_CFG = path.join(DIFF_SUM_DIR, "moon-fuzz.json");

function runNodeCli(args) {
  const [command, ...prefix] = CLI;
  const res = spawnSync(command, [...prefix, ...args], {
    cwd: REPO_ROOT,
    encoding: "utf8",
  });
  return {
    status: res.status,
    stdout: res.stdout,
    stderr: res.stderr,
  };
}

test("M01-M05 E2E: examples/diff-sum diff -> shrink -> replay -> regression -> cross (js/wasm/wasm-gc)", () => {
  const tmpRoot = mkdtempSync(path.join(os.tmpdir(), "mf-e2e-"));
  const storeDir = path.join(tmpRoot, "store");
  const tmpExampleDir = path.join(tmpRoot, "diff-sum-work");

  try {
    // 1. Differential campaign on examples/diff-sum (seeds: 0102, ffff)
    const diff1 = runNodeCli([
      "diff",
      "sum",
      "--config",
      DIFF_SUM_CFG,
      "--seed",
      "2026",
      "--iterations",
      "100",
      "--run",
      "e2e-run-1",
      "--out",
      storeDir,
    ]);
    assert.equal(diff1.status, 1, `expected exit 1, stderr: ${diff1.stderr}`);
    const report1 = JSON.parse(diff1.stdout);
    assert.equal(report1.stop_reason, "max_findings_reached");
    assert.equal(report1.iterations, 2);
    assert.equal(report1.passes, 1);
    assert.equal(report1.failures, 1);
    assert.equal(report1.confirm_evals, 2);
    assert.equal(report1.verify_evals, 2);
    assert.equal(report1.findings.length, 1);

    const findingId = report1.findings[0].finding_id;
    const findingJsonPath = path.join(
      storeDir,
      "sum",
      "runs",
      "e2e-run-1",
      "findings",
      `${findingId}.json`,
    );
    const finding = JSON.parse(readFileSync(findingJsonPath, "utf8"));
    assert.equal(finding.property_id, "sum.u8");
    assert.equal(finding.kind, "value_mismatch");
    assert.equal(finding.rule_id, "exact-v1");
    assert.equal(finding.status, "confirmed");
    assert.equal(finding.original_hex, "ffff");
    assert.equal(finding.minimized_hex, "01ff");
    assert.equal(finding.original.reference, "510");
    assert.equal(finding.original.candidate, "254");
    assert.equal(finding.minimized.reference, "256");
    assert.equal(finding.minimized.candidate, "0");

    // 2. Determinism check: identical settings produce identical minimized bytes
    const diff2 = runNodeCli([
      "diff",
      "sum",
      "--config",
      DIFF_SUM_CFG,
      "--seed",
      "2026",
      "--iterations",
      "100",
      "--run",
      "e2e-run-2",
      "--out",
      storeDir,
    ]);
    assert.equal(diff2.status, 1);
    const report2 = JSON.parse(diff2.stdout);
    assert.equal(report2.findings[0].finding_id, findingId);
    assert.equal(
      report2.findings[0].minimized_sha256,
      finding.minimized_sha256,
    );

    // 3. Fresh-process replay of both original and minimized inputs
    const replayBuggy = runNodeCli([
      "replay",
      "sum",
      "--config",
      DIFF_SUM_CFG,
      "--run",
      "e2e-run-1",
      "--finding",
      findingId,
      "--input",
      "both",
      "--out",
      storeDir,
    ]);
    assert.equal(replayBuggy.status, 1);
    const replayReport = JSON.parse(replayBuggy.stdout);
    assert.equal(replayReport.results.length, 2);
    assert.equal(replayReport.results[0].status, "reproduced_same");
    assert.equal(replayReport.results[0].reference, "510");
    assert.equal(replayReport.results[0].candidate, "254");
    assert.equal(replayReport.results[1].status, "reproduced_same");
    assert.equal(replayReport.results[1].reference, "256");
    assert.equal(replayReport.results[1].candidate, "0");

    // Replay against fixed candidate resolves the diff (exit code 0)
    const fixedCfgPath = path.join(tmpRoot, "fixed-moon-fuzz.json");
    const fixedCfg = JSON.parse(readFileSync(DIFF_SUM_CFG, "utf8"));
    fixedCfg.targets[0].reference.args = [
      path.join(DIFF_SUM_DIR, "oracle-ref.mjs"),
    ];
    fixedCfg.targets[0].candidate.args = [
      path.join(DIFF_SUM_DIR, "oracle-cand.mjs"),
      "--fixed",
    ];
    writeFileSync(fixedCfgPath, JSON.stringify(fixedCfg, null, 2));
    const replayFixed = runNodeCli([
      "replay",
      "sum",
      "--config",
      fixedCfgPath,
      "--run",
      "e2e-run-1",
      "--finding",
      findingId,
      "--input",
      "both",
      "--out",
      storeDir,
    ]);
    assert.equal(replayFixed.status, 0);
    const replayFixedReport = JSON.parse(replayFixed.stdout);
    assert.equal(replayFixedReport.results[0].status, "resolved");
    assert.equal(replayFixedReport.results[1].status, "resolved");

    // 4. Automatic regression test generation in temp copy of examples/diff-sum
    cpSync(DIFF_SUM_DIR, tmpExampleDir, { recursive: true });
    rmSync(path.join(tmpExampleDir, "_build"), { recursive: true, force: true });

    const gen1 = runNodeCli([
      "regression",
      "generate",
      "sum",
      "--config",
      DIFF_SUM_CFG,
      "--run",
      "e2e-run-1",
      "--finding",
      findingId,
      "--store",
      storeDir,
      "--out",
      tmpExampleDir,
    ]);
    assert.equal(gen1.status, 0, `regression generate failed: ${gen1.stderr}`);
    const gen1Out = JSON.parse(gen1.stdout);
    assert.equal(gen1Out.generated_test, true);
    assert.equal(gen1Out.unchanged, false);
    assert.equal(gen1Out.expected_value, "256");

    // Idempotent regeneration: identical content -> unchanged: true, exit 0
    const gen2 = runNodeCli([
      "regression",
      "generate",
      "sum",
      "--config",
      DIFF_SUM_CFG,
      "--run",
      "e2e-run-1",
      "--finding",
      findingId,
      "--store",
      storeDir,
      "--out",
      tmpExampleDir,
    ]);
    assert.equal(gen2.status, 0);
    const gen2Out = JSON.parse(gen2.stdout);
    assert.equal(gen2Out.unchanged, true);

    // Buggy version MUST fail on assertion (not compilation error)
    const moonTestBuggy = spawnSync("moon", ["test", "--target", "js"], {
      cwd: tmpExampleDir,
      encoding: "utf8",
    });
    assert.notEqual(moonTestBuggy.status, 0);
    const buggyOutput = moonTestBuggy.stdout + moonTestBuggy.stderr;
    assert.match(buggyOutput, /FAILED/);
    assert.match(buggyOutput, /Some\(0\) != Some\(256\)/);

    // Fixed version MUST pass moon test
    const sumMbtPath = path.join(tmpExampleDir, "sum.mbt");
    const fixedSumMbt = readFileSync(sumMbtPath, "utf8").replace(
      "candidate_sum_buggy(input)",
      "candidate_sum_fixed(input)",
    );
    writeFileSync(sumMbtPath, fixedSumMbt, "utf8");
    const moonTestFixed = execFileSync("moon", ["test", "--target", "js"], {
      cwd: tmpExampleDir,
      encoding: "utf8",
    });
    assert.match(moonTestFixed, /passed: 1, failed: 0/);

    // 5. Cross-target consistency across js, wasm, wasm-gc
    const crossOk = runNodeCli([
      "cross",
      "sum",
      "--config",
      DIFF_SUM_CFG,
      "--targets",
      "js,wasm,wasm-gc",
      "--run",
      "e2e-run-1",
      "--out",
      storeDir,
    ]);
    assert.equal(crossOk.status, 0, `cross failed: ${crossOk.stderr}`);
    const crossOkReport = JSON.parse(crossOk.stdout);
    assert.equal(crossOkReport.consistent, true);
    assert.equal(crossOkReport.incomplete, false);
    assert.deepEqual(crossOkReport.divergences, []);
    assert.equal(crossOkReport.cases_evaluated, 3); // 0102, ffff, 01ff

    // Fault-inject 1 backend (wasm) and confirm report pinpoints target + input
    const crossFault = runNodeCli([
      "cross",
      "sum",
      "--config",
      DIFF_SUM_CFG,
      "--targets",
      "js,wasm,wasm-gc",
      "--run",
      "e2e-run-1",
      "--out",
      storeDir,
      "--fault-inject-target",
      "wasm",
    ]);
    assert.equal(crossFault.status, 1);
    const crossFaultReport = JSON.parse(crossFault.stdout);
    assert.equal(crossFaultReport.consistent, false);
    assert.equal(crossFaultReport.incomplete, false);
    assert.equal(crossFaultReport.divergences.length, 2); // (js, wasm) and (wasm, wasm-gc)
    for (const d of crossFaultReport.divergences) {
      assert.ok(d.pair.includes("wasm"));
      assert.equal(d.input_hex, "0102");
      assert.equal(d.kind, "value_mismatch");
    }

    // Unsupported/unavailable target -> exit 2 (incomplete/config error)
    const crossBad = runNodeCli([
      "cross",
      "sum",
      "--config",
      DIFF_SUM_CFG,
      "--targets",
      "js,nonexistent",
      "--out",
      storeDir,
    ]);
    assert.equal(crossBad.status, 2);
  } finally {
    rmSync(tmpRoot, { recursive: true, force: true });
  }
});
