# Changelog

All notable changes to the images and tooling in this repository are listed
here. Image releases follow Playwright's version numbers; each Playwright
release also gets a GitHub release with pull and verification commands.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- `docker/Dockerfile.node`: Node.js 22 LTS + Playwright Chromium on `debian:bookworm-slim`.
- `docker/Dockerfile.python`: Python 3.12 + Playwright Chromium (virtualenv at `/opt/venv`).
- Chromium only (Firefox and WebKit are never downloaded); docs, man pages, apt lists
  and non-English locales never reach an image layer.
- `tini` as PID 1, numeric non-root user `pwuser` (UID/GID 1001), group-0 permissions
  for OpenShift random UIDs, `HOME` fallback for UIDs without a writable home.
- Noto core, Noto CJK, Noto Color Emoji and Liberation fonts.
- `PLAYWRIGHT_BROWSERS_PATH=/ms-playwright`, `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1`.
- OCI labels with Playwright version, Chromium version and revision, build date, git SHA;
  `/etc/playwright-slim-ci/versions` and a `doctor` command.
- Smoke tests: Chromium launch, font coverage checked through the DevTools protocol,
  colour emoji, screenshots, trace, concurrent heavy pages on a 64 MB `/dev/shm`,
  random-UID run (Node.js); sync + async APIs and fonts (Python).
- Workflows: native amd64 + arm64 builds, smoke tests and Trivy gate per architecture,
  push by digest, multi-arch manifests, keyless Cosign signing, SBOM and provenance
  attestations, Trivy SARIF upload, optional Docker Hub mirror; 6-hourly upstream
  sync with automatic tags and releases; weekly security rebuild; PR checks.
- `scripts/check-upstream.sh`, `scripts/benchmark.sh`, `Makefile`, CI examples for
  GitHub Actions, GitLab CI and Docker Compose.

### Changed

- The images are now headless only: they ship Chromium's headless shell without the full
  browser. Headed mode, browser extensions and `channel: 'chromium'` need the full browser,
  which can be added in a derived image or with an empty `PLAYWRIGHT_INSTALL_FLAGS` build argument.
- Headless-only images no longer include Xvfb, which only headed mode uses, or the Mesa and
  LLVM packages it pulled in. Builds that include the full browser keep it.
- Fonts, system libraries and the browser are separate layers, so they download in parallel.
- Published layers are compressed with zstd instead of gzip. Pulling them needs Docker Engine 23+
  or containerd 1.5+.

### Fixed

- Font caches shipped in both images are now valid and include Chromium's own cache
  format, so the first Chromium launch in a container no longer rescans all fonts
  (about 265 ms down to 50 ms on amd64). The smoke tests check for this.
