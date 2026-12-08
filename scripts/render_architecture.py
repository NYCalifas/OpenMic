#!/usr/bin/env python3
"""Render docs/architecture/architecture.json into docs/architecture/architecture.svg.

Standard library only. Usage: python3 scripts/render_architecture.py [--check]
  --check  exit 1 if architecture.svg is out of date (used by CI).
"""
import json
import sys
from pathlib import Path
from xml.sax.saxutils import escape

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "docs" / "architecture" / "architecture.json"
OUT = ROOT / "docs" / "architecture" / "architecture.svg"

LEFT = 176         # room for layer names
COL_W, COL_GAP = 290, 28
BOX_H, ROW_GAP = 84, 60
TOP = 132
MARGIN = 32
FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', Arial, sans-serif"
INK, QUIET, EDGE = "#111827", "#4B5563", "#6B7280"

KIND = {
    "hardware": {"label": "Hardware", "stroke": "#374151", "fill": "#F3F4F6", "dash": ""},
    "logic": {"label": "App logic", "stroke": "#2563EB", "fill": "#FFFFFF", "dash": ""},
    "model": {"label": "AI model (on device)", "stroke": "#7C3AED", "fill": "#EDE9FE", "dash": ""},
    "cloud": {"label": "Cloud (planned, not enabled)", "stroke": "#D97706", "fill": "#FEF3C7", "dash": "6 4"},
    "data": {"label": "Generated data", "stroke": "#059669", "fill": "#D1FAE5", "dash": ""},
    "feature": {"label": "Screen / feature", "stroke": "#1D4ED8", "fill": "#DBEAFE", "dash": ""},
}
MAX_CHARS = 36  # per body line of a 1-column box (wider boxes allow more)


def text(x, y, s, size, weight=400, fill=INK, anchor="start", halo=False):
    extra = ' stroke="#FFFFFF" stroke-width="4" paint-order="stroke"' if halo else ""
    return (f'<text x="{x:.0f}" y="{y:.0f}" font-size="{size}" font-weight="{weight}" fill="{fill}" '
            f'text-anchor="{anchor}"{extra}>{escape(s)}</text>')


def geometry(box):
    span = box.get("span", 1)
    x = LEFT + box["col"] * (COL_W + COL_GAP)
    w = span * COL_W + (span - 1) * COL_GAP
    y = TOP + box["row"] * (BOX_H + ROW_GAP)
    return x, y, w, BOX_H


def render(data):
    boxes = {b["id"]: b for b in data["boxes"]}
    for b in data["boxes"]:
        if b["kind"] not in KIND:
            raise SystemExit(f"unknown kind {b['kind']!r} in {b['id']!r}")
        limit = MAX_CHARS * b.get("span", 1) + 10 * (b.get("span", 1) - 1)
        if any(len(line) > limit for line in b["lines"]):
            raise SystemExit(f"line too long in {b['id']!r} (max {limit} chars)")
    rows = len(data["layers"])
    width = LEFT + 4 * COL_W + 3 * COL_GAP + MARGIN
    height = TOP + rows * (BOX_H + ROW_GAP) - ROW_GAP + 40
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" width="{width}" '
           f'height="{height}" font-family="{FONT}" role="img" aria-label="{escape(data["title"])}">',
           f'<rect width="{width}" height="{height}" fill="#FFFFFF"/>',
           '<defs><marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" '
           f'orient="auto-start-reverse"><path d="M0 0L10 5L0 10z" fill="{EDGE}"/></marker></defs>',
           text(MARGIN, 42, data["title"], 24, 700),
           text(MARGIN, 68, f"Top to bottom: hardware, capture, models, what they generate, and the screens "
                            f"that use it. Updated {data['updated']}.", 14, 400, QUIET)]
    lx = MARGIN
    for k in KIND.values():
        out.append(f'<rect x="{lx}" y="88" width="16" height="16" rx="4" fill="{k["fill"]}" stroke="{k["stroke"]}" '
                   f'stroke-width="1.5"{" stroke-dasharray=" + chr(34) + k["dash"] + chr(34) if k["dash"] else ""}/>')
        out.append(text(lx + 22, 101, k["label"], 13, 500))
        lx += 22 + len(k["label"]) * 7.2 + 28

    # layer bands
    for r, name in enumerate(data["layers"]):
        y = TOP + r * (BOX_H + ROW_GAP)
        out.append(f'<rect x="{MARGIN - 8}" y="{y - 10}" width="{width - 2 * MARGIN + 16}" height="{BOX_H + 20}" '
                   f'rx="12" fill="{"#F9FAFB" if r % 2 == 0 else "#FFFFFF"}"/>')
        out.append(text(MARGIN + 4, y + BOX_H / 2 + 5, name, 14, 700, QUIET))

    # edges first so boxes sit on top of line ends
    for e in data["edges"]:
        a, b = boxes[e["from"]], boxes[e["to"]]
        ax, ay, aw, ah = geometry(a)
        bx, by, bw, bh = geometry(b)
        if a["row"] == b["row"]:
            if bx > ax:
                x1, x2 = ax + aw, bx
            else:
                x1, x2 = ax, bx + bw
            y1 = y2 = ay + ah / 2
            lxp, lyp, anchor = (x1 + x2) / 2, y1 - 8, "middle"
        else:
            down = b["row"] > a["row"]
            acx, bcx = ax + aw / 2, bx + bw / 2
            x1 = min(max(bcx, ax + 40), ax + aw - 40)
            x2 = min(max(acx, bx + 40), bx + bw - 40)
            if abs(x1 - x2) < 60 and ax <= x2 <= ax + aw and bx <= x1 <= bx + bw:
                x1 = x2 = (max(ax, bx) + min(ax + aw, bx + bw)) / 2
            y1, y2 = (ay + ah, by) if down else (ay, by + bh)
            lxp, lyp, anchor = (x1 + x2) / 2 + 8, (y1 + y2) / 2 + 4, "start"
        out.append(f'<line x1="{x1:.0f}" y1="{y1:.0f}" x2="{x2:.0f}" y2="{y2:.0f}" stroke="{EDGE}" '
                   f'stroke-width="1.5" marker-end="url(#arrow)"/>')
        if e.get("label"):
            out.append(text(lxp, lyp, e["label"], 12, 600, QUIET, anchor, halo=True))

    for b in data["boxes"]:
        x, y, w, h = geometry(b)
        k = KIND[b["kind"]]
        dash = f' stroke-dasharray="{k["dash"]}"' if k["dash"] else ""
        out.append(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="10" fill="{k["fill"]}" '
                   f'stroke="{k["stroke"]}" stroke-width="1.75"{dash}/>')
        out.append(text(x + 14, y + 26, b["name"], 15, 700))
        for i, line in enumerate(b["lines"][:2]):
            out.append(text(x + 14, y + 48 + i * 18, line, 13, 400, QUIET))
    out.append("</svg>")
    return "\n".join(out) + "\n"


def main():
    svg = render(json.loads(SRC.read_text()))
    if "--check" in sys.argv:
        if not OUT.exists() or OUT.read_text() != svg:
            print("docs/architecture/architecture.svg is out of date. Run: make diagrams")
            return 1
        print("architecture.svg is up to date")
        return 0
    OUT.write_text(svg)
    print(f"wrote {OUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
