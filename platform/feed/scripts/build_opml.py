#!/usr/bin/env python3
"""Generate FreshRSS OPML seeds in feeds/ from feeds.yaml.

Each category in feeds.yaml declares a `pack`. Categories sharing a pack are
written to feeds/<pack>.opml as sibling <outline> groups, which FreshRSS
imports as categories.
"""

from __future__ import annotations

import argparse
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from urllib.parse import urlparse

import yaml

BASE = Path(__file__).resolve().parent.parent
FEEDS_YAML = BASE / "feeds.yaml"
OUT_DIR = BASE / "feeds"

# Entries of these types are placeholders for sources with no native feed.
SKIP_TYPES = frozenset({"website"})
# A YouTube entry is only importable once its handle URL is resolved to a
# channel feed; a bare /@handle URL is not parseable by FreshRSS.
YOUTUBE_FEED_PATH = "/feeds/videos.xml"


class FeedsError(Exception):
    """Raised for malformed feeds.yaml input."""


def load_categories(path: Path) -> list[dict]:
    with path.open("r", encoding="utf-8") as fh:
        data = yaml.safe_load(fh)

    if not isinstance(data, dict) or "rss" not in data:
        raise FeedsError(f"{path}: expected a top-level 'rss' key")

    categories = data["rss"]
    if not isinstance(categories, list):
        raise FeedsError(f"{path}: 'rss' must be a list of categories")

    return categories


def is_importable(feed: dict, category: str, warnings: list[str]) -> bool:
    name = feed.get("name", "<unnamed>")
    url = feed.get("url")
    feed_type = feed.get("type", "rss")

    if not url:
        warnings.append(f"{category}/{name}: no url, skipped")
        return False

    if feed_type in SKIP_TYPES:
        warnings.append(f"{category}/{name}: type={feed_type}, skipped")
        return False

    if feed_type == "youtube" and YOUTUBE_FEED_PATH not in urlparse(url).path:
        warnings.append(f"{category}/{name}: not a channel feed url, skipped ({url})")
        return False

    return True


def group_by_pack(categories: list[dict], warnings: list[str]) -> dict[str, list[tuple[str, list[dict]]]]:
    packs: dict[str, list[tuple[str, list[dict]]]] = {}

    for category in categories:
        name = category.get("name")
        if not name:
            raise FeedsError("a category is missing 'name'")

        pack = category.get("pack")
        if not pack:
            raise FeedsError(f"category {name!r} is missing 'pack'")

        feeds = [
            feed
            for feed in (category.get("feeds") or [])
            if is_importable(feed, name, warnings)
        ]
        if feeds:
            packs.setdefault(pack, []).append((name, feeds))

    return packs


def build_opml(pack: str, groups: list[tuple[str, list[dict]]]) -> bytes:
    opml = ET.Element("opml", version="2.0")
    head = ET.SubElement(opml, "head")
    ET.SubElement(head, "title").text = pack
    body = ET.SubElement(opml, "body")

    for category, feeds in groups:
        outline = ET.SubElement(body, "outline", text=category, title=category)
        for feed in feeds:
            url = feed["url"]
            ET.SubElement(
                outline,
                "outline",
                text=feed["name"],
                title=feed["name"],
                type="rss",
                xmlUrl=url,
                htmlUrl=feed.get("website", url),
            )

    tree = ET.ElementTree(opml)
    ET.indent(tree, space="  ")
    return ET.tostring(opml, encoding="utf-8", xml_declaration=True) + b"\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--check",
        action="store_true",
        help="verify feeds/ matches feeds.yaml without writing; exit 1 on drift",
    )
    parser.add_argument(
        "--pack",
        action="append",
        metavar="NAME",
        help="only build this pack (repeatable)",
    )
    parser.add_argument(
        "--quiet",
        action="store_true",
        help="suppress per-feed skip warnings",
    )
    args = parser.parse_args()

    warnings: list[str] = []
    try:
        packs = group_by_pack(load_categories(FEEDS_YAML), warnings)
    except (FeedsError, yaml.YAMLError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    if args.pack:
        unknown = sorted(set(args.pack) - packs.keys())
        if unknown:
            print(
                f"error: unknown pack(s) {', '.join(unknown)}; "
                f"known: {', '.join(sorted(packs))}",
                file=sys.stderr,
            )
            return 1
        packs = {name: groups for name, groups in packs.items() if name in args.pack}

    if not args.quiet:
        for warning in warnings:
            print(f"skip: {warning}", file=sys.stderr)

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    drift: list[str] = []

    for pack in sorted(packs):
        groups = packs[pack]
        out = OUT_DIR / f"{pack}.opml"
        rendered = build_opml(pack, groups)
        count = sum(len(feeds) for _, feeds in groups)

        if args.check:
            current = out.read_bytes() if out.exists() else b""
            if current != rendered:
                drift.append(out.name)
                print(f"drift: {out.relative_to(BASE)}", file=sys.stderr)
            continue

        out.write_bytes(rendered)
        plural = "category" if len(groups) == 1 else "categories"
        print(f"{out.relative_to(BASE)}: {len(groups)} {plural}, {count} feeds")

    if args.check:
        if drift:
            print(
                f"\n{len(drift)} file(s) out of date; run scripts/build_opml.py",
                file=sys.stderr,
            )
            return 1
        print("feeds/ is up to date")

    return 0


if __name__ == "__main__":
    sys.exit(main())
