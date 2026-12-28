#!/bin/bash
# Fetches Web Chat provider brand tiles (build-time only, never at runtime).
#
# Why this exists: the Web Chat switcher + settings chips are icon-first
# (names in dropdowns/tooltips only, zero chrome growth), but Utilix ships
# no brand assets. Six tiles come from Simple Icons (CC0, pinned versions,
# verified slugs); the OpenAI knot was removed from Simple Icons v7+ on
# brand-guideline grounds, so it pins the last v6 release. Grok has no
# Simple Icons entry at all, so its tile comes from grok.com's own
# android-chrome-512x512.png (fetched once here, bundled, offline-safe).
#
# Brand marks remain their providers'; in-app provider identification is
# standard nominative use. Simple Icons themselves are CC0-1.0.
#
# Output: Sources/Resources/WebChat/<slug>.png + @2x (NSImage(named:)
# pattern, same as UtilixMenuBar.png, no SVG parser needed on macOS 13).
# Rendering: qlmanage SVG thumbnail (flattened opaque) -> PIL: glyph mask
# -> white glyph on transparency -> 26px (@1x) + 52px (@2x). Grok arrives
# as PNG and skips the SVG step. Idempotent: re-running overwrites files.
#
# Deps: bash 3.2-safe (no assoc arrays), curl, qlmanage, sips, python3+PIL
# (stdlib + Pillow only, no numpy).
#
# Usage: ./scripts/fetch_webchat_icons.sh [--check]
#   --check verifies the pinned URLs still serve (CI freshness), no writes.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="Sources/Resources/WebChat"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# slug|source URL, one per line. v16 slugs verified 2026-09-16 (anthropic,
# googlegemini, deepseek, perplexity, mistralai all 200); openai pins v6
# (removed in v7+).
SVG_LIST="anthropic|https://cdn.jsdelivr.net/npm/simple-icons@v16/icons/anthropic.svg
googlegemini|https://cdn.jsdelivr.net/npm/simple-icons@v16/icons/googlegemini.svg
deepseek|https://cdn.jsdelivr.net/npm/simple-icons@v16/icons/deepseek.svg
perplexity|https://cdn.jsdelivr.net/npm/simple-icons@v16/icons/perplexity.svg
mistralai|https://cdn.jsdelivr.net/npm/simple-icons@v16/icons/mistralai.svg
openai|https://cdn.jsdelivr.net/npm/simple-icons@v6/icons/openai.svg"
GROK_SRC="https://grok.com/images/android-chrome-512x512.png"

svg_url_for() {
  echo "$SVG_LIST" | grep "^$1|" | cut -d'|' -f2
}

if [ "${1:-}" = "--check" ]; then
  fail=0
  echo "$SVG_LIST" | while IFS='|' read -r slug url; do
    code="$(curl -sL --max-time 20 -o /dev/null -w "%{http_code}" "$url")"
    echo "$slug -> $code"
    [ "$code" = "200" ] || exit 1
  done || fail=1
  code="$(curl -sL --max-time 20 -o /dev/null -w "%{http_code}" "$GROK_SRC")"
  echo "grok -> $code"
  [ "$code" = "200" ] || fail=1
  exit $fail
fi

mkdir -p "$OUT"

