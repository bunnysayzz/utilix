#!/usr/bin/env python3
"""AI-polish release notes + stamp WhatsNew.swift banner entries.

Called from scripts/release.sh when UTILIX_AI_NOTES=1 (opt-in). Reads the
raw git-log draft, asks AgentRouter (OpenAI-compatible) to rewrite it as
user-facing changelog bullets + short banner entries, then:

  1. overwrites NOTES_FILE with polished markdown ("## What's new in X"),
  2. prints a Swift `case` block for Sources/WhatsNew.swift to stdout
     (release.sh stamps it in; this script never touches source itself).

Auth: env UTILIX_RELEASE_API_KEY ONLY. No args, no files, no keychain.
The key is never printed, never logged, never committed. Missing/empty key
-> exit 2 (caller falls back to raw notes, release continues).

Any network/API/parse failure -> exit 3 with the raw draft untouched, so a
release NEVER dies because AI flaked. Caller treats 2 and 3 as "go offline".

Endpoint/model (from the AgentRouter setup guide, free-form constants ,
no secrets here):
  base:  https://agentrouter-5c61ba90b667.herokuapp.com/v1
  model: deepseek/deepseek-v4-flash (fast; notes are a tiny job)
"""
import json
import os
import subprocess
import sys
import urllib.request

BASE_URL = "https://agentrouter-5c61ba90b667.herokuapp.com/v1"
MODEL = "deepseek/deepseek-v4-flash"
# 25s, not 120: notes are a tiny flash-model job, and release.sh runs this
# in a background lane overlapping the build. A hung call must fail fast to
# the raw draft (exit 3) instead of holding the JOIN open for two minutes.
TIMEOUT_SEC = 25

# SF Symbols the banner actually renders (WhatsNewBanner uses 10pt
# monochrome glyphs). Anything outside this list is remapped to "sparkles"
# so a creative model can never break the UI.
ALLOWED_ICONS = {
    "command", "calendar", "sparkles", "sparkle", "list.bullet",
    "xmark.circle", "checkmark.seal", "checkmark.circle", "minus",
    "arrow.down.circle", "rectangle.split.2x1", "timer",
    "character.bubble", "film", "paintpalette", "eyedropper", "bell",
    "lock.shield", "keyboard", "doc.on.doc", "trash", "wifi",
    "face.smiling", "curlybraces", "text.cursor", "camera.viewfinder",
    "gearshape", "info.circle", "power", "star", "bolt",
}

MAX_NOTE_LEN = 90
MAX_BANNER_LEN = 60

# Terms that must NEVER reach a user (1.0.35 shipped "bring-here summon"
# and "slide a Space open" because the prompt only said "no jargon" without
# defining it). Matched case-insensitively against the finished bullet; a
# hit drops the bullet (defense in depth: the prompt bans them too, this
# catches the model when it disobeys). Keep this list to internals a Mac
# user would never say: user words like "keychain", "update", or "itch.io"
# stay legal.
BANNED_TERMS = (
    "bring-here", "summon", "collectionbehavior", "movetoactivespace",
    "fullscreenauxiliary", "activation policy", "singleton", "appkit",
    "nspopover", "nspanel", "nswindow", "nsmenu", "nsstatusitem",
    "sqlite", "wal mode", "tier-3", "tier 3", "debounce", "appcast",
    "sparkle", "eddsa", "butler", "caffeinate", "lsuielement", "accessory",
    "harness", "xctest", "utilix-tests", "test suite", "unit test",
    "refactor", "flake", "lane ", "subprocess", "plist",
    "entitlements", "bundle id", "build number", "viewgraph", "runloop",
    "dispatchqueue", "main thread", "race condition", "deadlock",
    "could ", "might ",
)


def contains_banned(text):
    lowered = text.lower()
    return any(term in lowered for term in BANNED_TERMS)


