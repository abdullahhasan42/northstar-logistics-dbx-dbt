"""Builds northstar_ops.lvdash.json, the AI/BI dashboard the bundle deploys.

The dashboard is generated rather than hand-edited so the five pages stay consistent:
one palette, centred titles, and every dataset reading northstar.serving only, which
is what lets the model_source switch move the dashboard between the dbt and native
tracks without touching it.

    python databricks/src/dashboards/build_dashboard.py
"""
import base64
import json
from pathlib import Path

NAVY, SLATE, MIST, AMBER = "#1F3A5F", "#5B6B7F", "#A7B3C2", "#C98A16"
# A mid blue for lines: navy disappears on the dark canvas, mist on the light one.
LINE = "#4F86C6"
OUT = Path(__file__).with_name("northstar_ops.lvdash.json")

# The scorecard's first and last months are partial, so the headline uses complete months only.
COMPLETE_MONTHS = """WITH m AS (SELECT * FROM northstar.serving.dec_leadership_scorecard),
        complete AS (SELECT * FROM m WHERE report_month > (SELECT min(report_month) FROM m)
                                       AND report_month < (SELECT max(report_month) FROM m))"""

DATASETS = {
    "dec_kpi": ("Decision headline", COMPLETE_MONTHS + """
        SELECT round(100 * max_by(on_time_rate, report_month), 1) AS last_month_pct,
               count_if(status = 'act') AS act_months,
               round(sum(est_late_cost_usd) / 1000, 0) AS late_cost_k
        FROM complete"""),
    "dec_trend": ("On-time against target", COMPLETE_MONTHS + """
        SELECT report_month,
               round(100 * on_time_rate, 1) AS on_time_pct,
               round(100 * on_time_target, 1) AS target_pct
        FROM complete
        ORDER BY report_month"""),
    "dec_savings": ("Savings by lever", """
        SELECT 'Fuel-card rule' AS lever, round(sum(est_saving_usd) / 1000, 1) AS saving_k FROM northstar.serving.dec_fuel_policy
        UNION ALL
        SELECT 'Winter transit quotes', round(sum(est_saving_usd) / 1000, 1) FROM northstar.serving.dec_winter_lane_buffer
        UNION ALL
        SELECT 'Carrier volume', round(sum(est_saving_usd) / 1000, 1) FROM northstar.serving.dec_carrier_mix"""),
    "dec_savings_kpi": ("Savings found", """
        SELECT round(((SELECT sum(est_saving_usd) FROM northstar.serving.dec_fuel_policy)
                    + (SELECT sum(est_saving_usd) FROM northstar.serving.dec_winter_lane_buffer)
                    + (SELECT sum(est_saving_usd) FROM northstar.serving.dec_carrier_mix)) / 1000, 0) AS saving_k"""),
    "dec_carriers": ("Carrier calls", """
        SELECT carrier_name, round(100 * on_time_rate, 1) AS on_time_pct, status, recommended_action,
               cast(round(est_saving_usd) AS BIGINT) AS saving_usd
        FROM northstar.serving.dec_carrier_mix
        ORDER BY on_time_rate"""),
    "dec_fuel": ("Fuel calls", """
        SELECT state, round(premium_per_gallon, 2) AS premium_usd, status, recommended_action,
               cast(round(est_saving_usd) AS BIGINT) AS saving_usd
        FROM northstar.serving.dec_fuel_policy
        ORDER BY premium_per_gallon DESC"""),
    "dec_lanes": ("Winter lane calls", """
        SELECT lane, winter_deliveries,
               round(100 * winter_on_time_rate, 1) AS winter_pct,
               round(100 * other_on_time_rate, 1) AS other_pct,
               buffer_days, late_loads_avoided, cast(round(est_saving_usd) AS BIGINT) AS saving_usd
        FROM northstar.serving.dec_winter_lane_buffer
        WHERE status = 'act'
        ORDER BY est_saving_usd DESC, lane"""),
    "dec_drivers": ("Coaching queue", """
        SELECT driver_name, home_terminal, dated_deliveries,
               round(100 * on_time_rate, 1) AS on_time_pct,
               round(100 * on_time_upper_95, 1) AS upper_pct,
               safety_score, tenure_years
        FROM northstar.serving.dec_driver_coaching_queue
        WHERE status = 'act'
        ORDER BY on_time_upper_95"""),
    "dec_assumptions": ("Assumptions", """
        SELECT assumption_key, value, unit, basis
        FROM northstar.serving.decision_assumptions
        ORDER BY assumption_key"""),
    "weekly": ("Weekly on-time", """
        SELECT delivery_week,
               sum(delivered_count) AS delivered,
               sum(dated_delivery_count) AS dated,
               sum(on_time_count) AS on_time,
               sum(late_count) AS late,
               sum(undated_delivery_count) AS undated,
               round(100 * sum(on_time_count) / sum(dated_delivery_count), 1) AS on_time_pct
        FROM northstar.serving.rpt_on_time_performance
        GROUP BY delivery_week
        HAVING sum(dated_delivery_count) >= 100
        ORDER BY delivery_week"""),
    "kpi": ("Headline numbers", """
        SELECT round(100 * sum(on_time_count) / sum(dated_delivery_count), 1) AS on_time_pct,
               sum(delivered_count) AS delivered,
               sum(late_count) AS late,
               sum(undated_delivery_count) AS undated
        FROM northstar.serving.rpt_on_time_performance"""),
    "carrier": ("By carrier", """
        SELECT carrier_name,
               round(100 * sum(on_time_count) / sum(dated_delivery_count), 1) AS on_time_pct,
               sum(late_count) AS late
        FROM northstar.serving.rpt_on_time_performance
        GROUP BY carrier_name"""),
    "lanes": ("Lane delay", """
        SELECT lane, delivered_count, p50_delay_days, p90_delay_days, avg_delay_days,
               round(100 * on_time_rate, 1) AS on_time_pct,
               round(100 - 100 * on_time_rate, 1) AS late_pct
        FROM northstar.serving.rpt_lane_delay_percentiles"""),
    "drivers": ("Driver scorecard", """
        SELECT driver_name, driver_id, delivered_shipments,
               round(100 * on_time_rate, 1) AS on_time_pct, avg_delay_days, revenue_usd
        FROM northstar.serving.rpt_driver_scorecard
        ORDER BY on_time_rate ASC"""),
    "fuel_kpi": ("Fleet fuel", """
        SELECT round(sum(fuel_cost_usd) / sum(loaded_miles), 3) AS cost_per_mile,
               round(sum(loaded_miles) / sum(gallons), 2) AS loaded_mpg,
               round(sum(fuel_cost_usd) / 1000000, 2) AS fuel_spend_musd
        FROM northstar.serving.rpt_fuel_cost_per_mile
        WHERE loaded_miles > 0 AND gallons > 0"""),
    "fuel_month": ("Fuel by month", """
        SELECT fuel_month,
               round(sum(fuel_cost_usd) / sum(loaded_miles), 3) AS cost_per_mile
        FROM northstar.serving.rpt_fuel_cost_per_mile
        WHERE loaded_miles > 0 AND gallons > 0
        GROUP BY fuel_month
        HAVING sum(loaded_miles) > 50000
        ORDER BY fuel_month"""),
    "fuel_type": ("Fuel by vehicle type", """
        SELECT coalesce(vehicle_type, 'Unknown') AS vehicle_type,
               round(sum(fuel_cost_usd) / sum(loaded_miles), 3) AS cost_per_mile
        FROM northstar.serving.rpt_fuel_cost_per_mile
        WHERE loaded_miles > 0 AND gallons > 0
        GROUP BY 1"""),
    "fuel_vehicle": ("Fuel by vehicle", """
        SELECT vehicle_id, vehicle_type, sum(loaded_miles) AS loaded_miles,
               round(sum(fuel_cost_usd), 0) AS fuel_cost_usd,
               round(sum(fuel_cost_usd) / sum(loaded_miles), 3) AS cost_per_mile,
               sum(derived_cost_txns) AS rebuilt_totals
        FROM northstar.serving.rpt_fuel_cost_per_mile
        WHERE loaded_miles > 0
        GROUP BY vehicle_id, vehicle_type
        ORDER BY cost_per_mile DESC"""),
    "quarantine": ("Quarantine", """
        SELECT concat(entity, ': ', reason) AS rule_broken, count(*) AS rows
        FROM northstar.serving.health_quarantine
        GROUP BY 1"""),
    "late": ("Late corrections", """
        SELECT batch, landed_at, rows_in_file, new_shipments, status_moves, late_corrections, same_file_resends
        FROM northstar.serving.health_late_corrections
        ORDER BY landed_at, batch"""),
    "parity": ("Parity", """
        SELECT mart, metric, dbt_value, native_value, abs_diff,
               CASE WHEN passed THEN 'pass' ELSE 'FAIL' END AS result, run_id, checked_at
        FROM northstar.serving.health_parity
        ORDER BY passed, mart, metric"""),
    "parity_kpi": ("Parity summary", """
        SELECT count_if(passed) AS passed, count(*) AS checks
        FROM northstar.serving.health_parity"""),
    "fresh": ("Freshness", """
        SELECT feed, rows, last_loaded_at, hours_since_load
        FROM northstar.serving.health_freshness
        ORDER BY feed"""),
}


