import { createHash } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  writeFileSync,
} from "node:fs";
import path from "node:path";

export const SCHEMA_VERSION = 1;
const TARGET_ID_RE = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;

export function validateTargetId(targetId) {
  if (typeof targetId !== "string" || !TARGET_ID_RE.test(targetId)) {
    throw new Error(
      `Invalid target_id "${String(targetId)}": must start with alphanumeric and contain only [A-Za-z0-9._-]`,
    );
  }
}

export function sha256Hex(buffer) {
  return createHash("sha256").update(buffer).digest("hex");
}

export function computeFindingId({
  target_id,
  property_id,
  kind,
  rule_id,
  roles,
}) {
  const arr = [
    String(target_id ?? ""),
    String(property_id ?? ""),
    String(kind ?? ""),
    String(rule_id ?? ""),
    ...(Array.isArray(roles) ? roles.map((r) => String(r)) : []),
  ];
  return sha256Hex(Buffer.from(JSON.stringify(arr), "utf8"));
}

export function writeFileAtomic(filePath, content) {
  const dir = path.dirname(filePath);
  mkdirSync(dir, { recursive: true });
  const tmpPath = `${filePath}.tmp.${process.pid}.${Date.now()}.${Math.random()
    .toString(16)
    .slice(2)}`;
  writeFileSync(tmpPath, content);
  renameSync(tmpPath, filePath);
}

export function writeJsonAtomic(filePath, obj) {
  writeFileAtomic(filePath, JSON.stringify(obj, null, 2) + "\n");
}

export class TargetStore {
  constructor(baseDir, targetId) {
    validateTargetId(targetId);
    this.targetId = targetId;
    this.rootDir = path.resolve(baseDir, targetId);
    this.objectsDir = path.join(this.rootDir, "objects");
    this.runsDir = path.join(this.rootDir, "runs");
    mkdirSync(this.objectsDir, { recursive: true });
    mkdirSync(this.runsDir, { recursive: true });
  }

  objectPath(digest) {
    if (typeof digest !== "string" || !/^[0-9a-f]{64}$/.test(digest)) {
      throw new Error(`Invalid object sha256 digest: ${String(digest)}`);
    }
    return path.join(this.objectsDir, `${digest}.bin`);
  }

  putObjectHex(hex) {
    const buf = Buffer.from(hex, "hex");
    return this.putObject(buf);
  }

  putObject(buf) {
    const digest = sha256Hex(buf);
    const objPath = this.objectPath(digest);
    if (!existsSync(objPath)) {
      writeFileAtomic(objPath, buf);
    }
    return digest;
  }

  getObjectVerified(digest) {
    const objPath = this.objectPath(digest);
    if (!existsSync(objPath)) {
      throw new Error(`Missing object in store: ${digest}`);
    }
    const buf = readFileSync(objPath);
    const actual = sha256Hex(buf);
    if (actual !== digest) {
      throw new Error(
        `Corrupt object in store: expected ${digest}, got ${actual}`,
      );
    }
    return buf;
  }

  runDir(runId) {
    if (
      typeof runId !== "string" ||
      runId.length === 0 ||
      runId.includes("/") ||
      runId.includes("\\") ||
      runId.includes("..")
    ) {
      throw new Error(`Invalid run_id: ${String(runId)}`);
    }
    return path.join(this.runsDir, runId);
  }

  initRun(runId, manifest) {
    const dir = this.runDir(runId);
    mkdirSync(path.join(dir, "findings"), { recursive: true });
    writeJsonAtomic(path.join(dir, "manifest.json"), manifest);
    return dir;
  }

  readManifest(runId) {
    const p = path.join(this.runDir(runId), "manifest.json");
    if (!existsSync(p)) {
      throw new Error(`Missing manifest for run ${runId}`);
    }
    const manifest = JSON.parse(readFileSync(p, "utf8"));
    if (manifest.schema_version !== SCHEMA_VERSION) {
      throw new Error(
        `Unsupported manifest schema_version: ${String(manifest.schema_version)}`,
      );
    }
    return manifest;
  }

