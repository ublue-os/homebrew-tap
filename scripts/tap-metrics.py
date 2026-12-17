#!/usr/bin/env python3
"""
Publish install and download metrics for a Homebrew tap.

Combines Homebrew's public 30d/90d/365d install analytics with download
counts for the tap repository's GitHub release assets, then writes a
self-contained static site (index.html + metrics.json).

Usage:
    ./scripts/tap-metrics.py
    ./scripts/tap-metrics.py --repository ublue-os/homebrew-tap --output _site
"""

from __future__ import annotations

import argparse
import html
import json
import logging
import os
import re
import sys
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

logger = logging.getLogger(__name__)

DEFAULT_REPOSITORY = "ublue-os/homebrew-tap"
DEFAULT_WINDOWS = ("30d", "90d", "365d")
ANALYTICS_CATEGORIES = (("install", "formula"), ("cask-install", "cask"))
VERSION_SUFFIX_RE = re.compile(r"[-_.]v?\d+(?:[._-]\d+)*(?:[-_.][A-Za-z0-9]+)*$")


@dataclass(frozen=True)
class HomebrewPackage:
    """Install counts for one tap package across analytics windows."""

    name: str
    kind: str
    counts: dict[str, int] = field(default_factory=dict)


@dataclass(frozen=True)
class ReleaseAsset:
    """Download count for one GitHub release asset."""

    package: str
    release: str
    name: str
    downloads: int
    url: str


def parse_count(value: object) -> int:
    """Parse a Homebrew analytics count (often a comma-formatted string)."""
    if isinstance(value, int):
        return value
    return int(str(value).replace(",", "").strip() or 0)


def derive_tap(repository: str, tap: str | None = None) -> str:
    """Return the Homebrew tap name for a repository such as owner/homebrew-tap."""
    if tap:
        return tap.strip().strip("/")
    owner, _, name = repository.partition("/")
    if not name:
        return repository
    name = name.removeprefix("homebrew-")
    return f"{owner}/{name}"


def window_label(window: str) -> str:
    """Turn an analytics window such as 90d into a human label."""
    if window.endswith("d") and window[:-1].isdigit():
        return f"{window[:-1]} days"
    return window


def load_package_names(tap_dir: Path) -> dict[str, str]:
    """Map local formula/cask names and aliases to their canonical tap name."""
    aliases: dict[str, str] = {}
    for folder in ("Formula", "Casks"):
        for path in sorted((tap_dir / folder).glob("*.rb")):
            name = path.stem
            aliases[name.lower()] = name
            if "@" in name:
                aliases[name.split("@", 1)[0].lower()] = name
    return aliases


def classify_package(
    release_tag: str, asset_name: str, package_names: dict[str, str]
) -> str:
    """Find the tap package an asset belongs to, falling back to the release tag."""
    haystack = f"{release_tag} {asset_name}".lower()
    for alias in sorted(package_names, key=len, reverse=True):
        if re.search(rf"(?<![a-z0-9]){re.escape(alias)}(?![a-z0-9])", haystack):
            return package_names[alias]

    fallback = VERSION_SUFFIX_RE.sub("", release_tag.lower()).strip("-_.")
    return fallback or release_tag.lower() or "unknown"


def fetch_json(url: str, token: str | None = None) -> object:
    """Fetch and decode a JSON document."""
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "tap-metrics",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"
    logger.debug("Fetching %s", url)
    with urlopen(Request(url, headers=headers), timeout=60) as response:
        return json.loads(response.read().decode())


def _collect_homebrew(
    tap: str, windows: tuple[str, ...], get_data
) -> list[HomebrewPackage]:
    """Filter tap entries out of Homebrew analytics documents."""
    counts: dict[tuple[str, str], dict[str, int]] = defaultdict(dict)
    prefix = f"{tap}/"

    for window in windows:
        for endpoint, key in ANALYTICS_CATEGORIES:
            data = get_data(endpoint, window)
            items = data.get("items", []) if isinstance(data, dict) else []
            for item in items:
                qualified = item.get(key)
                if not isinstance(qualified, str) or not qualified.startswith(prefix):
                    continue
                name = qualified[len(prefix) :]
                counts[(name, key)][window] = parse_count(item.get("count"))

    return [
        HomebrewPackage(name=name, kind=kind, counts=window_counts)
        for (name, kind), window_counts in counts.items()
    ]


