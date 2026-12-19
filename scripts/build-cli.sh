#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
moon build --release --target js
# Preserve the source entry point's import.meta.url in the extensionless Node bundle.
npx --yes esbuild@0.25.12 cli/main.mjs --bundle --platform=node --target=node20 \
  --format=cjs --define:MOON_FUZZ_BUNDLED=true --define:import.meta.url=entryURL \
  --banner:js='const entryURL = require("node:url").pathToFileURL(__filename).href;' \
  --outfile=_build/bin/moon-fuzz
chmod +x _build/bin/moon-fuzz
echo '{"type":"commonjs"}' > _build/bin/package.json
