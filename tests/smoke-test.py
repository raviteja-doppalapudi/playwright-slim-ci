#!/usr/bin/env python3
"""playwright-slim-ci smoke test (Python).

Checks the sync and async Playwright APIs can launch Chromium, render
CJK/emoji text with the bundled Noto fonts, and write a screenshot. Inside the
image it also checks that launching Chromium uses the shipped font cache.

Usage:
    docker run --rm --shm-size=64m -v "$PWD/tests:/tests:ro" IMAGE-python python /tests/smoke-test.py
Environment:
    SMOKE_OUT  directory for screenshots (default: /tmp/smoke-out)
"""

from __future__ import annotations

import asyncio
import os
import re
import sys
import time
from pathlib import Path

from playwright.async_api import async_playwright
from playwright.sync_api import sync_playwright

OUT = Path(os.environ.get("SMOKE_OUT", "/tmp/smoke-out"))
IN_IMAGE = Path("/etc/playwright-slim-ci/versions").exists()
PNG_MAGIC = b"\x89PNG\r\n\x1a\n"

SAMPLES = {
    "cjk": ("ja", "日本語のテキスト 简体中文 한국어", re.compile(r"CJK", re.I)),
    "emoji": ("", "😀🚀🎉👍🏽", re.compile(r"Noto Color Emoji", re.I)),
}
PAGE = "<!doctype html><meta charset='utf-8'><style>body{font:28px sans-serif;margin:24px}</style>" + "".join(
    f"<div id='{key}' lang='{lang}'>{text}</div>" for key, (lang, text, _) in SAMPLES.items()
)

results: list[tuple[str, bool, int, str]] = []


def record(name: str, started: float, ok: bool, detail: str) -> None:
    results.append((name, ok, int((time.monotonic() - started) * 1000), detail))


def valid_png(path: Path) -> bool:
    data = path.read_bytes()
    return len(data) > 100 and data[:8] == PNG_MAGIC


def user_font_caches() -> set[str]:
    """Per-user fontconfig caches, written only when the shipped ones are rejected."""
    base = os.environ.get("XDG_CACHE_HOME") or os.path.join(os.environ.get("HOME") or "/tmp", ".cache")
    return {p.name for p in Path(base, "fontconfig").glob("*.cache-*")}


def sync_checks() -> None:
    started = time.monotonic()
    try:
        with sync_playwright() as p:
            browser = p.chromium.launch()
            page = browser.new_page()
            page.set_content(PAGE)
            page.evaluate("document.fonts.ready")

            cdp = page.context.new_cdp_session(page)
            cdp.send("DOM.enable")
            cdp.send("CSS.enable")
            root = cdp.send("DOM.getDocument", {"depth": -1})["root"]["nodeId"]
            used, missing = [], []
            for key, (_, _, expect) in SAMPLES.items():
                node = cdp.send("DOM.querySelector", {"nodeId": root, "selector": f"#{key}"})["nodeId"]
                fonts = cdp.send("CSS.getPlatformFontsForNode", {"nodeId": node})["fonts"]
                families = sorted({f["familyName"] for f in fonts if f["glyphCount"] > 0})
                used.append(f"{key}={'+'.join(families) or 'none'}")
                if not any(expect.search(f) for f in families):
                    missing.append(f"{key} rendered with {families}")

            shot = OUT / "python-sync.png"
            page.screenshot(path=str(shot), full_page=True)
            version = browser.version
            browser.close()

        if missing:
            record("sync: fonts", started, False, "; ".join(missing))
        else:
            record("sync: fonts", started, True, " ".join(used))
        record("sync: launch + screenshot", started, valid_png(shot), f"Chromium {version}, {shot.stat().st_size} B")
    except Exception as exc:  # noqa: BLE001 - report every failure as a check result
        record("sync: launch + screenshot", started, False, repr(exc))


async def async_checks() -> None:
    started = time.monotonic()
    try:
        async with async_playwright() as p:
            browser = await p.chromium.launch()
            context = await browser.new_context()
            pages = [await context.new_page() for _ in range(3)]
            await asyncio.gather(*(pg.set_content(PAGE) for pg in pages))
            shots = [OUT / f"python-async-{i}.png" for i in range(len(pages))]
            await asyncio.gather(*(pg.screenshot(path=str(s)) for pg, s in zip(pages, shots)))
            await browser.close()
        ok = all(valid_png(s) for s in shots)
        record("async: 3 concurrent pages + screenshots", started, ok, f"{len(shots)} PNGs")
    except Exception as exc:  # noqa: BLE001
        record("async: 3 concurrent pages + screenshots", started, False, repr(exc))


def image_checks(font_caches_before: set[str]) -> None:
    # Root can write to the system cache, so a rescan would go unnoticed there.
    if os.getuid() != 0:
        started = time.monotonic()
        rebuilt = user_font_caches() - font_caches_before
        detail = f"Chromium rescanned fonts and wrote {len(rebuilt)} cache files" if rebuilt else "no rescan on launch"
        record("image: shipped font cache is used", started, not rebuilt, detail)
    started = time.monotonic()
    pid1 = Path("/proc/1/comm").read_text().strip()
    ok = pid1 in ("tini", "docker-init") or os.environ.get("SMOKE_SKIP_PID1") == "1"
    record("image: tini is PID 1", started, ok, pid1)
    started = time.monotonic()
    ok = (os.getuid() != 0 or os.environ.get("SMOKE_ALLOW_ROOT") == "1") and os.access(
        os.environ.get("PLAYWRIGHT_BROWSERS_PATH", "/ms-playwright"), os.R_OK
    )
    record("image: non-root and browsers readable", started, ok, f"uid={os.getuid()}")


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    print(f"playwright-slim-ci python smoke test: python {sys.version.split()[0]}, output: {OUT}")
    font_caches_before = user_font_caches()
    sync_checks()
    asyncio.run(async_checks())
    if IN_IMAGE:
        image_checks(font_caches_before)

    width = max(len(r[0]) for r in results)
    print()
    for name, ok, ms, detail in results:
        print(f"{'PASS' if ok else 'FAIL'}  {name.ljust(width)}  {ms:>6} ms  {detail}")
    failed = sum(1 for r in results if not r[1])
    print(f"\n{len(results) - failed}/{len(results)} checks passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
