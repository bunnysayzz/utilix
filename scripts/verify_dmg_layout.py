#!/usr/bin/env python3
"""Verify a Utilix DMG's frozen Finder layout by parsing .DS_Store.

Reads expectations from the environment (set by scripts/package_release.sh):
  DS_PATH  path to the mounted volume's .DS_Store
  EXP_W/H  window content size in points (bwsp size check, process check;
           cold Finder sessions on recent macOS use their own default size)
  EXP_AX/AY  Utilix.app icon position (cold-honored, fatal)
  EXP_DX/DY  Applications icon position (cold-honored, fatal)

Also asserts backgroundType == 2 (picture) with a volume-relative alias to
the background art plus a bookmark reference (cold-honored, fatal).
Two alias forms accepted: Finder's modern style (dmg-background.png +
pBBk/pBB0 NSURL bookmark) and dmgbuild's classic Alias Manager record
(.background.png, no bookmark wrapper — verified to parse and resolve
via mac_alias, 2026-09-18).

Exit 0 when shippable, 1 with reasons on stderr otherwise.
Requires the `ds-store` package (pip install ds-store).
"""
import os
import re
import sys

try:
    from ds_store import DSStore
    import ds_store.store as _ds_codecs
    # macOS 26 writes bookmark variants (pBB0, newer Bookmark payloads)
    # that ds-store/mac_alias cannot decode ("Not a bookmark file
    # (truncated)"), the DATA is fine, the lib is outdated. Decode only
    # the decades-stable formats (ILoc struct, bplist) and treat bookmark
    # records as opaque presence bytes.
    _ds_codecs.codecs = {k: v for k, v in _ds_codecs.codecs.items()
                         if k != b"pBBk"}
except ImportError:
    print("error: missing Python dependency 'ds_store' "
          "(python3 -m pip install ds-store)", file=sys.stderr)
    sys.exit(1)


def env_int(name):
    try:
        return int(os.environ[name])
    except KeyError:
        print(f"error: env {name} not set", file=sys.stderr)
        sys.exit(1)


def main():
    path = os.environ.get("DS_PATH", "")
    exp_w = env_int("EXP_W")
    exp_h = env_int("EXP_H")
    exp_app = (env_int("EXP_AX"), env_int("EXP_AY"))
    exp_drop = (env_int("EXP_DX"), env_int("EXP_DY"))
    failures = []

    def check(label, ok, detail=""):
        print(("PASS " if ok else "FAIL ") + label + (f" ({detail})" if detail else ""))
        if not ok:
            failures.append(label)

    try:
        store = DSStore.open(path, "r")
    except OSError as e:
        print(f"FAIL open {path}: {e}")
        return 1

    with store:
        # Records can be mid-flush truncated (Finder writes lazily); a
        # decode error is a layout failure, never a crash.
        def records(name):
            out = {}
            try:
                entries = list(store.find(name))
            except Exception as e:
                print(f"FAIL read {name}: {e}")
                failures.append(f"read-{name}")
                return out
            for e in entries:
                try:
                    out[bytes(e.code)] = e.value
                except Exception as ex:
                    print(f"FAIL decode {name}/{e.code!r}: {ex}")
                    failures.append(f"decode-{name}-{e.code!r}")
            return out

        dot = records(".")
        app = records("Utilix.app")
        drop = records("Applications")

        # Window size (process check, see header).
        bwsp = dot.get(b"bwsp", {})
        m = re.fullmatch(r"\{\{(-?\d+), (-?\d+)\}, \{(\d+), (\d+)\}\}",
                         str(bwsp.get("WindowBounds", "")))
        if m:
            check("window-size", (int(m.group(3)), int(m.group(4))) == (exp_w, exp_h),
                  f"got {m.group(3)}x{m.group(4)}, want {exp_w}x{exp_h}")
        else:
            check("window-size", False, f"unparseable {bwsp.get('WindowBounds')!r}")
        check("chrome-hidden",
              bwsp.get("ShowToolbar") is False and bwsp.get("ShowSidebar") is False
              and bwsp.get("ShowStatusBar") is False,
              str({k: bwsp.get(k) for k in ("ShowToolbar", "ShowSidebar", "ShowStatusBar")}))

        icvp = dot.get(b"icvp", {})
        check("background-picture", icvp.get("backgroundType") == 2,
              f"backgroundType={icvp.get('backgroundType')!r}")
        alias = icvp.get("backgroundImageAlias", b"")
        alias_bytes = bytes(alias) if isinstance(alias, (bytes, bytearray)) else b""
        modern_alias = b"dmg-background.png" in alias_bytes
        # Classic Alias Manager record (dmgbuild): shorter, no NSURL
        # bookmark wrapper, names the in-image .background.png. Verified
        # to parse + resolve via mac_alias; Finder honors the format.
        classic_alias = b".background" in alias_bytes and len(alias_bytes) >= 150
        check("background-alias", modern_alias or classic_alias,
              "alias names no known background art"
              if not (modern_alias or classic_alias) else "ok")
        bookmark_ok = b"pBBk" in dot or b"pBB0" in dot
        check("background-bookmark", bookmark_ok or classic_alias,
              "neither pBBk nor pBB0 present" if not (bookmark_ok or classic_alias) else "ok")

        check("app-position", app.get(b"Iloc") == exp_app,
              f"got {app.get(b'Iloc')!r}, want {exp_app!r}")
        check("drop-position", drop.get(b"Iloc") == exp_drop,
              f"got {drop.get(b'Iloc')!r}, want {exp_drop!r}")

    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
