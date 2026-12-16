#!/usr/bin/env bash
# Benchmark playwright-slim-ci against the official Microsoft Playwright image.
#
# Measures, for one platform:
#   - compressed size   (sum of layer sizes in the registry manifest = bytes pulled)
#   - uncompressed size (unpacked root filesystem, `du -sx /` inside the image)
#   - cold pull time    (image removed first; median of RUNS pulls)
#   - browser launch    (chromium.launch() -> page rendered -> closed, inside the
#                        container; median of RUNS runs, plus `docker run` wall time)
#
#   scripts/benchmark.sh                                   # defaults below
#   SLIM_IMAGE=playwright-slim-ci:dev SKIP_PULL=1 scripts/benchmark.sh   # local build
#
# Environment:
#   PLAYWRIGHT_VERSION  default: version label of SLIM_IMAGE, else npm latest
#   SLIM_IMAGE          default: ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v$PLAYWRIGHT_VERSION
#   OFFICIAL_IMAGE      default: mcr.microsoft.com/playwright:v$PLAYWRIGHT_VERSION-noble
#   PLATFORM            default: linux/amd64
#   RUNS                default: 3
#   SKIP_PULL=1         skip registry size + pull timing (for local, unpushed images)
#   RESULTS_FILE        default: benchmark-results.md
#   CLIENT_DIR          existing dir whose node_modules has playwright (skips npm install)
#
# Needs: docker (with buildx), jq, awk. Results depend on your network and disk;
# always publish them together with the machine they came from.
set -euo pipefail

PLATFORM="${PLATFORM:-linux/amd64}"
RUNS="${RUNS:-3}"
RESULTS_FILE="${RESULTS_FILE:-benchmark-results.md}"
SKIP_PULL="${SKIP_PULL:-0}"

for bin in docker jq awk; do
  command -v "$bin" >/dev/null || { echo "error: $bin is required" >&2; exit 2; }
done

if [[ -z "${PLAYWRIGHT_VERSION:-}" && -n "${SLIM_IMAGE:-}" ]]; then
  PLAYWRIGHT_VERSION=$(docker image inspect -f '{{ index .Config.Labels "dev.playwright.version" }}' "$SLIM_IMAGE" 2>/dev/null || true)
