"""Draws docs/architecture.png for Northstar Logistics.

Writes docs/src/architecture.svg, then renders it to PNG at 2x with headless Microsoft Edge.
Every name in the drawing comes from databricks/resources, databricks/src/pipeline and dbt/models.

    python docs/src/architecture.py [--edge <path to msedge.exe>]
"""
import argparse
import math
import pathlib
import subprocess
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
SVG, PNG = HERE / "architecture.svg", HERE.parent / "architecture.png"
EDGE = r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
SANS = "'Segoe UI', 'Helvetica Neue', Arial, sans-serif"
MONO = "'Cascadia Mono', Consolas, 'SF Mono', monospace"

C = {'name': 'Northstar Logistics',
 'short': 'Northstar',
 'catalog': 'northstar',
 'tagline': 'Weekly on-time delivery for a freight carrier, built twice and served from one schema',
 'canvas': '#F4F6F9',
 'surface': '#FFFFFF',
 'ink': '#17212C',
 'sec': '#4F5D6E',
 'muted': '#8693A3',
 'line': '#DCE2E9',
 'dbt': '#1F3A5F',
 'native': '#6B7C90',
 'accent': '#C98A16',
 'signature': 'route',
 'sources': [('TMS', 'shipments'),
             ('Legacy Oracle', 'US dates, old keys'),
             ('Driver app + ELD', 'events, local time'),
             ('Partner EDI', 'nested JSON, lbs')],
 'bronze': ['shipments',
            'tracking_events',
            'customers',
            'drivers',
            'vehicles',
            'fuel_transactions',
            'facilities (COPY INTO)'],
 'silver': ['shipments_versions',
            'shipments (AUTO CDC)',
            'tracking_events',
            'customers_history (SCD2)',
            'drivers, vehicles, carriers',
            'fuel_transactions',
            'quarantine'],
 'gold': ['fct_shipments',
          'fct_tracking_events',
          'rpt_on_time_performance',
          'rpt_driver_scorecard',
          'rpt_fuel_cost_per_mile',
          'rpt_lane_delay_percentiles', 'dec_ decision marts (5)'],
 'stg': ['stg_shipments',
         'stg_tracking_events',
         'stg_customers',
         'stg_drivers',
         'stg_vehicles',
         'stg_fuel_transactions',
         'stg_facilities'],
 'mid': ['int_shipments_enriched', 'int_quarantine_records', 'snp_customers'],
 'marts': ['fct_shipments',
           'fct_tracking_events',
           'rpt_on_time_performance v1, v2',
           'rpt_driver_scorecard',
           'rpt_fuel_cost_per_mile',
           'rpt_lane_delay_percentiles (py)', 'dec_ decision marts (5)'],
 'serving': ['eleven mart views', 'four health views', 'account users: SELECT'],
 'ops': ['serving_config', 'parity_results', 'pipeline_event_log', 'table_history', 'time_travel_check'],
 'checks': '39 checks: row counts and key sums',
 'dag': ['setup',
         'ingest_autoloader',
         'ingest_facilities',
         'row_count_checks',
         ['native_pipeline', 'dbt_build'],
         'parity',
         'parity_passed',
         'serving_switch',
         'dashboard_refresh'],
 'jobs': [('northstar_main', 'file arrival on shipments'),
          ('northstar_nightly', '04:30, then delta_maintenance'),
          ('northstar_serving_switch', 'table update on serving_config'),
          ('northstar_rebuild', 'manual full refresh')],
 'dash': 'AI/BI dashboard, 5 pages',
 'genie': 'Genie space, 16 tables',
 'zoom': {'title': 'One shipment, both ways',
          'entity': 'shipments',
          'native': [('bronze.shipments', 'strings, _source_file'),
                     ('silver.shipments_versions', 'drop: null shipment_id'),
                     ('silver.shipments', 'AUTO CDC, latest version'),
                     ('gold.fct_shipments', 'clustered by lane, pickup date')],
          'dbt': [('bronze.shipments', 'source, freshness 48 h'),
                  ('stg_shipments', 'parsing macros, unit tested'),
                  ('int_shipments_enriched', 'ephemeral join'),
                  ('dbt_marts.fct_shipments', 'merge, lookback, contract')]},
 'sim': 'simulate_drops.py --history',
 'sim_next': 'simulate_drops.py --next',
 'main': 'northstar_main',
 'switch': 'northstar_serving_switch'}


