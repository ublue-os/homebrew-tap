#!/usr/bin/env python3
"""Tests for tap-metrics.py."""

from __future__ import annotations

import importlib.util
import json
import sys
import tempfile
import unittest
from datetime import UTC, datetime
from pathlib import Path

SCRIPT = Path(__file__).with_name("tap-metrics.py")
SPEC = importlib.util.spec_from_file_location("tap_metrics", SCRIPT)
assert SPEC and SPEC.loader
tap_metrics = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = tap_metrics
SPEC.loader.exec_module(tap_metrics)


def write_analytics(
    root: Path,
    endpoint: str,
    window: str,
    key: str,
    items: list[dict],
) -> None:
    path = root / endpoint / f"{window}.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"items": items}), encoding="utf-8")


class TapMetricsTests(unittest.TestCase):
    def test_parse_count(self) -> None:
        self.assertEqual(tap_metrics.parse_count("1,234"), 1234)
        self.assertEqual(tap_metrics.parse_count(42), 42)
        self.assertEqual(tap_metrics.parse_count(""), 0)

    def test_derive_tap(self) -> None:
        self.assertEqual(
            tap_metrics.derive_tap("ublue-os/homebrew-tap"), "ublue-os/tap"
        )
        self.assertEqual(
            tap_metrics.derive_tap("someone/homebrew-casks"), "someone/casks"
        )
        self.assertEqual(
            tap_metrics.derive_tap("owner/tap", tap="custom/tap"),
            "custom/tap",
        )
        self.assertEqual(tap_metrics.derive_tap("owner/repo"), "owner/repo")

    def test_classify_package_prefers_longest_name(self) -> None:
        names = {
            "visual-studio-code-linux": "visual-studio-code-linux",
            "visual-studio-code-linux@insiders": "visual-studio-code-linux@insiders",
            "code": "code",
        }
        self.assertEqual(
            tap_metrics.classify_package(
                "visual-studio-code-linux-1.2.3",
                "visual-studio-code-linux-1.2.3.zip",
                names,
            ),
            "visual-studio-code-linux",
        )
        self.assertEqual(
            tap_metrics.classify_package(
                "visual-studio-code-linux@insiders-1.2.3",
                "visual-studio-code-linux@insiders-1.2.3.zip",
                names,
            ),
            "visual-studio-code-linux@insiders",
        )
        self.assertEqual(
            tap_metrics.classify_package("mystery-1.2.3", "mystery.zip", names),
            "mystery",
        )

    def test_collect_release_assets_skips_drafts(self) -> None:
        names = {"linux-mcp-server": "linux-mcp-server"}
        releases = [
            {
                "draft": True,
                "tag_name": "linux-mcp-server-9.9.9",
                "assets": [{"name": "ignored.tar.gz", "download_count": 1}],
            },
            {
                "tag_name": "linux-mcp-server-1.0.0",
                "assets": [
                    {
                        "name": "linux-mcp-server-1.0.0.x86_64_linux.bottle.tar.gz",
                        "download_count": 7,
                        "browser_download_url": "https://example.test/bottle",
                    }
                ],
            },
        ]
        assets = tap_metrics.collect_release_assets(releases, names)
        self.assertEqual(len(assets), 1)
        self.assertEqual(assets[0].package, "linux-mcp-server")
        self.assertEqual(assets[0].downloads, 7)

    def test_release_package_totals(self) -> None:
        assets = [
            tap_metrics.ReleaseAsset("foo", "foo-1", "a", 10, ""),
            tap_metrics.ReleaseAsset("foo", "foo-2", "b", 5, ""),
            tap_metrics.ReleaseAsset("bar", "bar-1", "c", 20, ""),
        ]
        totals = tap_metrics.release_package_totals(assets)
        self.assertEqual([entry["name"] for entry in totals], ["bar", "foo"])
        self.assertEqual(totals[1]["downloads"], 15)
        self.assertEqual(totals[1]["releases"], 2)

    def test_load_homebrew_analytics_filters_tap(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            write_analytics(
                root,
                "install",
                "30d",
                "formula",
                [
                    {"formula": "ublue-os/tap/foo", "count": "1,234"},
                    {"formula": "other/tap/foo", "count": "999"},
                ],
            )
            write_analytics(
                root,
                "cask-install",
                "30d",
                "cask",
                [{"cask": "ublue-os/tap/bar", "count": "12"}],
            )
            packages = tap_metrics.load_homebrew_analytics(
                "ublue-os/tap", ("30d",), root
            )
        by_name = {package.name: package for package in packages}
        self.assertEqual(set(by_name), {"foo", "bar"})
        self.assertEqual(by_name["foo"].kind, "formula")
        self.assertEqual(by_name["foo"].counts["30d"], 1234)
        self.assertEqual(by_name["bar"].kind, "cask")

    def test_render_html_escapes_untrusted_values(self) -> None:
        homebrew = [
            tap_metrics.HomebrewPackage(
                "<script>alert(1)</script>", "formula", {"30d": 1}
            )
        ]
        assets = [
            tap_metrics.ReleaseAsset(
                "foo", "foo-1", "<img src=x>", 1, '"><script>alert(2)</script>'
            )
        ]
        page = tap_metrics.render_html(
            "owner/tap",
            "owner/tap",
            ("30d",),
            homebrew,
            assets,
            datetime(2026, 1, 1, tzinfo=UTC),
        )
        self.assertIn("&lt;script&gt;alert(1)&lt;/script&gt;", page)
        self.assertIn("&lt;img src=x&gt;", page)
        self.assertNotIn("<script>alert(1)</script>", page)
        self.assertNotIn("<script>alert(2)</script>", page)


if __name__ == "__main__":
    unittest.main()
