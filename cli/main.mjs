#!/usr/bin/env node
import { existsSync } from "node:fs";
import path from "node:path";
import {
  DEFAULT_CONFIG_FILE,
  DEFAULT_STORE_DIR,
  findTargetConfig,
  loadConfigFile,
  resolveRunOptions,
} from "./config.mjs";
import { runCrossTarget } from "./cross.mjs";
import { runMultiCampaign } from "./multi.mjs";
import { generateRegression } from "./regression.mjs";
import { replayFinding, runCampaign } from "./runner.mjs";
import { SCHEMA_VERSION, writeJsonAtomic } from "./store.mjs";

const VALUE_OPTIONS = new Set([
  "--config",
  "--out",
  "--store",
  "--seed",
  "--iterations",
  "--max-input-len",
  "--max-mutations",
  "--shrink-budget",
  "--max-findings",
  "--confirm-runs",
  "--timeout",
  "--resume",
  "--run",
  "--finding",
  "--input",
  "--targets",
  "--inputs",
  "--checkpoint-every",
  "--fault-inject-target",
  "--scheduler",
]);

const BOOLEAN_OPTIONS = new Set(["--allow-comparator-change"]);

export function parseArgs(argv) {
  const positionals = [];
  const flags = {};
  for (let i = 0; i < argv.length; i++) {
    const tok = argv[i];
    if (tok.startsWith("--")) {
      if (BOOLEAN_OPTIONS.has(tok)) {
        flags[tok.slice(2)] = true;
        continue;
      }
      if (!VALUE_OPTIONS.has(tok)) {
        throw new Error(`Unknown option: ${tok}`);
      }
      const next = argv[i + 1];
      if (next === undefined || next.startsWith("--")) {
        throw new Error(`Option ${tok} requires a value`);
      }
      flags[tok.slice(2)] = next;
      i += 1;
    } else if (tok.startsWith("-")) {
      throw new Error(`Unknown option: ${tok}`);
    } else {
      positionals.push(tok);
    }
  }
  return { positionals, flags };
}

function cmdInit(configPath) {
  const resolved = path.resolve(configPath);
  if (existsSync(resolved)) {
    throw new Error(
      `Refusing to overwrite existing configuration file: ${resolved}`,
    );
  }
  const starter = {
    schema_version: SCHEMA_VERSION,
    targets: [
      {
        id: "sum",
        version: "0.1.0",
        mode: "diff",
        adapter: "protocol-v1",
        property_id: "sum.u8",
        comparator: "exact-v1",
        seeds: ["0102", "ffff"],
        reference: {
          command: "node",
          args: ["examples/diff-sum/oracle-ref.mjs"],
        },
        candidate: {
          command: "node",
          args: ["examples/diff-sum/oracle-cand.mjs"],
        },
        regression_template: "examples/diff-sum/regression.mbt.tmpl",
        cross_driver: {
          module_dir: "examples/diff-sum",
          package: "cross_driver",
          generated_inputs_file: "cross_driver/inputs.mbt",
        },
      },
    ],
  };
  writeJsonAtomic(resolved, starter);
  return { initialized: resolved, exitCode: 0 };
}

