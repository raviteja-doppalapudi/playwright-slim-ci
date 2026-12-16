---
name: Version request
about: Ask for an image for a specific Playwright version (or a missing tag)
title: "version: Playwright X.Y.Z"
labels: version-request
---

New Playwright releases are picked up automatically within about 6 hours
(see `.github/workflows/upstream-sync.yml`). Use this template when a version
is still missing after that, or when you need an older release.

- Playwright version: <!-- e.g. 1.66.0 -->
- Variant(s): <!-- node / python / both -->
- Architecture(s): <!-- amd64 / arm64 / both -->
- Why you need it: <!-- e.g. pinned in package.json, regression in a newer release -->