fi
if [[ -z "${PLAYWRIGHT_VERSION:-}" ]]; then
  PLAYWRIGHT_VERSION=$(curl -fsSL https://registry.npmjs.org/playwright/latest | jq -r .version)
fi
SLIM_IMAGE="${SLIM_IMAGE:-ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v${PLAYWRIGHT_VERSION}}"
OFFICIAL_IMAGE="${OFFICIAL_IMAGE:-mcr.microsoft.com/playwright:v${PLAYWRIGHT_VERSION}-noble}"

log() { echo "[benchmark] $*" >&2; }

median() { sort -n | awk '{ a[NR] = $1 } END { if (NR == 0) { print "n/a"; exit } m = (NR % 2) ? a[(NR + 1) / 2] : (a[NR / 2] + a[NR / 2 + 1]) / 2; printf "%.1f\n", m }'; }

human() { awk -v b="$1" 'BEGIN { if (b == "" || b == "n/a") { print "n/a"; exit } split("B KB MB GB", u); i = 1; while (b >= 1000 && i < 4) { b /= 1000; i++ } printf (i == 4 ? "%.2f %s\n" : "%.0f %s\n"), b, u[i] }'; }

now_ms() { date +%s%3N; }

# Sum of compressed layer sizes for $PLATFORM, straight from the registry.
compressed_bytes() {
  local image=$1 raw digest
  raw=$(docker buildx imagetools inspect --raw "$image")
  if jq -e '.manifests' >/dev/null <<<"$raw"; then
    local os=${PLATFORM%%/*} arch=${PLATFORM#*/}
    digest=$(jq -r --arg os "$os" --arg arch "$arch" \
      '.manifests[] | select(.platform.os == $os and .platform.architecture == $arch) | .digest' <<<"$raw" | head -1)
    [[ -n "$digest" ]] || { echo "n/a"; return; }
    raw=$(docker buildx imagetools inspect --raw "${image%%@*}@${digest}")
  fi
  jq '[.layers[].size] | add' <<<"$raw"
}

# Unpacked filesystem size. `docker image inspect .Size` is not comparable
# across storage drivers (the containerd store also counts compressed blobs).
uncompressed_bytes() {
  docker run --rm --platform "$PLATFORM" --entrypoint "" "$1" \
    sh -c 'du -sxk / 2>/dev/null | cut -f1' | awk '{ print $1 * 1024 }'
}

cold_pull_seconds() {
  local image=$1 t0 t1
  for _ in $(seq "$RUNS"); do
    docker image rm -f "$image" >/dev/null 2>&1 || true
    t0=$(now_ms)
    docker pull -q --platform "$PLATFORM" "$image" >/dev/null
    t1=$(now_ms)
    awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.1f\n", (b - a) / 1000 }'
  done | median
}

# Playwright is installed once into a scratch dir and mounted into both images,
# so both run exactly the same client code.
BENCH_DIR=$(mktemp -d)
trap 'rm -rf "$BENCH_DIR"' EXIT
chmod 0777 "$BENCH_DIR"
cat >"$BENCH_DIR/launch.mjs" <<'EOF'
import { createRequire } from 'node:module';
const { chromium } = createRequire('/bench/x.js')('playwright');
const t0 = performance.now();
const browser = await chromium.launch();
const page = await browser.newPage();
await page.setContent('<h1>hello 世界 🚀</h1>');
await page.screenshot();
await browser.close();
console.log((performance.now() - t0).toFixed(0));
EOF

prepare_client() {
  if [[ -n "${CLIENT_DIR:-}" ]]; then
    log "using playwright client from ${CLIENT_DIR}"
    cp -R "${CLIENT_DIR}/node_modules" "$BENCH_DIR/"
    return
  fi
  log "installing playwright@${PLAYWRIGHT_VERSION} client into scratch dir"
  docker run --rm --platform "$PLATFORM" --user "$(id -u):$(id -g)" -e HOME=/tmp \
    -e PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 -v "$BENCH_DIR:/bench" -w /bench --entrypoint "" \
    "$OFFICIAL_IMAGE" npm install --no-audit --no-fund --loglevel=error "playwright@${PLAYWRIGHT_VERSION}" >&2
}

launch_ms() {
  local image=$1
  for _ in $(seq "$RUNS"); do
    docker run --rm --platform "$PLATFORM" --ipc=host -v "$BENCH_DIR:/bench:ro" "$image" node /bench/launch.mjs
  done | median
}

run_wall_s() {
  local image=$1 t0 t1
  for _ in $(seq "$RUNS"); do
    t0=$(now_ms)
    docker run --rm --platform "$PLATFORM" --ipc=host -v "$BENCH_DIR:/bench:ro" "$image" node /bench/launch.mjs >/dev/null
    t1=$(now_ms)
    awk -v a="$t0" -v b="$t1" 'BEGIN { printf "%.2f\n", (b - a) / 1000 }'
  done | median
}

declare -A R
for name in slim official; do
  if [[ "$name" == slim ]]; then image=$SLIM_IMAGE; else image=$OFFICIAL_IMAGE; fi
  log "== $name: $image ($PLATFORM)"
  if [[ "$SKIP_PULL" == 1 ]]; then
    R[$name,compressed]="n/a"
    R[$name,pull]="n/a"
  else
    R[$name,compressed]=$(compressed_bytes "$image")
    R[$name,pull]=$(cold_pull_seconds "$image")
  fi
  if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker pull -q --platform "$PLATFORM" "$image" >/dev/null
  fi
  R[$name,uncompressed]=$(uncompressed_bytes "$image")
done

prepare_client
for name in slim official; do
  if [[ "$name" == slim ]]; then image=$SLIM_IMAGE; else image=$OFFICIAL_IMAGE; fi
  log "timing browser launch in $name"
  R[$name,launch]=$(launch_ms "$image")
  R[$name,wall]=$(run_wall_s "$image")
done

ratio() { awk -v a="$1" -v b="$2" 'BEGIN { if (a == "n/a" || b == "n/a" || b == 0) print "n/a"; else printf "%.0f%%\n", (1 - a / b) * 100 }'; }

{
  echo "### Benchmark: Playwright v${PLAYWRIGHT_VERSION} on ${PLATFORM}"
  echo
  echo "Measured $(date -u +%Y-%m-%dT%H:%MZ) on $(uname -sm), $(nproc 2>/dev/null || echo '?') CPUs, median of ${RUNS} runs."
  echo
  echo "| Metric | \`${SLIM_IMAGE}\` | \`${OFFICIAL_IMAGE}\` | Saving |"
  echo "|---|---|---|---|"
  echo "| Compressed size (pulled bytes) | $(human "${R[slim,compressed]}") | $(human "${R[official,compressed]}") | $(ratio "${R[slim,compressed]}" "${R[official,compressed]}") |"
  echo "| Uncompressed size | $(human "${R[slim,uncompressed]}") | $(human "${R[official,uncompressed]}") | $(ratio "${R[slim,uncompressed]}" "${R[official,uncompressed]}") |"
  echo "| Cold pull time | ${R[slim,pull]} s | ${R[official,pull]} s | $(ratio "${R[slim,pull]}" "${R[official,pull]}") |"
  echo "| Chromium launch + first screenshot | ${R[slim,launch]} ms | ${R[official,launch]} ms | $(ratio "${R[slim,launch]}" "${R[official,launch]}") |"
  echo "| \`docker run\` wall time | ${R[slim,wall]} s | ${R[official,wall]} s | $(ratio "${R[slim,wall]}" "${R[official,wall]}") |"
} | tee "$RESULTS_FILE"

log "results written to $RESULTS_FILE"