export async function runCli(argv) {
  let parsed;
  try {
    parsed = parseArgs(argv);
  } catch (err) {
    console.error(`Error: ${err.message}`);
    return 2;
  }

  const { positionals, flags } = parsed;
  const cmd = positionals[0];
  const configPath = flags.config || DEFAULT_CONFIG_FILE;
  const storeBaseDir = flags.store || flags.out || DEFAULT_STORE_DIR;

  try {
    if (!cmd || cmd === "help") {
      console.log(
        [
          "Usage: node cli/main.mjs <command> [args] [options]",
          "Commands:",
          "  init",
          "  list",
          "  diff <target> [--seed N] [--iterations N] [--resume RUN] [--out DIR]",
          "  run <target> [--seed N] [--iterations N] [--resume RUN] [--out DIR]",
          "  multi <target> [--scheduler uniform-v1|balanced-v1] [--seed N] [--iterations N] [--resume RUN] [--out DIR]",
          "  replay <target> --run RUN --finding ID [--input original|minimized|both] [--allow-comparator-change]",
          "  regression generate <target> --run RUN --finding ID --out DIR",
          "  cross <target> --targets js,wasm,wasm-gc [--run RUN] [--inputs HEX,...]",
        ].join("\n"),
      );
      return cmd === "help" ? 0 : 2;
    }

    if (cmd === "init") {
      const res = cmdInit(configPath);
      console.log(JSON.stringify(res, null, 2));
      return res.exitCode;
    }

    if (cmd === "list") {
      const config = loadConfigFile(configPath);
      const list = config.data.targets.map((t) => ({
        id: t.id,
        mode: t.mode || "diff",
        property_id: t.property_id || `${t.id}.default`,
        comparator: t.comparator || "exact-v1",
        generator: t.generator || "bytes-v1",
      }));
      console.log(JSON.stringify({ targets: list }, null, 2));
      return 0;
    }

    if (cmd === "diff" || cmd === "run") {
      const targetId = positionals[1];
      if (!targetId) {
        throw new Error(`${cmd} requires a <target> argument`);
      }
      const config = loadConfigFile(configPath);
      const target = findTargetConfig(config, targetId);
      const resolved = resolveRunOptions(
        target,
        {
          seed: flags.seed,
          iterations: flags.iterations,
          maxInputLen: flags["max-input-len"],
          maxMutations: flags["max-mutations"],
          shrinkBudget: flags["shrink-budget"],
          maxFindings: flags["max-findings"],
          confirmRuns: flags["confirm-runs"],
          timeoutMs: flags.timeout,
        },
        config.dir,
      );
      const res = await runCampaign({
        target,
        resolved,
        baseDir: config.dir,
        storeBaseDir,
        runId: flags.run || null,
        resumeRunId: flags.resume || null,
        checkpointEvery: flags["checkpoint-every"]
          ? Number(flags["checkpoint-every"])
          : 50,
      });
      console.log(JSON.stringify(res.report, null, 2));
      return res.exitCode;
    }

    if (cmd === "multi") {
      const targetId = positionals[1];
      if (!targetId) {
        throw new Error("multi requires a <target> argument");
      }
      const config = loadConfigFile(configPath);
      const target = findTargetConfig(config, targetId);
      const resolved = resolveRunOptions(
        target,
        {
          seed: flags.seed,
          iterations: flags.iterations,
          maxInputLen: flags["max-input-len"],
          maxMutations: flags["max-mutations"],
          shrinkBudget: flags["shrink-budget"],
          maxFindings: flags["max-findings"],
          confirmRuns: flags["confirm-runs"],
          timeoutMs: flags.timeout,
          scheduler: flags.scheduler,
        },
        config.dir,
      );
      const res = await runMultiCampaign({
        target,
        resolved,
        baseDir: config.dir,
        storeBaseDir,
        runId: flags.run || null,
        resumeRunId: flags.resume || null,
        checkpointEvery: flags["checkpoint-every"]
          ? Number(flags["checkpoint-every"])
          : 50,
      });
      console.log(JSON.stringify(res.report, null, 2));
      return res.exitCode;
    }

    if (cmd === "replay") {
      const targetId = positionals[1];
      if (!targetId || !flags.run || !flags.finding) {
        throw new Error(
          "replay requires <target> --run <RUN> --finding <ID>",
        );
      }
      const config = loadConfigFile(configPath);
      const target = findTargetConfig(config, targetId);
      const resolved = resolveRunOptions(target, {}, config.dir);
      const res = await replayFinding({
        target,
        resolved,
        baseDir: config.dir,
        storeBaseDir,
        runId: flags.run,
        findingId: flags.finding,
        inputMode: flags.input || "both",
        allowComparatorChange: Boolean(flags["allow-comparator-change"]),
      });
      console.log(JSON.stringify(res, null, 2));
      return res.exitCode;
    }

    if (cmd === "regression") {
      const sub = positionals[1];
      const targetId = positionals[2];
      if (
        sub !== "generate" ||
        !targetId ||
        !flags.run ||
        !flags.finding ||
        !flags.out
      ) {
        throw new Error(
          "Usage: regression generate <target> --run <RUN> --finding <ID> --out <DIR>",
        );
      }
      const config = loadConfigFile(configPath);
      const target = findTargetConfig(config, targetId);
      const resolved = resolveRunOptions(target, {}, config.dir);
      const res = await generateRegression({
        target,
        resolved,
        baseDir: config.dir,
        storeBaseDir: flags.store || DEFAULT_STORE_DIR,
        runId: flags.run,
        findingId: flags.finding,
        outDir: flags.out,
      });
      console.log(JSON.stringify(res, null, 2));
      return res.exitCode;
    }

    if (cmd === "cross") {
      const targetId = positionals[1];
      if (!targetId) {
        throw new Error("cross requires a <target> argument");
      }
      const config = loadConfigFile(configPath);
      const target = findTargetConfig(config, targetId);
      const resolved = resolveRunOptions(target, {}, config.dir);
      const targets = (flags.targets || "js,wasm,wasm-gc")
        .split(",")
        .map((s) => s.trim())
        .filter(Boolean);
      const inputsHex = flags.inputs
        ? flags.inputs
            .split(",")
            .map((s) => s.trim())
            .filter(Boolean)
        : null;
      const report = await runCrossTarget({
        target,
        resolved,
        baseDir: config.dir,
        storeBaseDir,
        targets,
        runId: flags.run || null,
        inputsHex,
        faultInjectTarget: flags["fault-inject-target"] || null,
      });
      console.log(JSON.stringify(report, null, 2));
      return report.exit_code;
    }

    throw new Error(`Unknown command: ${cmd}`);
  } catch (err) {
    console.error(`Error: ${err.message}`);
    return 2;
  }
}

const isMain =
  process.argv[1] &&
  path.resolve(process.argv[1]) ===
    path.resolve(new URL(import.meta.url).pathname);

if (isMain) {
  runCli(process.argv.slice(2)).then((code) => {
    process.exitCode = code;
  });
}
