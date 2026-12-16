import { spawn } from "node:child_process";

export const DEFAULT_TIMEOUT_MS = 1000;
export const DEFAULT_MAX_STDOUT_BYTES = 1024 * 1024; // 1 MiB
export const DEFAULT_MAX_STDERR_BYTES = 64 * 1024; // 64 KiB

const VALID_VALUE_TYPES_V1 = new Set([
  "unit",
  "bool",
  "i32",
  "i64",
  "u64",
  "f64",
  "str",
  "bytes",
]);

const VALID_VALUE_TYPES_V2 = new Set([
  ...VALID_VALUE_TYPES_V1,
  "f64_bits",
]);

/**
 * Encodes a JS number as a 16-character lowercase big-endian IEEE 754 binary64 hex string.
 * Preserves NaN, -0, +0, +Infinity, -Infinity, and subnormals before JSON.stringify.
 */
export function encodeF64Bits(num) {
  const buf = new ArrayBuffer(8);
  const view = new DataView(buf);
  view.setFloat64(0, Number(num), false);
  let hex = "";
  for (let i = 0; i < 8; i++) {
    hex += view.getUint8(i).toString(16).padStart(2, "0");
  }
  return hex;
}

/**
 * Decodes a 16-character lowercase big-endian IEEE 754 binary64 hex string to a JS number.
 */
export function decodeF64Bits(hex16) {
  if (typeof hex16 !== "string" || !/^[0-9a-f]{16}$/.test(hex16)) {
    throw new Error(`Invalid f64_bits hex: ${String(hex16)}`);
  }
  const buf = new ArrayBuffer(8);
  const view = new DataView(buf);
  for (let i = 0; i < 8; i++) {
    view.setUint8(i, parseInt(hex16.slice(i * 2, i * 2 + 2), 16));
  }
  return view.getFloat64(0, false);
}

export function validateProtocolResponse(
  msg,
  expectedCaseId,
  expectedProtocolVersion = null,
) {
  if (!msg || typeof msg !== "object" || Array.isArray(msg)) {
    return "protocol violation: response must be a JSON object";
  }
  if (msg.v !== 1 && msg.v !== 2) {
    return `protocol violation: unsupported version ${String(msg.v)}`;
  }
  if (expectedProtocolVersion !== null && msg.v !== expectedProtocolVersion) {
    return `protocol violation: expected protocol v${expectedProtocolVersion}, got v${String(msg.v)}`;
  }
  if (String(msg.case_id) !== String(expectedCaseId)) {
    return `protocol violation: case_id mismatch (expected ${expectedCaseId}, got ${String(msg.case_id)})`;
  }

  // Protocol v2 optional coverage attribution fields validation
  if (msg.v === 2) {
    if (msg.target_id !== undefined && msg.target_id !== null && typeof msg.target_id !== "string") {
      return "protocol violation: target_id must be a string";
    }
    if (msg.layout_id !== undefined && msg.layout_id !== null && typeof msg.layout_id !== "string") {
      return "protocol violation: layout_id must be a string";
    }
    if (msg.feature_ids !== undefined && msg.feature_ids !== null) {
      if (!Array.isArray(msg.feature_ids)) {
        return "protocol violation: feature_ids must be an array or null";
      }
      for (const fid of msg.feature_ids) {
        if (!Number.isInteger(fid) || fid < 0) {
          return `protocol violation: feature_ids entries must be non-negative integers (got ${String(fid)})`;
        }
      }
    }
  }

  const validTypes = msg.v === 2 ? VALID_VALUE_TYPES_V2 : VALID_VALUE_TYPES_V1;
  const tag = msg.tag;
  if (tag === "value") {
    if (typeof msg.type !== "string" || !validTypes.has(msg.type)) {
      return `protocol violation: unsupported value type ${String(msg.type)} for protocol v${msg.v}`;
    }
    if (msg.type === "i64") {
      if (typeof msg.value !== "string" || !/^-?\d+$/.test(msg.value)) {
        return `protocol violation: i64 value must be a decimal string`;
      }
    } else if (msg.type === "u64") {
      if (typeof msg.value !== "string" || !/^\d+$/.test(msg.value)) {
        return `protocol violation: u64 value must be an unsigned decimal string`;
      }
    } else if (msg.type === "f64_bits") {
      if (typeof msg.value !== "string" || !/^[0-9a-f]{16}$/.test(msg.value)) {
        return `protocol violation: f64_bits value must be 16 lowercase hex chars`;
      }
    } else if (msg.type === "bytes") {
      if (
        typeof msg.value !== "string" ||
        msg.value.length % 2 !== 0 ||
        !/^[0-9a-f]*$/.test(msg.value)
      ) {
        return `protocol violation: bytes value must be even-length lowercase hex`;
      }
    } else if (msg.type === "bool" && typeof msg.value !== "boolean") {
      return `protocol violation: bool value must be boolean`;
    } else if (msg.type === "str" && typeof msg.value !== "string") {
      return `protocol violation: str value must be string`;
    } else if (
      (msg.type === "i32" || msg.type === "f64") &&
      (typeof msg.value !== "number" || !Number.isFinite(msg.value))
    ) {
      return `protocol violation: ${msg.type} value must be a finite number`;
    }
    return null;
  }
  if (tag === "domain_error") {
    if (typeof msg.code !== "string" || msg.code.length === 0) {
      return "protocol violation: domain_error requires non-empty string code";
    }
    return null;
  }
  if (tag === "unsupported") {
    if (typeof msg.reason !== "string" || msg.reason.length === 0) {
      return "protocol violation: unsupported requires non-empty string reason";
    }
    return null;
  }
  if (tag === "reject") {
    return null;
  }
  return `protocol violation: unknown tag ${String(tag)}`;
}

