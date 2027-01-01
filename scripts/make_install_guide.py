#!/usr/bin/env python3
"""Build the Utilix Install Guide PDF for a release (deterministic).

Usage: make_install_guide.py <version> <output.pdf>

Reads the committed install screenshots from docs-assets/install/ and
emits a guided install PDF: DMG drag-install, the Gatekeeper dance
("Not Opened" -> Privacy & Security -> Open Anyway -> Touch ID), first
launch, and the permission primer. Runs with the release venv python
(reportlab lives there; see package_release.sh).

The PDF ships as a release asset next to the DMG on every release.
"""
import datetime
import os
import sys

VERSION = sys.argv[1] if len(sys.argv) > 1 else "1.0.0"
OUTPUT = sys.argv[2] if len(sys.argv) > 2 else "Utilix-Install-Guide.pdf"

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, "docs-assets", "install")

from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
from reportlab.lib.units import mm
from reportlab.platypus import (Image, PageBreak, Paragraph, SimpleDocTemplate,
                                Spacer)

PAGE_W, PAGE_H = A4
MARGIN = 18 * mm
CONTENT_W = PAGE_W - 2 * MARGIN
IMG_W = CONTENT_W
# Screenshots are ~1180px wide; cap display height so text + image share a page.
IMG_MAX_H = 130 * mm

styles = getSampleStyleSheet()
sTitle = ParagraphStyle("Title2", parent=styles["Title"], fontSize=28,
                        leading=34, spaceAfter=6)
sSub = ParagraphStyle("Sub", parent=styles["Normal"], fontSize=12,
                      leading=16, textColor="#555555", spaceAfter=12)
sH1 = ParagraphStyle("H1", parent=styles["Heading1"], fontSize=18,
                     leading=22, spaceBefore=14, spaceAfter=6)
sBody = ParagraphStyle("Body", parent=styles["Normal"], fontSize=11,
                       leading=15, spaceAfter=6)
sBullet = ParagraphStyle("Bullet", parent=sBody, leftIndent=14,
                         bulletIndent=4, spaceAfter=3)
sFoot = ParagraphStyle("Foot", parent=styles["Normal"], fontSize=8,
                       leading=10, textColor="#888888")
sCaption = ParagraphStyle("Caption", parent=styles["Normal"], fontSize=9,
                          leading=12, textColor="#555555", spaceAfter=10,
                          alignment=1)


def shot(name):
    return os.path.join(ASSETS, name)


def img_block(path, caption):
    if not os.path.exists(path):
        # Screenshots are not in the public repo. The guide still
        # ships with the full text steps, just without that image.
        print(f"note: install screenshot missing, text only: {path}")
        return
    from PIL import Image as PILImage
    w, h = PILImage.open(path).size
    scale = min(IMG_W / w, IMG_MAX_H / h)
    story.append(Image(path, width=w * scale, height=h * scale))
    story.append(Paragraph(caption, sCaption))


def bullets(items):
    for text in items:
        story.append(Paragraph(text, sBullet, bulletText="\u2022"))


def footer(canvas, doc):
    canvas.saveState()
    canvas.setFont("Helvetica", 8)
    canvas.setFillColorRGB(0.53, 0.53, 0.53)
    canvas.drawString(MARGIN, 12 * mm,
                      f"Utilix {VERSION} Install Guide")
    canvas.drawRightString(PAGE_W - MARGIN, 12 * mm, f"Page {doc.page}")
    canvas.restoreState()


story = []
today = datetime.date.today().isoformat()

story.append(Paragraph("Utilix", sTitle))
story.append(Paragraph(f"Install Guide &mdash; Version {VERSION} ({today})", sSub))
story.append(Paragraph(
    "Utilix is a macOS menu-bar utility (command palette, clipboard history, "
    "OCR, AI chat, and more). This guide walks through a first install: "
    "drag-install, the macOS security approval, first launch, and the "
    "permissions each feature asks for when you use it.", sBody))

story.append(Paragraph("1 &mdash; Install from the DMG", sH1))
bullets([
    "Download the latest <b>Utilix-&lt;version&gt;.dmg</b> from the "
    "<b>Releases</b> page (one Universal build for Apple Silicon and Intel).",
    "Open the DMG and <b>drag Utilix into Applications</b> &mdash; never run "
    "it from inside the disk image.",
    "Eject the disk image afterwards.",
])
img_block(shot("01-drag-to-applications.png"),
          "Drag Utilix into Applications, then eject the disk image.")

