#!/usr/bin/env python3
"""Draws the 10 Kuberdev icons and writes every copy of them:

  resources/logos/<slug>.svg            the drawing
  resources/logos/png/<slug>-<px>.png   for the website: 1024, 512, 256, 128, 64, 32
  resources/logos/index.html            all ten side by side
  src/logos/<slug>.png                  128 px, drawn in the rail and in Settings
  src/logos/<slug>-dock.png             512 px with the Dock's margin, set as the running app's icon
  resources/icon.png                    1024 px with the Dock's margin: the default, built into the app bundle

Run from anywhere: python3 resources/logos/make.py   (needs rsvg-convert: brew install librsvg)
An optional argument is a path for one review sheet (SVG) of all ten."""
import math, sys, os, subprocess

OUT = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(OUT))
SHEET = sys.argv[1] if len(sys.argv) > 1 else None
DEFAULT = "06-gada-prompt"
WEB_SIZES = (1024, 512, 256, 128, 64, 32)
# Every color is one the app itself draws with (src/ui_theme.zig), used flat as the app does.
INK0, INK1, INK2, RULE, RULE2, RULE3 = "#0b0b0a", "#111110", "#181816", "#242320", "#34332e", "#4b4a43"
BONE, BONE2, BONE3 = "#eceae1", "#b8b5aa", "#858277"
SIG, SIG_HOVER, WARN, CRIT, BRAND = "#d6f53d", "#e2fb6a", "#f4b740", "#ff4b3a", "#f59a45"
L_INK0, L_BONE, L_SIG = "#f4f3ee", "#1a1916", "#4a7a0a"   # the light appearance
# Roles in the marks: Kuber's gold is the amber with the brand orange as its shade; the
# developer and the cluster are the signal lime; everything else is graphite and bone.
GOLD_HI, GOLD, GOLD_LO = BONE, WARN, BRAND
BLUE_HI, BLUE, BLUE_LO = SIG, SIG, L_SIG
INK, PAPER = INK0, L_INK0


def poly(n, cx, cy, r, rot=-90.0):
    return [(cx + r * math.cos(math.radians(rot + 360.0 * k / n)),
             cy + r * math.sin(math.radians(rot + 360.0 * k / n))) for k in range(n)]


def pts(p):
    return " ".join(f"{x:.1f},{y:.1f}" for x, y in p)


def polygon(p, fill, stroke="none", sw=0, extra=""):
    return f'<polygon points="{pts(p)}" fill="{fill}" stroke="{stroke}" stroke-width="{sw}" stroke-linejoin="round" {extra}/>'


def line(p, color, w):
    return f'<polyline points="{pts(p)}" fill="none" stroke="{color}" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round"/>'


def code(cx, cy, s, color, w):
    """</>"""
    return (line([(cx - 0.52 * s, cy - 0.42 * s), (cx - 1.0 * s, cy), (cx - 0.52 * s, cy + 0.42 * s)], color, w)
            + line([(cx + 0.52 * s, cy - 0.42 * s), (cx + 1.0 * s, cy), (cx + 0.52 * s, cy + 0.42 * s)], color, w)
            + line([(cx + 0.2 * s, cy - 0.6 * s), (cx - 0.2 * s, cy + 0.6 * s)], color, w))


def prompt(cx, cy, s, color, w):
    """>_"""
    return (line([(cx - 0.9 * s, cy - 0.5 * s), (cx - 0.3 * s, cy), (cx - 0.9 * s, cy + 0.5 * s)], color, w)
            + line([(cx + 0.1 * s, cy + 0.5 * s), (cx + 0.9 * s, cy + 0.5 * s)], color, w))


