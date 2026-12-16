import test from "node:test";
import assert from "node:assert/strict";
import {
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { runProtocolV1Oracle } from "../adapters/protocol-v1.mjs";
import { loadBridge } from "../cli/bridge.mjs";
import { runCli } from "../cli/main.mjs";
import { generateRegression } from "../cli/regression.mjs";
import { computeFindingId, SCHEMA_VERSION, TargetStore } from "../cli/store.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");

function makeTmpDir(prefix) {
  return mkdtempSync(path.join(os.tmpdir(), prefix));
}

test("protocol-v1 adapter validates responses and rejects violations as infra errors", async () => {
  const ok = await runProtocolV1Oracle({
    command: process.execPath,
    args: [path.join(REPO_ROOT, "examples/diff-sum/oracle-ref.mjs")],
    caseId: "42",
    inputHex: "ffff",
  });
  assert.equal(ok.ok, true);
  assert.deepEqual(ok.response, {
    v: 1,
    case_id: "42",
    tag: "value",
    type: "i64",
    value: "510",
  });

  // Case ID mismatch -> infra error
  const mismatch = await runProtocolV1Oracle({
    command: process.execPath,
    args: [
      "-e",
      'process.stdout.write(JSON.stringify({v:1,case_id:"999",tag:"value",type:"i64",value:"1"})+"\\n")',
    ],
    caseId: "42",
    inputHex: "0102",
  });
  assert.equal(mismatch.ok, false);
  assert.match(mismatch.infraError, /case_id mismatch/);

  // Extra stdout line -> infra error
  const extraLine = await runProtocolV1Oracle({
    command: process.execPath,
    args: [
      "-e",
      'console.log(JSON.stringify({v:1,case_id:"1",tag:"value",type:"i64",value:"1"})); console.log("extra");',
    ],
    caseId: "1",
    inputHex: "0102",
  });
  assert.equal(extraLine.ok, false);
  assert.match(extraLine.infraError, /expected 1 JSON line/);

  // Non-zero exit -> infra error
  const nonZero = await runProtocolV1Oracle({
    command: process.execPath,
    args: ["-e", "process.exit(7)"],
    caseId: "1",
    inputHex: "0102",
  });
  assert.equal(nonZero.ok, false);
  assert.match(nonZero.infraError, /non-zero code 7/);

  // Timeout -> infra error
  const timeout = await runProtocolV1Oracle({
    command: process.execPath,
    args: ["-e", "setTimeout(() => {}, 5000)"],
    caseId: "1",
    inputHex: "0102",
    timeoutMs: 120,
  });
  assert.equal(timeout.ok, false);
  assert.match(timeout.infraError, /timed out/);
});