# Shared PIL post-step (PIL only, no numpy): glyph mask from the render,
# white glyph on transparency (dark palette needs white marks), tight
# square crop + even 12% padding, 26px (@1x) + 52px (@2x).
# Args: <src> <dst1x> <dst2x>
# (Simple Icons path only; Grok has its own block below for the 1.5x
# optical-weight upscale.)
write_tiles() {
python3 - "$1" "$2" "$3" <<'EOF'
import sys
from PIL import Image, ImageFilter
src, dst1x, dst2x = sys.argv[1], sys.argv[2], sys.argv[3]
img = Image.open(src).convert("RGBA")
# Simple Icons: black glyph on white (qlmanage flattens SVG renders
# opaque). Threshold the luminance for the glyph mask, then emit a
# white glyph on transparency for the dark palette. Dilate 1px so
# thin strokes survive the crop.
gray = img.convert("L")
mask = gray.point(lambda v: 255 if v < 128 else 0).filter(ImageFilter.MaxFilter(3))
bbox = mask.getbbox()
if bbox is None:
    print("no mark found in %s" % src, file=sys.stderr)
    sys.exit(1)
# White glyph on transparency, shaped by the (dilated) glyph mask.
white_mark = Image.new("RGBA", img.size, (255, 255, 255, 255))
blank = Image.new("RGBA", img.size, (255, 255, 255, 0))
shaped = Image.composite(white_mark, blank, mask)
crop = shaped.crop(bbox)
img = crop
# Square the crop with even padding (12% breathing room so glyphs never
# kiss the tile edge).
w, h = img.size
side = max(w, h)
sq = Image.new("RGBA", (side, side), (255, 255, 255, 0))
sq.alpha_composite(img, ((side - w) // 2, (side - h) // 2))
img = sq
pad = int(side * 0.12)
canvas = Image.new("RGBA", (side + pad * 2, side + pad * 2), (255, 255, 255, 0))
canvas.alpha_composite(img, (pad, pad))
img = canvas
img = img.resize((52, 52), Image.LANCZOS)
img.resize((26, 26), Image.LANCZOS).save(dst1x)
img.save(dst2x)
print("wrote", dst1x, dst2x)
EOF
}

echo "$SVG_LIST" | while IFS='|' read -r slug url; do
  echo "fetch $slug"
  curl -sSL --max-time 30 -o "$TMP/$slug.svg" "$url"
  # qlmanage renders the SVG flattened (opaque); the .png suffix names output.
  qlmanage -t -s 512 -o "$TMP" "$TMP/$slug.svg" >/dev/null 2>&1
  write_tiles "$TMP/$slug.svg.png" "$OUT/$slug.png" "$OUT/${slug}@2x.png"
done

# Grok: official PNG, skips the SVG step. Its glyph is finer than the
# Simple Icons marks, so it renders at 1.5x relative scale for equal
# optical weight in the tile row: composite onto a padded square FIRST,
# then crop the alpha bbox of the COMPOSITE (never the raw key, whose
# bbox can exceed the square and clip the glyph on paste).
echo "fetch grok"
curl -sSL --max-time 30 -o "$TMP/grok-src.png" "$GROK_SRC"
python3 - "$TMP/grok-src.png" "$TMP/grok-big.png" <<'EOF'
import sys
from PIL import Image
src, dst = sys.argv[1], sys.argv[2]
img = Image.open(src).convert("RGBA")
gray = img.convert("L")
alpha = gray.point(lambda v: min(255, max(0, (v - 40) * 255 // 160)))
white_mark = Image.new("RGBA", img.size, (255, 255, 255, 255))
blank = Image.new("RGBA", img.size, (255, 255, 255, 0))
img = Image.composite(white_mark, blank, alpha)
bbox = alpha.getbbox()
img = img.crop(bbox)
# Square + pad (same 12% rule as write_tiles).
w, h = img.size
side = max(w, h)
sq = Image.new("RGBA", (side, side), (255, 255, 255, 0))
sq.alpha_composite(img, ((side - w) // 2, (side - h) // 2))
pad = int(side * 0.12)
canvas = Image.new("RGBA", (side + pad * 2, side + pad * 2), (255, 255, 255, 0))
canvas.alpha_composite(sq, (pad, pad))
# 1.5x glyph scale for optical weight: scale the CANVAS, then re-crop the
# composite's own alpha bbox onto a fresh square (clipping-safe).
glyph = canvas.resize((int(canvas.width * 1.5), int(canvas.height * 1.5)), Image.LANCZOS)
gb = glyph.split()[3].getbbox()
glyph = glyph.crop(gb)
gw, gh = glyph.size
gside = max(gw, gh)
gsq = Image.new("RGBA", (gside, gside), (255, 255, 255, 0))
gsq.alpha_composite(glyph, ((gside - gw) // 2, (gside - gh) // 2))
gsq.save(dst)
print("wrote", dst)
EOF
python3 - "$TMP/grok-big.png" "$OUT/grok.png" "$OUT/grok@2x.png" <<'EOF'
import sys
from PIL import Image
src, dst1x, dst2x = sys.argv[1], sys.argv[2], sys.argv[3]
img = Image.open(src).convert("RGBA").resize((52, 52), Image.LANCZOS)
img.resize((26, 26), Image.LANCZOS).save(dst1x)
img.save(dst2x)
print("wrote", dst1x, dst2x)
EOF

echo "done: $(ls "$OUT" | wc -l | tr -d ' ') files in $OUT"