def dataset(name):
    title, sql = DATASETS[name]
    lines = [l.strip() for l in sql.strip().splitlines()]
    return {"name": name, "displayName": title, "queryLines": [l + "\n" for l in lines[:-1]] + [lines[-1]]}


def place(widget, x, y, w, h):
    return {"widget": widget, "position": {"x": x, "y": y, "width": w, "height": h}}


def text(name, heading, sub=None):
    lines = [f'## <span style="text-align:center;display:block">{heading}</span>']
    if sub:
        lines.append(f'<span style="text-align:center;display:block;color:{SLATE}">{sub}</span>')
    return {"name": name, "multilineTextboxSpec": {"lines": lines}}


def query(ds, fields, disaggregated=True):
    return [{"name": "main_query", "query": {"datasetName": ds, "disaggregated": disaggregated,
             "fields": [{"name": f, "expression": f"`{f}`"} for f in fields]}}]


def frame(title, description=None):
    f = {"showTitle": True, "title": title}
    if description:
        f.update(showDescription=True, description=description)
    return f


def counter(name, ds, field, title, description=None):
    return {"name": name, "queries": query(ds, [field]),
            "spec": {"version": 2, "widgetType": "counter",
                     "encodings": {"value": {"fieldName": field, "displayName": title}},
                     "frame": frame(title, description)}}


