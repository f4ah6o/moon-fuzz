import { createHash } from "node:crypto";
import { existsSync, readFileSync, statSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { SCHEMA_VERSION, validateTargetId } from "./store.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");

export const DEFAULT_CONFIG_FILE = "moon-fuzz.json";
export const DEFAULT_STORE_DIR = ".moon-fuzz";
export const BRIDGE_VERSION = "3";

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
  generator: "bytes-v1",
  scheduler: "uniform-v1",
  protocol: 1,
  roles: ["reference", "candidate"],
};

function f64ToLowerHex16(num) {
  const buf = Buffer.allocUnsafe(8);
  buf.writeDoubleBE(Object.is(num, -0) ? 0 : num, 0);
  return buf.toString("hex");
}

/**
 * Validates and canonicalizes a comparator specification (`exact-v1`, `float-v1`, `json-v1`).
 * Digest and rule_id match Pure MoonBit `FloatConfig` / `JsonConfig` byte-for-byte.
 */
export function normalizeComparatorConfig(raw) {
  const spec = raw === undefined || raw === null ? "exact-v1" : raw;
  if (spec === "exact-v1" || (typeof spec === "object" && spec.id === "exact-v1")) {
    const canonicalJson = '{"id":"exact-v1"}';
    return {
      id: "exact-v1",
      rule_id: "exact-v1",
      digest: "exact-v1",
      canonical_json: canonicalJson,
      config: { id: "exact-v1" },
      is_default_exact: true,
    };
  }
  if (typeof spec !== "object" || Array.isArray(spec)) {
    throw new Error(
      `Unsupported comparator "${String(spec)}" (supported: exact-v1, float-v1, json-v1)`,
    );
  }
  if (spec.id === "float-v1") {
    const allowed = new Set(["id", "abs_tol", "rel_tol", "nan", "signed_zero"]);
    for (const k of Object.keys(spec)) {
      if (!allowed.has(k)) {
        throw new Error(`float-v1 unknown option: "${k}"`);
      }
    }
    const absTol = spec.abs_tol === undefined ? 0 : Number(spec.abs_tol);
    const relTol = spec.rel_tol === undefined ? 0 : Number(spec.rel_tol);
    const nan = spec.nan === undefined ? "unequal" : String(spec.nan);
    const signedZero =
      spec.signed_zero === undefined ? "equal" : String(spec.signed_zero);

    if (!Number.isFinite(absTol) || absTol < 0) {
      throw new Error(
        `float-v1 abs_tol must be finite and >= 0 (got ${String(spec.abs_tol)})`,
      );
    }
    if (!Number.isFinite(relTol) || relTol < 0 || relTol > 1) {
      throw new Error(
        `float-v1 rel_tol must be finite and in [0, 1] (got ${String(spec.rel_tol)})`,
      );
    }
    if (nan !== "unequal" && nan !== "equal") {
      throw new Error(`float-v1 invalid nan policy: "${nan}"`);
    }
    if (signedZero !== "equal" && signedZero !== "distinct") {
      throw new Error(`float-v1 invalid signed_zero policy: "${signedZero}"`);
    }
    const normAbs = Object.is(absTol, -0) ? 0 : absTol;
    const normRel = Object.is(relTol, -0) ? 0 : relTol;
    const canonicalJson = `{"abs_tol_bits":"${f64ToLowerHex16(normAbs)}","id":"float-v1","nan":"${nan}","rel_tol_bits":"${f64ToLowerHex16(normRel)}","signed_zero":"${signedZero}"}`;
    const digest = createHash("sha256").update(canonicalJson, "utf8").digest("hex");
    return {
      id: "float-v1",
      rule_id: `float-v1:${digest.slice(0, 16)}`,
      digest,
      canonical_json: canonicalJson,
      config: {
        id: "float-v1",
        abs_tol: normAbs,
        rel_tol: normRel,
        nan,
        signed_zero: signedZero,
      },
      is_default_exact: false,
    };
  }
  if (spec.id === "json-v1") {
    const allowed = new Set([
      "id",
      "numbers",
      "max_depth",
      "max_bytes",
      "max_digits",
      "max_exponent",
    ]);
    for (const k of Object.keys(spec)) {
      if (!allowed.has(k)) {
        throw new Error(`json-v1 unknown option: "${k}"`);
      }
    }
    const numbers = spec.numbers === undefined ? "decimal" : String(spec.numbers);
    const maxDepth = spec.max_depth === undefined ? 64 : Number(spec.max_depth);
    const maxBytes =
      spec.max_bytes === undefined ? 1048576 : Number(spec.max_bytes);
    const maxDigits =
      spec.max_digits === undefined ? 1024 : Number(spec.max_digits);
    const maxExponent =
      spec.max_exponent === undefined ? 1000000 : Number(spec.max_exponent);

    if (numbers !== "decimal") {
      throw new Error(
        `json-v1 unsupported numbers mode: "${numbers}" (supported: decimal)`,
      );
    }
    for (const [k, v] of Object.entries({
      max_depth: maxDepth,
      max_bytes: maxBytes,
      max_digits: maxDigits,
      max_exponent: maxExponent,
    })) {
      if (!Number.isInteger(v) || v < 1) {
        throw new Error(`json-v1 ${k} must be an integer >= 1 (got ${String(v)})`);
      }
    }
    const canonicalJson = `{"id":"json-v1","max_bytes":${maxBytes},"max_depth":${maxDepth},"max_digits":${maxDigits},"max_exponent":${maxExponent},"numbers":"${numbers}"}`;
    const digest = createHash("sha256").update(canonicalJson, "utf8").digest("hex");
    return {
      id: "json-v1",
      rule_id: `json-v1:${digest.slice(0, 16)}`,
      digest,
      canonical_json: canonicalJson,
      config: {
        id: "json-v1",
        numbers,
        max_depth: maxDepth,
        max_bytes: maxBytes,
        max_digits: maxDigits,
        max_exponent: maxExponent,
      },
      is_default_exact: false,
    };
  }
  throw new Error(
    `Unsupported comparator "${String(spec.id)}" (supported: exact-v1, float-v1, json-v1)`,
  );
}

