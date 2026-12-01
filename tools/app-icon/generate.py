"""Overglaze app icon (ensō) and its menu bar template glyph.
Writes <out>/svg/overglaze.svg (flattened preview), <out>/layers/*.svg (Icon Composer layers)
and <out>/glyph/overglaze-menubar.svg."""
import math
import random
import sys
from pathlib import Path

OUT = Path(sys.argv[1])
(OUT / "svg").mkdir(parents=True, exist_ok=True)
(OUT / "glyph").mkdir(parents=True, exist_ok=True)

C, A, N = 512, 412, 5.0


def squircle(cx=C, cy=C, a=A, n=N, steps=400):
    pts = []
    for i in range(steps):
        t = 2 * math.pi * i / steps
        ct, st = math.cos(t), math.sin(t)
        pts.append(f"{cx + a * math.copysign(abs(ct) ** (2 / n), ct):.2f},"
                   f"{cy + a * math.copysign(abs(st) ** (2 / n), st):.2f}")
    return "M" + " L".join(pts) + " Z"


SQ = squircle()


def poly(pts):
    return "M" + " L".join(f"{x:.1f},{y:.1f}" for x, y in pts)


GRAIN = """    <filter id="grain" x="0" y="0" width="100%" height="100%">
      <feTurbulence type="fractalNoise" baseFrequency="0.85" numOctaves="2" seed="7"/>
      <feColorMatrix values="0 0 0 0 0  0 0 0 0 0  0 0 0 0 0  0 0 0 0.10 0"/>
      <feComposite in2="SourceGraphic" operator="in"/>
    </filter>"""


def wrap(defs, body, gloss=True):
    """Icon shell: drop shadow, body clip, porcelain gloss, edge light."""
    top = ""
    if gloss:
        top = f"""
    <g clip-path="url(#body)">
      <path d="M80,60 L944,60 L944,330 C760,250 470,236 80,330 Z" fill="url(#gloss)" filter="url(#b26)"/>
    </g>"""
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <clipPath id="body"><path d="{SQ}"/></clipPath>
    <filter id="shadow" x="-20%" y="-20%" width="140%" height="140%">
      <feGaussianBlur in="SourceAlpha" stdDeviation="14"/>
      <feOffset dy="12"/>
      <feComponentTransfer><feFuncA type="linear" slope="0.30"/></feComponentTransfer>
      <feMerge><feMergeNode/><feMergeNode in="SourceGraphic"/></feMerge>
    </filter>
    <linearGradient id="gloss" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#fff" stop-opacity="0.30"/>
      <stop offset="1" stop-color="#fff" stop-opacity="0"/>
    </linearGradient>
    <linearGradient id="edge" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#fff" stop-opacity="0.6"/>
      <stop offset="0.5" stop-color="#fff" stop-opacity="0.06"/>
      <stop offset="1" stop-color="#fff" stop-opacity="0.22"/>
    </linearGradient>
{GRAIN}
    <filter id="b2"><feGaussianBlur stdDeviation="2"/></filter>
    <filter id="b6"><feGaussianBlur stdDeviation="6"/></filter>
    <filter id="b14"><feGaussianBlur stdDeviation="14"/></filter>
    <filter id="b26"><feGaussianBlur stdDeviation="26"/></filter>
{defs}
  </defs>
  <g filter="url(#shadow)">
    <g clip-path="url(#body)">
{body}
    </g>{top}
    <path d="{SQ}" fill="none" stroke="url(#edge)" stroke-width="3"/>
  </g>