story.append(Paragraph("2 &mdash; First open: approve in Privacy &amp; Security", sH1))
story.append(Paragraph(
    "Utilix is directly distributed (not App Store), so macOS Gatekeeper "
    "blocks the very first launch. This is expected &mdash; do <b>not</b> "
    "choose Move to Bin.", sBody))
img_block(shot("02-gatekeeper-not-opened.png"),
          "First double-click: click Done (not Move to Bin).")
story.append(Paragraph(
    "Open <b>System Settings &rarr; Privacy &amp; Security</b>, scroll to the "
    "Security section, and click <b>Open Anyway</b> next to the Utilix notice.",
    sBody))
img_block(shot("03-privacy-open-anyway.png"),
          "Privacy &amp; Security: allow Utilix with Open Anyway.")

story.append(Paragraph("3 &mdash; Confirm and authenticate", sH1))
story.append(Paragraph(
    "Launch Utilix again and confirm <b>Open Anyway</b> in the dialog, then "
    "approve with Touch ID or your password. macOS remembers this &mdash; "
    "you only do it once.", sBody))
img_block(shot("04-open-anyway-dialog.png"),
          "Second launch: choose Open Anyway.")
img_block(shot("05-touch-id-confirm.png"),
          "Authenticate once with Touch ID or password.")

story.append(PageBreak())
story.append(Paragraph("4 &mdash; First launch", sH1))
bullets([
    "The <b>Utilix icon appears in the menu bar</b> and the <b>command "
    "palette opens automatically</b> (press <b>&#8984;Space</b> anytime later)."
    ,
    "<b>22 utilities are already on</b> (clipboard, snippets, OCR, AI chat, "
    "shortcuts, and more). Only Calendar stays opt-in.",
    "Utilix registers itself to <b>launch at login</b> on first install "
    "(toggle in Settings &rarr; General).",
    "Updates install themselves silently in the background &mdash; no action "
    "needed, ever.",
])
story.append(Paragraph("5 &mdash; Permissions: asked when you use them", sH1))
story.append(Paragraph(
    "Nothing is asked at launch. Each permission appears the first time its "
    "feature runs; after that, manage everything in <b>Settings &rarr; "
    "Permissions</b> (live status, deep links included):", sBody))
bullets([
    "<b>Accessibility</b> &mdash; window snap, snippet expansion, global "
    "hotkeys, auto-typing, Desktop Switch. Asked on first use.",
    "<b>Screen Recording</b> &mdash; Mac Vision OCR, GIF recording. Asked on "
    "first capture (reopen Utilix once after granting).",
    "<b>Calendars</b> &mdash; meetings with one-click join. Asked on first "
    "calendar open; holidays need no permission at all.",
    "<b>Full Disk Access</b> &mdash; Trash and file tools. No system prompt "
    "exists: flip it manually via the in-app Fix button.",
    "<b>Notifications</b> &mdash; timers and meeting warnings. Asked on "
    "first delivery.",
])
story.append(Paragraph("6 &mdash; Keys and data", sH1))
bullets([
    "Web AI (ChatGPT, Gemini, Grok, &hellip;) works immediately &mdash; "
    "no key needed.",
    "API chat needs your own provider key: <b>Settings &rarr; AI Settings "
    "&rarr; Add key</b> (stored encrypted locally).",
    "Everything else lives on your Mac (<b>~/Library/Application "
    "Support/Utilix</b>). Uninstall anytime: quit, delete the app, "
    "optionally remove its preferences and support folder.",
])
story.append(Spacer(1, 12))
story.append(Paragraph(
    "Support: file a bug from inside the app (bug icon) or on GitHub Issues. "
    "Full user docs ship in the community repo under docs/.", sFoot))

doc = SimpleDocTemplate(OUTPUT, pagesize=A4,
                        leftMargin=MARGIN, rightMargin=MARGIN,
                        topMargin=MARGIN, bottomMargin=20 * mm,
                        title=f"Utilix {VERSION} Install Guide",
                        author="Utilix")
doc.build(story, onFirstPage=footer, onLaterPages=footer)
print(f"wrote {OUTPUT}")