/**
 * Invokes an external Oracle command in a fresh child process using Protocol v1 or v2.
 * Never invokes a shell (`shell: false`).
 */
export function runProtocolV1Oracle({
  command,
  args = [],
  cwd = process.cwd(),
  env = process.env,
  caseId,
  inputHex,
  wireSha256 = null,
  targetId = null,
  protocolVersion = 1,
  strictVersion = false,
  timeoutMs = DEFAULT_TIMEOUT_MS,
  maxStdoutBytes = DEFAULT_MAX_STDOUT_BYTES,
  maxStderrBytes = DEFAULT_MAX_STDERR_BYTES,
}) {
  return new Promise((resolve) => {
    if (typeof command !== "string" || command.length === 0) {
      resolve({
        ok: false,
        infraError: "oracle command must be a non-empty string",
        stderr: "",
      });
      return;
    }
    if (!Array.isArray(args)) {
      resolve({
        ok: false,
        infraError: "oracle args must be an array",
        stderr: "",
      });
      return;
    }

    let child;
    try {
      child = spawn(command, args, {
        cwd,
        env,
        shell: false,
        stdio: ["pipe", "pipe", "pipe"],
      });
    } catch (err) {
      resolve({
        ok: false,
        infraError: `spawn failed: ${err.message}`,
        stderr: "",
      });
      return;
    }

    const stdoutChunks = [];
    const stderrChunks = [];
    let stdoutLen = 0;
    let stderrLen = 0;
    let stdoutOverflow = false;
    let timedOut = false;
    let settled = false;

    const finish = (result) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(result);
    };

    const timer = setTimeout(() => {
      timedOut = true;
      try {
        child.kill("SIGKILL");
      } catch {}
    }, timeoutMs);

    child.on("error", (err) => {
      finish({
        ok: false,
        infraError: `process error: ${err.message}`,
        stderr: Buffer.concat(stderrChunks).toString("utf8"),
      });
    });

    child.stdout.on("data", (chunk) => {
      stdoutLen += chunk.length;
      if (stdoutLen > maxStdoutBytes) {
        stdoutOverflow = true;
        try {
          child.kill("SIGKILL");
        } catch {}
        return;
      }
      stdoutChunks.push(chunk);
    });

    child.stderr.on("data", (chunk) => {
      if (stderrLen < maxStderrBytes) {
        const remaining = maxStderrBytes - stderrLen;
        stderrChunks.push(
          chunk.length > remaining ? chunk.subarray(0, remaining) : chunk,
        );
        stderrLen += Math.min(chunk.length, remaining);
      }
    });

    child.on("close", (code, signal) => {
      const stderr = Buffer.concat(stderrChunks).toString("utf8");
      if (timedOut) {
        finish({
          ok: false,
          infraError: `oracle timed out after ${timeoutMs}ms`,
          stderr,
        });
        return;
      }
      if (stdoutOverflow) {
        finish({
          ok: false,
          infraError: `oracle stdout exceeded ${maxStdoutBytes} bytes limit`,
          stderr,
        });
        return;
      }
      if (signal) {
        finish({
          ok: false,
          infraError: `oracle terminated by signal ${signal}`,
          stderr,
        });
        return;
      }
      if (code !== 0) {
        finish({
          ok: false,
          infraError: `oracle exited with non-zero code ${code}`,
          stderr,
        });
        return;
      }

      const rawStdout = Buffer.concat(stdoutChunks).toString("utf8");
      const lines = rawStdout
        .split(/\r?\n/)
        .map((l) => l.trim())
        .filter((l) => l.length > 0);
      if (lines.length === 0) {
        finish({
          ok: false,
          infraError: "protocol violation: empty stdout response",
          stderr,
        });
        return;
      }
      if (lines.length > 1) {
        finish({
          ok: false,
          infraError: `protocol violation: expected 1 JSON line, got ${lines.length}`,
          stderr,
        });
        return;
      }

      let parsed;
      try {
        parsed = JSON.parse(lines[0]);
      } catch (err) {
        finish({
          ok: false,
          infraError: `protocol violation: invalid JSON (${err.message})`,
          stderr,
        });
        return;
      }

      const validationError = validateProtocolResponse(
        parsed,
        caseId,
        strictVersion ? protocolVersion : null,
      );
      if (validationError) {
        finish({
          ok: false,
          infraError: validationError,
          stderr,
        });
        return;
      }

      finish({
        ok: true,
        response: parsed,
        stderr,
      });
    });

    const reqObj = {
      v: protocolVersion,
      case_id: String(caseId),
      input_hex: inputHex,
    };
    if (wireSha256) reqObj.wire_sha256 = wireSha256;
    if (targetId) reqObj.target_id = targetId;
    const requestLine = JSON.stringify(reqObj) + "\n";
    child.stdin.on("error", () => {});
    child.stdin.end(requestLine);
  });
}