def esc(s):
    return str(s).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


class S:
    def __init__(self, w, h, c):
        self.w, self.h, self.c, self.parts = w, h, c, []

    def add(self, x):
        self.parts.append(x)

    def rect(self, x, y, w, h, fill=None, stroke=None, r=10, sw=1, dash=None):
        d = f' stroke-dasharray="{dash}"' if dash else ""
        self.add(f'<rect x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" rx="{r}" fill="{fill or "none"}" '
                 f'stroke="{stroke or "none"}" stroke-width="{sw}"{d}/>')

    def text(self, x, y, s, size=13, color=None, weight=400, anchor="middle", font=SANS, ls=0):
        self.add(f'<text x="{x:.1f}" y="{y:.1f}" text-anchor="{anchor}" font-family="{font}" font-size="{size}" '
                 f'font-weight="{weight}" fill="{color or self.c["ink"]}" letter-spacing="{ls}">{esc(s)}</text>')

    def line(self, pts, color, sw=1.5, dash=None, arrow=False, round_=True):
        d = "M" + " L".join(f"{x:.1f},{y:.1f}" for x, y in pts)
        da = f' stroke-dasharray="{dash}"' if dash else ""
        m = ' marker-end="url(#ah)"' if arrow else ""
        cap = ' stroke-linecap="round" stroke-linejoin="round"' if round_ else ""
        self.add(f'<path d="{d}" fill="none" stroke="{color}" stroke-width="{sw}"{da}{cap}{m}/>')

    def path(self, d, color, sw=1.5, fill="none", dash=None, arrow=False):
        da = f' stroke-dasharray="{dash}"' if dash else ""
        m = ' marker-end="url(#ah)"' if arrow else ""
        self.add(f'<path d="{d}" fill="{fill}" stroke="{color}" stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round"{da}{m}/>')

    def circle(self, x, y, r, fill, stroke=None, sw=1.5):
        self.add(f'<circle cx="{x:.1f}" cy="{y:.1f}" r="{r}" fill="{fill}" stroke="{stroke or "none"}" stroke-width="{sw}"/>')

    def card(self, x, y, w, h, title, sub=None, fill=None, stroke=None, tcolor=None, scolor=None, tsize=14, ssize=11.5, r=10, sw=1):
        """A box whose title and subtitle sit centred on the box's own axis."""
        self.rect(x, y, w, h, fill or self.c["surface"], stroke or self.c["line"], r, sw)
        lines = [sub] if isinstance(sub, str) else (sub or [])
        total = tsize + sum(ssize + 5 for _ in lines)
        ty = y + h / 2 - total / 2 + tsize * 0.82
        self.text(x + w / 2, ty, title, tsize, tcolor or self.c["ink"], 500)
        for i, s in enumerate(lines):
            self.text(x + w / 2, ty + (ssize + 5) * (i + 1), s, ssize, scolor or self.c["sec"])

    def svg(self):
        c = self.c
        head = (f'<svg xmlns="http://www.w3.org/2000/svg" width="{self.w}" height="{self.h}" viewBox="0 0 {self.w} {self.h}">'
                f'<defs><marker id="ah" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">'
                f'<path d="M1,1 L9,5 L1,9" fill="none" stroke="{c["muted"]}" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></marker></defs>'
                f'<rect width="{self.w}" height="{self.h}" fill="{c["canvas"]}"/>')
        return head + "".join(self.parts) + "</svg>"


def fit(text, width, base=11.5, mono=True):
    """Largest size up to base at which text fits the width (mono glyphs are about 0.6 em wide)."""
    per = 0.61 if mono else 0.52
    return round(min(base, (width - 14) / (per * max(1, len(text)))), 2)


