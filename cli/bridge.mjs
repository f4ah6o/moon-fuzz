import { existsSync } from "node:fs";
import { execFileSync } from "node:child_process";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(__dirname, "..");

let cachedBridge = null;

function resolveBridgePath() {
  const candidates = [
    path.join(REPO_ROOT, "_build/js/debug/build/bridge/bridge.js"),
    path.join(REPO_ROOT, "_build/js/release/build/bridge/bridge.js"),
  ];
  for (const p of candidates) {
    if (existsSync(p)) return p;
  }
  return null;
}

export async function loadBridge() {
  if (cachedBridge) return cachedBridge;
  if (typeof MOON_FUZZ_BUNDLED !== "undefined" && MOON_FUZZ_BUNDLED) {
    cachedBridge = wrapBridge(await import("../_build/js/release/build/bridge/bridge.js"));
    return cachedBridge;
  }
  let bridgePath = resolveBridgePath();
  if (!bridgePath) {
    execFileSync("moon", ["build", "--target", "js"], {
      cwd: REPO_ROOT,
      stdio: "pipe",
    });
    bridgePath = resolveBridgePath();
    if (!bridgePath) {
      throw new Error("Failed to build MoonBit JS bridge at _build/js/.../bridge.js");
    }
  }
  const mod = await import(pathToFileURL(bridgePath).href);
  cachedBridge = wrapBridge(mod);
  return cachedBridge;
}

function unwrap(rawJson) {
  const parsed = JSON.parse(rawJson);
  if (!parsed.ok) {
    const err = new Error(parsed.error || "MoonBit bridge error");
    err.code = parsed.error_code || "bridge_error";
    throw err;
  }
  return parsed.data;
}

function wrapBridge(mod) {
  return {
    campaignNew(configObj) {
      return unwrap(mod.campaign_new(JSON.stringify(configObj))).handle;
    },
    campaignNext(handle) {
      return unwrap(mod.campaign_next(handle));
    },
    campaignSubmit(handle, caseId, resultObj) {
      return unwrap(
        mod.campaign_submit(handle, caseId, JSON.stringify(resultObj)),
      );
    },
    campaignSnapshot(handle) {
      return unwrap(mod.campaign_snapshot(handle));
    },
    campaignRestore(snapshotObj, expectedIdentity) {
      return unwrap(
        mod.campaign_restore(JSON.stringify(snapshotObj), expectedIdentity),
      ).handle;
    },
    campaignSummary(handle) {
      return unwrap(mod.campaign_summary(handle));
    },
    campaignDrop(handle) {
      return unwrap(mod.campaign_drop(handle));
    },
    compareOutcomes(refOutcome, candOutcome) {
      return unwrap(
        mod.compare_outcomes_json(
          JSON.stringify(refOutcome),
          JSON.stringify(candOutcome),
        ),
      );
    },
    findingId(keyObj) {
      return unwrap(mod.finding_id_json(JSON.stringify(keyObj)));
    },
    sha256HexFromHex(inputHex) {
      return unwrap(mod.sha256_hex_from_hex(inputHex));
    },
  };
}