  writeCheckpoint(runId, snapshot, { faultHook } = {}) {
    // 1. Persist and verify every referenced binary object before updating checkpoint
    const digestsToVerify = new Set();
    for (const hex of snapshot.seeds_hex || []) {
      digestsToVerify.add(this.putObjectHex(hex));
    }
    for (const hex of snapshot.queue_hex || []) {
      digestsToVerify.add(this.putObjectHex(hex));
    }
    for (const entry of snapshot.corpus_entries || []) {
      const digest = this.putObjectHex(entry.hex);
      if (digest !== entry.id) {
        throw new Error(
          `Corpus digest mismatch before checkpoint write: ${entry.id} vs ${digest}`,
        );
      }
      digestsToVerify.add(digest);
    }
    for (const entry of snapshot.all_parents || []) {
      const digest = this.putObjectHex(entry.hex);
      if (digest !== entry.sha) {
        throw new Error(
          `Parent digest mismatch before checkpoint write: ${entry.sha} vs ${digest}`,
        );
      }
      digestsToVerify.add(digest);
    }
    for (const f of [
      ...(snapshot.findings || []),
      ...(snapshot.flaky_findings || []),
    ]) {
      digestsToVerify.add(this.putObjectHex(f.original_hex));
      digestsToVerify.add(this.putObjectHex(f.minimized_hex));
    }
    for (const d of digestsToVerify) {
      this.getObjectVerified(d);
    }

    if (typeof faultHook === "function") {
      faultHook("before_checkpoint_rename");
    }

    const p = path.join(this.runDir(runId), "checkpoint.json");
    writeJsonAtomic(p, snapshot);
  }

  readCheckpointVerified(runId, expectedIdentity, expectedSchemaVersions = [SCHEMA_VERSION]) {
    const manifest = this.readManifest(runId);
    if (expectedIdentity && manifest.identity !== expectedIdentity) {
      throw new Error(
        `Manifest identity mismatch for resume: expected ${expectedIdentity}, got ${manifest.identity}`,
      );
    }
    const p = path.join(this.runDir(runId), "checkpoint.json");
    if (!existsSync(p)) {
      throw new Error(`Missing checkpoint for run ${runId}`);
    }
    let snapshot;
    try {
      snapshot = JSON.parse(readFileSync(p, "utf8"));
    } catch (err) {
      throw new Error(`Corrupt checkpoint JSON: ${err.message}`);
    }
    if (!expectedSchemaVersions.includes(snapshot.schema_version)) {
      throw new Error(
        `Unsupported checkpoint schema_version: ${String(snapshot.schema_version)}`,
      );
    }
    if (expectedIdentity && snapshot.identity !== expectedIdentity) {
      throw new Error(
        `Checkpoint identity mismatch: expected ${expectedIdentity}, got ${snapshot.identity}`,
      );
    }
    // Verify all referenced objects in object store
    for (const entry of snapshot.corpus_entries || []) {
      const buf = this.getObjectVerified(entry.id);
      if (buf.toString("hex") !== String(entry.hex).toLowerCase()) {
        throw new Error(`Object store hex mismatch for corpus entry ${entry.id}`);
      }
    }
    for (const entry of snapshot.all_parents || []) {
      const buf = this.getObjectVerified(entry.sha);
      if (buf.toString("hex") !== String(entry.hex).toLowerCase()) {
        throw new Error(`Object store hex mismatch for parent entry ${entry.sha}`);
      }
    }
    for (const f of [
      ...(snapshot.findings || []),
      ...(snapshot.flaky_findings || []),
    ]) {
      const origBuf = this.getObjectVerified(f.original_sha256);
      if (origBuf.toString("hex") !== String(f.original_hex).toLowerCase()) {
        throw new Error(`Checkpoint finding original_hex mismatch for ${f.finding_id}`);
      }
      const minBuf = this.getObjectVerified(f.minimized_sha256);
      if (minBuf.toString("hex") !== String(f.minimized_hex).toLowerCase()) {
        throw new Error(`Checkpoint finding minimized_hex mismatch for ${f.finding_id}`);
      }
    }
    return { manifest, snapshot };
  }