def chart(name, kind, ds, x, ys, title, colors, x_type="categorical", x_label=None, y_label=None, sort_x=None):
    enc_x = {"fieldName": x, "displayName": x_label or x, "scale": {"type": x_type}}
    if sort_x:
        enc_x["scale"]["sort"] = {"by": sort_x}
    if len(ys) == 1:
        enc_y = {"fieldName": ys[0][0], "displayName": ys[0][1], "scale": {"type": "quantitative"}}
    else:
        enc_y = {"scale": {"type": "quantitative"}, "fields": [{"fieldName": f, "displayName": d} for f, d in ys]}
        if y_label:
            enc_y["axis"] = {"title": y_label}
    return {"name": name, "queries": query(ds, [x] + [f for f, _ in ys]),
            "spec": {"version": 3, "widgetType": kind,
                     "encodings": {"x": enc_x, "y": enc_y, "label": {"show": kind == "bar"}},
                     "mark": {"colors": colors},
                     "frame": frame(title)}}


def table(name, ds, cols, title):
    return {"name": name, "queries": query(ds, [c for c, _ in cols]),
            "spec": {"version": 2, "widgetType": "table",
                     "encodings": {"columns": [{"fieldName": c, "displayName": d} for c, d in cols]},
                     "frame": frame(title)}}