def clamp(text: str, max_len: int) -> str:
    """Shorten to max_len WITHOUT cutting mid-word (1.0.06 shipped
    "…protected bef…" because the old slice cut at a char boundary).
    Prefers the last space inside the budget; falls back to a hard cut
    only when one word alone exceeds the budget."""
    text = text.strip()
    if len(text) <= max_len:
        return text
    budget = max_len - 1  # reserve one cell for the ellipsis
    cut = text[:budget].rstrip()
    space = cut.rfind(" ")
    if space >= int(budget * 0.6):
        cut = cut[:space].rstrip()
    return cut + "…"


def clean_bullets(raw_items, max_len, fallback_icon="sparkles"):
    """Validate + clamp one list. Returns (notes[], banner[]).

    ASCII-only: any em/en dash (model habit) becomes a comma, curly quotes
    become straight quotes, so no release note ever ships fancy punctuation.
    """
    notes = []
    banner = []
    if not isinstance(raw_items, list):
        return notes, banner
    for entry in raw_items:
        if isinstance(entry, str):
            text, icon = entry.strip(), fallback_icon
        elif isinstance(entry, dict):
            text, icon = str(entry.get("text", "")).strip(), str(entry.get("icon", fallback_icon)).strip()
        else:
            continue
        if not text:
            continue
        text = asciify(text)
        # Hard denylist (see BANNED_TERMS): a bullet that smuggles
        # internals or hedging past the prompt is dropped, never shipped.
        if contains_banned(text):
            continue
        text = clamp(text, max_len)
        if icon not in ALLOWED_ICONS:
            icon = fallback_icon
        notes.append(text)
        if len(banner) < 3 and len(text) <= MAX_BANNER_LEN + 10:
            banner.append({"icon": icon, "text": clamp(text, MAX_BANNER_LEN)})
    return notes, banner


def asciify(text):
    """Replace fancy punctuation with ASCII equivalents (idempotent).

    Em dash joins like "Fixed sync, faster now" so normalize to comma-space:
    collapse whitespace first, then map dash variants, then fix spacing.
    """
    out = text
    while "  " in out:
        out = out.replace("  ", " ")
    out = (
        out.replace("\u2014", ", ")
        .replace("\u2013", "-")
        .replace("\u201c", '"')
        .replace("\u201d", '"')
        .replace("\u2018", "'")
        .replace("\u2019", "'")
    )
    out = out.replace(" ,", ",").replace(",  ", ", ")
    while "  " in out:
        out = out.replace("  ", " ")
    return out