/**
 * Validates and canonicalizes a generator specification (`bytes-v1`, `sum-pair-v1`, `int-expr-v1`).
 */
export function normalizeGeneratorConfig(raw) {
  const spec = raw === undefined || raw === null ? "bytes-v1" : raw;
  const id = typeof spec === "string" ? spec : spec?.id;
  if (id === "bytes-v1") {
    const desc = '{"codec":"identity","id":"bytes-v1","version":1}';
    return {
      id: "bytes-v1",
      version: 1,
      codec: "identity",
      digest: createHash("sha256").update(desc, "utf8").digest("hex"),
      config: { id: "bytes-v1" },
      is_default_bytes: true,
    };
  }
  if (id === "sum-pair-v1") {
    const desc = '{"codec":"raw-bytes-v1","id":"sum-pair-v1","version":1}';
    return {
      id: "sum-pair-v1",
      version: 1,
      codec: "raw-bytes-v1",
      digest: createHash("sha256").update(desc, "utf8").digest("hex"),
      config: { id: "sum-pair-v1" },
      is_default_bytes: false,
    };
  }
  if (id === "int-expr-v1") {
    const obj = typeof spec === "object" ? spec : { id: "int-expr-v1" };
    const maxDepth = obj.max_depth === undefined ? 8 : Number(obj.max_depth);
    const maxNodes = obj.max_nodes === undefined ? 127 : Number(obj.max_nodes);
    const maxWireBytes =
      obj.max_wire_bytes === undefined ? 4096 : Number(obj.max_wire_bytes);
    if (!Number.isInteger(maxDepth) || maxDepth < 0) {
      throw new Error(`int-expr-v1 max_depth must be an integer >= 0`);
    }
    if (!Number.isInteger(maxNodes) || maxNodes < 1) {
      throw new Error(`int-expr-v1 max_nodes must be an integer >= 1`);
    }
    if (!Number.isInteger(maxWireBytes) || maxWireBytes < 1) {
      throw new Error(`int-expr-v1 max_wire_bytes must be an integer >= 1`);
    }
    const desc = `{"codec":"ascii-expr-v1","grammar":"Expr=Int|(Expr Op Expr);Op=+|-|*;Int=0..255","id":"int-expr-v1","max_depth":${maxDepth},"max_nodes":${maxNodes},"max_wire_bytes":${maxWireBytes},"version":1}`;
    return {
      id: "int-expr-v1",
      version: 1,
      codec: "ascii-expr-v1",
      digest: createHash("sha256").update(desc, "utf8").digest("hex"),
      config: {
        id: "int-expr-v1",
        max_depth: maxDepth,
        max_nodes: maxNodes,
        max_wire_bytes: maxWireBytes,
      },
      is_default_bytes: false,
    };
  }
  throw new Error(
    `Unsupported generator "${String(id)}" (supported: bytes-v1, sum-pair-v1, int-expr-v1)`,
  );
}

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
  try {
    if (!statSync(filePath).isFile()) return null;
  } catch {
    return null;
  }
  return createHash("sha256").update(readFileSync(filePath)).digest("hex");
}