def crown(cx, base, w, h, fill, jewel=None, jr=None):
    p = [(cx - w / 2, base), (cx - w / 2 - 0.05 * w, base - 0.78 * h), (cx - w / 4, base - 0.38 * h),
         (cx, base - h), (cx + w / 4, base - 0.38 * h), (cx + w / 2 + 0.05 * w, base - 0.78 * h), (cx + w / 2, base)]
    out = polygon(p, fill, fill, max(4, w * 0.035))
    if jewel:
        jr = jr or w * 0.055
        for x, y in (p[1], p[3], p[5]):
            out += f'<circle cx="{x:.1f}" cy="{y:.1f}" r="{jr:.1f}" fill="{jewel}"/>'
    return out


def brace(x, cy, h, d, color, w):
    """A curly brace centered on cy; d > 0 opens to the right ({), d < 0 to the left (})."""
    t, b = cy - h / 2, cy + h / 2
    k = abs(d)
    return (f'<path d="M{x + d:.1f},{t:.1f} Q{x:.1f},{t:.1f} {x:.1f},{t + k:.1f} L{x:.1f},{cy - k:.1f} '
            f'Q{x:.1f},{cy:.1f} {x - d:.1f},{cy:.1f} Q{x:.1f},{cy:.1f} {x:.1f},{cy + k:.1f} L{x:.1f},{b - k:.1f} '
            f'Q{x:.1f},{b:.1f} {x + d:.1f},{b:.1f}" fill="none" stroke="{color}" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round"/>')


def defs(i):
    return ""


def tile(i):
    return f'<rect x="6" y="6" width="500" height="500" rx="112" fill="{INK2}" stroke="{RULE3}" stroke-width="4"/>'


def l1(i):
    g, b = GOLD, SIG
    hep = poly(7, 256, 296, 158, rot=-90 + 180 / 7)   # flat edge on top, for the crown to rest on
    return (polygon(hep, b, b, 14) + code(256, 300, 78, INK, 24)
            + crown(256, 162, 176, 104, g, jewel=GOLD_HI))


def l2(i):
    g, b = GOLD, SIG
    pot = ('<path d="M176,236 L336,236 Q352,236 352,220 L352,214 Q352,198 336,198 L176,198 Q160,198 160,214 L160,220 Q160,236 176,236 Z" fill="%s"/>'
           '<path d="M190,236 Q104,290 122,366 Q140,440 256,440 Q372,440 390,366 Q408,290 322,236 Z" fill="%s"/>') % (g, g)
    pods = "".join(polygon(poly(6, x, y, 40), b, INK2, 8) for x, y in ((190, 150), (256, 102), (322, 150)))
    return pods + pot + prompt(256, 336, 70, INK, 24)


def l3(i):
    g, b = GOLD, SIG
    cell, gap = 78, 20
    x0 = 256 - (3 * cell + 2 * gap) / 2
    out = ""
    for r in range(3):          # links first, so cells sit on top
        for c in range(3):
            cx, cy = x0 + c * (cell + gap) + cell / 2, x0 + r * (cell + gap) + cell / 2
            if c < 2: out += line([(cx, cy), (cx + cell + gap, cy)], BLUE, 8)
            if r < 2: out += line([(cx, cy), (cx, cy + cell + gap)], BLUE, 8)
    for r in range(3):
        for c in range(3):
            x, y = x0 + c * (cell + gap), x0 + r * (cell + gap)
            mid = r == 1 and c == 1
            out += f'<rect x="{x}" y="{y}" width="{cell}" height="{cell}" rx="18" fill="{g if mid else INK2}" stroke="{g if mid else b}" stroke-width="7"/>'
    out += crown(256, 280, 44, 40, INK)
    for x, d in ((66, 26), (446, -26)):
        out += line([(x + d, 112), (x, 112), (x, 400), (x + d, 400)], GOLD, 16)
    return out


def l4(i):
    g, b = GOLD, SIG
    hep = poly(7, 256, 262, 196)
    return (polygon(hep, "none", b, 12, 'opacity="0.9"')
            + f'<rect x="150" y="170" width="56" height="212" rx="14" fill="{g}"/>'
            + crown(178, 152, 70, 52, g, jewel=GOLD_HI)
            + line([(346, 176), (238, 276), (346, 376)], BONE, 50))