test("TargetStore rejects invalid target_id, corrupt objects, unknown schema, and identity mismatch", () => {
  const tmp = makeTmpDir("mf-store-");
  try {
    assert.throws(() => new TargetStore(tmp, "../escape"), /Invalid target_id/);
    assert.throws(() => new TargetStore(tmp, "a/b"), /Invalid target_id/);

    const store = new TargetStore(tmp, "sum");
    const digest = store.putObjectHex("01ff");
    assert.equal(store.getObjectVerified(digest).toString("hex"), "01ff");

    // Corrupt object on disk -> rejected
    writeFileSync(store.objectPath(digest), Buffer.from("dead", "hex"));
    assert.throws(() => store.getObjectVerified(digest), /Corrupt object/);

    // Restore valid object, test unknown schema_version
    writeFileSync(store.objectPath(digest), Buffer.from("01ff", "hex"));
    store.initRun("r1", {
      schema_version: SCHEMA_VERSION,
      identity: "id-a",
    });
    writeFileSync(
      path.join(store.runDir("r1"), "checkpoint.json"),
      JSON.stringify({ schema_version: 99, identity: "id-a" }),
    );
    assert.throws(
      () => store.readCheckpointVerified("r1", "id-a"),
      /Unsupported checkpoint schema_version/,
    );

    // Identity mismatch -> rejected
    writeFileSync(
      path.join(store.runDir("r1"), "checkpoint.json"),
      JSON.stringify({ schema_version: 1, identity: "id-a" }),
    );
    assert.throws(
      () => store.readCheckpointVerified("r1", "id-b"),
      /Manifest identity mismatch/,
    );
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("1000-iteration continuous run equals 400 + fault-injected checkpoint + resume 600 via MoonBit bridge", async () => {
  const tmp = makeTmpDir("mf-resume-");
  try {
    const bridge = await loadBridge();
    const store = new TargetStore(tmp, "equiv");
    const identity = "manifest-equiv-v1";
    const config = {
      options: {
        seed: "2026",
        max_iterations: 1000,
        max_input_len: 16,
        max_mutations_per_step: 3,
        shrink_budget: 64,
        max_findings: 1,
        confirm_runs: 2,
        target_id: "equiv",
        target_version: "1.0.0",
        roles: ["reference", "candidate"],
      },
      seeds_hex: ["0102"],
      identity,
    };

    const evalInput = (hex) => {
      const buf = Buffer.from(hex, "hex");
      if (buf.length === 0) return { tag: "pass", features: [0] };
      if (buf[0] === 0x52) return { tag: "reject", code: "starts_R" };
      const features = [1];
      if (buf[0] === 0x42) features.push(2);
      if (buf.length >= 2 && buf[1] === 0x00) features.push(3);
      return { tag: "pass", features };
    };

    // Continuous 1000 iterations
    const h1 = bridge.campaignNew(config);
    const inputs1 = [];
    let sum1 = null;
    while (true) {
      const step = bridge.campaignNext(h1);
      if (step.kind === "done") {
        sum1 = step.summary;
        break;
      }
      inputs1.push(step.input_hex);
      bridge.campaignSubmit(h1, step.case_id, evalInput(step.input_hex));
    }
    bridge.campaignDrop(h1);

    // Split 400 + checkpoint + fault-injected second checkpoint + restore + 600
    store.initRun("r-equiv", { schema_version: 1, identity });
    const h2 = bridge.campaignNew(config);
    const inputs2 = [];
    for (let i = 0; i < 400; i++) {
      const step = bridge.campaignNext(h2);
      assert.equal(step.kind, "evaluate");
      inputs2.push(step.input_hex);
      bridge.campaignSubmit(h2, step.case_id, evalInput(step.input_hex));
    }
    const snap400 = bridge.campaignSnapshot(h2);
    store.writeCheckpoint("r-equiv", snap400);

    // Simulate crash during a subsequent checkpoint write before atomic rename
    assert.throws(
      () =>
        store.writeCheckpoint("r-equiv", snap400, {
          faultHook(stage) {
            if (stage === "before_checkpoint_rename") {
              throw new Error("simulated crash before rename");
            }
          },
        }),
      /simulated crash before rename/,
    );
    bridge.campaignDrop(h2);

    // Recover cleanly from verified checkpoint on disk
    const { snapshot: loaded } = store.readCheckpointVerified(
      "r-equiv",
      identity,
    );
    const h3 = bridge.campaignRestore(loaded, identity);
    let sum2 = null;
    while (true) {
      const step = bridge.campaignNext(h3);
      if (step.kind === "done") {
        sum2 = step.summary;
        break;
      }
      inputs2.push(step.input_hex);
      bridge.campaignSubmit(h3, step.case_id, evalInput(step.input_hex));
    }
    bridge.campaignDrop(h3);

    assert.equal(inputs1.length, 1000);
    assert.deepEqual(inputs2, inputs1);
    assert.deepEqual(sum2, sum1);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("CLI init does not overwrite, list reads config, and unknown options fail with exit 2", async () => {
  const tmp = makeTmpDir("mf-cli-");
  try {
    const cfgPath = path.join(tmp, "moon-fuzz.json");
    const init1 = await runCli(["init", "--config", cfgPath]);
    assert.equal(init1, 0);

    // Second init must refuse to overwrite
    const init2 = await runCli(["init", "--config", cfgPath]);
    assert.equal(init2, 2);

    // list succeeds
    const listCode = await runCli(["list", "--config", cfgPath]);
    assert.equal(listCode, 0);

    // Unknown flag rejected with exit code 2
    const badFlag = await runCli(["list", "--unknown-flag", "1"]);
    assert.equal(badFlag, 2);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("regression generate without template outputs fixture only and does not claim test generated", async () => {
  const tmp = makeTmpDir("mf-notmpl-");
  try {
    const store = new TargetStore(tmp, "sum");
    store.initRun("run-1", { schema_version: 1, identity: "id1" });
    const fid = computeFindingId({ target_id: "sum", property_id: "sum.u8", kind: "value_mismatch", rule_id: "exact-v1", roles: ["reference", "candidate"] });
    store.writeFinding("run-1", {
      finding_id: fid,
      property_id: "sum.u8",
      kind: "value_mismatch",
      rule_id: "exact-v1",
      roles: ["reference", "candidate"],
      iteration: 2,
      original_hex: "ffff",
      minimized_hex: "01ff",
      status: "confirmed",
      shrink_steps: 10,
    });
    const outDir = path.join(tmp, "out");
    const res = await generateRegression({
      target: {
        id: "sum",
        reference: {
          command: process.execPath,
          args: [path.join(REPO_ROOT, "examples/diff-sum/oracle-ref.mjs")],
        },
      },
      resolved: { target_id: "sum", timeout_ms: 1000 },
      baseDir: REPO_ROOT,
      storeBaseDir: tmp,
      runId: "run-1",
      findingId: fid,
      outDir,
    });
    assert.equal(res.generated_test, false);
    assert.equal(res.expected_value, "256");
    const meta = JSON.parse(readFileSync(res.instructions_path, "utf8"));
    assert.equal(meta.generated_test, false);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});