def signature(s, x, y, w, c):
    """The project's small recurring detail, drawn as a rule under the title."""
    if c["signature"] == "route":
        s.line([(x, y), (x + w, y)], c["accent"], 2.4, dash="0.1 7")
        s.circle(x, y, 3.6, c["accent"])
        s.circle(x + w, y, 3.6, c["accent"])
    elif c["signature"] == "meter":
        for i in range(int(w // 8) + 1):
            hgt = 8 if i % 5 == 0 else 4
            col = c["accent"] if i >= int(w // 8) - 3 else c["muted"]
            s.line([(x + i * 8, y + 4 - hgt / 2), (x + i * 8, y + 4 + hgt / 2)], col, 1.4)
    else:
        pts = [(x + t, y + 3.2 * math.sin(t / w * 6 * 2 * math.pi)) for t in range(0, int(w) + 1, 2)]
        s.line(pts, c["accent"], 2)


def header(s, c, title_suffix, y=56):
    s.text(s.w / 2, y, c["name"], 30, c["ink"], 500)
    s.text(s.w / 2, y + 30, c["tagline"], 15, c["sec"])
    signature(s, s.w / 2 - 60, y + 50, 120, c)
    if title_suffix:
        s.text(s.w / 2, y + 82, title_suffix, 12.5, c["muted"])


def section_label(s, x, y, text, c, w=None, anchor="middle"):
    s.text(x, y, text, 13, c["muted"], 500, anchor)


def variation_a(c):
    s = S(1800, 1240, c)
    header(s, c, "")
    # band 1, high level
    s.rect(40, 168, 1720, 340, c["surface"], c["line"], 16)
    section_label(s, 900, 200, "At a glance", c)
    y0, h = 248, 96
    xs = [70, 290, 480, 670]
    s.card(xs[0], 236, 180, 220, "Sources", [nm for nm, _ in c["sources"]], ssize=12)
    s.card(xs[1], y0 + 24, 160, h, "Landing volume", ["landing.raw_files", "one folder per feed"])
    s.card(xs[2], y0 + 24, 160, h, "Bronze", ["Auto Loader", "every column a string"])
    # twin tracks: the moment
    s.card(700, 230, 330, 104, "dbt Core track", ["staging, intermediate, marts", "into dbt_marts"], fill=c["dbt"], stroke=c["dbt"], tcolor="#FFFFFF", scolor="#E3E8EE" if c["signature"] != "meter" else "#E6E1EC")
    s.card(700, 364, 330, 104, "Lakeflow pipeline", ["streaming tables, expectations", "materialized views into gold"], fill=c["native"], stroke=c["native"], tcolor="#FFFFFF", scolor="#F1F3F5")
    s.card(1080, y0 + 24, 170, h, "Parity gate", [c["checks"].split(":")[0], "condition: 0 failed"], fill=c["surface"], stroke=c["accent"], tcolor=c["accent"], sw=2)
    s.card(1300, y0 + 24, 170, h, f"{c['catalog']}.serving", ["views over one track", "model_source switch"])
    s.card(1520, 236, 210, 104, "Dashboard", [c["dash"].replace("AI/BI dashboard, ", "AI/BI, ")])
    s.card(1520, 352, 210, 104, "Genie", [c["genie"].replace("Genie space, ", "")])
    my = y0 + 24 + h / 2
    s.line([(250, my), (288, my)], c["muted"], 1.5, arrow=True)
    s.line([(450, my), (478, my)], c["muted"], 1.5, arrow=True)
    s.line([(640, my), (668, my), (668, 282), (698, 282)], c["muted"], 1.5, arrow=True)
    s.line([(668, my), (668, 416), (698, 416)], c["muted"], 1.5, arrow=True)
    s.line([(1030, 282), (1055, 282), (1055, my), (1078, my)], c["dbt"], 2, arrow=True)
    s.line([(1030, 416), (1055, 416), (1055, my)], c["native"], 2)
    s.line([(1250, my), (1298, my)], c["muted"], 1.5, arrow=True)
    s.line([(1470, my), (1495, my), (1495, 288), (1518, 288)], c["muted"], 1.5, arrow=True)
    s.line([(1495, my), (1495, 404), (1518, 404)], c["muted"], 1.5, arrow=True)
    s.text(1165, 470, "the switch runs only when every check agrees", 12, c["muted"])
    # band 2, low level
    section_label(s, 900, 548, "Under the hood", c)
    cols = [("Bronze", c["bronze"]), ("dbt staging", c["stg"]), ("dbt intermediate", c["mid"]), ("dbt marts", c["marts"]),
            ("Pipeline silver", c["silver"]), ("Pipeline gold", c["gold"])]
    cw, gap, x = 272, 16, 40
    for i, (title, items) in enumerate(cols):
        cx = x + i * (cw + gap)
        col = c["dbt"] if title.startswith("dbt") else (c["native"] if title.startswith("Pipeline") else c["sec"])
        s.rect(cx, 568, cw, 300, c["surface"], c["line"], 14)
        s.rect(cx + cw / 2 - 18, 586, 36, 3, col, None, 1.5)
        s.text(cx + cw / 2, 612, title, 14, c["ink"], 500)
        for k, it in enumerate(items[:8]):
            s.text(cx + cw / 2, 642 + k * 27, it, 12.5, c["sec"], 400, font=MONO)
    # job DAG
    s.rect(40, 888, 1720, 156, c["surface"], c["line"], 14)
    s.text(900, 918, f"{c['main']}, task by task", 14, c["ink"], 500)
    dag = c["dag"]
    n = len(dag)
    step = (1640) / n
    yy = 980
    prev = None
    for i, t in enumerate(dag):
        cx = 80 + step * i + step / 2
        if isinstance(t, list):
            for j, tt in enumerate(t):
                ty = yy - 24 + j * 48
                col = c["dbt"] if "dbt" in tt else c["native"]
                s.rect(cx - step / 2 + 8, ty - 15, step - 16, 30, c["surface"], col, 8, 1.4)
                s.text(cx, ty + 4.5, tt, fit(tt, step - 16), c["ink"], 400, font=MONO)
            cur = ("split", cx)
        else:
            accent = t in ("parity", "parity_passed")
            s.rect(cx - step / 2 + 8, yy - 15, step - 16, 30, c["surface"], c["accent"] if accent else c["line"], 8, 1.4 if accent else 1)
            s.text(cx, yy + 4.5, t, fit(t, step - 16), c["accent"] if accent else c["ink"], 400, font=MONO)
            cur = ("one", cx)
        if prev is not None:
            x1 = prev[1] + step / 2 - 8
            x2 = cx - step / 2 + 8
            if prev[0] == "split":
                s.line([(x1, yy - 24), (x1 + 4, yy - 24), (x1 + 4, yy), (x2 - 2, yy)], c["muted"], 1.2, arrow=True)
                s.line([(x1, yy + 24), (x1 + 4, yy + 24), (x1 + 4, yy)], c["muted"], 1.2)
            elif cur[0] == "split":
                s.line([(x1, yy), (x2 - 4, yy), (x2 - 4, yy - 24), (x2 - 2, yy - 24)], c["muted"], 1.2, arrow=True)
                s.line([(x2 - 4, yy), (x2 - 4, yy + 24), (x2 - 2, yy + 24)], c["muted"], 1.2, arrow=True)
            else:
                s.line([(x1, yy), (x2 - 2, yy)], c["muted"], 1.2, arrow=True)
        prev = cur
    # jobs and ops
    s.rect(40, 1062, 1100, 140, c["surface"], c["line"], 14)
    s.text(590, 1092, "Jobs, every trigger deployed paused", 14, c["ink"], 500)
    for i, (j, trig) in enumerate(c["jobs"]):
        jx = 60 + i * 270
        s.text(jx + 125, 1130, j, 12.5, c["ink"], 500, font=MONO)
        s.text(jx + 125, 1154, trig, 12, c["sec"])
    s.rect(1156, 1062, 604, 140, c["surface"], c["line"], 14)
    s.text(1458, 1092, f"{c['catalog']}.ops", 14, c["ink"], 500)
    for i, o in enumerate(c["ops"]):
        s.text(1458, 1114 + i * 17, o, 12, c["sec"], 400, font=MONO)
    return s


def render(svg, png, w, h):
    html = f'<html><head><style>html,body{{margin:0;padding:0;overflow:hidden}}</style></head><body>{svg}</body></html>'
    with tempfile.TemporaryDirectory() as td:
        page = pathlib.Path(td) / "a.html"
        page.write_text(html, encoding="utf-8")
        subprocess.run([EDGE, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=2",
                        f"--window-size={w},{h}", f"--screenshot={png}", page.as_uri()], check=True, capture_output=True, timeout=120)

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--edge", default=EDGE)
    a = ap.parse_args()
    EDGE = a.edge
    s = variation_a(C)
    SVG.write_text(s.svg(), encoding="utf-8")
    render(s.svg(), PNG, s.w, s.h)
    print(f"wrote {SVG.name} and {PNG.name}")
