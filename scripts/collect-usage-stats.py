#!/usr/bin/env python3
"""Collect usage statistics for this repository and its images, and append them
to CSV/JSON files in a data directory (the `usage-stats` branch in CI).

GitHub keeps repository traffic (views, clones, referrers, popular paths) for
only 14 days. Run this at least weekly (daily is better) and the history is
kept for good: each run merges the latest 14-day window into the CSV files,
keyed by date, so re-running is safe.

What it records:
  data/views.csv, data/clones.csv          daily views/clones (count, uniques)
  data/referrers/<date>.json               top referring sites, 14-day window
  data/paths/<date>.json                   top content paths, 14-day window
  data/daily.csv                           one snapshot row per run: stars,
                                           forks, watchers, GHCR downloads,
                                           Docker Hub pulls, code references
  data/stargazers.csv                      every stargazer with starred_at and
                                           basic public profile facts
  data/code-references.csv                 public files on GitHub that reference
                                           the image, with the date first seen
  SUMMARY.md                               human-readable roll-up

Environment:
  STATS_TOKEN        fine-grained token with "Administration: read" (traffic)
                     and "Metadata: read" on this repository. Required.
  GITHUB_REPOSITORY  owner/repo (set by GitHub Actions)
  GHCR_PACKAGE       container package name (default: repo name)
  DOCKERHUB_REPO     namespace/repo on Docker Hub (optional)
  IMAGE_REFS         comma-separated strings to search code for
                     (default: ghcr.io/<owner>/<repo>, plus the Docker Hub repo)
  DATA_DIR           output directory (default: ./usage-stats)

Only the Python standard library is used.
"""

from __future__ import annotations

import csv
import datetime as dt
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

API = "https://api.github.com"
UA = "playwright-slim-ci-usage-stats"
TODAY = dt.datetime.now(dt.timezone.utc).date().isoformat()


def log(msg: str) -> None:
    print(msg, file=sys.stderr, flush=True)


def http_get(url: str, headers: dict[str, str] | None = None, retries: int = 3):
    hdrs = {"User-Agent": UA}
    hdrs.update(headers or {})
    for attempt in range(1, retries + 1):
        req = urllib.request.Request(url, headers=hdrs)
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                return resp.status, dict(resp.headers), resp.read()
        except urllib.error.HTTPError as err:
            body = err.read()
            if err.code in (403, 429) and attempt < retries:
                reset = err.headers.get("Retry-After") or "20"
                log(f"  {err.code} on {url}, waiting {reset}s")
                time.sleep(min(int(reset) if reset.isdigit() else 20, 90))
                continue
            return err.code, dict(err.headers), body
        except urllib.error.URLError as err:
            if attempt < retries:
                time.sleep(5 * attempt)
                continue
            log(f"  network error on {url}: {err}")
            return 0, {}, b""
    return 0, {}, b""


class GitHub:
    def __init__(self, token: str):
        self.headers = {
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
        }

    def get(self, path: str, accept: str | None = None):
        headers = dict(self.headers)
        if accept:
            headers["Accept"] = accept
        url = path if path.startswith("http") else f"{API}{path}"
        status, hdrs, body = http_get(url, headers)
        if status != 200:
            raise RuntimeError(f"GET {path} -> {status}: {body[:300]!r}")
        return json.loads(body), hdrs

    def paged(self, path: str, accept: str | None = None):
        sep = "&" if "?" in path else "?"
        page = 1
        while True:
            data, _ = self.get(f"{path}{sep}per_page=100&page={page}", accept)
            if not data:
                return
            yield from data
            if len(data) < 100:
                return
            page += 1


# ---------- CSV helpers ----------

def read_csv(path: Path, key: str) -> dict[str, dict[str, str]]:
    if not path.exists():
        return {}
    with path.open(newline="") as fh:
        return {row[key]: row for row in csv.DictReader(fh)}