def page(name, title, layout):
    return {"name": name, "displayName": title, "pageType": "PAGE_TYPE_CANVAS", "layout": layout}


decisions = page("decisions", "Decisions", [
    place(text("t_decisions", "Decisions",
               "What to change, who owns it, and what it is worth."), 0, 0, 12, 2),
    # Board
    place(text("t_board", "Board: are we on target?",
               "Complete months only."), 0, 2, 12, 2),
    place(counter("k_last_month", "dec_kpi", "last_month_pct", "On-time last month, %"), 0, 4, 3, 2),
    place(counter("k_act_months", "dec_kpi", "act_months", "Months in act"), 3, 4, 3, 2),
    place(counter("k_late_cost", "dec_kpi", "late_cost_k", "Late-load cost, USD k"), 6, 4, 3, 2),
    place(counter("k_savings", "dec_savings_kpi", "saving_k", "Savings a year, USD k"), 9, 4, 3, 2),
    place(chart("c_dec_trend", "line", "dec_trend", "report_month", [("on_time_pct", "On-time, %"), ("target_pct", "Target, %")],
                "On-time against target by month", [LINE, AMBER], x_type="temporal", x_label="Month", y_label="%"), 0, 6, 7, 6),
    place(chart("c_dec_savings", "bar", "dec_savings", "lever", [("saving_k", "USD k a year")],
                "Where the savings are", [NAVY], x_label="Lever", sort_x="y-reversed"), 7, 6, 5, 6),
    # Directors
    place(text("t_directors", "Directors: what should change?",
               "Carrier volume, fuel buying, winter quotes."), 0, 12, 12, 2),
    place(table("tb_dec_carriers", "dec_carriers", [("carrier_name", "Carrier"), ("on_time_pct", "On-time, %"), ("status", "Status"),
                                                   ("recommended_action", "Next step"), ("saving_usd", "Saving, USD")],
                "Carriers. Owner: VP Operations"), 0, 14, 12, 5),
    place(table("tb_dec_fuel", "dec_fuel", [("state", "State"), ("premium_usd", "Premium, USD/gal"), ("status", "Status"),
                                           ("recommended_action", "Next step"), ("saving_usd", "Saving, USD")],
                "Fuel buying. Owner: fleet director"), 0, 19, 12, 6),
    place(table("tb_dec_lanes", "dec_lanes", [("lane", "Lane"), ("winter_deliveries", "Winter loads"), ("winter_pct", "Winter on-time, %"),
                                             ("other_pct", "Rest of year, %"), ("buffer_days", "Extra days to quote"),
                                             ("late_loads_avoided", "Late loads covered"), ("saving_usd", "Saving, USD")],
                "Lanes to quote longer in winter. Owner: sales and operations"), 0, 25, 12, 9),
    # Managers
    place(text("t_managers", "Terminal managers: who to coach?",
               "Below the fleet by more than chance."), 0, 34, 12, 2),
    place(table("tb_dec_drivers", "dec_drivers", [("driver_name", "Driver"), ("home_terminal", "Terminal"),
                                                 ("dated_deliveries", "Deliveries"), ("on_time_pct", "On-time, %"),
                                                 ("upper_pct", "Best case, %"), ("safety_score", "Safety score"),
                                                 ("tenure_years", "Years")],
                "Coaching queue: ride-along and route review"), 0, 36, 12, 10),
    place(table("tb_dec_assumptions", "dec_assumptions", [("assumption_key", "Assumption"), ("value", "Value"), ("unit", "Unit"),
                                                         ("basis", "What it stands for")],
                "Assumptions behind the numbers (dbt seed decision_assumptions)"), 0, 46, 12, 7),
])