def fetch_homebrew_analytics(
    tap: str, windows: tuple[str, ...], base_url: str
) -> list[HomebrewPackage]:
    """Fetch install analytics for a tap from formulae.brew.sh."""

    def get_data(endpoint: str, window: str) -> object:
        url = f"{base_url.rstrip('/')}/{endpoint}/{window}.json"
        return fetch_json(url)

    return _collect_homebrew(tap, windows, get_data)


def load_homebrew_analytics(
    tap: str, windows: tuple[str, ...], directory: Path
) -> list[HomebrewPackage]:
    """Read Homebrew analytics from a local fixture directory."""

    def get_data(endpoint: str, window: str) -> object:
        path = directory / endpoint / f"{window}.json"
        return json.loads(path.read_text(encoding="utf-8"))

    return _collect_homebrew(tap, windows, get_data)


def fetch_releases(
    repository: str, api_url: str, token: str | None = None
) -> list[dict]:
    """Fetch every release for a repository, handling API pagination."""
    releases: list[dict] = []
    page = 1
    base = api_url.rstrip("/")
    while True:
        url = f"{base}/repos/{repository}/releases?per_page=100&page={page}"
        batch = fetch_json(url, token)
        if not isinstance(batch, list) or not batch:
            break
        releases.extend(batch)
        if len(batch) < 100:
            break
        page += 1
    return releases


def collect_release_assets(
    releases: list[dict], package_names: dict[str, str]
) -> list[ReleaseAsset]:
    """Flatten releases into one record per downloadable asset."""
    assets: list[ReleaseAsset] = []
    for release in releases:
        if release.get("draft"):
            continue
        tag = release.get("tag_name") or release.get("name") or "unknown"
        for asset in release.get("assets", []):
            name = asset.get("name")
            if not name:
                continue
            assets.append(
                ReleaseAsset(
                    package=classify_package(tag, name, package_names),
                    release=tag,
                    name=name,
                    downloads=int(asset.get("download_count", 0)),
                    url=asset.get("browser_download_url", ""),
                )
            )
    return assets


def release_package_totals(assets: list[ReleaseAsset]) -> list[dict]:
    """Aggregate release assets by package."""
    totals: dict[str, dict] = defaultdict(
        lambda: {"name": "", "downloads": 0, "assets": 0, "releases": set()}
    )
    for asset in assets:
        entry = totals[asset.package]
        entry["name"] = asset.package
        entry["downloads"] += asset.downloads
        entry["assets"] += 1
        entry["releases"].add(asset.release)

    return sorted(
        (
            {
                "name": entry["name"],
                "downloads": entry["downloads"],
                "assets": entry["assets"],
                "releases": len(entry["releases"]),
            }
            for entry in totals.values()
        ),
        key=lambda entry: (-entry["downloads"], entry["name"]),
    )


def escape(value: object) -> str:
    return html.escape(str(value), quote=True)


def format_number(value: int) -> str:
    return f"{value:,}"


def _window_totals(
    homebrew: list[HomebrewPackage], windows: tuple[str, ...]
) -> dict[str, int]:
    return {
        window: sum(package.counts.get(window, 0) for package in homebrew)
        for window in windows
    }


