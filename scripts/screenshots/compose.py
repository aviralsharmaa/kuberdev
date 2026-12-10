#!/usr/bin/env python3
"""Composes the README pictures from the demo screenshots: a hero and six feature cards.
Usage: compose.py SHOTS_DIR LOGOS_PNG_DIR OUT_DIR   (needs rsvg-convert: brew install librsvg)"""
import base64, os, subprocess, sys

SHOTS, LOGOS, OUT = sys.argv[1:4]
# The app's own colors (src/ui_theme.zig).
INK0, INK1, INK2, RULE, RULE2, RULE3 = "#0b0b0a", "#111110", "#181816", "#242320", "#34332e", "#4b4a43"
BONE, BONE2, BONE3 = "#eceae1", "#b8b5aa", "#858277"
SIG, WARN, CRIT, BRAND = "#d6f53d", "#f4b740", "#ff4b3a", "#f59a45"
HEAD = 'font-family="DIN Condensed" font-weight="bold"'
MONO = 'font-family="Menlo"'
SANS = 'font-family="Helvetica Neue"'

_cache = {}


def data(path):
    if path not in _cache:
        _cache[path] = "data:image/png;base64," + base64.b64encode(open(path, "rb").read()).decode()
    return _cache[path]


def crop(name, sx, sy, sw, sh, x, y, w, pts=(1480, 920)):
    """Part of a screenshot (sx, sy, sw, sh in window points) drawn at x, y with width w."""
    h = w * sh / sw
    return (f'<svg x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" viewBox="{sx} {sy} {sw} {sh}" preserveAspectRatio="xMidYMid slice">'
            f'<image width="{pts[0]}" height="{pts[1]}" xlink:href="{data(os.path.join(SHOTS, name))}"/></svg>'), h