def l5(i):
    g = GOLD
    out = f'<circle cx="256" cy="256" r="150" fill="{g}"/><circle cx="256" cy="256" r="128" fill="none" stroke="{GOLD_LO}" stroke-width="6"/>'
    for x, y in poly(7, 256, 256, 104):
        out += line([(256, 256), (x, y)], INK, 16)
    out += f'<circle cx="256" cy="256" r="74" fill="none" stroke="{INK}" stroke-width="16"/><circle cx="256" cy="256" r="26" fill="{INK}"/>'
    out += brace(62, 256, 250, 30, BLUE_HI, 16) + brace(450, 256, 250, -30, BLUE_HI, 16)
    return out


def l6(i):
    g, b = GOLD, SIG
    head = poly(7, 318, 184, 86)
    out = line([(104, 176), (206, 256), (104, 336)], BLUE_HI, 44)
    out += f'<rect x="304" y="250" width="28" height="170" rx="10" fill="{g}"/>'
    out += f'<rect x="286" y="262" width="64" height="20" rx="10" fill="{GOLD_LO}"/>'
    out += f'<circle cx="318" cy="424" r="24" fill="{g}"/>'
    out += polygon(head, g, g, 12)
    out += f'<circle cx="318" cy="88" r="14" fill="{GOLD_LO}"/>'
    for x, y in poly(7, 318, 184, 50):
        out += f'<circle cx="{x:.1f}" cy="{y:.1f}" r="9" fill="{INK}"/>'
    out += f'<circle cx="318" cy="184" r="14" fill="{INK}"/>'
    return out


def l7(i):
    g, b = GOLD, SIG
    path = [(122, 340), (106, 178), (182, 262), (256, 128), (330, 262), (406, 178), (390, 340)]
    out = line(path, GOLD, 14)
    out += line([(106, 178), (256, 128), (406, 178)], GOLD_LO, 6)
    out += line([(182, 262), (330, 262)], GOLD_LO, 6)
    for k, (x, y) in enumerate(path[1:-1]):
        big = k % 2 == 0
        out += f'<circle cx="{x}" cy="{y}" r="{28 if big else 17}" fill="{b if big else INK2}" stroke="{GOLD}" stroke-width="7"/>'
    out += f'<rect x="100" y="330" width="312" height="72" rx="20" fill="{g}"/>'
    out += code(256, 366, 34, INK, 13)
    return out


def l8(i):
    g, b = GOLD, SIG
    out = ""
    petal = "M0,-70 C58,-118 46,-186 0,-222 C-46,-186 -58,-118 0,-70 Z"
    for k in range(7):
        out += f'<path d="{petal}" transform="translate(256,262) rotate({k * 360 / 7 + 180 / 7:.2f})" fill="{GOLD_LO}" opacity="0.85"/>'
    for k in range(7):
        out += f'<path d="{petal}" transform="translate(256,262) rotate({k * 360 / 7:.2f})" fill="{g}" stroke="{INK}" stroke-width="4"/>'
    out += polygon(poly(7, 256, 262, 96), b, INK, 8)
    out += code(256, 262, 46, INK, 16)
    return out