function bridgeFingerprint() {
  const candidates = [
    path.join(REPO_ROOT, "_build/js/debug/build/bridge/bridge.js"),
    path.join(REPO_ROOT, "_build/js/release/build/bridge/bridge.js"),
    path.join(REPO_ROOT, "src/bridge/bridge.mbt"),
  ];
  for (const p of candidates) {
    const h = hashFileIfExists(p);
    if (h) return `${BRIDGE_VERSION}:${h}`;
  }
  return BRIDGE_VERSION;
}

/**
 * Shared command/cwd/args resolution used identically by both execution and identity hashing (R4).
 */
export function resolveOracleCommand(oracleSpec, baseDir) {
  const resolvedBase = path.resolve(baseDir);
  const cwd = oracleSpec.cwd
    ? path.resolve(resolvedBase, oracleSpec.cwd)
    : resolvedBase;
  const rawCommand = oracleSpec.command;
  let command = rawCommand;
  if (
    typeof rawCommand === "string" &&
    (rawCommand.startsWith(".") ||
      rawCommand.includes("/") ||
      rawCommand.includes("\\")) &&
    !path.isAbsolute(rawCommand)
  ) {
    command = path.resolve(resolvedBase, rawCommand);
  }
  const args = (oracleSpec.args || []).map((a) => {
    if (
      typeof a === "string" &&
      (a.endsWith(".mjs") || a.endsWith(".cjs") || a.endsWith(".js"))
    ) {
      return path.resolve(resolvedBase, a);
    }
    return a;
  });
  return {
    command,
    args,
    cwd,
  };
}

export function oracleBuildHash(oracleSpec, baseDir) {
  if (!oracleSpec) return null;
  const resolved = resolveOracleCommand(oracleSpec, baseDir);
  const resolvedBase = path.resolve(baseDir);
  const h = createHash("sha256");

  let commandHash = null;
  if (
    typeof resolved.command === "string" &&
    resolved.command !== "node" &&
    resolved.command !== process.execPath
  ) {
    commandHash = hashFileIfExists(resolved.command);
  }

  const argFiles = [];
  for (const arg of resolved.args) {
    if (typeof arg === "string" && !arg.startsWith("-")) {
      const candidate = path.isAbsolute(arg)
        ? arg
        : path.resolve(resolvedBase, arg);
      const fh = hashFileIfExists(candidate);
      if (fh) {
        argFiles.push({ path: candidate, sha256: fh });
      }
    }
  }

  const deps = [];
  if (Array.isArray(oracleSpec.dependencies)) {
    for (const dep of oracleSpec.dependencies) {
      const depPath = path.resolve(resolvedBase, String(dep));
      const fh = hashFileIfExists(depPath);
      if (!fh) {
        throw new Error(`Oracle dependency file not found: ${depPath}`);
      }
      deps.push({ path: depPath, sha256: fh });
    }
  }

  const payload = {
    command: resolved.command,
    command_sha256: commandHash,
    args: resolved.args,
    cwd: resolved.cwd,
    arg_files: argFiles,
    dependencies: deps,
    build_id: oracleSpec.build_id ? String(oracleSpec.build_id) : null,
  };
  h.update(JSON.stringify(payload));
  return h.digest("hex");
}

