"""The DNS zones dashboard (dnsdata_* metrics of modules/coredns), built in code so it stays reviewable."""

DS = {"type": "prometheus", "uid": "bdx83b2uusrgga"}  # the Prometheus datasource on grafana.srv
STALE_FETCH_SECONDS = 3600  # vcsrepo fetches every 30 minutes; an hour without one is a problem
STALE_METRICS_SECONDS = 15 * 60  # three missed runs of the 5-minute timer

# CoreDNS is scraped by instance (host.domain:9153); the dnsdata metrics carry the short host name
COREDNS_START = 'label_replace(process_start_time_seconds{job="coredns"}, "host", "$1", "instance", "([^.:]+).*")'
# 1 when CoreDNS restarted after the checkout moved to its current commit, i.e. serves it
LIVE = f"{COREDNS_START} >= bool on(host) dnsdata_rollout_timestamp_seconds"


def build():
    """Return the dashboard model (uid "dns-zones")."""
    pid = 0

    def panel(kind, title, x, y, w, h, targets, **kw):
        nonlocal pid
        pid += 1
        p = {"id": pid, "type": kind, "title": title, "datasource": DS,
             "gridPos": {"x": x, "y": y, "w": w, "h": h},
             "targets": [dict(datasource=DS, refId=chr(65 + i), **t) for i, t in enumerate(targets)]}
        p.update(kw)
        return p

    def instant(expr, legend="{{host}}", **kw):
        return {"expr": expr, "legendFormat": legend, "instant": True, "range": False, **kw}

    def stat(title, x, w, expr, unit="none", steps=None, mappings=None, text_mode="value", desc="", legend="{{host}}"):
        return panel("stat", title, x, 0, w, 4, [instant(expr, legend)], description=desc,
            fieldConfig={"defaults": {"unit": unit, "mappings": mappings or [], "color": {"mode": "thresholds"},
                "thresholds": {"mode": "absolute", "steps": steps or [{"color": "green", "value": None}]}}, "overrides": []},
            options={"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                     "colorMode": "background", "graphMode": "none", "textMode": text_mode, "orientation": "vertical"})

    def mapping(*texts):
        """Value mapping for 0/1 given as (text, color) pairs."""
        return [{"type": "value", "options": {str(i): {"text": text, "color": color} for i, (text, color) in enumerate(texts)}}]

    panels = [
        stat("Same commit on all hosts", 0, 4, "count(count by (commit) (dnsdata_commit_info)) == bool 1",
             steps=[{"color": "red", "value": None}, {"color": "green", "value": 1}],
             mappings=mapping(("DIFFER", "red"), ("YES", "green")), legend="same"),
        stat("Commit", 4, 5, "dnsdata_commit_info", text_mode="value_and_name", legend="{{host}}: {{commit}}",
             desc="Checked out dnsdata commit per host"),
        stat("Live", 9, 4, LIVE, steps=[{"color": "red", "value": None}, {"color": "green", "value": 1}],
             mappings=mapping(("NOT SERVED", "red"), ("LIVE", "green")), text_mode="value_and_name",
             desc="CoreDNS restarted after the checkout moved to the current commit. "
                  "The zone files are only reloaded by that restart, so red means the new zones are not served yet."),
        stat("Since rollout", 13, 4, "time() - dnsdata_rollout_timestamp_seconds", unit="dtdurations",
             desc="Time since the checkout on the host moved to its current commit"),
        stat("Since last fetch", 17, 4, "time() - dnsdata_last_fetch_timestamp_seconds", unit="dtdurations",
             steps=[{"color": "green", "value": None}, {"color": "red", "value": STALE_FETCH_SECONDS}],
             desc="Time since the last successful git fetch; red above one hour"),
        stat("Metrics age", 21, 3, "time() - dnsdata_metrics_last_run_timestamp_seconds", unit="dtdurations",
             steps=[{"color": "green", "value": None}, {"color": "red", "value": STALE_METRICS_SECONDS}],
             desc="Time since dnsdata-metrics last ran (timer every 5 min); red means every value above is stale"),
    ]

    # The merge joins rows on equal label columns; max by (host, zone) drops __name__, which would
    # otherwise split each zone into one row per query.
    table_targets = [
        {"expr": "max by (host, zone) (dnsdata_zone_records)", "format": "table", "instant": True, "range": False},
        {"expr": "max by (host, zone) (dnsdata_zone_serial)", "format": "table", "instant": True, "range": False},
        {"expr": "max by (host, zone) (time() - dnsdata_zone_last_change_timestamp_seconds)", "format": "table", "instant": True, "range": False},
        {"expr": "max by (host, zone) (dnsdata_zone_file_bytes)", "format": "table", "instant": True, "range": False},
    ]

    def override(name, props):
        return {"matcher": {"id": "byName", "options": name}, "properties": props}

    panels.append(panel("table", "Zones per host", 0, 4, 24, 8, table_targets,
        transformations=[
            {"id": "merge", "options": {}},
            {"id": "organize", "options": {
                "excludeByName": {"Time": True, "instance": True, "job": True, "__name__": True},
                "indexByName": {"host": 0, "zone": 1, "Value #A": 2, "Value #B": 3, "Value #C": 4, "Value #D": 5},
                "renameByName": {"Value #A": "Records", "Value #B": "Serial", "Value #C": "Last change (ago)",
                                 "Value #D": "File size"}}},
            {"id": "sortBy", "options": {"sort": [{"field": "zone"}, {"field": "host"}]}},
        ],
        fieldConfig={"defaults": {"custom": {"align": "auto"}}, "overrides": [
            override("Serial", [{"id": "decimals", "value": 0}, {"id": "custom.align", "value": "left"}]),
            override("Last change (ago)", [{"id": "unit", "value": "dtdurations"}, {"id": "decimals", "value": 0}]),
            override("File size", [{"id": "unit", "value": "bytes"}]),
        ]}))

    def ts(title, x, w, expr, legend, unit="none"):
        return panel("timeseries", title, x, 12, w, 8, [{"expr": expr, "legendFormat": legend, "range": True}],
                     fieldConfig={"defaults": {"unit": unit, "custom": {"lineInterpolation": "stepAfter", "fillOpacity": 10, "showPoints": "never"}}, "overrides": []},
                     options={"legend": {"displayMode": "list", "placement": "bottom"}, "tooltip": {"mode": "multi"}})

    panels += [
        ts("Records per zone", 0, 12, "dnsdata_zone_records", "{{host}} {{zone}}"),
        ts("Time since last fetch", 12, 12, "time() - dnsdata_last_fetch_timestamp_seconds", "{{host}}", "dtdurations"),
    ]

    rollouts = {"name": "Rollouts", "datasource": DS, "enable": True, "iconColor": "blue",
                "expr": "changes(dnsdata_rollout_timestamp_seconds[5m]) > 0", "step": "1m",
                "titleFormat": "dnsdata rollout", "textFormat": "{{host}}", "useValueForTime": False}

    return {"uid": "dns-zones", "title": "DNS zones", "tags": ["dns"], "timezone": "browser", "schemaVersion": 39,
            "refresh": "1m", "time": {"from": "now-7d", "to": "now"},
            "annotations": {"list": [rollouts]}, "templating": {"list": []}, "panels": panels}