def l9(i):
    g, b = GOLD, SIG
    out = ""
    for x in (138, 374):                                         # ears and earrings
        out += f'<circle cx="{x}" cy="286" r="24" fill="{GOLD_LO}"/><circle cx="{x}" cy="326" r="13" fill="{BLUE_HI}"/>'
    out += f'<circle cx="256" cy="282" r="118" fill="{g}"/>'
    out += crown(256, 186, 190, 112, g, jewel=GOLD_HI)
    out += f'<rect x="150" y="170" width="212" height="34" rx="12" fill="{GOLD_LO}"/>'
    out += polygon(poly(7, 256, 187, 22), b, INK, 4)      # the crown's gem
    out += f'<path d="M256,222 l9,22 l-9,10 l-9,-10 Z" fill="{CRIT}"/>'  # tilak
    for x in (210, 302):                                         # calm eyes
        out += f'<path d="M{x - 24},274 Q{x},252 {x + 24},274" fill="none" stroke="{INK}" stroke-width="11" stroke-linecap="round"/>'
    # The moustache is a curly brace lying on its side.
    out += (f'<path d="M176,346 Q176,318 204,318 L232,318 Q256,318 256,300 Q256,318 280,318 L308,318 Q336,318 336,346" '
            f'fill="none" stroke="{INK}" stroke-width="15" stroke-linecap="round" stroke-linejoin="round"/>')
    out += f'<path d="M232,356 Q256,374 280,356" fill="none" stroke="{INK}" stroke-width="9" stroke-linecap="round"/>'
    beads = [(156, 404), (204, 430), (256, 440), (308, 430), (356, 404)]   # necklace of linked nodes
    out += line(beads, BLUE_HI, 6)
    for x, y in beads:
        out += f'<circle cx="{x}" cy="{y}" r="15" fill="{b}" stroke="{INK2}" stroke-width="5"/>'
    return out


def l10(i):
    g, b = GOLD, SIG
    R, out = 74, ""
    ring = [(256 + math.sqrt(3) * R * math.cos(math.radians(a)), 256 + math.sqrt(3) * R * math.sin(math.radians(a))) for a in range(0, 360, 60)]
    for x, y in ring:
        out += line([(256, 256), (x, y)], BLUE_LO, 10)
    for x, y in ring:
        out += polygon(poly(6, x, y, R - 12), INK2, b, 9)
        out += f'<circle cx="{x:.1f}" cy="{y:.1f}" r="12" fill="{BLUE_HI}"/>'
    out += polygon(poly(6, 256, 256, R - 4), g, INK2, 6)
    out += prompt(256, 252, 36, INK, 14)
    return out


LOGOS = [
    ("01-crowned-helm", "Crowned helm", l1, "Kuber's crown resting on the seven-sided Kubernetes shape, with </> inside."),
    ("02-nidhi-pot", "Nidhi pot", l2, "Kuber's treasure pot. What rises out of it is pods, and the pot carries a shell prompt."),
    ("03-yantra-cluster", "Yantra cluster", l3, "The 3 × 3 Kuber yantra drawn as nine linked nodes inside array brackets; the crown sits in the middle cell."),
    ("04-crowned-k", "Crowned K", l4, "A K built from a gold pillar and a code chevron, crowned, inside the seven-sided outline."),
    ("05-helm-coin", "Helm coin", l5, "A gold coin struck with the seven-spoke helm wheel, held between curly braces."),
    ("06-gada-prompt", "Gada prompt", l6, "A shell prompt whose cursor is Kuber's mace; the mace head is seven-sided."),
    ("07-topology-crown", "Topology crown", l7, "A crown whose points are linked cluster nodes, on a band that reads </>."),
    ("08-padma-seven", "Seven-petal padma", l8, "The lotus of Kuber's Padma treasure with seven petals, around a seven-sided core with </>."),
    ("09-kuber-mascot", "Kuber mascot", l9, "Lord Kuber's face: crown with a seven-sided gem, a curly brace as the moustache, a necklace of linked nodes."),
    ("10-hex-hoard", "Hex hoard", l10, "Seven pods in a honeycomb; the gold one at the core holds the prompt, the six around it are the cluster."),
]


def svg(i, body, size=512):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="{size}" height="{size}">'
            f'{defs(i)}{tile(i)}{body}</svg>\n')


def png(svg_text, px, path):
    subprocess.run(["rsvg-convert", "-w", str(px), "-h", str(px), "-o", path], input=svg_text.encode(), check=True)