def frame(x, y, w, h, inner, glow=SIG, lights=False, r=12):
    """A window: soft colored glow, shadow, rounded picture, hairline edge."""
    cid = f"c{abs(hash((x, y, w, h))) % 10 ** 8}"
    out = (f'<rect x="{x - 30}" y="{y - 20}" width="{w + 60}" height="{h + 60}" rx="40" fill="{glow}" opacity="0.13" filter="url(#glow)"/>'
           f'<rect x="{x}" y="{y + 14}" width="{w}" height="{h}" rx="{r}" fill="#000" opacity="0.75" filter="url(#shadow)"/>'
           f'<clipPath id="{cid}"><rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}"/></clipPath>'
           f'<g clip-path="url(#{cid})"><rect x="{x}" y="{y}" width="{w}" height="{h}" fill="{INK0}"/>{inner}</g>'
           f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{r}" fill="none" stroke="{RULE3}" stroke-width="1.5"/>')
    if lights:
        s = w / 1480
        for i, c in enumerate(("#ff5f57", "#febc2e", "#28c840")):
            out += f'<circle cx="{x + (20 + i * 20) * s:.1f}" cy="{y + 22 * s:.1f}" r="{6 * s:.1f}" fill="{c}"/>'
    return out


def page(w, h, body, name, accent=SIG, accent2=WARN):
    grid = "".join(f'<line x1="{x}" y1="0" x2="{x}" y2="{h}" stroke="{RULE}" stroke-width="1"/>' for x in range(0, w, 48))
    grid += "".join(f'<line x1="0" y1="{y}" x2="{w}" y2="{y}" stroke="{RULE}" stroke-width="1"/>' for y in range(0, h, 48))
    svg = f'''<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="{w}" height="{h}" viewBox="0 0 {w} {h}">
<defs>
<filter id="glow" x="-50%" y="-50%" width="200%" height="200%"><feGaussianBlur stdDeviation="60"/></filter>
<filter id="shadow" x="-20%" y="-20%" width="140%" height="150%"><feGaussianBlur stdDeviation="22"/></filter>
<radialGradient id="ga" cx="0.08" cy="0.0" r="0.9"><stop offset="0" stop-color="{accent}" stop-opacity="0.20"/><stop offset="0.55" stop-color="{accent}" stop-opacity="0"/></radialGradient>
<radialGradient id="gb" cx="1.0" cy="1.0" r="0.8"><stop offset="0" stop-color="{accent2}" stop-opacity="0.16"/><stop offset="0.6" stop-color="{accent2}" stop-opacity="0"/></radialGradient>
<linearGradient id="fade" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="{INK0}" stop-opacity="1"/><stop offset="1" stop-color="{INK0}" stop-opacity="0"/></linearGradient>
<clipPath id="card"><rect width="{w}" height="{h}" rx="28"/></clipPath>
</defs>
<g clip-path="url(#card)">
<rect width="{w}" height="{h}" fill="{INK0}"/><g opacity="0.55">{grid}</g>
<rect width="{w}" height="{h}" fill="url(#ga)"/><rect width="{w}" height="{h}" fill="url(#gb)"/>
{body}
</g>
<rect x="1" y="1" width="{w - 2}" height="{h - 2}" rx="27" fill="none" stroke="{RULE2}" stroke-width="2"/>
</svg>'''
    path = os.path.join(OUT, name)
    subprocess.run(["rsvg-convert", "--unlimited", "-o", path], input=svg.encode(), check=True)
    print(name, os.path.getsize(path) // 1024, "KB")


def title(x, y, label, lines, sub, size=62, width=None):
    out = f'<rect x="{x}" y="{y - 13}" width="18" height="3" fill="{SIG}"/>'
    out += f'<text x="{x + 28}" y="{y - 7}" {MONO} font-size="14" letter-spacing="2" fill="{SIG}">{label}</text>'
    yy = y + 22 + size * 0.78
    for ln in lines:
        out += f'<text x="{x}" y="{yy:.0f}" {HEAD} font-size="{size}" fill="{BONE}">{ln}</text>'
        yy += size * 0.92
    yy += 2
    for ln in sub:
        out += f'<text x="{x}" y="{yy:.0f}" {SANS} font-size="19" fill="{BONE2}">{ln}</text>'
        yy += 27
    return out, yy


def pill(x, y, text, color=BONE2, edge=RULE3):
    w = len(text) * 8.5 + 26
    return (f'<rect x="{x}" y="{y}" width="{w:.0f}" height="30" fill="{INK1}" stroke="{edge}" stroke-width="1"/>'
            f'<text x="{x + 13}" y="{y + 20}" {MONO} font-size="13" letter-spacing="1" fill="{color}">{text}</text>'), w


def logo(slug, x, y, size):
    return f'<image x="{x}" y="{y}" width="{size}" height="{size}" xlink:href="{data(os.path.join(LOGOS, slug + "-256.png"))}"/>'


os.makedirs(OUT, exist_ok=True)

# ------------------------------------------------------------------ hero
W, H = 1600, 840
shot, sh = crop("chain.png", 0, 0, 1480, 920, 0, 0, 1120)
win = f'<g transform="translate(640 150) rotate(-3)">{frame(0, 0, 1120, sh, shot, lights=True)}</g>'
body = win
body += f'<rect x="0" y="0" width="640" height="{H}" fill="url(#fade)"/>'
body += logo("06-gada-prompt", 84, 96, 112)
body += f'<text x="84" y="356" {HEAD} font-size="150" fill="{BONE}">KUBERDEV</text>'
body += f'<rect x="86" y="382" width="64" height="5" fill="{SIG}"/>'
for i, ln in enumerate(("Kubernetes and its AWS edge,", "one hop at a time.")):
    body += f'<text x="84" y="{446 + i * 42}" {SANS} font-size="33" fill="{BONE}">{ln}</text>'
for i, ln in enumerate(("A native macOS workspace written in Zig.", "It reads your cluster, follows every request", "from namespace to DNS, and points at the hop", "that is broken.")):
    body += f'<text x="84" y="{548 + i * 29}" {SANS} font-size="20" fill="{BONE2}">{ln}</text>'
px = 84
for text, col, edge in (("NATIVE · ZIG · METAL", SIG, SIG), ("READ-ONLY BY DEFAULT", BONE2, RULE3), ("2.8 MB", BONE2, RULE3)):
    p, pw = pill(px, 690, text, col, edge)
    body += p
    px += pw + 12
page(W, H, body, "hero.png")

# ------------------------------------------------------------------ cards
CW, CH = 1200, 760

# 01 chain
t, _ = title(64, 78, "01 / TOPOLOGY CHAIN", ["OPEN ONE HOP", "AT A TIME"], ["The chain starts as namespaces.", "A tab on each card opens the", "next hop. A failing route is red", "before you open it."])
shot, sh = crop("chain.png", 628, 205, 730, 650, 0, 0, 800)
body = t + f'<g transform="translate(452 96) rotate(2)">{frame(0, 0, 800, sh, shot, glow=CRIT)}</g>'
page(CW, CH, body, "01-chain.png", accent=SIG, accent2=CRIT)

# 02 route
t, _ = title(64, 78, "02 / REQUEST ROUTE", ["NAMESPACE TO DNS, ONE LINE"], ["Trace any object and Kuberdev shows its whole way in: ten hops, each link drawn", "only from evidence the Kubernetes and AWS APIs returned."], size=58)
r1, h1 = crop("route.png", 118, 290, 1226, 244, 56, 262, 1090, pts=(2640, 700))
r2, h2 = crop("route.png", 1362, 290, 1212, 90, 56, 262 + h1 + 78, 1090, pts=(2640, 700))
body = t + frame(56, 262, 1090, h1, r1) + frame(56, 262 + h1 + 78, 1090, h2, r2, glow=WARN)
ya, yb = 262 + h1, 262 + h1 + 78
body += (f'<path d="M1100 {ya + 8} V{ya + 39} H100 V{yb - 12}" fill="none" stroke="{SIG}" stroke-width="2.5" stroke-dasharray="7 6"/>'
         f'<path d="M92 {yb - 16} L100 {yb - 4} L108 {yb - 16} Z" fill="{SIG}"/>')
body += f'<text x="600" y="{ya + 33}" {MONO} font-size="13" letter-spacing="2" fill="{BONE3}" text-anchor="middle">CONTINUES INTO AWS</text>'
page(CW, CH, body, "02-route.png")

# 03 dark and light
t, _ = title(64, 78, "03 / APPEARANCE", ["DARK AND LIGHT"], ["The same instrument panel on graphite or on warm paper. Color only ever means state."], size=58)
x0, y0, w0 = 96, 226, 1008
dark, h0 = crop("overview-dark.png", 0, 0, 1480, 920, x0, y0, w0)
light, _ = crop("overview-light.png", 0, 0, 1480, 920, x0, y0, w0)
a, b = x0 + w0 * 0.60, x0 + w0 * 0.40
inner = (f'<clipPath id="dk"><polygon points="{x0},{y0} {a},{y0} {b},{y0 + h0} {x0},{y0 + h0}"/></clipPath>'
         f'<clipPath id="lt"><polygon points="{a},{y0} {x0 + w0},{y0} {x0 + w0},{y0 + h0} {b},{y0 + h0}"/></clipPath>'
         f'<g clip-path="url(#dk)">{dark}</g><g clip-path="url(#lt)">{light}</g>'
         f'<line x1="{a}" y1="{y0}" x2="{b}" y2="{y0 + h0}" stroke="{SIG}" stroke-width="3"/>')
body = t + frame(x0, y0, w0, h0, inner, lights=True)
page(CW, CH, body, "03-appearance.png", accent=WARN, accent2=SIG)

# 04 signals
t, _ = title(64, 78, "04 / OVERVIEW", ["IT POINTS AT", "WHAT IS BROKEN"], ["Capacity against the 75% line,", "and every failing or degraded", "route as a signal you can", "trace into the chain."])
shot, sh = crop("overview-dark.png", 232, 132, 1010, 790, 0, 0, 830)
body = t + f'<g transform="translate(430 104) rotate(-2)">{frame(0, 0, 830, sh, shot, glow=WARN)}</g>'
page(CW, CH, body, "04-overview.png", accent=CRIT, accent2=WARN)

# 05 AWS edge
t, _ = title(64, 78, "05 / AWS", ["THE AWS EDGE,", "SAME WINDOW"], ["Load balancers, listener rules,", "target health, certificates,", "subnets and Route 53, read", "through your own AWS CLI", "profile."])
shot, sh = crop("aws.png", 222, 46, 958, 600, 0, 0, 790, pts=(1180, 760))
body = t + f'<g transform="translate(424 170) rotate(2)">{frame(0, 0, 790, sh, shot, glow=BRAND)}</g>'
page(CW, CH, body, "05-aws.png", accent=BRAND, accent2=SIG)

# 06 icons
t, yy = title(64, 78, "06 / SETTINGS", ["TEN ICONS, YOUR PICK"], ["Lord Kuber, the developer and the cluster in every one. The Gada prompt is the default."], size=58)
names = [("01-crowned-helm", "Crowned helm"), ("02-nidhi-pot", "Nidhi pot"), ("03-yantra-cluster", "Yantra cluster"), ("04-crowned-k", "Crowned K"),
         ("05-helm-coin", "Helm coin"), ("06-gada-prompt", "Gada prompt"), ("07-topology-crown", "Topology crown"), ("08-padma-seven", "Seven-petal padma"),
         ("09-kuber-mascot", "Kuber mascot"), ("10-hex-hoard", "Hex hoard")]
body = t
for i, (slug, name) in enumerate(names):
    x, y = 70 + (i % 5) * 150, 250 + (i // 5) * 218
    if slug == "06-gada-prompt":
        body += f'<rect x="{x - 12}" y="{y - 12}" width="144" height="188" fill="{INK1}" stroke="{SIG}" stroke-width="2"/>'
        body += f'<rect x="{x + 42}" y="{y - 22}" width="78" height="20" fill="{SIG}"/><text x="{x + 81}" y="{y - 8}" {MONO} font-size="12" font-weight="bold" fill="{INK0}" text-anchor="middle">DEFAULT</text>'
    body += logo(slug, x, y, 120)
    body += f'<text x="{x + 60}" y="{y + 150}" {MONO} font-size="12" fill="{BONE2}" text-anchor="middle">{name.upper()}</text>'
shot, sh = crop("settings.png", 226, 574, 320, 332, 0, 0, 330)
body += f'<g transform="translate(838 258) rotate(3)">{frame(0, 0, 330, sh, shot, glow=SIG, r=8)}</g>'
page(CW, CH, body, "06-icons.png", accent=WARN, accent2=SIG)
