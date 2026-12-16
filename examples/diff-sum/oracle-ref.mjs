#!/usr/bin/env node
import { createInterface } from "node:readline";

const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.once("line", (line) => {
  const req = JSON.parse(line);
  const buf = Buffer.from(req.input_hex, "hex");
  if (buf.length !== 2) {
    process.stdout.write(
      JSON.stringify({
        v: 1,
        case_id: req.case_id,
        tag: "reject",
        code: "invalid_length",
      }) + "\n",
    );
    return;
  }
  const sum = buf[0] + buf[1];
  process.stdout.write(
    JSON.stringify({
      v: 1,
      case_id: req.case_id,
      tag: "value",
      type: "i64",
      value: String(sum),
    }) + "\n",
  );
});