</svg>
"""


# ---------------------------------------------------------------- brush stroke

class Brush:
    """A loaded brush dragged along a curve: full body, then a dry, splitting tail."""

    def __init__(self, center, width, seed):
        self.center = center
        self.width = lambda u: width(min(max(u, 0.0), 1.0 - 1e-9))
        rnd = random.Random(seed)
        self.waves = [(rnd.uniform(2, 7), rnd.uniform(0, 6.3), rnd.uniform(0.006, 0.016)) for _ in range(6)]
        self.rnd = rnd

    def wobble(self, u, side):
        return sum(a * math.sin(f * u * math.pi * 2 + p + side * 1.7) for f, p, a in self.waves)

    def normal(self, u, eps=1e-4):
        u = min(max(u, eps), 1 - eps)
        x0, y0 = self.center(u - eps)
        x1, y1 = self.center(u + eps)
        dx, dy = x1 - x0, y1 - y0
        ln = math.hypot(dx, dy)
        return -dy / ln, dx / ln

    def at(self, u, k):
        """Point at parameter u, k in [-1, 1] across the width."""
        x, y = self.center(u)
        nx, ny = self.normal(u)
        w = self.width(u) / 2
        return x + nx * w * k, y + ny * w * k

    def outline(self, samples=260):
        top, bot = [], []
        for i in range(samples + 1):
            u = i / samples
            w = self.width(u)
            kt = 1 + self.wobble(u, 1) * (0.6 + 2.4 * u)
            kb = 1 + self.wobble(u, -1) * (0.6 + 2.4 * u)
            x, y = self.center(u)
            nx, ny = self.normal(u)
            top.append((x + nx * w / 2 * kt, y + ny * w / 2 * kt))
            bot.append((x - nx * w / 2 * kb, y - ny * w / 2 * kb))
        return poly(top + bot[::-1]) + " Z"

    def streak(self, k, u0, u1, samples=70):
        return poly([self.at(u0 + (u1 - u0) * i / samples, k) for i in range(samples + 1)])


def brush_layer(brush, ink, ground, spot, n_gaps=16, n_spots=16, seed=4):
    rnd = random.Random(seed)
    outline = brush.outline()
    gaps = []
    for _ in range(n_gaps):
        k = rnd.uniform(-0.9, 0.9)
        u0 = rnd.uniform(0.42, 0.82)
        gaps.append(f'<path d="{brush.streak(k, u0, 1.0)}" fill="none" stroke="{ground}" '
                    f'stroke-width="{rnd.uniform(1.6, 5.2):.1f}" stroke-linecap="round" stroke-opacity="{rnd.uniform(0.7, 1):.2f}"/>')
    hairs = []
    for _ in range(5):
        k = rnd.uniform(-0.7, 0.7)
        hairs.append(f'<path d="{brush.streak(k, 0.86, 1.04)}" fill="none" stroke="{ink}" stroke-width="{rnd.uniform(1.5, 3):.1f}" '
                     f'stroke-linecap="round" stroke-opacity="{rnd.uniform(0.35, 0.7):.2f}"/>')
    spots = []
    for _ in range(n_spots):
        u = rnd.betavariate(1.2, 2.6) * 0.8
        k = rnd.uniform(-0.85, 0.85)
        x, y = brush.at(u, k)
        r = rnd.uniform(3, 9)
        spots.append(f'<ellipse cx="{x:.0f}" cy="{y:.0f}" rx="{r * 1.4:.1f}" ry="{r:.1f}" fill="{spot}" opacity="{rnd.uniform(0.12, 0.3):.2f}" filter="url(#b6)"/>')
    edge_pool = brush.streak(-0.92, 0.0, 0.7)
    return outline, f"""
        <clipPath id="strokeclip"><path d="{outline}"/></clipPath>""", f"""
      <g filter="url(#bleed)">
        <path d="{outline}" fill="url(#ink)"/>
        <g clip-path="url(#strokeclip)">
          <path d="{edge_pool}" fill="none" stroke="{spot}" stroke-width="26" opacity="0.45" filter="url(#b6)"/>
          <path d="{brush.streak(0.9, 0.0, 0.6)}" fill="none" stroke="{spot}" stroke-width="16" opacity="0.3" filter="url(#b6)"/>
          {''.join(spots)}
        </g>
        {''.join(gaps)}
        {''.join(hairs)}
      </g>"""


BLEED = """
    <filter id="bleed" x="-5%" y="-5%" width="110%" height="110%">
      <feTurbulence type="fractalNoise" baseFrequency="0.045" numOctaves="3" seed="3"/>
      <feDisplacementMap in="SourceGraphic" scale="11"/>
    </filter>"""


def wave(level, amp, wavelength, phase, x0=180, x1=844, tilt=-0.05, steps=160):
    """Water surface: a sine swell on a slightly tilted level, as if the water just moved."""
    pts = []
    for i in range(steps + 1):
        x = x0 + (x1 - x0) * i / steps
        pts.append((x, level + tilt * (x - 512) + amp * math.sin(2 * math.pi * (x - x0) / wavelength + phase)))
    return pts


# Ensō: one brush circle, the "O" of Overglaze; the cobalt water inside is the allowance left.
R = 268
enso = Brush(lambda u: (512 + R * math.cos(math.radians(-38 - 322 * u)),
                        512 + R * math.sin(math.radians(-38 - 322 * u))),
             lambda u: 104 * math.sqrt(min(u / 0.05, 1)) * (1 - 0.25 * u) if u < 0.62
             else 6 + (104 * 0.845 - 6) * (1 - (u - 0.62) / 0.38) ** 1.5, seed=5)
outline, cdefs, cbody = brush_layer(enso, "#1B3A93", "#F5F3EE", "#0B1650", n_gaps=12, n_spots=12, seed=8)

# The heavy left side of the stroke pulls the ink mass left; shift the motif to balance it optically.
DX, DY = 28, 0
LV, AMP, WL, PH = 548, 24, 290, 1.2
front = wave(LV, AMP, WL, PH)
crest_light = wave(LV + 18, AMP * 0.9, WL, PH, x0=250, x1=790)
ripples = [wave(LV + 92, AMP * 0.45, WL * 0.9, PH + 0.9, x0=300, x1=720)]


def filled(pts):
    return poly(pts) + " L860,900 L160,900 Z"


INK_DEFS = f"""
    <linearGradient id="ink" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#3E62C4"/><stop offset="0.5" stop-color="#1C3C98"/><stop offset="1" stop-color="#132A73"/>
    </linearGradient>
    <linearGradient id="water" gradientUnits="userSpaceOnUse" x1="0" x2="0" y1="{LV - AMP}" y2="780">
      <stop offset="0" stop-color="#3A60C6" stop-opacity="0.42"/><stop offset="1" stop-color="#2447AA" stop-opacity="0.62"/>
    </linearGradient>
    <clipPath id="inside"><circle cx="512" cy="512" r="{R - 18}"/></clipPath>
    <filter id="wet" x="-5%" y="-5%" width="110%" height="110%">
      <feTurbulence type="fractalNoise" baseFrequency="0.02" numOctaves="2" seed="9"/>
      <feDisplacementMap in="SourceGraphic" scale="4"/>
    </filter>"""
RIPPLES = ''.join(f'<path d="{poly(r)}" fill="none" stroke="#1E3E9E" stroke-width="4" stroke-opacity="0.22" stroke-linecap="round"/>'
                  for r in ripples)
WATER_SURFACE = f'<path d="{poly(front)}" fill="none" stroke="#1C3C98" stroke-width="8" stroke-opacity="0.85" stroke-linecap="round"/>'

CREST_LIGHT = (f'<path d="{poly(crest_light)}" fill="none" stroke="#FFFFFF" stroke-width="7" stroke-opacity="0.35" '
               f'stroke-linecap="round" filter="url(#b2)"/>')
PORCELAIN_DEFS = """
    <radialGradient id="porc" cx="0.3" cy="0.18" r="1.1">
      <stop offset="0" stop-color="#FFFFFF"/><stop offset="0.65" stop-color="#F3F1EB"/><stop offset="1" stop-color="#DCD8CE"/>
    </radialGradient>"""

svg = wrap(BLEED + cdefs + INK_DEFS + PORCELAIN_DEFS, f"""
      <rect width="1024" height="1024" fill="url(#porc)"/>
      <rect width="1024" height="1024" fill="#000" filter="url(#grain)" opacity="0.3"/>
      <g transform="translate({DX},{DY})">
      <g clip-path="url(#inside)" filter="url(#wet)">
        <path d="{filled(front)}" fill="url(#water)"/>
        {RIPPLES}
        {CREST_LIGHT}
        {WATER_SURFACE}
      </g>
      {cbody}
      </g>""")


# Icon Composer layers. Icon Composer's 1024 canvas is the icon shape itself, which the system masks
# and sizes; here the shape spans 100..924 (A = 412), so each layer views exactly that square to keep
# the artwork's proportions to the shape. Layers keep the flattened icon's paint and omit what the
# system draws itself: the squircle mask, drop shadow, top gloss and rim light.
def layer(defs, body):
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="{C - A} {C - A} {2 * A} {2 * A}" width="1024" height="1024">
  <defs>
    <filter id="b2"><feGaussianBlur stdDeviation="2"/></filter>
    <filter id="b6"><feGaussianBlur stdDeviation="6"/></filter>
{defs}
  </defs>
{body}
</svg>
"""