def call_ai(version, subjects):
    key = os.environ.get("UTILIX_RELEASE_API_KEY", "").strip()
    if not key:
        return None, "no-key"
    subject_lines = "\n".join(f"- {s}" for s in subjects if s.strip()) or "- (no commits listed)"
    banned = ", ".join(t.strip() for t in BANNED_TERMS)
    system = (
        "You write macOS app release notes for NON-TECHNICAL Mac users. "
        "Each commit subject below is developer shorthand: translate it into "
        "what the user can now do, see, or stop suffering. If a subject has "
        "no user-visible effect (tests, refactors, build plumbing, release "
        "scripts), DROP it silently instead of paraphrasing it. "
        "Rules: 3-6 bullets, each one line, max 90 chars. State facts, never "
        "hedge: no could/might/may/should, no guessing at mechanisms. "
        "Plain everyday words only. BANNED words and phrases, never emit them "
        "in any form: " + banned + ". "
        "Plain ASCII punctuation only: never em dashes, en dashes, curly "
        "quotes, or emoji. Use commas, colons, or hyphens instead. "
        "Examples of the translation (learn the pattern, do not copy): "
        "'Fix Settings swiping Spaces open + bring-here summon' becomes "
        "'Settings now opens on the desktop you are using' and "
        "'Opening Settings again brings it to you instead of closing it'. "
        "'Auto-push DMG + guide to itch.io on every release' becomes "
        "'New versions now appear on itch.io automatically'. "
        "Anti-example (NEVER write like this): 'The bring-here summon now "
        "appears correctly when you call it'. "
        "Also pick the 1-3 most user-visible items as banner entries with an "
        "SF Symbol icon name from this list: "
        + ", ".join(sorted(ALLOWED_ICONS)) + ". "
        "Banner entries MUST each fit in 60 characters with whole words, "
        "shorten the phrasing yourself rather than letting anything truncate. "
        "Respond with STRICT JSON only, no markdown fences: "
        '{"notes": ["..."], "banner": [{"icon": "...", "text": "..."}]}'
    )
    user = f"App: Utilix (macOS menu-bar utilities). Version {version}.\nCommits since last release:\n{subject_lines}"
    payload = json.dumps({
        "model": MODEL,
        "messages": [
            {"role": "system", "content": system},
            {"role": "user", "content": user},
        ],
        "temperature": 0.3,
        "max_tokens": 600,
    }).encode()
    req = urllib.request.Request(
        BASE_URL + "/chat/completions",
        data=payload,
        headers={"Content-Type": "application/json", "Authorization": "Bearer " + key},
    )
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT_SEC) as resp:
            body = json.load(resp)
        content = body["choices"][0]["message"]["content"].strip()
        # Tolerate fenced responses even though we asked for raw JSON.
        if content.startswith("```"):
            content = content.strip("`").split("\n", 1)[1].rsplit("```", 1)[0].strip()
            if content.lower().startswith("json"):
                content = content[4:].strip()
        return json.loads(content), None
    except Exception as e:  # network, auth, shape, all non-fatal to release
        return None, f"ai-error: {type(e).__name__}"


def swift_case_block(version, banner):
    lines = [f'        case "{version}":', "            return ["]
    for b in banner:
        safe = b["text"].replace("\\", "\\\\").replace('"', '\\"')
        lines.append(f'                WhatsNewEntry(icon: "{b["icon"]}", text: "{safe}"),')
    lines.append("            ]")
    return "\n".join(lines) + "\n"


def main() -> int:
    if len(sys.argv) != 4:
        print("usage: ai_release_notes.py <version> <subjects_file> <notes_file>", file=sys.stderr)
        return 3
    version, subjects_file, notes_file = sys.argv[1], sys.argv[2], sys.argv[3]
    subjects = open(subjects_file).read().splitlines()

    data, err = call_ai(version, subjects)
    if data is None:
        # exit 2 = offline by config (no key), 3 = attempted but failed.
        # Either way release.sh continues with the raw draft.
        # NOTE: stdout is captured by release.sh as the Swift case file ,
        # ALL human log lines must go to stderr, or they get stamped into
        # Sources/WhatsNew.swift as code (broke the 1.0.06 build this way).
        print(f"AI notes skipped ({err}); keeping raw draft.", file=sys.stderr, flush=True)
        return 2 if err == "no-key" else 3

    notes, banner = clean_bullets(data.get("notes", []), MAX_NOTE_LEN)
    _, banner2 = clean_bullets(data.get("banner", []), MAX_BANNER_LEN)
    if banner2:
        banner = banner2[:3]
    if not notes:
        print("AI notes empty; keeping raw draft.", file=sys.stderr, flush=True)
        return 3
    if not banner:
        _, banner = clean_bullets(notes, MAX_BANNER_LEN)

    with open(notes_file, "w") as f:
        f.write(f"## What's new in {version}\n\n")
        for n in notes[:6]:
            f.write(f"- {n}\n")
    sys.stdout.write(swift_case_block(version, banner[:3]))
    # Progress line goes to stderr: stdout is the Swift case block only.
    print(f"AI notes polished ({len(notes)} bullets, {len(banner[:3])} banner).", file=sys.stderr, flush=True)
    return 0


if __name__ == "__main__":
    # Never leak env into tracebacks printed to the release log.
    try:
        sys.exit(main())
    except BrokenPipeError:
        sys.exit(3)
