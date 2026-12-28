#!/usr/bin/env python3
"""Fail-closed appcast entry gate for release.sh.

Usage: verify-appcast-entry.py <appcast.xml> <version> <build>

Parses the feed, takes the top <item>, and demands a complete enclosure:
https URL ending in .dmg, numeric build EQUAL to the expected build,
dotted version EQUAL to the expected version, 88-char base64 Ed25519
signature, positive length. Anything else -> stderr reason + exit 1
(release.sh dies: a broken feed ships to zero users rather than bricking
updates for all).

Mirrors Sources/UpdateFeedContract.swift (same shapes, two languages on
purpose: the Swift side pins the contract in tests, this side enforces
the live file at release time).
"""
import base64
import re
import sys
import xml.etree.ElementTree as ET

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"


def fail(reason):
    print(f"appcast entry invalid: {reason}", file=sys.stderr)
    return 1


def main() -> int:
    if len(sys.argv) != 4:
        print("usage: verify-appcast-entry.py <appcast.xml> <version> <build>",
              file=sys.stderr)
        return 1
    path, version, build = sys.argv[1], sys.argv[2], sys.argv[3]
    try:
        root = ET.parse(path).getroot()
    except Exception as e:
        return fail(f"unparseable XML ({e})")
    channel = root.find("channel")
    items = channel.findall("item") if channel is not None else []
    if not items:
        return fail("no <item> entries")
    enc = items[0].find("enclosure")
    if enc is None:
        return fail("top item has no <enclosure>")

    def attr(local):
        if local in enc.attrib:
            return enc.attrib[local]
        for key, value in enc.attrib.items():
            if key.endswith("}" + local) or key.endswith(":" + local):
                return value
        return None

    url = attr("url") or ""
    enc_build = attr("version") or ""
    enc_version = attr("shortVersionString") or ""
    sig = attr("edSignature") or ""
    length = attr("length") or ""

    if not (url.startswith("https://") and url.endswith(".dmg")):
        return fail(f"enclosure url not an https .dmg ({url[:80]})")
    if enc_build != build or not build.isdigit():
        return fail(f"enclosure build {enc_build!r} != expected {build!r}")
    if enc_version != version or not re.fullmatch(r"[0-9]+(\.[0-9]+){1,3}", version):
        return fail(f"enclosure version {enc_version!r} != expected {version!r}")
    try:
        raw = base64.b64decode(sig, validate=True)
    except Exception:
        raw = b""
    if len(sig) != 88 or len(raw) != 64:
        return fail("edSignature is not a 64-byte Ed25519 signature")
    if not length.isdigit() or int(length) <= 0:
        return fail(f"length {length!r} is not positive")
    print(f"appcast entry OK: {version} ({build}), {length} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