  writeFinding(runId, findingRecord) {
    const origDigest = this.putObjectHex(findingRecord.original_hex);
    const minDigest = this.putObjectHex(findingRecord.minimized_hex);
    const record = {
      schema_version: SCHEMA_VERSION,
      ...findingRecord,
      original_hex: String(findingRecord.original_hex).toLowerCase(),
      minimized_hex: String(findingRecord.minimized_hex).toLowerCase(),
      original_sha256: origDigest,
      minimized_sha256: minDigest,
    };
    const p = path.join(
      this.runDir(runId),
      "findings",
      `${record.finding_id}.json`,
    );
    writeJsonAtomic(p, record);
    return p;
  }

  readFinding(runId, findingId) {
    if (
      typeof findingId !== "string" ||
      !/^[0-9a-f]{64}$/.test(findingId)
    ) {
      throw new Error(`Invalid finding_id: ${String(findingId)}`);
    }
    const p = path.join(this.runDir(runId), "findings", `${findingId}.json`);
    if (!existsSync(p)) {
      throw new Error(`Finding ${findingId} not found in run ${runId}`);
    }
    let rec;
    try {
      rec = JSON.parse(readFileSync(p, "utf8"));
    } catch (err) {
      throw new Error(`Corrupt finding JSON for ${findingId}: ${err.message}`);
    }
    if (rec.schema_version !== SCHEMA_VERSION) {
      throw new Error(
        `Unsupported finding schema_version: ${String(rec.schema_version)}`,
      );
    }
    if (rec.finding_id !== findingId) {
      throw new Error(
        `Finding finding_id mismatch: requested ${findingId}, recorded ${String(rec.finding_id)}`,
      );
    }
    const recomputedId = computeFindingId({
      target_id: this.targetId,
      property_id: rec.property_id,
      kind: rec.kind,
      rule_id: rec.rule_id,
      roles: rec.roles,
    });
    if (recomputedId !== findingId) {
      throw new Error(
        `Finding finding_id mismatch: expected ${recomputedId} from key, recorded ${findingId}`,
      );
    }
    // Verify referenced binary objects and reconstruct hex to detect metadata tampering
    const origBuf = this.getObjectVerified(rec.original_sha256);
    const reconstructedOrigHex = origBuf.toString("hex");
    if (
      typeof rec.original_hex !== "string" ||
      rec.original_hex.toLowerCase() !== reconstructedOrigHex
    ) {
      throw new Error(
        `Finding original_hex mismatch against verified object ${rec.original_sha256}`,
      );
    }
    const minBuf = this.getObjectVerified(rec.minimized_sha256);
    const reconstructedMinHex = minBuf.toString("hex");
    if (
      typeof rec.minimized_hex !== "string" ||
      rec.minimized_hex.toLowerCase() !== reconstructedMinHex
    ) {
      throw new Error(
        `Finding minimized_hex mismatch against verified object ${rec.minimized_sha256}`,
      );
    }
    return {
      ...rec,
      original_hex: reconstructedOrigHex,
      minimized_hex: reconstructedMinHex,
    };
  }

  writeReport(runId, report) {
    const p = path.join(this.runDir(runId), "report.json");
    writeJsonAtomic(p, report);
    return p;
  }

  readReport(runId) {
    const p = path.join(this.runDir(runId), "report.json");
    if (!existsSync(p)) {
      throw new Error(`Missing report for run ${runId}`);
    }
    return JSON.parse(readFileSync(p, "utf8"));
  }
}
