<h1 align="center">playwright-slim-ci</h1>

<p align="center">
  <b>Lean, signed, multi-arch Playwright + Chromium images for CI.</b><br>
  Debian slim · Chromium only · non-root · tini · real fonts · amd64 + arm64
</p>

<p align="center">
  <a href="https://github.com/raviteja-doppalapudi/playwright-slim-ci/actions/workflows/build-and-push.yml"><img alt="build" src="https://github.com/raviteja-doppalapudi/playwright-slim-ci/actions/workflows/build-and-push.yml/badge.svg"></a>
  <a href="https://github.com/raviteja-doppalapudi/playwright-slim-ci/actions/workflows/upstream-sync.yml"><img alt="upstream sync" src="https://github.com/raviteja-doppalapudi/playwright-slim-ci/actions/workflows/upstream-sync.yml/badge.svg"></a>
  <a href="https://www.npmjs.com/package/playwright"><img alt="Playwright" src="https://img.shields.io/npm/v/playwright?label=tracks%20playwright&color=2EAD33"></a>
  <img alt="platforms" src="https://img.shields.io/badge/platforms-amd64%20%7C%20arm64-blue">
  <img alt="signed" src="https://img.shields.io/badge/signed-cosign-6f42c1">
  <a href="LICENSE"><img alt="license" src="https://img.shields.io/badge/license-Apache--2.0-blue"></a>
</p>

```yaml
# .github/workflows/e2e.yml
container:
  image: ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0   # was mcr.microsoft.com/playwright:v1.66.0-noble
  options: --ipc=host
```

The official `mcr.microsoft.com/playwright` image is built for every use case: three browsers,
Ubuntu, root user. Most CI pipelines run **only Chromium**, and pay for the rest on every cold
runner. `playwright-slim-ci` is the same Playwright release, cut down to what CI needs and
hardened for the places CI actually runs.

> **Needs Docker 23 or newer** (or containerd 1.5+). The layers are zstd-compressed, which older versions can't pull.