on_time = page("on_time", "Weekly on-time", [
    place(text("t_on_time", "Weekly on-time performance",
               "Delivered shipments by planned delivery week. Every number reads northstar.serving."), 0, 0, 12, 2),
    place(counter("k_rate", "kpi", "on_time_pct", "On-time rate, %", "On-time over dated deliveries (definition v2)"), 0, 2, 3, 2),
    place(counter("k_delivered", "kpi", "delivered", "Delivered shipments"), 3, 2, 3, 2),
    place(counter("k_late", "kpi", "late", "Late deliveries"), 6, 2, 3, 2),
    place(counter("k_undated", "kpi", "undated", "Delivered without a date"), 9, 2, 3, 2),
    place(chart("c_trend", "line", "weekly", "delivery_week", [("on_time_pct", "On-time, %")],
                "On-time rate by week", [LINE], x_type="temporal", x_label="Planned delivery week"), 0, 4, 12, 6),
    place(chart("c_carrier", "bar", "carrier", "carrier_name", [("on_time_pct", "On-time, %")],
                "On-time rate by carrier", [NAVY], x_label="Carrier", sort_x="y-reversed"), 0, 10, 6, 6),
    place(chart("c_carrier_late", "bar", "carrier", "carrier_name", [("late", "Late deliveries")],
                "Late deliveries by carrier", [AMBER], x_label="Carrier", sort_x="y-reversed"), 6, 10, 6, 6),
    place({"name": "t_definition", "multilineTextboxSpec": {"lines": [
        '<span style="text-align:center;display:block">'
        "**How on-time is counted.** Version 2 divides on-time deliveries by deliveries that carry a proof-of-delivery date. "
        "Version 1 divided by every Delivered row, so a missing date counted as a miss and the rate read about "
        "two and a half points lower. Version 1 is still published as rpt_on_time_performance_v1 until 2027-03-31."
        "</span>"]}}, 0, 16, 12, 2),
])

lanes = page("lanes", "Lanes and drivers", [
    place(text("t_lanes", "Lanes and drivers",
               "Dated deliveries only. p90 is the delay nine in ten deliveries on the lane beat."), 0, 0, 12, 2),
    # p50 and p90 are 0 and 1 day on every lane in this data, so the chart shows the late
    # share, which does separate lanes, and the percentiles sit in the table below.
    place(chart("c_lane_late", "bar", "lanes", "lane", [("late_pct", "Late, %")],
                "Share of deliveries late, by lane", [AMBER], x_label="Lane (origin-destination state)",
                sort_x="y-reversed"), 0, 2, 12, 7),
    place(table("tb_lanes", "lanes", [("lane", "Lane"), ("delivered_count", "Deliveries"), ("on_time_pct", "On-time, %"),
                                     ("p50_delay_days", "Median delay"), ("p90_delay_days", "p90 delay"),
                                     ("avg_delay_days", "Average delay")], "Lane detail"), 0, 9, 5, 9),
    place(table("tb_drivers", "drivers", [("driver_name", "Driver"), ("driver_id", "ID"),
                                         ("delivered_shipments", "Deliveries"), ("on_time_pct", "On-time, %"),
                                         ("avg_delay_days", "Average delay"), ("revenue_usd", "Revenue, USD")],
                "Driver scorecard, lowest on-time first"), 5, 9, 7, 9),
])