def docked(i, body):
    """The tile on the macOS icon grid: 824 of 1024, clear around it."""
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">'
            f'<svg x="90" y="90" width="844" height="844" viewBox="0 0 512 512">{defs(i)}{tile(i)}{body}</svg></svg>')


os.makedirs(os.path.join(OUT, "png"), exist_ok=True)
os.makedirs(os.path.join(ROOT, "src", "logos"), exist_ok=True)
for i, (slug, name, fn, note) in enumerate(LOGOS, 1):
    body = fn(i)
    flat = svg(i, body)
    open(os.path.join(OUT, slug + ".svg"), "w").write(flat)
    for px in WEB_SIZES:
        png(flat, px, os.path.join(OUT, "png", f"{slug}-{px}.png"))
    png(flat, 128, os.path.join(ROOT, "src", "logos", slug + ".png"))
    png(docked(i, body), 512, os.path.join(ROOT, "src", "logos", slug + "-dock.png"))
    if slug == DEFAULT:
        png(docked(i, body), 1024, os.path.join(ROOT, "resources", "icon.png"))

# One sheet with every option large and at the two small sizes the app uses, for review.
W, H = 5 * 300 + 40, 2 * 400 + 40
sheet = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}"><rect width="{W}" height="{H}" fill="{INK0}"/>']
for i, (slug, name, fn, note) in enumerate(LOGOS, 1):
    x, y = 30 + ((i - 1) % 5) * 300, 30 + ((i - 1) // 5) * 400
    body = defs(i) + tile(i) + fn(i)
    sheet.append(f'<svg x="{x}" y="{y}" width="260" height="260" viewBox="0 0 512 512">{body}</svg>')
    sheet.append(f'<rect x="{x}" y="{y + 276}" width="126" height="76" fill="{INK1}"/><rect x="{x + 134}" y="{y + 276}" width="126" height="76" fill="{PAPER}"/>')
    for bx in (x, x + 134):
        sheet.append(f'<svg x="{bx + 14}" y="{y + 290}" width="48" height="48" viewBox="0 0 512 512">{body}</svg>')
        sheet.append(f'<svg x="{bx + 82}" y="{y + 303}" width="22" height="22" viewBox="0 0 512 512">{body}</svg>')
    sheet.append(f'<text x="{x}" y="{y + 378}" font-family="Helvetica" font-size="17" fill="{BONE}">{i:02d} · {name}</text>')
sheet.append("</svg>")
if SHEET: open(SHEET, "w").write("".join(sheet))

cards = ""
for i, (slug, name, fn, note) in enumerate(LOGOS, 1):
    cards += f'''<section>
  <div class="big"><img src="{slug}.svg" alt="{name}"></div>
  <h2><span>{i:02d}</span> {name}{' <em>default</em>' if slug == DEFAULT else ''}</h2>
  <p>{note}</p>
  <div class="row dark"><img src="{slug}.svg" class="s64" alt=""><img src="{slug}.svg" class="s22" alt=""><b>kuberdev</b></div>
  <div class="row light"><img src="{slug}.svg" class="s64" alt=""><img src="{slug}.svg" class="s22" alt=""><b>kuberdev</b></div>
</section>
'''
swatches = "".join(
    f'<li><i style="background:{c}"></i><b>{n}</b><code>{c}</code><span>{use}</span></li>'
    for n, c, use in (
        ("warn", WARN, "Kuber's gold"), ("brand", BRAND, "its shade"), ("sig", SIG, "developer · cluster"),
        ("bone", BONE, "strokes"), ("ink2", INK2, "tile"), ("ink0", INK0, "cut-outs"), ("rule3", RULE3, "tile edge"), ("crit", CRIT, "tilak, 09 only")))
open(os.path.join(OUT, "index.html"), "w").write(f'''<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>Kuberdev icons</title>
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
  :root {{ color-scheme: dark; --mono: ui-monospace, "SF Mono", Menlo, monospace; }}
  body {{ margin: 0; padding: 36px 44px 64px; background: {INK0}; color: {BONE}; font: 14px/1.5 -apple-system, "Helvetica Neue", sans-serif; }}
  .crumb {{ font: 11px var(--mono); letter-spacing: 0.08em; text-transform: uppercase; color: {BONE3}; }}
  .crumb em {{ color: {SIG}; font-style: normal; }}
  h1 {{ font: 700 44px/1 "DIN Condensed", "Helvetica Neue", sans-serif; text-transform: uppercase; margin: 10px 0 8px; }}
  .lead {{ color: {BONE2}; max-width: 780px; margin: 0 0 22px; }}
  .label {{ font: 11px var(--mono); letter-spacing: 0.08em; text-transform: uppercase; color: {BONE3}; display: flex; align-items: center; gap: 12px; margin: 26px 0 12px; }}
  .label::after {{ content: ""; flex: 1; height: 1px; background: {RULE}; }}
  ul {{ list-style: none; margin: 0; padding: 0; display: grid; grid-template-columns: repeat(auto-fill, minmax(190px, 1fr)); gap: 1px; background: {RULE}; border: 1px solid {RULE}; }}
  li {{ background: {INK1}; padding: 12px 14px; display: grid; grid-template-columns: 26px 1fr; column-gap: 12px; align-items: center; }}
  li i {{ grid-row: span 3; width: 26px; height: 44px; border: 1px solid {RULE2}; }}
  li b {{ font: 600 11px var(--mono); letter-spacing: 0.08em; text-transform: uppercase; }}
  li code {{ font: 11px var(--mono); color: {BONE2}; }}
  li span {{ font-size: 12px; color: {BONE3}; }}
  main {{ display: grid; grid-template-columns: repeat(auto-fill, minmax(270px, 1fr)); gap: 1px; background: {RULE}; border: 1px solid {RULE}; }}
  section {{ background: {INK1}; padding: 18px 18px 16px; }}
  .big {{ display: flex; justify-content: center; padding: 10px 0 16px; }}
  .big img {{ width: 190px; height: 190px; }}
  h2 {{ font: 600 12px var(--mono); letter-spacing: 0.08em; text-transform: uppercase; margin: 0 0 6px; }}
  h2 span {{ color: {SIG}; margin-right: 8px; }}
  h2 em {{ font-style: normal; color: {INK0}; background: {SIG}; padding: 1px 6px; margin-left: 8px; }}
  p {{ color: {BONE3}; margin: 0 0 14px; min-height: 64px; font-size: 13px; }}
  .row {{ display: flex; align-items: center; gap: 14px; padding: 10px 12px; border: 1px solid {RULE2}; }}
  .row + .row {{ margin-top: 8px; }}
  .dark {{ background: {INK0}; }}
  .light {{ background: {L_INK0}; color: {L_BONE}; border-color: #cfcdc3; }}
  .s64 {{ width: 64px; height: 64px; }}
  .s22 {{ width: 22px; height: 22px; border-radius: 5px; }}
  .row b {{ font: 700 11px var(--mono); letter-spacing: 0.04em; text-transform: uppercase; }}
</style></head><body>
<div class="crumb">Kuberdev / <em>Icons</em></div>
<h1>Kuberdev icons</h1>
<p class="lead">Ten icons, each joining Lord Kuber, the developer and the Kubernetes cluster, in the app's own colors from <code>src/ui_theme.zig</code> and flat, the way the app draws. The Gada prompt is the default; the other nine can be picked in the app under Settings. Each is shown large, then at the Dock size and at the 22-point size used beside the name in the rail, on the dark and the light appearance. PNG copies at 1024, 512, 256, 128, 64 and 32 pixels are in <code>png/</code>.</p>
<div class="label">Colors used</div>
<ul>{swatches}</ul>
<div class="label">Icons · 10</div>
<main>
{cards}</main>
</body></html>
''')
print("wrote", len(LOGOS), "icons to", OUT)
