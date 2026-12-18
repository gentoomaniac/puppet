"""The pixel-tracker dashboard (page views per site and country), built in code.

Metrics come from the Prometheus job "pixel-tracker" (modules/pixel_tracker): pixel_hits_total{site,country},
pixel_ignored_total{site,reason}, pixel_site_info{site,name,enabled} and the geo database build time. The
counters reset when the container restarts, so every query goes through increase(). Since v0.1.1 the tracker
creates a hit series at 0 for every site and country, so per-country panels keep only countries with views
(`> 0`); otherwise the map and the table would list all of them.
"""

DS = {"type": "prometheus", "uid": "bdx83b2uusrgga"}  # the Prometheus datasource on grafana.srv
GEO_DB_STALE_AFTER_SECONDS = 45 * 24 * 3600  # DB-IP publishes monthly; older means the update stopped
TOP_COUNTRIES = 10  # countries in the "over time" panel; the table lists every country with views
RANGE = "$__range"

HITS = 'pixel_hits_total{site=~"$site"}'
HITS_ON_MAP = 'pixel_hits_total{site=~"$site", country!~"private|unknown"}'
IGNORED = 'pixel_ignored_total{site=~"$site"}'


def views(by="", window=RANGE, offset="", selector=HITS):
    """Page views in the window, summed over `by`; offset shifts the window into the past.

    Plain increase(), which never counts a series' first sample. Since v0.1.1 pixel-tracker creates
    every series at 0, so that sample is no hit. The earlier fallback took the current value of a series
    that is younger than the window, which is wrong after a counter reset (a container restart).
    """
    sel = f"{selector}[{window}]{f' offset {offset}' if offset else ''}"
    return f"sum{f' by ({by})' if by else ''} (increase({sel}))"


def with_views(by):
    """Groups of `by` with page views in the time range or in the period before it."""
    return f"(({views(by)} > 0) or ({views(by, offset=RANGE)} > 0))"


def change_percent(by=""):
    """Page views of the range against the previous range; empty when the previous range had none."""
    return f"({views(by)} / ({views(by, offset=RANGE)} > 0) - 1) * 100"


