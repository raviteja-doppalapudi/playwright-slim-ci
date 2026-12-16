---
name: Bug report
about: Something in the image does not work as documented
title: "bug: "
labels: bug
---

### What happened

<!-- What did you run and what went wrong? Paste the error. -->

### Image

- Tag and digest: <!-- e.g. ghcr.io/raviteja-doppalapudi/playwright-slim-ci:v1.66.0@sha256:... -->
- Variant: <!-- node / python -->
- Architecture: <!-- amd64 / arm64 -->

### Diagnostics

Please paste the output of:

```sh
docker run --rm <your-image-tag> doctor
```

### CI environment

- Platform: <!-- GitHub Actions / GitLab / Jenkins / Kubernetes / local Docker ... -->
- Runs as user: <!-- default (pwuser) / root / random UID -->
- `/dev/shm` settings: <!-- default / --ipc=host / --shm-size=... -->

### Minimal reproduction

<!-- A small test or config that shows the problem. -->

### Does it work with mcr.microsoft.com/playwright?

<!-- yes / no / not tried. This helps us tell image bugs from Playwright bugs. -->
