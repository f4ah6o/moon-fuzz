import { createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { SCHEMA_VERSION, validateTargetId } from "./store.mjs";

export const DEFAULT_CONFIG_FILE = "moon-fuzz.json";
export const DEFAULT_STORE_DIR = ".moon-fuzz";

export const DEFAULTS = {
  seed: "2026",
  max_iterations: 1000,
  max_input_len: 256,
  max_mutations_per_step: 4,
  shrink_budget: 512,
  max_findings: 1,
  confirm_runs: 2,
  timeout_ms: 1000,
  comparator: "exact-v1",
  roles: ["reference", "candidate"],
};

export function loadConfigFile(configPath = DEFAULT_CONFIG_FILE) {
  const resolved = path.resolve(configPath);
  if (!existsSync(resolved)) {
    throw new Error(`Configuration file not found: ${resolved}`);
  }
  const raw = JSON.parse(readFileSync(resolved, "utf8"));
  if (raw.schema_version !== SCHEMA_VERSION) {
    throw new Error(
      `Unsupported moon-fuzz.json schema_version: ${String(raw.schema_version)}`,
    );
  }
  if (!Array.isArray(raw.targets)) {
    throw new Error("moon-fuzz.json must define a targets array");
  }
  return { path: resolved, dir: path.dirname(resolved), data: raw };
}

export function findTargetConfig(config, targetId) {
  validateTargetId(targetId);
  const target = config.data.targets.find((t) => t.id === targetId);
  if (!target) {
    throw new Error(
      `Target "${targetId}" not found in ${config.path}. Available: ${config.data.targets.map((t) => t.id).join(", ")}`,
    );
  }
  return target;
}

function hashFileIfExists(filePath) {
  if (!filePath || !existsSync(filePath)) return null;
  return createHash("sha256").update(readFileSync(filePath)).digest("hex");
}

function oracleBuildHash(oracleSpec, baseDir) {
  if (!oracleSpec) return null;
  const h = createHash("sha256");
  h.update(JSON.stringify({ command: oracleSpec.command, args: oracleSpec.args || [] }));
  for (const arg of oracleSpec.args || []) {
    if (typeof arg === "string" && !arg.startsWith("-")) {
      const candidate = path.resolve(baseDir, arg);
      const fh = hashFileIfExists(candidate);
      if (fh) {
        h.update(arg);
        h.update(fh);
      }
    }
  }
  return h.digest("hex");
}

export function resolveRunOptions(target, cliOverrides = {}, baseDir = process.cwd()) {
  const seedStr = String(
    cliOverrides.seed ?? target.seed ?? DEFAULTS.seed,
  );
  if (!/^\d+$/.test(seedStr)) {
    throw new Error(`Invalid seed "${seedStr}": must be an unsigned integer`);
  }
  const maxIterations = Number(
    cliOverrides.iterations ?? target.max_iterations ?? DEFAULTS.max_iterations,
  );
  const maxInputLen = Number(
    cliOverrides.maxInputLen ?? target.max_input_len ?? DEFAULTS.max_input_len,
  );
  const maxMutations = Number(
    cliOverrides.maxMutations ??
      target.max_mutations_per_step ??
      DEFAULTS.max_mutations_per_step,
  );
  const shrinkBudget = Number(
    cliOverrides.shrinkBudget ?? target.shrink_budget ?? DEFAULTS.shrink_budget,
  );
  const maxFindings = Number(
    cliOverrides.maxFindings ?? target.max_findings ?? DEFAULTS.max_findings,
  );
  const confirmRuns = Number(
    cliOverrides.confirmRuns ?? target.confirm_runs ?? DEFAULTS.confirm_runs,
  );
  const timeoutMs = Number(
    cliOverrides.timeoutMs ?? target.timeout_ms ?? DEFAULTS.timeout_ms,
  );

  for (const [k, v] of Object.entries({
    maxIterations,
    maxInputLen,
    maxMutations,
    shrinkBudget,
    maxFindings,
    confirmRuns,
    timeoutMs,
  })) {
    if (!Number.isInteger(v) || v < 0) {
      throw new Error(`Invalid numeric option ${k}: ${String(v)}`);
    }
  }

  const seedsHex = (cliOverrides.seedsHex ?? target.seeds ?? [""]).map((s) => {
    const clean = String(s).toLowerCase();
    if (clean.length % 2 !== 0 || !/^[0-9a-f]*$/.test(clean)) {
      throw new Error(`Invalid hex seed: "${s}"`);
    }
    return clean;
  });

  const comparator = cliOverrides.comparator ?? target.comparator ?? DEFAULTS.comparator;
  if (comparator !== "exact-v1") {
    throw new Error(`Unsupported comparator "${comparator}" (supported: exact-v1)`);
  }

  const roles = target.roles ?? DEFAULTS.roles;
  const propertyId = target.property_id ?? `${target.id}.default`;
  const targetVersion = target.version ?? "0.1.0";

  const buildHashes = {
    reference: oracleBuildHash(target.reference, baseDir),
    candidate: oracleBuildHash(target.candidate, baseDir),
    single: oracleBuildHash(target.oracle, baseDir),
  };

  const seedHashes = seedsHex.map((hex) =>
    createHash("sha256").update(Buffer.from(hex, "hex")).digest("hex"),
  );

  const identityPayload = {
    schema_version: SCHEMA_VERSION,
    target_id: target.id,
    target_version: targetVersion,
    mode: target.mode || "diff",
    property_id: propertyId,
    comparator,
    roles,
    rng_version: 1,
    mutator_version: 1,
    coverage_layout_id: target.coverage_layout_id || "none",
    build_hashes: buildHashes,
    options: {
      seed: seedStr,
      max_iterations: maxIterations,
      max_input_len: maxInputLen,
      max_mutations_per_step: maxMutations,
      shrink_budget: shrinkBudget,
      max_findings: maxFindings,
      confirm_runs: confirmRuns,
    },
    seed_hashes: seedHashes,
  };

  const identity = createHash("sha256")
    .update(JSON.stringify(identityPayload))
    .digest("hex");

  return {
    target_id: target.id,
    target_version: targetVersion,
    mode: target.mode || "diff",
    property_id: propertyId,
    comparator,
    roles,
    timeout_ms: timeoutMs,
    seeds_hex: seedsHex,
    seed_hashes: seedHashes,
    build_hashes: buildHashes,
    identity,
    campaign_options: {
      seed: seedStr,
      max_iterations: maxIterations,
      max_input_len: maxInputLen,
      max_mutations_per_step: maxMutations,
      shrink_budget: shrinkBudget,
      max_findings: maxFindings,
      confirm_runs: confirmRuns,
      target_id: target.id,
      target_version: targetVersion,
      roles,
    },
    manifest: {
      schema_version: SCHEMA_VERSION,
      identity,
      target_id: target.id,
      target_version: targetVersion,
      mode: target.mode || "diff",
      property_id: propertyId,
      comparator,
      roles,
      rng_version: 1,
      mutator_version: 1,
      generator_version: 1,
      coverage_layout_id: target.coverage_layout_id || "none",
      toolchain: {
        node: process.version,
      },
      build_hashes: buildHashes,
      options: {
        seed: seedStr,
        max_iterations: maxIterations,
        max_input_len: maxInputLen,
        max_mutations_per_step: maxMutations,
        shrink_budget: shrinkBudget,
        max_findings: maxFindings,
        confirm_runs: confirmRuns,
        timeout_ms: timeoutMs,
      },
      seed_hashes: seedHashes,
    },
  };
}