fuel = page("fuel", "Fuel cost per mile", [
    place(text("t_fuel", "Fuel cost per loaded mile",
               "Fuel card spend over TMS planned miles. Deadhead is not in the TMS, so these run above an all-in figure."), 0, 0, 12, 2),
    place(counter("k_cpm", "fuel_kpi", "cost_per_mile", "Fuel cost per loaded mile, USD"), 0, 2, 4, 2),
    place(counter("k_mpg", "fuel_kpi", "loaded_mpg", "Loaded miles per gallon"), 4, 2, 4, 2),
    place(counter("k_spend", "fuel_kpi", "fuel_spend_musd", "Fuel spend, USD millions"), 8, 2, 4, 2),
    place(chart("c_fuel_month", "line", "fuel_month", "fuel_month", [("cost_per_mile", "USD per loaded mile")],
                "Fuel cost per loaded mile by month", [LINE], x_type="temporal", x_label="Month"), 0, 4, 7, 6),
    place(chart("c_fuel_type", "bar", "fuel_type", "vehicle_type", [("cost_per_mile", "USD per loaded mile")],
                "By vehicle type", [SLATE], x_label="Vehicle type", sort_x="y-reversed"), 7, 4, 5, 6),
    place(table("tb_fuel", "fuel_vehicle", [("vehicle_id", "Vehicle"), ("vehicle_type", "Type"),
                                           ("loaded_miles", "Loaded miles"), ("fuel_cost_usd", "Fuel, USD"),
                                           ("cost_per_mile", "USD per mile"), ("rebuilt_totals", "Totals rebuilt")],
                "Vehicles, highest cost per mile first"), 0, 10, 12, 8),
])

health = page("health", "Data health", [
    place(text("t_health", "Data health",
               "What the pipeline refused, what arrived late, and whether the two tracks still agree."), 0, 0, 12, 2),
    place(counter("k_parity", "parity_kpi", "passed", "Parity checks passed", "Out of the checks in the latest run"), 0, 2, 4, 2),
    place(chart("c_quarantine", "bar", "quarantine", "rule_broken", [("rows", "Rows")],
                "Quarantined rows by rule", [AMBER], x_label="Feed and rule", sort_x="y-reversed"), 4, 2, 8, 8),
    place(table("tb_fresh", "fresh", [("feed", "Feed"), ("rows", "Bronze rows"), ("last_loaded_at", "Last load (UTC)"),
                                     ("hours_since_load", "Hours since")], "Freshness"), 0, 4, 4, 6),
    place(table("tb_late", "late", [("batch", "File"), ("landed_at", "Landed (UTC)"), ("rows_in_file", "Rows"),
                                   ("new_shipments", "New"), ("status_moves", "Status moves"),
                                   ("late_corrections", "Late corrections"), ("same_file_resends", "Re-sent in file")],
                "Shipment rows per landed file"), 0, 10, 12, 5),
    place(table("tb_parity", "parity", [("mart", "Mart"), ("metric", "Metric"), ("dbt_value", "dbt"),
                                       ("native_value", "Native"), ("abs_diff", "Difference"), ("result", "Result")],
                "Parity, latest run"), 0, 15, 12, 8),
])

dashboard = {
    "datasets": [dataset(n) for n in DATASETS],
    "pages": [decisions, on_time, lanes, fuel, health],
    "uiSettings": {"theme": {
        "widgetHeaderAlignment": "CENTER",
        "canvasBackgroundColor": {"light": "#F6F7F9", "dark": "#11171C"},
        "widgetBackgroundColor": {"light": "#FFFFFF", "dark": "#18212B"},
        "widgetBorderColor": {"light": "#E3E7EC", "dark": "#2A3642"},
        "fontColor": {"light": "#1B2733", "dark": "#E8ECF0"},
        "selectionColor": {"light": NAVY, "dark": "#8FB3DA"},
        "visualizationColors": [NAVY, SLATE, MIST, AMBER],
    }},
}

# Side pane: a full-height column on the left of every page. Each page's pane is a flat image drawn by
# tools/brand/make_brand.py (in the portfolio folder) and stored next to this file as panes/pane-<n>.webp.
# AI/BI accepts images inside a custom Vega-Lite widget only as an inline data URI of 37 KB or less, which
# also keeps the dashboard free of any workspace host or file path. The widget background carries the brand
# colour, so the pane reads as one column to the bottom of the page whatever its height.
PANE_COLUMNS = 2
PANE_BACKGROUND = "#1F3A5F"
PANES = Path(__file__).with_name("panes")