def _package_rows(
    homebrew: list[HomebrewPackage], windows: tuple[str, ...]
) -> str:
    if not homebrew:
        return (
            '<tr><td colspan="'
            + str(len(windows) + 2)
            + '" class="empty">No Homebrew analytics found for this tap yet.</td></tr>'
        )

    sort_window = "90d" if "90d" in windows else windows[-1]
    packages = sorted(
        homebrew,
        key=lambda package: (
            -package.counts.get(sort_window, 0),
            -sum(package.counts.values()),
            package.name,
        ),
    )
    largest = max(
        (package.counts.get(sort_window, 0) for package in packages), default=0
    )

    rows = []
    for package in packages:
        cells = "".join(
            f"<td class=\"num\">{format_number(package.counts.get(window, 0))}</td>"
            for window in windows
        )
        highlight = package.counts.get(sort_window, 0)
        width = (highlight / largest * 100) if largest else 0
        rows.append(
            "<tr>"
            f"<td><span class=\"package\">{escape(package.name)}</span>"
            f"<span class=\"bar\" style=\"--width:{width:.1f}%\"></span></td>"
            f"<td><span class=\"kind\">{escape(package.kind)}</span></td>"
            f"{cells}"
            "</tr>"
        )
    return "\n".join(rows)


def _release_rows(assets: list[ReleaseAsset]) -> str:
    if not assets:
        return (
            '<tr><td colspan="4" class="empty">'
            "No GitHub release assets found.</td></tr>"
        )

    rows = []
    for asset in sorted(
        assets, key=lambda asset: (-asset.downloads, asset.package, asset.name)
    ):
        link = (
            f'<a href="{escape(asset.url)}">{escape(asset.name)}</a>'
            if asset.url
            else escape(asset.name)
        )
        rows.append(
            "<tr>"
            f"<td><span class=\"package\">{escape(asset.package)}</span></td>"
            f"<td class=\"asset\">{link}</td>"
            f"<td class=\"mono\">{escape(asset.release)}</td>"
            f"<td class=\"num\">{format_number(asset.downloads)}</td>"
            "</tr>"
        )
    return "\n".join(rows)


def render_html(
    repository: str,
    tap: str,
    windows: tuple[str, ...],
    homebrew: list[HomebrewPackage],
    assets: list[ReleaseAsset],
    generated_at: datetime,
) -> str:
    """Render a self-contained analytics page."""
    totals = _window_totals(homebrew, windows)
    package_totals = release_package_totals(assets)
    release_downloads = sum(asset.downloads for asset in assets)
    updated = generated_at.strftime("%Y-%m-%d %H:%M UTC")
    repo_url = f"https://github.com/{repository}"
    title = f"{tap} metrics"

    cards = "".join(
        f'<div class="card"><span class="card-label">{escape(window_label(window))}'
        f'</span><span class="card-value">{format_number(totals[window])}</span>'
        '<span class="card-note">Homebrew installs</span></div>'
        for window in windows
    )
    tracked_packages = len(
        {package.name for package in homebrew}
        | {entry["name"] for entry in package_totals}
    )
    cards += (
        f'<div class="card"><span class="card-label">Release downloads</span>'
        f'<span class="card-value">{format_number(release_downloads)}</span>'
        '<span class="card-note">GitHub assets</span></div>'
        f'<div class="card"><span class="card-label">Packages tracked</span>'
        f'<span class="card-value">{format_number(tracked_packages)}'
        '</span><span class="card-note">Homebrew + releases</span></div>'
    )

    window_headers = "".join(
        f'<th class="num">{escape(window_label(window))}</th>' for window in windows
    )

    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{escape(title)}</title>