> **Headless only.** The image ships Chromium's headless shell, which Playwright uses by default.
> Testing browser extensions, or need headed mode or `channel: 'chromium'`?
> [Add the full browser](#add-the-full-chromium-browser).

| Problem in CI | What this image does |
|---|---|
| ~1 GB compressed / ~2.6 GB unpacked image, slow cold pulls on ephemeral runners | Only Chromium is installed. Firefox and WebKit (~614 MB unpacked in the official image) are never downloaded; apt lists, docs, man pages and non-English locales are stripped in the layer that would add them. Layers are zstd-compressed (needs Docker 23+ or containerd 1.5+) |
| Screenshots with `□□□` tofu, or that differ between a laptop and CI | Noto (core, CJK, color emoji) and Liberation fonts. The smoke test checks, through the DevTools protocol, which font Chromium actually used for Latin, Japanese, Chinese, Korean, emoji, Arabic and Devanagari |
| Chromium crashes on Docker's 64 MB `/dev/shm` | Every build is smoke-tested with `--shm-size=64m` and concurrent heavy pages. Docs below for `--ipc=host` / `--shm-size` |
| Zombie `chrome` processes, jobs that ignore cancel | [`tini`](https://github.com/krallin/tini) is PID 1: reaps zombies and forwards `SIGTERM` |
| `EACCES` on rootless runners, OpenShift, hardened Kubernetes | Runs as `pwuser` (UID/GID **1001**, same UID as GitHub-hosted runners). Browsers are group-0 readable, so OpenShift random UIDs work too (tested in CI) |
| `npm ci` downloads browsers again | `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1` stops install-time browser downloads; `PLAYWRIGHT_BROWSERS_PATH=/ms-playwright` points every Playwright client at the baked-in Chromium |
| "Which Chromium is in this image?" | OCI labels carry the exact Playwright version, Chromium version and revision, build date and git SHA. `docker run IMAGE doctor` prints them |
| Supply chain | Keyless Cosign signatures, SBOM + SLSA provenance attestations, Trivy gate on every build |

## Benchmark

Measured on 2026-12-16 with `make benchmark` against the published images, on Linux x86_64 (WSL2)
with 8 CPUs, median of 3 runs. Pull and launch times depend on your network and machine.

Playwright **v1.66.0**, `linux/amd64`:

| | `playwright-slim-ci:v1.66.0` | `mcr.microsoft.com/playwright:v1.66.0-noble` | Saving |
|---|---|---|---|
| Compressed size (bytes pulled) | **320 MB** (arm64: 317 MB) | **999 MB** (arm64: 978 MB) | 68% |
| Unpacked size | **769 MB** | **2.60 GB** | 70% |
| Browsers included | Chromium headless shell (+ ffmpeg) | Chromium, Firefox, WebKit | |
| Cold pull time | **27.9 s** | **60.4 s** | 54% (varies with the network) |
| Chromium launch + first screenshot | 191 ms | 165 ms | about the same (171 ms and 176 ms over 11 alternating runs) |
| `docker run` wall time for that script | 1.0 s | 0.9 s | about the same |
| Default user | `pwuser` (1001) | `root` | |
| PID 1 | `tini` | your command (no init) | |
| Smoke-test font check (Noto for CJK, Arabic, Devanagari) | must pass to publish | fails: Korean falls back to WenQuanYi Zen Hei, Arabic to FreeSerif, Devanagari to FreeSans (measured) | |

Python variant (amd64, compressed): **337 MB**, against **1.06 GB** for the official `mcr.microsoft.com/playwright/python:v1.66.0-noble`.

Reproduce on your own machine (measures compressed size from the registry, unpacked size, cold pull time and launch time, median of 3 runs):

```sh
SLIM_IMAGE=ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0 make benchmark PLAYWRIGHT_VERSION=1.66.0
```

## Quick start

```sh
docker run --rm -it --ipc=host -v "$PWD:/work" -w /work \
  ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0 \
  sh -c "npm ci && npx playwright test"
```

> **Match the versions.** Use the image tag that equals the `@playwright/test` (or `playwright`)
> version in your lockfile. Each image contains exactly the browser build that release expects.

### GitHub Actions

```yaml
jobs:
  e2e:
    runs-on: ubuntu-latest   # or ubuntu-24.04-arm, the image is multi-arch
    container:
      image: ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0
      options: --ipc=host
    steps:
      - uses: actions/checkout@v7
      - run: npm ci
      - run: npx playwright test
```

Full example with sharding and report upload: [`examples/github-actions.yml`](examples/github-actions.yml).

### GitLab CI

```yaml
e2e:
  image: ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0
  parallel: 4
  script:
    - npm ci
    - npx playwright test --shard="${CI_NODE_INDEX}/${CI_NODE_TOTAL}"
```

Full example with caching and JUnit reports: [`examples/gitlab-ci.yml`](examples/gitlab-ci.yml).

### Python

```yaml
container:
  image: ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0-python
steps:
  - run: pip install -r requirements.txt     # Playwright is already in /opt/venv
  - run: pytest --browser chromium
```

### Local runs that match CI pixel for pixel

[`examples/docker-compose.yml`](examples/docker-compose.yml) runs your suite, or refreshes visual
baselines, in the same image CI uses:

```sh
docker compose run --rm update-snapshots
```

## Tags

| Tag | Contents | Moves? |
|---|---|---|
| `vX.Y.Z` | Node.js 22 LTS + Playwright X.Y.Z Chromium | Rebuilt weekly for Debian security fixes |
| `vX.Y` | Newest patch of X.Y | Yes |
| `latest` | Newest Playwright release | Yes |
| `vX.Y.Z-YYYYMMDD` | One specific build | **Never**, pin this (or a digest) for full reproducibility |
| `vX.Y.Z-python`, `vX.Y-python`, `latest-python`, `vX.Y.Z-python-YYYYMMDD` | Python 3.12 + Playwright X.Y.Z Chromium | as above |

Registries: `ghcr.io/raviteja-doppalapudi/playwright-slim-ci` (primary) and
[`docker.io/ravitejareenu/playwright-slim-ci`](https://hub.docker.com/r/ravitejareenu/playwright-slim-ci) (mirror, same digests). Every tag is a manifest list for
`linux/amd64` and `linux/arm64`. New Playwright releases are picked up within about 6 hours.

```sh
docker pull ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0
docker pull ravitejareenu/playwright-slim-ci:v1.66.0   # Docker Hub mirror
```

## Migrating from `mcr.microsoft.com/playwright`

```diff
- image: mcr.microsoft.com/playwright:v1.66.0-noble
+ image: ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0
```

Things that differ:

1. **Headless Chromium only.** Headed mode, browser extensions and `channel: 'chromium'` need the [full browser](#add-the-full-chromium-browser). Projects that also run Firefox or WebKit should keep the official image for those jobs (or install them in a derived image).
2. **Not root by default.** The image runs as UID 1001. On GitHub-hosted runners that matches the runner user, so checkout and caches just work. If a step really needs root, use `options: --user 0` (GitHub) or `user: root` (Compose).
3. **Debian 12 instead of Ubuntu 24.04.** Rendering of Latin text uses Liberation/Noto in both; if you have pixel-exact baselines from the official image, regenerate them once with `--update-snapshots`.
4. **Delete `npx playwright install --with-deps` steps.** Chromium and its system packages are already in the image, and `--with-deps` needs root, so it fails as UID 1001.
5. **Python:** Playwright is preinstalled in a virtualenv at `/opt/venv` (on `PATH`, owned by `pwuser`), so `pip install -r requirements.txt` works without root.

## `/dev/shm` and Chromium crashes

Docker gives containers a 64 MB `/dev/shm`. Chromium normally keeps renderer shared memory there,
and big pages can exhaust it and crash the tab (`Target crashed`, `Page crashed`).

- Playwright itself launches Chromium with `--disable-dev-shm-usage`, which moves that memory to `/tmp`. That is why the image works on the default 64 MB, and CI proves it on every build by rendering several heavy pages at once with `--shm-size=64m`.
- For large suites, many workers, or anything that launches Chrome without Playwright's defaults (Puppeteer, `ignoreDefaultArgs`, a custom `executablePath`), give it real shared memory:

```sh
docker run --ipc=host ...          # share the host's /dev/shm (recommended for CI)
docker run --shm-size=1g ...       # or a fixed size
```

Kubernetes (and GitLab's Kubernetes executor) has no `--ipc=host`; mount a memory-backed volume:

```yaml
spec:
  securityContext:
    runAsNonRoot: true
    runAsUser: 1001
    runAsGroup: 1001
  containers:
    - name: e2e
      image: ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0
      volumeMounts:
        - { name: dshm, mountPath: /dev/shm }
  volumes:
    - name: dshm
      emptyDir: { medium: Memory, sizeLimit: 1Gi }
```

## Fonts

| Package | Covers |
|---|---|
| `fonts-liberation` | Metric-compatible Arial, Times New Roman, Courier New |
| `fonts-noto-core` | Latin, Greek, Cyrillic, Arabic, Hebrew, Devanagari, Thai and most other scripts |
| `fonts-noto-cjk` | Chinese, Japanese, Korean |
| `fonts-noto-color-emoji` | Color emoji |

Playwright's own `--with-deps` also installs FreeFont, WenQuanYi Zen Hei, IPAGothic and Loma. The build
removes them again because fontconfig can rank them above Noto. The smoke test fails the build
if any of the sample scripts falls back to a non-Noto font or if emoji render in monochrome.

## Verify what you pull

Every published manifest is signed with [Sigstore Cosign](https://github.com/sigstore/cosign) using
GitHub's OIDC identity (no long-lived keys). Use Cosign 3: Cosign 2 doesn't read this signature format
and reports "no signatures found".

```sh
cosign verify ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0 \
  --certificate-identity-regexp '^https://github.com/raviteja-doppalapudi/playwright-slim-ci/.github/workflows/build-and-push.yml@' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

SBOM and SLSA provenance are attached as BuildKit attestations:

```sh
docker buildx imagetools inspect ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0 --format '{{ json .SBOM }}'
docker buildx imagetools inspect ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0 --format '{{ json .Provenance }}'
```

Each build is blocked on fixable `CRITICAL` vulnerabilities (Trivy), and full Trivy results are
published to the repository's Security tab.

## Diagnostics

```console
$ docker run --rm ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0 doctor
== playwright-slim-ci doctor ==
  variant=node
  playwright=1.66.0
  node=v22.x.y
  chromium=...
  chromium_revision=...
  ...
```

Set `PWSLIM_DOCTOR=1` to print the same report to stderr before your command runs, which is handy
for a first CI run. The labels are also readable without pulling:

```sh
docker buildx imagetools inspect ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0 \
  --format '{{ json (index .Image "linux/amd64").Config.Labels }}'
```

## Build it yourself

```sh
make build test PLAYWRIGHT_VERSION=1.66.0      # build both variants for this machine, run smoke tests
make lint                                     # hadolint, shellcheck, actionlint
make doctor
make help                                     # all targets
```

Build arguments:

| Arg | Default | Purpose |
|---|---|---|
| `PLAYWRIGHT_VERSION` | (required) | Playwright release to bake in |
| `NODE_VERSION` / `PYTHON_VERSION` | `22` / `3.12` | Runtime version |
| `DEBIAN_RELEASE` | `bookworm` | Debian base. `trixie` (Debian 13) is supported by Playwright's dependency installer too, but untested here |
| `PLAYWRIGHT_INSTALL_FLAGS` | `--only-shell` | Flags for `playwright install`. Set it to an empty value to include the full Chromium browser (~420 MB more unpacked) |
| `STRIP_CHROMIUM_LOCALES` | `false` | `true` drops Chromium UI translations except en-US. Smaller, but localized browser UI (form validation bubbles) changes in screenshots |
| `PWUSER_UID` / `PWUSER_GID` | `1001` | Runtime user |

### Add the full Chromium browser

Either extend the published image:

```dockerfile
FROM ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0
USER root
RUN apt-get update && apt-get install -y --no-install-recommends xvfb \
    && rm -rf /var/lib/apt/lists/* \
    && npx -y playwright@1.66.0 install --no-shell chromium \
    && chmod -R a+rX /ms-playwright
USER 1001:1001
```

(On the `-python` image, use `playwright install --no-shell chromium` instead of the `npx` line.)

or build it in from source:

```sh
make build PLAYWRIGHT_VERSION=1.66.0 BUILD_ARGS="--build-arg PLAYWRIGHT_INSTALL_FLAGS="
```

Headed mode also needs a display. Both options above include Xvfb, which the published image leaves out
(start it directly: `xvfb-run` also needs `xauth`):

```sh
Xvfb :99 -screen 0 1280x1024x24 -nolisten tcp & export DISPLAY=:99
npx playwright test --headed
```

## How releases happen

```text
upstream-sync.yml (every 6 h)            build-and-push.yml
  npm + PyPI latest ──► missing tag? ──► per arch, on native runners:
                                           build ► doctor ► smoke test (64 MB shm, random UID) ► Trivy gate ► push by digest
                                         per variant:
                                           multi-arch manifest ► tags ► Cosign sign ► Trivy SARIF
                         ◄── git tag + GitHub release
```

A weekly forced rebuild picks up Debian security fixes; the dated tag keeps each build addressable.

## FAQ

**Why not Alpine?** Playwright's Chromium builds are linked against glibc. On musl they either do
not start or need a distro Chromium of a different version than Playwright expects, and font
rendering differs. Debian slim keeps binary compatibility with the official builds.

**Why not distroless?** Playwright shells out, Chromium needs fontconfig and a writable HOME, and CI
jobs need a shell for `npm ci`. Debian slim is the smallest base that works everywhere CI runs.

**I get "Executable doesn't exist at /ms-playwright/...".** Either your project's Playwright version
differs from the image tag (use the tag that matches your lockfile), or the test needs the full browser
for headed mode, extensions or `channel: 'chromium'` ([add it](#add-the-full-chromium-browser)).

**Can I add Firefox?** `FROM ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0`, switch to
`USER root`, run `npx -y playwright@1.66.0 install --with-deps firefox && chmod -R a+rX /ms-playwright`,
and switch back to `USER 1001`. Explicit `playwright install` commands ignore `PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD`.

## Adopters

Using this image? Add yourself to [ADOPTERS.md](ADOPTERS.md). It helps others decide, and helps the
project keep going.

## Maintaining this repository

- Package visibility: after the first publish, set the GHCR package to **public** and link it to this repository (Package settings).
- Docker Hub mirror: set the repository variable `DOCKERHUB_USERNAME` and the secret `DOCKERHUB_TOKEN`. Docker IDs allow only letters and digits, so the mirror lives under that username, not under the GitHub owner name.
- Usage statistics: add the `STATS_TOKEN` secret (fine-grained token, this repository only, Administration and Metadata read-only). The `usage-stats` workflow then saves traffic, stars, pulls and public references daily to the `usage-stats` branch; GitHub itself keeps traffic for only 14 days.
- Runners: arm64 builds use GitHub's `ubuntu-24.04-arm` runners (free for public repositories). Override with the `ARM64_RUNNER` / `AMD64_RUNNER` variables.
- Vulnerability gate: `TRIVY_GATE_SEVERITY` variable (default `CRITICAL`).
- GitHub disables scheduled workflows after 60 days without repository activity; re-enable `upstream-sync` if that happens.

## License

[Apache-2.0](LICENSE). Playwright, Chromium, Node.js, Python, Debian and the bundled fonts keep their
own licenses (see `/usr/share/doc/*/copyright` in the image).

This is a community project. It is not affiliated with or endorsed by Microsoft or the Playwright team.
