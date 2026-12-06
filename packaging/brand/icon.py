#!/usr/bin/env python3
"""Draws Consolidatex's app icon as SVG.

The mark is `acc ls` reduced to its shape: three accounts, each a usage meter, and the dot
that marks the one new sessions start on. Sizes of 32 pixels and under get a heavier drawing,
so the meters stay whole pixels instead of blurring into the background.
"""
import sys

ACCENT_TOP, ACCENT_BOTTOM = "#B4C8FF", "#6F8CFF"


def svg(small: bool) -> str:
    # macOS icon grid: a 1024 canvas, an 824 body inset 100, continuous-ish corner of 185.
    body = '<rect x="100" y="100" width="824" height="824" rx="185" ry="185"'
    if small:
        rows, bar, dot, left, right, dot_x = (382, 512, 642), 92, 50, 370, 800, 266
    else:
        rows, bar, dot, left, right, dot_x = (362, 512, 662), 76, 40, 376, 780, 282
    fills = (0.44, 0.78, 0.22)
    active = 1
    parts = [
        '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">',
        "<defs>",
        '<linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">'
        '<stop offset="0" stop-color="#2B2B2B"/><stop offset="1" stop-color="#121212"/></linearGradient>',
        '<linearGradient id="sheen" x1="0" y1="0" x2="0" y2="1">'
        '<stop offset="0" stop-color="#FFFFFF" stop-opacity="0.10"/>'
        '<stop offset="0.5" stop-color="#FFFFFF" stop-opacity="0"/></linearGradient>',
        f'<linearGradient id="accent" x1="0" y1="0" x2="0" y2="1">'
        f'<stop offset="0" stop-color="{ACCENT_TOP}"/><stop offset="1" stop-color="{ACCENT_BOTTOM}"/></linearGradient>',
        '<filter id="shadow" x="-20%" y="-20%" width="140%" height="140%">'
        '<feDropShadow dx="0" dy="12" stdDeviation="14" flood-color="#000" flood-opacity="0.32"/></filter>',
        # Fine grain keeps the dark gradient from banding in 8-bit renders.
        '<filter id="grain"><feTurbulence type="fractalNoise" baseFrequency="0.9" numOctaves="2" seed="7"/>'
        '<feColorMatrix values="0 0 0 0 1  0 0 0 0 1  0 0 0 0 1  0 0 0 0.05 0"/></filter>',
        '<clipPath id="clip"><rect x="100" y="100" width="824" height="824" rx="185" ry="185"/></clipPath>',
        '<filter id="glow" x="-50%" y="-200%" width="200%" height="500%">'
        '<feGaussianBlur stdDeviation="18"/></filter>',
        "</defs>",
        f'{body} fill="url(#bg)" filter="url(#shadow)"/>',
        f'{body} fill="url(#sheen)"/>',
        '<rect x="100" y="100" width="824" height="824" filter="url(#grain)" clip-path="url(#clip)"/>',
        '<rect x="102" y="102" width="820" height="820" rx="183" ry="183" fill="none" '
        'stroke="#FFFFFF" stroke-opacity="0.12" stroke-width="4"/>',
    ]
    width = right - left
    for i, (y, used) in enumerate(zip(rows, fills)):
        top, r = y - bar / 2, bar / 2
        parts.append(f'<rect x="{left}" y="{top}" width="{width}" height="{bar}" rx="{r}" fill="#FFFFFF" fill-opacity="0.09"/>')
        length = max(bar, width * used)
        if i == active:
            parts.append(f'<rect x="{left}" y="{top}" width="{length}" height="{bar}" rx="{r}" fill="{ACCENT_BOTTOM}" '
                         f'opacity="0.55" filter="url(#glow)"/>')
            parts.append(f'<rect x="{left}" y="{top}" width="{length}" height="{bar}" rx="{r}" fill="url(#accent)"/>')
            parts.append(f'<circle cx="{dot_x}" cy="{y}" r="{dot}" fill="url(#accent)"/>')
        else:
            parts.append(f'<rect x="{left}" y="{top}" width="{length}" height="{bar}" rx="{r}" fill="#F2F2F2" fill-opacity="0.62"/>')
            parts.append(f'<circle cx="{dot_x}" cy="{y}" r="{dot * 0.42}" fill="#FFFFFF" fill-opacity="0.22"/>')
    parts.append("</svg>")
    return "\n".join(parts)


if __name__ == "__main__":
    print(svg(small=len(sys.argv) > 1 and sys.argv[1] == "small"))