<style>
:root {{
  color-scheme: light dark;
  --bg: #f6f7f9;
  --panel: #ffffff;
  --text: #17202a;
  --muted: #5d6d7e;
  --line: #e3e7ec;
  --accent: #1f6feb;
  --accent-soft: #dbeafe;
  --shadow: 0 1px 2px rgb(16 24 40 / 6%), 0 8px 24px rgb(16 24 40 / 6%);
}}
@media (prefers-color-scheme: dark) {{
  :root {{
    --bg: #0d1117;
    --panel: #161b22;
    --text: #e6edf3;
    --muted: #8b949e;
    --line: #30363d;
    --accent: #58a6ff;
    --accent-soft: #1f3552;
    --shadow: 0 1px 2px rgb(0 0 0 / 30%), 0 8px 24px rgb(0 0 0 / 30%);
  }}
}}
* {{ box-sizing: border-box; }}
body {{
  margin: 0;
  background: var(--bg);
  color: var(--text);
  font: 15px/1.55 -apple-system, BlinkMacSystemFont, "Segoe UI", Helvetica, Arial, sans-serif;
}}
main {{ max-width: 1080px; margin: 0 auto; padding: 48px 20px 72px; }}
header {{ margin-bottom: 28px; }}
.eyebrow {{
  margin: 0 0 6px;
  color: var(--accent);
  font-size: 12px;
  font-weight: 700;
  letter-spacing: .12em;
  text-transform: uppercase;
}}
h1 {{ margin: 0; font-size: clamp(30px, 5vw, 44px); letter-spacing: -.02em; }}
h2 {{ margin: 0 0 4px; font-size: 20px; letter-spacing: -.01em; }}
a {{ color: var(--accent); text-decoration: none; }}
a:hover {{ text-decoration: underline; }}
.lede {{ margin: 10px 0 0; color: var(--muted); font-size: 17px; }}
.updated {{ margin: 8px 0 0; color: var(--muted); font-size: 13px; }}
.cards {{
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(150px, 1fr));
  gap: 12px;
  margin: 28px 0 36px;
}}
.card {{
  display: flex;
  flex-direction: column;
  gap: 2px;
  padding: 16px 18px;
  background: var(--panel);
  border: 1px solid var(--line);
  border-radius: 14px;
  box-shadow: var(--shadow);
}}
.card-label {{ color: var(--muted); font-size: 12px; font-weight: 700; text-transform: uppercase; letter-spacing: .06em; }}
.card-value {{ font-size: 27px; font-weight: 750; letter-spacing: -.02em; }}
.card-note {{ color: var(--muted); font-size: 12px; }}
section {{
  margin-top: 34px;
  padding: 22px;
  background: var(--panel);
  border: 1px solid var(--line);
  border-radius: 16px;
  box-shadow: var(--shadow);
}}
.section-head {{ display: flex; flex-wrap: wrap; align-items: baseline; justify-content: space-between; gap: 8px; }}
.note {{ margin: 2px 0 18px; color: var(--muted); font-size: 13px; }}
.table-wrap {{ overflow-x: auto; }}
table {{ width: 100%; border-collapse: collapse; font-variant-numeric: tabular-nums; }}
th, td {{ padding: 10px 12px; border-bottom: 1px solid var(--line); text-align: left; vertical-align: middle; }}
th {{ color: var(--muted); font-size: 12px; letter-spacing: .04em; text-transform: uppercase; }}
tbody tr:last-child td {{ border-bottom: 0; }}
.num {{ text-align: right; white-space: nowrap; }}
.mono {{ font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; font-size: 12px; color: var(--muted); }}
.asset {{ max-width: 380px; overflow-wrap: anywhere; }}
.package {{ display: block; font-weight: 650; }}
.kind {{
  display: inline-block;
  padding: 2px 8px;
  border-radius: 999px;
  background: var(--accent-soft);
  color: var(--accent);
  font-size: 11px;
  font-weight: 700;
  text-transform: uppercase;
  letter-spacing: .05em;
}}
.bar {{
  display: block;
  width: var(--width);
  height: 4px;
  margin-top: 6px;
  border-radius: 999px;
  background: linear-gradient(90deg, var(--accent), #a371f7);
}}
.empty {{ padding: 28px 12px; color: var(--muted); text-align: center; }}
footer {{ margin-top: 28px; color: var(--muted); font-size: 12px; }}
footer p {{ margin: 6px 0; }}
@media (max-width: 640px) {{
  main {{ padding-top: 30px; }}
  section {{ padding: 16px; }}
  th, td {{ padding: 9px 8px; }}
}}
</style>
</head>
<body>
<main>
  <header>
    <p class="eyebrow">Homebrew tap metrics</p>
    <h1>{escape(tap)}</h1>
    <p class="lede">Install and download activity for <a href="{escape(repo_url)}">{escape(repository)}</a>.</p>
    <p class="updated">Updated {escape(updated)}</p>
  </header>

  <div class="cards">{cards}</div>

  <section>
    <div class="section-head">
      <h2>Homebrew installs</h2>
    </div>
    <p class="note">Public install analytics from formulae.brew.sh for <code>{escape(tap)}</code>. Formula installs and cask installs are counted separately.</p>
    <div class="table-wrap">
      <table>
        <thead>
          <tr><th>Package</th><th>Type</th>{window_headers}</tr>
        </thead>
        <tbody>
{_package_rows(homebrew, windows)}
        </tbody>
      </table>
    </div>
  </section>

  <section>
    <div class="section-head">
      <h2>GitHub release downloads</h2>
    </div>
    <p class="note">Cumulative download counts for assets attached to releases in this repository. GitHub does not expose a time series for release assets, so these are all-time totals.</p>
    <div class="table-wrap">
      <table>
        <thead>
          <tr><th>Package</th><th>Asset</th><th>Release</th><th class="num">Downloads</th></tr>
        </thead>
        <tbody>
{_release_rows(assets)}
        </tbody>
      </table>
    </div>
  </section>

  <footer>
    <p>Generated from the Homebrew analytics API and the GitHub Releases API. Install counts are not deduplicated across machines.</p>
    <p>Source: <a href="{escape(repo_url)}">{escape(repository)}</a></p>
  </footer>
</main>
</body>
</html>
"""


def build_document(
    repository: str,
    tap: str,
    windows: tuple[str, ...],
    homebrew: list[HomebrewPackage],
    assets: list[ReleaseAsset],
    generated_at: datetime,
) -> dict:
    """Build the machine-readable companion for the HTML page."""
    package_totals = release_package_totals(assets)
    return {
        "repository": repository,
        "tap": tap,
        "generated_at": generated_at.isoformat(),
        "windows": list(windows),
        "totals": {
            "homebrew": _window_totals(homebrew, windows),
            "release_downloads": sum(asset.downloads for asset in assets),
            "homebrew_packages": len(homebrew),
            "release_packages": len(package_totals),
        },
        "homebrew": [
            {
                "name": package.name,
                "kind": package.kind,
                "counts": dict(package.counts),
            }
            for package in sorted(
                homebrew,
                key=lambda package: (-sum(package.counts.values()), package.name),
            )
        ],
        "release_packages": package_totals,
        "release_assets": [
            {
                "package": asset.package,
                "release": asset.release,
                "name": asset.name,
                "downloads": asset.downloads,
                "url": asset.url,
            }
            for asset in sorted(
                assets, key=lambda asset: (-asset.downloads, asset.package, asset.name)
            )
        ],
    }


def write_site(
    output: Path,
    repository: str,
    tap: str,
    windows: tuple[str, ...],
    homebrew: list[HomebrewPackage],
    assets: list[ReleaseAsset],
) -> None:
    generated_at = datetime.now(UTC)
    output.mkdir(parents=True, exist_ok=True)
    (output / "index.html").write_text(
        render_html(repository, tap, windows, homebrew, assets, generated_at),
        encoding="utf-8",
    )
    document = build_document(
        repository, tap, windows, homebrew, assets, generated_at
    )
    (output / "metrics.json").write_text(
        json.dumps(document, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )


def parse_windows(value: str) -> tuple[str, ...]:
    windows = tuple(window.strip() for window in value.split(",") if window.strip())
    if not windows:
        raise argparse.ArgumentTypeError("at least one analytics window is required")
    return windows


def setup_logging(verbose: bool = False) -> None:
    logging.basicConfig(
        level=logging.DEBUG if verbose else logging.INFO,
        format="%(message)s",
        handlers=[logging.StreamHandler()],
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Publish Homebrew tap install and release download metrics"
    )
    parser.add_argument(
        "--repository",
        default=os.environ.get("GITHUB_REPOSITORY", DEFAULT_REPOSITORY),
        help="GitHub repository whose release assets to count (owner/name)",
    )
    parser.add_argument(
        "--tap",
        default=None,
        help="Homebrew tap name to filter analytics for (default: owner/tap)",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=Path("_site"),
        help="Directory for index.html and metrics.json",
    )
    parser.add_argument(
        "--tap-dir",
        type=Path,
        default=Path(os.environ.get("GITHUB_WORKSPACE", ".")),
        help="Checkout containing Formula/ and Casks/ (used to name release packages)",
    )
    parser.add_argument(
        "--windows",
        type=parse_windows,
        default=DEFAULT_WINDOWS,
        help="Comma-separated analytics windows (default: 30d,90d,365d)",
    )
    parser.add_argument(
        "--analytics-base-url",
        default="https://formulae.brew.sh/api/analytics",
        help="Base URL of the Homebrew analytics API",
    )
    parser.add_argument(
        "--api-url",
        default=os.environ.get("GITHUB_API_URL", "https://api.github.com"),
        help="Base URL of the GitHub API",
    )
    parser.add_argument(
        "--releases-file",
        type=Path,
        help="Read releases from a JSON file instead of the GitHub API",
    )
    parser.add_argument(
        "--analytics-dir",
        type=Path,
        help="Read Homebrew analytics from <dir>/<category>/<window>.json",
    )
    parser.add_argument(
        "--skip-homebrew",
        action="store_true",
        help="Do not fetch Homebrew install analytics",
    )
    parser.add_argument(
        "--skip-releases",
        action="store_true",
        help="Do not fetch GitHub release download counts",
    )
    parser.add_argument(
        "--token",
        default=None,
        help="GitHub token (defaults to GITHUB_TOKEN or GH_TOKEN)",
    )
    parser.add_argument("-v", "--verbose", action="store_true")
    args = parser.parse_args(argv)

    setup_logging(args.verbose)
    tap = derive_tap(args.repository, args.tap)
    token = args.token or os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")

    logger.info("Publishing metrics for %s (%s)", args.repository, tap)

    try:
        homebrew: list[HomebrewPackage] = []
        if not args.skip_homebrew:
            if args.analytics_dir:
                logger.info("Reading Homebrew analytics from %s", args.analytics_dir)
                homebrew = load_homebrew_analytics(
                    tap, args.windows, args.analytics_dir
                )
            else:
                logger.info("Fetching Homebrew analytics from %s", args.analytics_base_url)
                homebrew = fetch_homebrew_analytics(
                    tap, args.windows, args.analytics_base_url
                )
            logger.info("Found %d Homebrew packages", len(homebrew))

        releases: list[dict] = []
        if not args.skip_releases:
            if args.releases_file:
                logger.info("Reading releases from %s", args.releases_file)
                releases = json.loads(args.releases_file.read_text(encoding="utf-8"))
            else:
                logger.info("Fetching releases from %s", args.api_url)
                releases = fetch_releases(args.repository, args.api_url, token)
            if not isinstance(releases, list):
                raise ValueError("releases must be a JSON array")
            logger.info("Found %d releases", len(releases))

        package_names = load_package_names(args.tap_dir)
        assets = collect_release_assets(releases, package_names)
        write_site(
            args.output,
            args.repository,
            tap,
            args.windows,
            homebrew,
            assets,
        )
    except (HTTPError, URLError, OSError, ValueError, json.JSONDecodeError) as error:
        logger.error("Failed to publish metrics: %s", error)
        return 1

    logger.info("Wrote %s and %s", args.output / "index.html", args.output / "metrics.json")
    return 0


if __name__ == "__main__":
    sys.exit(main())