def build():
    """Return the dashboard model (uid "pixel-tracker")."""
    pid = 0

    def panel(kind, title, x, y, w, h, targets, **kw):
        nonlocal pid
        pid += 1
        p = {"id": pid, "type": kind, "title": title, "datasource": DS,
             "gridPos": {"x": x, "y": y, "w": w, "h": h},
             "targets": [dict(datasource=DS, refId=chr(65 + i), **t) for i, t in enumerate(targets)]}
        p.update(kw)
        return p

    def row(title, y):
        nonlocal pid
        pid += 1
        return {"id": pid, "type": "row", "title": title, "gridPos": {"x": 0, "y": y, "w": 24, "h": 1},
                "collapsed": False, "panels": []}

    def stat(title, x, expr, unit="none", steps=None, desc="", decimals=0, no_value=None):
        defaults = {"unit": unit, "decimals": decimals, "color": {"mode": "thresholds"},
                    "thresholds": {"mode": "absolute", "steps": steps or [{"color": "blue", "value": None}]}}
        if no_value is not None:
            defaults["noValue"] = no_value
        return panel("stat", title, x, 0, 4, 4, [{"expr": expr, "instant": True, "range": False}], description=desc,
                     fieldConfig={"defaults": defaults, "overrides": []},
                     options={"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                              "colorMode": "background", "graphMode": "none", "textMode": "value"})

    def ts(title, x, y, w, targets, desc="", stack=False, bars=False, unit="none", overrides=None):
        """A time series of (expr, legend) pairs."""
        custom = {"drawStyle": "bars" if bars else "line", "lineInterpolation": "linear", "showPoints": "never",
                  "fillOpacity": 60 if bars else 10, "stacking": {"mode": "normal" if stack else "none"}}
        return panel("timeseries", title, x, y, w, 8,
                     [{"expr": expr, "legendFormat": legend, "range": True} for expr, legend in targets], description=desc,
                     fieldConfig={"defaults": {"unit": unit, "decimals": 0, "custom": custom}, "overrides": overrides or []},
                     options={"legend": {"displayMode": "list", "placement": "bottom"}, "tooltip": {"mode": "multi", "sort": "desc"}})

    def table_query(expr):
        return {"expr": expr, "format": "table", "instant": True, "range": False}

    def override(name, props):
        return {"matcher": {"id": "byName", "options": name}, "properties": props}

    up_green_down_red = [{"color": "red", "value": None}, {"color": "green", "value": 0}]
    change_cell = [{"id": "unit", "value": "percent"}, {"id": "decimals", "value": 0},
                   {"id": "thresholds", "value": {"mode": "absolute", "steps": up_green_down_red}},
                   {"id": "custom.cellOptions", "value": {"type": "color-text"}}]

    panels = [
        stat("Page views", 0, f"{views()} or vector(0)", desc="Counted page views of the selected sites in the time range"),
        stat("Previous period", 4, f"{views(offset=RANGE)} or vector(0)",
             desc="Page views in the period of the same length just before the time range"),
        stat("Change", 8, change_percent(), unit="percent", steps=up_green_down_red, no_value="n/a",
             desc="Page views against the previous period; n/a when that had none"),
        stat("Countries", 12, f'count({views("country", selector=HITS_ON_MAP)} > 0) or vector(0)',
             desc="Countries with at least one page view in the time range (not counting private and unknown)"),
        stat("Ignored", 16,
             f"100 * {views(selector=IGNORED)} / ({views(selector=IGNORED)} + ({views()} or vector(0)))",
             unit="percent", decimals=1, no_value="n/a",
             desc="Share of the requests in the time range that were not counted (bots, DNT, excluded, ...)"),
        stat("Geo database age", 20, "time() - max(pixel_geoip_build_timestamp_seconds)", unit="dtdurations",
             steps=[{"color": "green", "value": None}, {"color": "orange", "value": GEO_DB_STALE_AFTER_SECONDS}],
             desc="Age of the loaded DB-IP country database; it should be replaced monthly"),
    ]

    # The previous-period series runs the same query shifted back by the range, so it lands on the same x axis
    # without timeShift; it is drawn as a dashed line next to the bars and not stacked on them.
    previous_period = [{"id": "custom.drawStyle", "value": "line"}, {"id": "custom.fillOpacity", "value": 0},
                       {"id": "custom.lineStyle", "value": {"fill": "dash", "dash": [10, 10]}},
                       {"id": "custom.stacking", "value": {"mode": "none", "group": "A"}},
                       {"id": "color", "value": {"mode": "fixed", "fixedColor": "gray"}}]
    panels += [
        row("Page views", 4),
        ts("Page views over time", 0, 5, 24,
           [(views("site", "$__interval"), "{{site}}"), (views("", "$__interval", RANGE), "Previous period")],
           stack=True, bars=True, overrides=[override("Previous period", previous_period)],
           desc="Per site; the dashed line is all selected sites in the period before the time range, shifted to line up"),
        ts("Daily page views and 7-day average", 0, 13, 12,
           [(views(window="1d"), "Last 24 hours"), (f"{views(window='7d')} / 7", "7-day average")],
           desc="Rolling 24 hours at each point and the average of the last 7 days"),
        ts("Week over week", 12, 13, 12,
           [(f"({views(window='7d')} / ({views(window='7d', offset='7d')} > 0) - 1) * 100", "Change")],
           unit="percent", desc="Page views of the last 7 days against the 7 days before"),

        row("Countries", 21),
        panel("geomap", "Page views by country", 0, 22, 14, 12,
              [table_query(f'{views("country", selector=HITS_ON_MAP)} > 0')],
              description="Page views in the time range; private and unknown addresses are left out",
              fieldConfig={"defaults": {"unit": "none", "decimals": 0, "color": {"mode": "continuous-BlPu"},
                                        "thresholds": {"mode": "absolute", "steps": [{"color": "blue", "value": None}]}},
                           "overrides": []},
              options={"view": {"id": "zero", "lat": 25, "lon": 10, "zoom": 1.6, "allLayers": True},
                       "controls": {"showZoom": True, "mouseWheelZoom": False, "showAttribution": True},
                       "basemap": {"type": "default", "name": "Basemap"},
                       "layers": [{"type": "markers", "name": "Page views", "tooltip": True,
                                   "location": {"mode": "lookup", "lookup": "country",
                                                "gazetteer": "public/gazetteer/countries.json"},
                                   "config": {"showLegend": True, "style": {
                                       "size": {"field": "Value", "min": 6, "max": 40, "fixed": 5},
                                       "color": {"field": "Value", "fixed": "dark-green"}, "opacity": 0.7,
                                       "symbol": {"mode": "fixed", "fixed": "img/icons/marker/circle.svg"}}}}]}),
        panel("table", "Top countries", 14, 22, 10, 12,
              [table_query(f'{views("country")} and {with_views("country")}'),
               table_query(f'{views("country", offset=RANGE)} and {with_views("country")}'),
               table_query(change_percent("country"))],
              description="Countries with page views in the time range or the previous period, against the previous period",
              fieldConfig={"defaults": {"custom": {"align": "auto"}, "decimals": 0},
                           "overrides": [override("Change", change_cell)]},
              options={"showHeader": True, "cellHeight": "sm", "sortBy": [{"displayName": "Page views", "desc": True}]},
              transformations=[
                  {"id": "merge", "options": {}},
                  {"id": "organize", "options": {
                      "excludeByName": {"Time": True},
                      "indexByName": {"country": 0, "Value #A": 1, "Value #B": 2, "Value #C": 3},
                      "renameByName": {"country": "Country", "Value #A": "Page views", "Value #B": "Previous period",
                                       "Value #C": "Change"}}}]),
        ts(f"Top {TOP_COUNTRIES} countries over time", 0, 34, 24,
           [(f"{views('country', '$__interval')} and topk({TOP_COUNTRIES}, {views('country')} > 0)", "{{country}}")],
           stack=True, bars=True, desc=f"Page views per country; only the {TOP_COUNTRIES} countries with most views in the time range"),

        row("Sites", 42),
        panel("table", "Sites", 0, 43, 24, 6,
              [table_query(views("site")), table_query(views("site", offset=RANGE)), table_query(change_percent("site")),
               table_query(views("site", selector=IGNORED)), table_query('max by (site, name) (pixel_site_info{site=~"$site"})')],
              description="Per site: page views in the time range, the previous period and requests that were not counted",
              fieldConfig={"defaults": {"custom": {"align": "auto"}, "decimals": 0},
                           "overrides": [override("Change", change_cell)]},
              options={"showHeader": True, "cellHeight": "sm", "sortBy": [{"displayName": "Page views", "desc": True}]},
              transformations=[
                  {"id": "merge", "options": {}},
                  {"id": "organize", "options": {
                      "excludeByName": {"Time": True, "Value #E": True},
                      "indexByName": {"site": 0, "name": 1, "Value #A": 2, "Value #B": 3, "Value #C": 4, "Value #D": 5},
                      "renameByName": {"site": "Site", "name": "Name", "Value #A": "Page views", "Value #B": "Previous period",
                                       "Value #C": "Change", "Value #D": "Ignored"}}}]),

        row("Ignored requests", 49),
        ts("Ignored requests over time", 0, 50, 16,
           [(views("reason", "$__interval", selector=IGNORED), "{{reason}}")], stack=True, bars=True,
           desc="Requests that were not counted, by reason; unknown_site means a site ID that is not configured"),
        panel("piechart", "Ignored by reason", 16, 50, 8, 8,
              [{"expr": f'{views("reason", selector=IGNORED)} > 0', "legendFormat": "{{reason}}", "instant": True, "range": False}],
              description="Requests that were not counted in the time range",
              fieldConfig={"defaults": {"unit": "none", "decimals": 0}, "overrides": []},
              options={"pieType": "donut", "displayLabels": ["value"], "legend": {"displayMode": "table", "placement": "right", "values": ["value"]},
                       "reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                       "tooltip": {"mode": "single"}}),
    ]

    # allValue matches every site, also the "unknown" one of the ignored requests, even before pixel_site_info exists
    site = {"name": "site", "label": "Site", "type": "query", "datasource": DS, "refresh": 2, "sort": 1,
            "query": {"query": "label_values(pixel_site_info, site)", "refId": "site"},
            "includeAll": True, "allValue": ".+", "multi": True, "current": {"text": "All", "value": "$__all"}}

    return {"uid": "pixel-tracker", "title": "Pixel tracker", "tags": ["pixel-tracker"], "timezone": "browser",
            "schemaVersion": 39, "description": "Page views per site and country from pixel-tracker, no visitor data",
            "refresh": "5m", "time": {"from": "now-30d", "to": "now"}, "graphTooltip": 1,
            "annotations": {"list": []}, "templating": {"list": [site]}, "panels": panels}