export function resolveRunOptions(
  target,
  cliOverrides = {},
  baseDir = process.cwd(),
) {
  const seedStr = String(cliOverrides.seed ?? target.seed ?? DEFAULTS.seed);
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

  const normCmp = normalizeComparatorConfig(
    cliOverrides.comparator ?? target.comparator ?? DEFAULTS.comparator,
  );
  const normGen = normalizeGeneratorConfig(
    cliOverrides.generator ?? target.generator ?? DEFAULTS.generator,
  );

  const protocol = Number(
    cliOverrides.protocol ?? target.protocol ?? DEFAULTS.protocol,
  );
  if (protocol !== 1 && protocol !== 2) {
    throw new Error(`Unsupported protocol version: ${String(protocol)} (expected 1 or 2)`);
  }

  const scheduler = String(
    cliOverrides.scheduler ?? target.scheduler ?? DEFAULTS.scheduler,
  );
  if (scheduler !== "uniform-v1" && scheduler !== "balanced-v1") {
    throw new Error(
      `Unsupported scheduler "${scheduler}" (supported: uniform-v1, balanced-v1)`,
    );
  }

  const rawSeeds =
    cliOverrides.seedsHex ??
    (!normGen.is_default_bytes && Array.isArray(target.choice_seeds)
      ? target.choice_seeds
      : target.seeds) ?? [""];

  const seedsHex = rawSeeds.map((s) => {
    const clean = String(s).toLowerCase();
    if (clean.length % 2 !== 0 || !/^[0-9a-f]*$/.test(clean)) {
      throw new Error(`Invalid hex seed: "${s}"`);
    }
    return clean;
  });

  const mode = target.mode || "diff";
  const roles =
    target.roles ??
    (Array.isArray(target.targets)
      ? target.targets.map((t) => t.id)
      : DEFAULTS.roles);
  const propertyId = target.property_id ?? `${target.id}.default`;
  const targetVersion = target.version ?? "0.1.0";

  const targetDeps = [];
  if (Array.isArray(target.dependencies)) {
    for (const dep of target.dependencies) {
      const depPath = path.resolve(baseDir, String(dep));
      const fh = hashFileIfExists(depPath);
      if (!fh) {
        throw new Error(`Target dependency file not found: ${depPath}`);
      }
      targetDeps.push({ path: depPath, sha256: fh });
    }
  }

  const buildHashes = {
    reference: oracleBuildHash(target.reference, baseDir),
    candidate: oracleBuildHash(target.candidate, baseDir),
    single: oracleBuildHash(target.oracle, baseDir),
  };

  let multiTargets = null;
  if (Array.isArray(target.targets)) {
    if (target.targets.length < 2) {
      throw new Error("Multi-target config requires at least 2 targets");
    }
    const seenIds = new Set();
    multiTargets = target.targets.map((mt) => {
      if (!mt || typeof mt.id !== "string" || !mt.id) {
        throw new Error("Each multi-target entry must have a non-empty string id");
      }
      if (seenIds.has(mt.id)) {
        throw new Error(`Duplicate multi-target id: "${mt.id}"`);
      }
      seenIds.add(mt.id);
      buildHashes[`target:${mt.id}`] = oracleBuildHash(mt, baseDir);
      return {
        id: mt.id,
        coverage_required: Boolean(mt.coverage_required),
        coverage: mt.coverage || null,
      };
    });
  }

  const seedHashes = seedsHex.map((hex) =>
    createHash("sha256").update(Buffer.from(hex, "hex")).digest("hex"),
  );

  const bridgeDigest = bridgeFingerprint();

  const identityPayload = {
    schema_version: SCHEMA_VERSION,
    target_id: target.id,
    target_version: targetVersion,
    mode,
    property_id: propertyId,
    comparator: normCmp.is_default_exact ? "exact-v1" : normCmp.canonical_json,
    roles,
    rng_version: 1,
    mutator_version: 1,
    coverage_layout_id: target.coverage_layout_id || "none",
    runtime: {
      node: process.version,
      bridge: bridgeDigest,
    },
    build_id: target.build_id ? String(target.build_id) : null,
    dependencies: targetDeps,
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
  };
  if (!normGen.is_default_bytes) {
    identityPayload.generator = normGen.config;
    identityPayload.generator_digest = normGen.digest;
  }
  if (protocol !== 1) {
    identityPayload.protocol = protocol;
  }
  if (mode === "multi" || multiTargets) {
    identityPayload.scheduler = scheduler;
    identityPayload.multi_targets = multiTargets;
  }

  const identity = createHash("sha256")
    .update(JSON.stringify(identityPayload))
    .digest("hex");

  return {
    target_id: target.id,
    target_version: targetVersion,
    mode,
    property_id: propertyId,
    comparator: normCmp.id,
    comparator_config: normCmp.config,
    comparator_rule_id: normCmp.rule_id,
    comparator_digest: normCmp.digest,
    comparator_canonical_json: normCmp.canonical_json,
    generator_id: normGen.id,
    generator_version: normGen.version,
    generator_codec: normGen.codec,
    generator_config: normGen.config,
    generator_digest: normGen.digest,
    protocol,
    scheduler,
    multi_targets: multiTargets,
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
      mode,
      property_id: propertyId,
      comparator: normCmp.config,
      comparator_rule_id: normCmp.rule_id,
      comparator_digest: normCmp.digest,
      generator: normGen.config,
      generator_digest: normGen.digest,
      protocol,
      scheduler,
      roles,
      rng_version: 1,
      mutator_version: 1,
      generator_version: normGen.version,
      coverage_layout_id: target.coverage_layout_id || "none",
      toolchain: {
        node: process.version,
        bridge: bridgeDigest,
      },
      build_id: target.build_id ? String(target.build_id) : null,
      dependencies: targetDeps,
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
