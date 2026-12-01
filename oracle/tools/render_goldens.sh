#!/usr/bin/env bash
# Renders mermaid goldens for every oracle chart into oracle/goldens/.
# Uses mermaid-cli with system Chrome (see puppeteer-config.json).
# puppeteer's postinstall is blocked by pnpm 10, so install does not download
# Chrome. First run installs @mermaid-js/mermaid-cli via pnpm into node_modules.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
TOOLS=$ROOT/oracle/tools
cd "$TOOLS"

if ! command -v pnpm >/dev/null 2>&1; then
  echo "pnpm 10 is required for oracle/tools. Enable it with:" >&2
  echo "  corepack enable && corepack prepare pnpm@10.34.9 --activate" >&2
  exit 1
fi

if [ ! -d node_modules/@mermaid-js ]; then
  pnpm install --frozen-lockfile
fi

# Puppeteer is mermaid-cli's peer, so its bin is not in this package's
# node_modules/.bin and `pnpm exec puppeteer` fails. Resolve the installed CLI.
puppeteer_cli() {
  node <<'NODE'
const path = require("path");
const fs = require("fs");
const { createRequire } = require("module");
const mermaidDir = fs.realpathSync(path.join("node_modules", "@mermaid-js", "mermaid-cli"));
const req = createRequire(path.join(mermaidDir, "package.json"));
const puppeteerPkg = req.resolve("puppeteer/package.json");
const bin = req(puppeteerPkg).bin;
const rel = typeof bin === "string" ? bin : bin.puppeteer;
process.stdout.write(path.resolve(path.dirname(puppeteerPkg), rel));
NODE
}

install_puppeteer_chrome() {
  local cli
  cli=$(puppeteer_cli)
  node "$cli" browsers install chrome
}

if [ "${1:-}" = "--install-chrome" ]; then
  install_puppeteer_chrome
  exit 0
fi

find_chrome() {
  if [ -n "${PUPPETEER_EXECUTABLE_PATH:-}" ] && [ -x "$PUPPETEER_EXECUTABLE_PATH" ]; then
    printf '%s\n' "$PUPPETEER_EXECUTABLE_PATH"
    return 0
  fi
  local configured=""
  configured=$(node -e 'const c=require(process.argv[1]); if (c.executablePath) process.stdout.write(c.executablePath)' "$TOOLS/puppeteer-config.json")
  if [ -n "$configured" ] && [ -x "$configured" ]; then
    printf '%s\n' "$configured"
    return 0
  fi
  local candidate
  for candidate in \
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
    "/usr/bin/google-chrome-stable" \
    "/usr/bin/google-chrome" \
    "/usr/local/bin/google-chrome" \
    "/usr/local/bin/chrome" \
    "/opt/google/chrome/chrome" \
    "/usr/bin/chromium-browser" \
    "/usr/bin/chromium"
  do
    if [ -x "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

CHROME=$(find_chrome) || {
  echo "oracle/tools uses system Chrome; puppeteer's install script is blocked (pnpm 10)." >&2
  echo "Install Google Chrome, set PUPPETEER_EXECUTABLE_PATH, or download Puppeteer's Chrome:" >&2
  echo "  $0 --install-chrome" >&2
  echo "  # or from oracle/tools: pnpm run install-chrome" >&2
  echo "  export PUPPETEER_EXECUTABLE_PATH=<chrome path printed by that command>" >&2
  exit 1
}

PUPPETEER_CFG=$(mktemp "${TMPDIR:-/tmp}/mermaid-puppeteer.XXXXXX.json")
trap 'rm -f "$PUPPETEER_CFG"' EXIT
node -e '
const fs = require("fs");
const cfg = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
cfg.executablePath = process.argv[2];
fs.writeFileSync(process.argv[3], JSON.stringify(cfg, null, 2) + "\n");
' "$TOOLS/puppeteer-config.json" "$CHROME" "$PUPPETEER_CFG"

run_mmdc() {
  pnpm exec mmdc -p "$PUPPETEER_CFG" -c "$TOOLS/mermaid-config.json" --cssFile "$TOOLS/golden.css" "$@"
}

for chart in "$ROOT"/oracle/charts/*.mmd; do
  id=$(basename "$chart" .mmd)
  run_mmdc -i "$chart" -o "$ROOT/oracle/goldens/$id.png" -b "#FFFCF0" -s 2 --quiet
  # The SVG is the structural oracle for the layout comparison.
  run_mmdc -i "$chart" -o "$ROOT/oracle/goldens/$id.svg" -b "#FFFCF0" --quiet
  echo "golden: $id (png + svg)"
done

# Extract the geometry (node ids/shapes/boxes, edges, labels, clusters) that the
# layout oracle compares Maradona's IL against.
"$ROOT/oracle/tools/.venv/bin/python" "$TOOLS/golden_geometry.py"
