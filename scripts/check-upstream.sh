#!/usr/bin/env bash
# Compare the latest Playwright releases on npm and PyPI with the tags already
# published to the container registry, and say what needs building.
#
#   scripts/check-upstream.sh                 # human-readable report
#   scripts/check-upstream.sh --json          # machine-readable
#   PLAYWRIGHT_VERSION=1.66.0 scripts/check-upstream.sh   # check a specific version
#
# In GitHub Actions the results are also written to $GITHUB_OUTPUT:
#   version, build_node, build_python, pypi_available
#
# Needs: bash, curl, jq. No registry credentials (public GHCR packages only).
set -euo pipefail

IMAGE="${IMAGE:-ghcr.io/raviteja-doppalapudi/playwright-slim-ci}"
NPM_REGISTRY="${NPM_REGISTRY:-https://registry.npmjs.org}"
PYPI="${PYPI:-https://pypi.org}"
OUTPUT_JSON=false
[[ "${1:-}" == "--json" ]] && OUTPUT_JSON=true

log() { if [[ "$OUTPUT_JSON" == false ]]; then echo "$@" >&2; fi; }

for bin in curl jq; do
  command -v "$bin" >/dev/null || { echo "error: $bin is required" >&2; exit 2; }
done

curl_json() {
  curl -fsSL --retry 3 --retry-delay 2 --max-time 30 -H 'Accept: application/json' "$@"
}

# 1. Upstream versions ------------------------------------------------------
npm_latest=$(curl_json "${NPM_REGISTRY}/playwright/latest" | jq -r '.version')
pypi_latest=$(curl_json "${PYPI}/pypi/playwright/json" | jq -r '.info.version')
version="${PLAYWRIGHT_VERSION:-$npm_latest}"

if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "error: '$version' is not a stable X.Y.Z version" >&2
  exit 2
fi

pypi_available=false
if curl -fsS -o /dev/null --max-time 30 "${PYPI}/pypi/playwright/${version}/json" 2>/dev/null; then
  pypi_available=true
fi

# 2. Tags already published ---------------------------------------------------
registry="${IMAGE%%/*}"
repo="${IMAGE#*/}"
tags_file=$(mktemp)
headers_file=$(mktemp)
trap 'rm -f "$tags_file" "$headers_file"' EXIT
token=$(curl -fsSL --max-time 30 "https://${registry}/token?scope=repository:${repo}:pull" 2>/dev/null | jq -r '.token // empty' || true)
if [[ -n "$token" ]]; then
  url="https://${registry}/v2/${repo}/tags/list?n=1000"
  while [[ -n "$url" ]]; do
    curl -fsS --max-time 30 -D "$headers_file" -H "Authorization: Bearer ${token}" "$url" \
      | jq -r '.tags // [] | .[]' >>"$tags_file" || break
    next=$(grep -i '^link:' "$headers_file" | sed -E 's/.*<([^>]+)>.*/\1/' | tr -d '\r' || true)
    if [[ -z "$next" ]]; then
      url=""
    elif [[ "$next" == http* ]]; then
      url="$next"
    else
      url="https://${registry}${next}"
    fi
  done
else
  log "note: could not get an anonymous token for ${IMAGE} (package missing or private); assuming no tags"
fi

has_tag() { grep -Fxq -- "$1" "$tags_file"; }

build_node=true
build_python=false
has_tag "v${version}" && build_node=false
if [[ "$pypi_available" == true ]] && ! has_tag "v${version}-python"; then
  build_python=true
fi

# 3. Report -------------------------------------------------------------------
if [[ "$OUTPUT_JSON" == true ]]; then
  jq -n \
    --arg version "$version" --arg npm "$npm_latest" --arg pypi "$pypi_latest" \
    --argjson pypi_available "$pypi_available" \
    --argjson build_node "$build_node" --argjson build_python "$build_python" \
    --argjson published "$(grep -cE '^v[0-9]+\.[0-9]+\.[0-9]+(-python)?$' "$tags_file" || true)" \
    '{version: $version, npm_latest: $npm, pypi_latest: $pypi, pypi_available: $pypi_available,
      build_node: $build_node, build_python: $build_python, published_release_tags: $published}'
else
  cat <<EOF
Image:                 ${IMAGE}
npm  playwright latest: ${npm_latest}
PyPI playwright latest: ${pypi_latest}
Target version:        ${version} (on PyPI: ${pypi_available})
Build node variant:    ${build_node}
Build python variant:  ${build_python}
EOF
fi

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "version=${version}"
    echo "build_node=${build_node}"
    echo "build_python=${build_python}"
    echo "pypi_available=${pypi_available}"
  } >>"$GITHUB_OUTPUT"
fi