def write_csv(path: Path, fields: list[str], rows: list[dict]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=fields, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(rows)


def write_json(path: Path, data) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")


# ---------- collectors ----------

def collect_traffic(gh: GitHub, repo: str, data: Path) -> dict:
    out = {}
    for kind in ("views", "clones"):
        payload, _ = gh.get(f"/repos/{repo}/traffic/{kind}?per=day")
        path = data / f"{kind}.csv"
        rows = read_csv(path, "date")
        for item in payload.get(kind, []):
            day = item["timestamp"][:10]
            # The newest day is partial; a later run overwrites it with the full count.
            rows[day] = {"date": day, "count": item["count"], "uniques": item["uniques"]}
        write_csv(path, ["date", "count", "uniques"], [rows[d] for d in sorted(rows)])
        out[kind] = rows
    referrers, _ = gh.get(f"/repos/{repo}/traffic/popular/referrers")
    paths, _ = gh.get(f"/repos/{repo}/traffic/popular/paths")
    write_json(data / "referrers" / f"{TODAY}.json", referrers)
    write_json(data / "paths" / f"{TODAY}.json", paths)
    return out


def collect_repo(gh: GitHub, repo: str) -> dict:
    info, _ = gh.get(f"/repos/{repo}")
    return {
        "stars": info.get("stargazers_count", 0),
        "forks": info.get("forks_count", 0),
        "watchers": info.get("subscribers_count", 0),
        "open_issues": info.get("open_issues_count", 0),
    }


def collect_stargazers(gh: GitHub, repo: str, data: Path) -> int:
    path = data / "stargazers.csv"
    known = read_csv(path, "login")
    fields = ["login", "starred_at", "account_created", "followers",
              "public_repos", "company", "location", "profile_url"]
    current = {}
    for item in gh.paged(f"/repos/{repo}/stargazers", "application/vnd.github.star+json"):
        login = item["user"]["login"]
        row = known.get(login)
        if row is None:
            try:
                user, _ = gh.get(f"/users/{login}")
            except RuntimeError as err:
                log(f"  profile lookup failed for {login}: {err}")
                user = {}
            row = {
                "login": login,
                "account_created": (user.get("created_at") or "")[:10],
                "followers": user.get("followers", ""),
                "public_repos": user.get("public_repos", ""),
                "company": (user.get("company") or "").strip(),
                "location": (user.get("location") or "").strip(),
                "profile_url": f"https://github.com/{login}",
            }
        row["starred_at"] = item["starred_at"]
        current[login] = row
    # People who unstar drop out: the file always matches the live list, and the
    # git history of this file shows every change.
    write_csv(path, fields, sorted(current.values(), key=lambda r: r["starred_at"]))
    return len(current)


def parse_count(text: str) -> int | None:
    text = text.strip().replace(",", "")
    m = re.fullmatch(r"([\d.]+)\s*([KMB]?)", text, re.I)
    if not m:
        return None
    mult = {"": 1, "K": 1_000, "M": 1_000_000, "B": 1_000_000_000}[m.group(2).upper()]
    return int(float(m.group(1)) * mult)


def collect_ghcr(owner: str, repo: str, package: str) -> int | None:
    """GHCR has no public API for download counts; read the package page.

    The page shows "Total downloads" followed by a heading whose title attribute
    holds the exact number (the visible text is rounded, e.g. 1.2K). If GitHub
    changes the page, this returns None and the run carries on.
    """
    urls = [
        f"https://github.com/{owner}/{repo}/pkgs/container/{urllib.parse.quote(package)}",
        f"https://github.com/users/{owner}/packages/container/package/{urllib.parse.quote(package)}",
        f"https://github.com/orgs/{owner}/packages/container/package/{urllib.parse.quote(package)}",
    ]
    for url in urls:
        status, _, body = http_get(url, {"Accept": "text/html"})
        if status != 200:
            continue
        html = body.decode("utf-8", "replace")
        idx = html.find("Total downloads")
        if idx < 0:
            continue
        window = html[idx: idx + 600]
        m = re.search(r'title="([\d,]+)"', window)
        if m:
            return int(m.group(1).replace(",", ""))
        m = re.search(r">\s*([\d.,]+\s*[KMB]?)\s*<", window, re.I)
        if m:
            return parse_count(m.group(1))
    log("  GHCR download count not found (package private, renamed, or page layout changed)")
    return None


def collect_dockerhub(dockerhub_repo: str) -> int | None:
    if not dockerhub_repo:
        return None
    status, _, body = http_get(f"https://hub.docker.com/v2/repositories/{dockerhub_repo}/")
    if status != 200:
        log(f"  Docker Hub lookup for {dockerhub_repo} -> {status}")
        return None
    return json.loads(body).get("pull_count")


def collect_code_refs(gh: GitHub, repo: str, refs: list[str], data: Path) -> int:
    """Public files on GitHub that mention the image: workflows, compose files,
    Dockerfiles. Container images do not show up in GitHub's dependency graph,
    so this is the closest thing to a "used by" list. Code search covers default
    branches only and is rate limited (10 requests/minute), so it is paced."""
    path = data / "code-references.csv"
    rows = read_csv(path, "url")
    fields = ["first_seen", "last_seen", "repository", "path", "url", "matched", "fork"]
    owner = repo.split("/")[0].lower()
    for ref in refs:
        q = urllib.parse.quote(f'"{ref}"')
        for page in (1, 2, 3):
            try:
                result, _ = gh.get(f"/search/code?q={q}&per_page=100&page={page}")
            except RuntimeError as err:
                log(f"  code search failed for {ref}: {err}")
                break
            items = result.get("items", [])
            for item in items:
                full = item["repository"]["full_name"]
                if full.split("/")[0].lower() == owner:
                    continue  # our own repos are not adoption
                url = item["html_url"].split("?")[0]
                row = rows.get(url) or {"first_seen": TODAY, "url": url}
                row.update({
                    "last_seen": TODAY,
                    "repository": full,
                    "path": item["path"],
                    "matched": ref,
                    "fork": item["repository"].get("fork", False),
                })
                rows[url] = row
            time.sleep(7)
            if len(items) < 100:
                break
    write_csv(path, fields, sorted(rows.values(), key=lambda r: (r["first_seen"], r["repository"])))
    return len({r["repository"] for r in rows.values() if r.get("last_seen") == TODAY})


def write_summary(data: Path, repo: str) -> None:
    daily = list(read_csv(data / "daily.csv", "date").values())
    views = read_csv(data / "views.csv", "date")
    clones = read_csv(data / "clones.csv", "date")
    refs = list(read_csv(data / "code-references.csv", "url").values())
    stargazers = list(read_csv(data / "stargazers.csv", "login").values())

    def total(rows, field):
        return sum(int(r[field] or 0) for r in rows.values())

    last = daily[-1] if daily else {}
    lines = [
        f"# Usage statistics for {repo}",
        "",
        f"Last updated: {TODAY} (UTC). Collected by `scripts/collect-usage-stats.py`;",
        "every change to these files is a dated commit on this branch.",
        "",
        "| Metric | Value |",
        "|---|---|",
        f"| Stars | {last.get('stars', '')} |",
        f"| Forks | {last.get('forks', '')} |",
        f"| GHCR total downloads | {last.get('ghcr_downloads') or 'n/a'} |",
        f"| Docker Hub pulls | {last.get('dockerhub_pulls') or 'n/a'} |",
        f"| Repositories referencing the image (current) | {last.get('code_ref_repos', '')} |",
        f"| Repositories referencing the image (ever seen) | {len({r['repository'] for r in refs})} |",
        f"| Page views recorded since {min(views) if views else '-'} | {total(views, 'count')} |",
        f"| Git clones recorded since {min(clones) if clones else '-'} | {total(clones, 'count')} |",
        f"| Stargazers with a company listed | {sum(1 for s in stargazers if s.get('company'))} |",
        "",
        "Files: `data/daily.csv`, `data/views.csv`, `data/clones.csv`, `data/stargazers.csv`,",
        "`data/code-references.csv`, `data/referrers/`, `data/paths/`.",
        "",
    ]
    (data.parent / "SUMMARY.md").write_text("\n".join(lines))


def main() -> int:
    token = os.environ.get("STATS_TOKEN", "").strip()
    repo = os.environ.get("GITHUB_REPOSITORY", "").strip()
    if not token or not repo:
        log("STATS_TOKEN and GITHUB_REPOSITORY must be set")
        return 2
    owner, name = repo.split("/", 1)
    package = os.environ.get("GHCR_PACKAGE") or name
    dockerhub_repo = os.environ.get("DOCKERHUB_REPO", "").strip()
    refs = [r.strip() for r in os.environ.get("IMAGE_REFS", "").split(",") if r.strip()]
    if not refs:
        refs = [f"ghcr.io/{owner}/{package}"]
        if dockerhub_repo:
            refs.append(dockerhub_repo)
    root = Path(os.environ.get("DATA_DIR", "usage-stats"))
    data = root / "data"
    data.mkdir(parents=True, exist_ok=True)

    gh = GitHub(token)
    failed: list[str] = []
    snapshot = {"date": TODAY}

    steps = [
        ("traffic", lambda: collect_traffic(gh, repo, data)),
        ("repo", lambda: snapshot.update(collect_repo(gh, repo))),
        ("stargazers", lambda: collect_stargazers(gh, repo, data)),
        ("ghcr", lambda: snapshot.update(ghcr_downloads=collect_ghcr(owner, name, package))),
        ("dockerhub", lambda: snapshot.update(dockerhub_pulls=collect_dockerhub(dockerhub_repo))),
        ("code refs", lambda: snapshot.update(code_ref_repos=collect_code_refs(gh, repo, refs, data))),
    ]
    for label, step in steps:
        log(f"Collecting {label}")
        try:
            step()
        except Exception as err:  # keep going: partial data beats none
            failed.append(label)
            log(f"::warning::{label} failed: {err}")

    path = data / "daily.csv"
    rows = read_csv(path, "date")
    rows[TODAY] = {k: ("" if v is None else v) for k, v in snapshot.items()}
    write_csv(path, ["date", "stars", "forks", "watchers", "open_issues",
                     "ghcr_downloads", "dockerhub_pulls", "code_ref_repos"],
              [rows[d] for d in sorted(rows)])
    write_summary(data, repo)
    log(json.dumps(snapshot))
    # Traffic is the data that expires: fail the run (after saving everything
    # else) so the failure email arrives while the 14-day window can still be saved.
    return 1 if "traffic" in failed else 0


if __name__ == "__main__":
    sys.exit(main())
