import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { runProtocolV1Oracle } from "../adapters/protocol-v1.mjs";
import { resolveOracleCommand } from "./config.mjs";
import { TargetStore, writeFileAtomic } from "./store.mjs";

function escapeMoonBitString(str) {
  return String(str)
    .replace(/\\/g, "\\\\")
    .replace(/"/g, '\\"')
    .replace(/\n/g, "\\n")
    .replace(/\r/g, "\\r")
    .replace(/\t/g, "\\t");
}

function bytesHexToMoonBitLiteral(hex) {
  let out = 'b"';
  for (let i = 0; i < hex.length; i += 2) {
    out += `\\x${hex.slice(i, i + 2)}`;
  }
  out += '"';
  return out;
}

function sanitizeIdentifier(str) {
  return String(str).replace(/[^A-Za-z0-9_]/g, "_");
}

function writeFixtureFallback({
  resolved,
  finding,
  runId,
  resolvedOutDir,
  shortId,
  verifiedExpected,
  expectedType,
  reason,
}) {
  const fixturePath = path.join(
    resolvedOutDir,
    `fixture_${sanitizeIdentifier(resolved.target_id)}_${shortId}.bin`,
  );
  const instructionsPath = path.join(
    resolvedOutDir,
    `fixture_${sanitizeIdentifier(resolved.target_id)}_${shortId}.json`,
  );
  const rawBytes = Buffer.from(finding.minimized_hex, "hex");
  if (existsSync(fixturePath)) {
    const existing = readFileSync(fixturePath);
    if (!existing.equals(rawBytes)) {
      throw new Error(
        `Refusing to overwrite existing differing fixture file: ${fixturePath}`,
      );
    }
  } else {
    writeFileAtomic(fixturePath, rawBytes);
  }
  const meta = {
    generated_test: false,
    reason,
    target_id: resolved.target_id,
    finding_id: finding.finding_id,
    property_id: finding.property_id,
    rule_id: finding.rule_id,
    comparator: resolved.comparator_config || { id: "exact-v1" },
    minimized_hex: finding.minimized_hex,
    minimized_sha256: finding.minimized_sha256,
    expected_value: verifiedExpected,
    expected_type: expectedType,
    replay_command: `node cli/main.mjs replay ${resolved.target_id} --run ${runId} --finding ${finding.finding_id} --input minimized`,
  };
  const metaStr = JSON.stringify(meta, null, 2) + "\n";
  if (existsSync(instructionsPath)) {
    const existing = readFileSync(instructionsPath, "utf8");
    if (existing !== metaStr) {
      throw new Error(
        `Refusing to overwrite existing differing metadata file: ${instructionsPath}`,
      );
    }
  } else {
    writeFileAtomic(instructionsPath, metaStr);
  }
  return {
    generated_test: false,
    unchanged: false,
    reason,
    fixture_path: fixturePath,
    instructions_path: instructionsPath,
    expected_value: verifiedExpected,
    exitCode: 0,
  };
}

export async function generateRegression({
  target,
  resolved,
  baseDir,
  storeBaseDir,
  runId,
  findingId,
  outDir,
}) {
  const store = new TargetStore(storeBaseDir, resolved.target_id);
  const finding = store.readFinding(runId, findingId);

  if (finding.status !== "confirmed") {
    throw new Error(
      `Finding ${finding.finding_id} has status "${finding.status}"; only confirmed findings are eligible for automatic regression test generation`,
    );
  }

  let verifiedExpected = null;
  let expectedType = null;
  if (target.reference) {
    const refCmd = resolveOracleCommand(target.reference, baseDir);
    const refRes = await runProtocolV1Oracle({
      ...refCmd,
      caseId: `regression-expected-${finding.finding_id.slice(0, 8)}`,
      inputHex: finding.minimized_hex,
      timeoutMs: resolved.timeout_ms,
      protocol: resolved.protocol || 1,
    });
    if (!refRes.ok) {
      throw new Error(
        `Failed to recompute expected value from reference oracle: ${refRes.infraError}`,
      );
    }
    if (refRes.response.tag === "value") {
      verifiedExpected = String(refRes.response.value);
      expectedType = refRes.response.type;
    }
  }

  const resolvedOutDir = path.resolve(outDir);
  mkdirSync(resolvedOutDir, { recursive: true });
  const shortId = finding.finding_id.slice(0, 12);

  if (!target.regression_template) {
    return writeFixtureFallback({
      resolved,
      finding,
      runId,
      resolvedOutDir,
      shortId,
      verifiedExpected,
      expectedType,
      reason: "no regression_template configured for target",
    });
  }

  // Non-exact comparators (float-v1, json-v1) fall back to fixture unless template explicitly supports them
  const comparatorId = resolved.comparator || "exact-v1";
  const supportedComparators = Array.isArray(target.regression_supported_comparators)
    ? target.regression_supported_comparators
    : ["exact-v1"];
  if (!supportedComparators.includes(comparatorId)) {
    return writeFixtureFallback({
      resolved,
      finding,
      runId,
      resolvedOutDir,
      shortId,
      verifiedExpected,
      expectedType,
      reason: `regression template does not support comparator "${comparatorId}"`,
    });
  }

  const templatePath = path.resolve(baseDir, target.regression_template);
  if (!existsSync(templatePath)) {
    throw new Error(`Regression template not found: ${templatePath}`);
  }
  const template = readFileSync(templatePath, "utf8");

  if (verifiedExpected === null) {
    throw new Error(
      "Unable to determine fixed expected value from minimized input for template rendering",
    );
  }
  if (
    (expectedType === "i64" || expectedType === "i32") &&
    !/^-?\d+$/.test(verifiedExpected)
  ) {
    throw new Error(`Unsafe integer expected value: ${verifiedExpected}`);
  }
  if (expectedType === "u64" && !/^\d+$/.test(verifiedExpected)) {
    throw new Error(`Unsafe unsigned integer expected value: ${verifiedExpected}`);
  }

  const testName = `regression_${sanitizeIdentifier(resolved.target_id)}_${shortId}`;
  const rendered = template
    .replaceAll("{{TEST_NAME}}", escapeMoonBitString(testName))
    .replaceAll("{{FINDING_ID}}", escapeMoonBitString(finding.finding_id))
    .replaceAll("{{PROPERTY_ID}}", escapeMoonBitString(finding.property_id))
    .replaceAll("{{RULE_ID}}", escapeMoonBitString(finding.rule_id))
    .replaceAll("{{INPUT_HEX}}", escapeMoonBitString(finding.minimized_hex))
    .replaceAll(
      "{{INPUT_BYTES_LITERAL}}",
      bytesHexToMoonBitLiteral(finding.minimized_hex),
    )
    .replaceAll("{{EXPECTED_VALUE}}", verifiedExpected);

  const outFile = path.join(resolvedOutDir, `${testName}_test.mbt`);
  if (existsSync(outFile)) {
    const existing = readFileSync(outFile, "utf8");
    if (existing === rendered) {
      return {
        generated_test: true,
        unchanged: true,
        output_path: outFile,
        finding_id: finding.finding_id,
        minimized_hex: finding.minimized_hex,
        expected_value: verifiedExpected,
        exitCode: 0,
      };
    }
    throw new Error(
      `Refusing to overwrite existing file with different content: ${outFile}`,
    );
  }

  writeFileSync(outFile, rendered, "utf8");
  return {
    generated_test: true,
    unchanged: false,
    output_path: outFile,
    finding_id: finding.finding_id,
    minimized_hex: finding.minimized_hex,
    expected_value: verifiedExpected,
    exitCode: 0,
  };
}