def water_part(body):
    return layer(INK_DEFS, f"""
  <g transform="translate({DX},{DY})">
    <g clip-path="url(#inside)" filter="url(#wet)">
      {body}
    </g>
  </g>""")


layers = {
    "0-porcelain": layer(GRAIN + PORCELAIN_DEFS, f"""
  <rect width="1024" height="1024" fill="url(#porc)"/>
  <rect width="1024" height="1024" fill="#000" filter="url(#grain)" opacity="0.3"/>"""),
    "1-water": water_part(f'<path d="{filled(front)}" fill="url(#water)"/>'),
    "2-ripple": water_part(RIPPLES),
    "3-crest-light": water_part(CREST_LIGHT),
    "4-surface": water_part(WATER_SURFACE),
    "5-enso": layer(BLEED + cdefs + INK_DEFS, f"""
  <g transform="translate({DX},{DY})">
{cbody}
  </g>"""),
}


# Menu bar template glyph: black on transparent, 18x18 pt drawn on a 36 grid.
g_enso = Brush(lambda u: (18 + 12 * math.cos(math.radians(-72 - 334 * u)), 18 + 12 * math.sin(math.radians(-72 - 334 * u))),
               lambda u: 4.6 * math.sqrt(min(u / 0.05, 1)) if u < 0.6 else 0.9 + 3.7 * (1 - (u - 0.6) / 0.4) ** 1.4, seed=1)
g_enso.waves = []
g_wave = [(x / 10, 18.6 - 0.08 * (x / 10 - 18) + 0.95 * math.sin(2 * math.pi * (x / 10 - 9) / 6.4 + 0.3)) for x in range(90, 271)]
glyph = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 36 36" width="36" height="36">'
         f'<path d="{g_enso.outline(160)}" fill="#000"/>'
         f'<clipPath id="c"><circle cx="18" cy="18" r="7.8"/></clipPath>'
         f'<path d="{poly(g_wave)} L27,30 L9,30 Z" fill="#000" clip-path="url(#c)"/></svg>\n')

(OUT / "svg" / "overglaze.svg").write_text(svg)
(OUT / "layers").mkdir(exist_ok=True)
for name, text in layers.items():
    (OUT / "layers" / f"{name}.svg").write_text(text)
(OUT / "glyph" / "overglaze-menubar.svg").write_text(glyph)