def _shift(position):
    """Maps a position on the 12-column grid onto the 10 columns right of the pane."""
    left = int(position["x"] * 10 / 12 + 0.5)
    right = int((position["x"] + position["width"]) * 10 / 12 + 0.5)
    return {**position, "x": PANE_COLUMNS + left, "width": max(1, right - left)}


def _webp_size(data):
    """Width and height from a lossy (VP8) WebP header, so the builder needs no imaging library."""
    assert data[:4] == b"RIFF" and data[8:16] == b"WEBPVP8 ", "pane images must be lossy WebP"
    return int.from_bytes(data[26:28], "little") & 0x3FFF, int.from_bytes(data[28:30], "little") & 0x3FFF


def pane_widget(index, rows):
    image = (PANES / f"pane-{index}.webp").read_bytes()
    assert len(image) <= 37 * 1024, f"pane-{index}.webp is over the 37 KB inline image limit"
    w_px, h_px = _webp_size(image)
    uri = "data:image/webp;base64," + base64.b64encode(image).decode()
    spec = {
        "$schema": "https://vega.github.io/schema/vega-lite/v5.json",
        "data": {"name": "databricks_query"},
        "width": "container", "height": "container", "background": PANE_BACKGROUND,
        "config": {"autosize": {"type": "fit", "contains": "padding"}, "view": {"stroke": None}},
        # Lakeview does not paint the Vega background, so a full-size rect in the brand colour sits under the image
        # and carries the pane down to the bottom of the widget at any screen width.
        "layer": [
            {"mark": {"type": "rect", "color": PANE_BACKGROUND},
             "encoding": {"x": {"value": 0}, "x2": {"value": {"expr": "width"}},
                          "y": {"value": 0}, "y2": {"value": {"expr": "height"}}}},
            {"mark": {"type": "image", "url": uri, "width": {"expr": "width"}, "height": {"expr": f"width * {h_px} / {w_px}"},
                      "align": "center", "baseline": "top", "aspect": True},
             "encoding": {"x": {"value": {"expr": "width / 2"}}, "y": {"value": 0}}},
        ],
    }
    widget = {"name": f"pane_{index}", "queries": query("pane", ["pane"]),
              "spec": {"version": 1, "widgetType": "custom-vega-viz",
                       "jsonSpec": {"type": "vega-lite", "spec": json.dumps(spec)},
                       "encodings": {"fields": [{"fieldName": "pane"}]}, "data": {"queryName": "main_query"}}}
    return {"widget": widget, "position": {"x": 0, "y": 0, "width": PANE_COLUMNS, "height": rows}}


def _horizontal_bars(dash):
    """Turns bar charts over named categories sideways: vertical bars squeeze carrier, rule and plan names
    into one rotated letter each, while horizontal bars leave room for the whole label."""
    for page in dash["pages"]:
        for item in page["layout"]:
            spec = item["widget"].get("spec", {})
            enc = spec.get("encodings", {})
            if spec.get("widgetType") != "bar" or enc.get("x", {}).get("scale", {}).get("type") != "categorical":
                continue
            x, y = enc["x"], enc["y"]
            sort = x["scale"].get("sort")
            if sort and sort.get("by", "").startswith("y"):
                sort["by"] = sort["by"].replace("y", "x", 1)
            enc["x"], enc["y"] = y, x


_horizontal_bars(dashboard)


for _i, _page in enumerate(dashboard["pages"], start=1):
    _rows = max(l["position"]["y"] + l["position"]["height"] for l in _page["layout"])
    _page["layout"] = [pane_widget(_i, _rows)] + [{**l, "position": _shift(l["position"])} for l in _page["layout"]]
dashboard["datasets"].append({"name": "pane", "displayName": "Side pane", "queryLines": ["SELECT 1 AS pane"]})

OUT.write_text(json.dumps(dashboard, indent=2) + "\n", encoding="utf-8")
print(f"wrote {OUT.name}: {len(dashboard['datasets'])} datasets, {sum(len(p['layout']) for p in dashboard['pages'])} widgets")
