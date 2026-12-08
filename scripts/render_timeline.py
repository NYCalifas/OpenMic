#!/usr/bin/env python3
"""Render docs/timeline/timeline.json into docs/timeline/timeline.svg.

Standard library only, so it runs on macOS, Linux and CI without installs.
Usage: python3 scripts/render_timeline.py [--check]
  --check  exit 1 if timeline.svg is out of date with timeline.json (used by CI).
"""
import json
import sys
from pathlib import Path
from xml.sax.saxutils import escape

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "docs" / "timeline" / "timeline.json"
OUT = ROOT / "docs" / "timeline" / "timeline.svg"

COL = 150          # horizontal step per item (order only, not time)
CARD_W = 270
CARD_H = 96
MARGIN = 48
STEM = 56          # gap between the stage band and a card
TITLE_H = 96
FONT = "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Helvetica Neue', Arial, sans-serif"

STATUS = {
    "shipped": {"label": "Built", "color": "#2563EB", "tint": "#DBEAFE"},
    "next": {"label": "Next (approved / on hold)", "color": "#D97706", "tint": "#FEF3C7"},
    "later": {"label": "Roadmap / backlog", "color": "#6B7280", "tint": "#E5E7EB"},
}
INK, QUIET = "#111827", "#4B5563"
MAX_TITLE, MAX_DETAIL = 30, 38


def text(x, y, s, size, weight=400, fill=INK, anchor="start"):
    return (f'<text x="{x:.0f}" y="{y:.0f}" font-size="{size}" font-weight="{weight}" '
            f'fill="{fill}" text-anchor="{anchor}">{escape(s)}</text>')


def render(data):
    items, stages = data["items"], data["stages"]
    for it in items:
        if it["status"] not in STATUS:
            raise SystemExit(f"unknown status {it['status']!r} in {it['title']!r}")
        if len(it["title"]) > MAX_TITLE or any(len(d) > MAX_DETAIL for d in it["detail"]):
            raise SystemExit(f"text too long for a card: {it['title']!r} "
                             f"(title <= {MAX_TITLE}, detail lines <= {MAX_DETAIL} chars)")
    n = len(items)
    width = MARGIN * 2 + n * COL + CARD_W // 2
    axis = TITLE_H + CARD_H + STEM + 14
    height = axis + 14 + STEM + CARD_H + 40
    x_of = lambda i: MARGIN + CARD_W // 2 - COL // 2 + i * COL + COL / 2  # noqa: E731

    out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {width} {height}" '
           f'width="{width}" height="{height}" font-family="{FONT}" role="img" '
           f'aria-label="{escape(data["title"])}">',
           f'<rect width="{width}" height="{height}" fill="#FFFFFF"/>',
           text(MARGIN, 44, data["title"], 26, 700),
           text(MARGIN, 72, f"Earliest on the left, latest on the right. Spacing shows order, not time. "
                            f"Updated {data['updated']}.", 15, 400, QUIET)]

    # legend
    lx = width - MARGIN - 640
    for key in ("shipped", "next", "later"):
        st = STATUS[key]
        out.append(f'<rect x="{lx}" y="32" width="16" height="16" rx="4" fill="{st["color"]}"/>')
        out.append(text(lx + 24, 45, st["label"], 14, 500, INK))
        lx += 24 + len(st["label"]) * 8 + 36

    # axis with arrow into the future
    out.append(f'<line x1="{MARGIN}" y1="{axis}" x2="{width - MARGIN}" y2="{axis}" stroke="#9CA3AF" stroke-width="2"/>')
    out.append(f'<path d="M{width - MARGIN} {axis} l-12 -7 v14 z" fill="#9CA3AF"/>')

    # stage bands
    for st in stages:
        idx = [i for i, it in enumerate(items) if it["stage"] == st["id"]]
        if not idx:
            continue
        status = items[idx[0]]["status"]
        c = STATUS[status]
        x0, x1 = x_of(idx[0]) - COL / 2 + 6, x_of(idx[-1]) + COL / 2 - 6
        out.append(f'<rect x="{x0:.0f}" y="{axis - 14}" width="{x1 - x0:.0f}" height="28" rx="14" '
                   f'fill="{c["tint"]}" stroke="{c["color"]}" stroke-width="1.5"/>')
        out.append(text((x0 + x1) / 2, axis + 5, st["name"], 13, 700, c["color"], "middle"))

    # "today" marker between the last built item and the first upcoming one
    last_built = max((i for i, it in enumerate(items) if it["status"] == "shipped"), default=None)
    if last_built is not None and last_built < n - 1:
        tx = x_of(last_built) + COL / 2
        # kept between the cards (cards are wider than one step, so a full-height line would cross them)
        out.append(f'<line x1="{tx:.0f}" y1="{axis - STEM + 6}" x2="{tx:.0f}" y2="{axis + STEM - 6}" '
                   f'stroke="#DC2626" stroke-width="2.5" stroke-dasharray="5 4"/>')
        out.append(f'<path d="M{tx:.0f} {axis - 9} l9 9 l-9 9 l-9 -9 z" fill="#DC2626"/>')
        out.append(text(tx - 8, axis - STEM + 18, "Today", 13, 700, "#DC2626", "end"))

    # cards, alternating above and below the axis
    for i, it in enumerate(items):
        c = STATUS[it["status"]]
        cx = x_of(i)
        above = i % 2 == 0
        y0 = axis - 14 - STEM - CARD_H if above else axis + 14 + STEM
        sy0, sy1 = (y0 + CARD_H, axis - 14) if above else (axis + 14, y0)
        out.append(f'<line x1="{cx:.0f}" y1="{sy0}" x2="{cx:.0f}" y2="{sy1}" stroke="{c["color"]}" stroke-width="1.5"/>')
        out.append(f'<circle cx="{cx:.0f}" cy="{sy1 if above else sy0}" r="4.5" fill="{c["color"]}"/>')
        x0 = cx - CARD_W / 2
        out.append(f'<rect x="{x0:.0f}" y="{y0}" width="{CARD_W}" height="{CARD_H}" rx="10" fill="#FFFFFF" '
                   f'stroke="{c["color"]}" stroke-width="1.5"/>')
        out.append(f'<rect x="{x0:.0f}" y="{y0}" width="6" height="{CARD_H}" rx="3" fill="{c["color"]}"/>')
        out.append(text(x0 + 18, y0 + 22, f'{i + 1}. {it["when"]}', 12, 600, c["color"]))
        out.append(text(x0 + 18, y0 + 44, it["title"], 16, 700))
        for k, line in enumerate(it["detail"][:2]):
            out.append(text(x0 + 18, y0 + 66 + k * 18, line, 13, 400, QUIET))
    out.append("</svg>")
    return "\n".join(out) + "\n"


def main():
    svg = render(json.loads(SRC.read_text()))
    if "--check" in sys.argv:
        if not OUT.exists() or OUT.read_text() != svg:
            print("docs/timeline/timeline.svg is out of date. Run: make diagrams")
            return 1
        print("timeline.svg is up to date")
        return 0
    OUT.write_text(svg)
    print(f"wrote {OUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
