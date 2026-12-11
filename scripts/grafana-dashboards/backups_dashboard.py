"""The Backups dashboard (metrics of modules/backup), built in code so it stays reviewable."""

DS = {"type": "prometheus", "uid": "bdx83b2uusrgga"}  # the Prometheus datasource on grafana.srv
STALE_AFTER_SECONDS = 26 * 3600  # a nightly backup is late after this
GCS_PRICE = "0.02"  # default USD per GiB-month (Standard); a dashboard variable overrides it


def build():
    """Return the dashboard model (uid "backups")."""
    pid = 0

    LABEL_FILTER = '{host=~"$host",service=~"$service"}'
    def sel(extra=""):
        return '{host=~"$host",service=~"$service"%s}' % ("," + extra if extra else "")
    GCS = sel('target="gcs"')
    TOTAL = sel('phase="total"')
    PHASES = sel('phase!="total"')

    def panel(kind, title, x, y, w, h, targets, **kw):
        nonlocal pid
        pid += 1
        p = {"id": pid, "type": kind, "title": title, "datasource": DS,
             "gridPos": {"x": x, "y": y, "w": w, "h": h},
             "targets": [dict(datasource=DS, refId=chr(65 + i), **t) for i, t in enumerate(targets)]}
        p.update(kw)
        return p

    def stat(title, x, expr, unit="none", steps=None, desc="", y=0, w=6, mappings=None):
        return panel("stat", title, x, y, w, 4, [{"expr": expr, "instant": True, "range": False}],
            description=desc,
            fieldConfig={"defaults": {"unit": unit, "color": {"mode": "thresholds"}, "mappings": mappings or [],
                "thresholds": {"mode": "absolute", "steps": steps or [{"color": "green", "value": None}]}}, "overrides": []},
            options={"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                     "colorMode": "background", "graphMode": "none", "textMode": "value"})

    red_if_any = [{"color": "green", "value": None}, {"color": "red", "value": 1}]
    panels = [
        stat("Services", 0, f"count(backup_last_run_timestamp_seconds{LABEL_FILTER})", desc="Backup jobs that reported at least one run"),
        stat("Last run failed", 6, f"count(backup_last_run_success{LABEL_FILTER} == 0) or vector(0)", steps=red_if_any),
        stat("No success in 26h", 12,
             f'count(time() - backup_last_success_timestamp_seconds{LABEL_FILTER} > 26 * 3600) or vector(0)', steps=red_if_any,
             desc="Services whose last successful backup is older than 26 hours"),
        stat("Size of latest archives", 18, f"sum(backup_size_bytes{LABEL_FILTER})", unit="bytes"),
    ]

    # The merge below joins rows on equal label columns, so every query keeps only (host, service) and at
    # most one label of its own; __name__ or job-specific labels would split a service over several rows.
    def row(expr, extra=""):
        return {"expr": f"max by (host, service{extra}) ({expr})", "format": "table", "instant": True, "range": False}

    table_targets = [
        row(f"backup_last_run_success{LABEL_FILTER}"),
        row(f"time() - backup_last_success_timestamp_seconds{LABEL_FILTER}"),
        row(f"backup_size_bytes{LABEL_FILTER}"),
        row(f"backup_files{LABEL_FILTER}"),
        row("backup_upload_success" + GCS),
        row("backup_duration_seconds" + TOTAL),
        row(f"backup_last_archive_info{LABEL_FILTER}", ", file"),
        row(f"backup_last_failure_info{LABEL_FILTER}", ", step"),
    ]
    def override(name, props):
        return {"matcher": {"id": "byName", "options": name}, "properties": props}
    ok_map = [{"type": "value", "options": {"0": {"text": "FAILED", "color": "red"}, "1": {"text": "OK", "color": "green"}}}]
    panels.append(panel("table", "Status per service", 0, 4, 24, 7, table_targets,
        transformations=[
            {"id": "merge", "options": {}},
            {"id": "organize", "options": {
                "excludeByName": {"Time": True, "instance": True, "job": True, "__name__": True, "target": True,
                                  "phase": True, "bucket": True, "Value #G": True, "Value #H": True},
                "indexByName": {"host": 0, "service": 1, "Value #A": 2, "step": 3, "Value #B": 4, "Value #F": 5,
                                "Value #C": 6, "Value #D": 7, "Value #E": 8, "file": 9},
                "renameByName": {"Value #A": "Last run", "step": "Failed step", "Value #B": "Last success",
                                 "Value #F": "Duration", "Value #C": "Size", "Value #D": "Files",
                                 "Value #E": "GCS upload", "file": "Archive"}}},
            {"id": "sortBy", "options": {"sort": [{"field": "host"}]}},
        ],
        fieldConfig={"defaults": {"custom": {"align": "auto"}}, "overrides": [
            override("Last run", [{"id": "mappings", "value": ok_map}, {"id": "custom.cellOptions", "value": {"type": "color-background"}}]),
            override("GCS upload", [{"id": "mappings", "value": ok_map}, {"id": "custom.cellOptions", "value": {"type": "color-text"}}]),
            override("Last success", [{"id": "unit", "value": "dtdurations"}, {"id": "decimals", "value": 0},
                {"id": "thresholds", "value": {"mode": "absolute", "steps": [{"color": "green", "value": None}, {"color": "red", "value": STALE_AFTER_SECONDS}]}},
                {"id": "custom.cellOptions", "value": {"type": "color-text"}}, {"id": "displayName", "value": "Last success (ago)"}]),
            override("Duration", [{"id": "unit", "value": "s"}]),
            override("Size", [{"id": "unit", "value": "bytes"}]),
            override("Failed step", [{"id": "custom.cellOptions", "value": {"type": "color-text"}}, {"id": "color", "value": {"mode": "fixed", "fixedColor": "red"}}]),
        ]}))

    def ts(title, x, y, w, expr, legend, unit, **extra):
        fc = {"defaults": {"unit": unit, "custom": {"lineInterpolation": "stepAfter", "fillOpacity": 10, "showPoints": "never"}}, "overrides": []}
        if "thresholds" in extra:
            fc["defaults"]["thresholds"] = extra.pop("thresholds")
            fc["defaults"]["custom"]["thresholdsStyle"] = {"mode": "line"}
        return panel("timeseries", title, x, y, w, 8, [{"expr": expr, "legendFormat": legend, "range": True}],
                     fieldConfig=fc, options={"legend": {"displayMode": "list", "placement": "bottom"}, "tooltip": {"mode": "multi"}}, **extra)

    panels += [
        ts("Time since last success", 0, 11, 12, f"time() - backup_last_success_timestamp_seconds{LABEL_FILTER}", "{{host}} {{service}}", "dtdurations",
           thresholds={"mode": "absolute", "steps": [{"color": "green", "value": None}, {"color": "red", "value": STALE_AFTER_SECONDS}]}),
        ts("Archive size", 12, 11, 12, f"backup_size_bytes{LABEL_FILTER}", "{{host}} {{service}}", "bytes"),
        ts("Duration per phase", 0, 19, 12, "backup_duration_seconds" + PHASES, "{{host}} {{service}} {{phase}}", "s"),
        ts("Uploaded bytes (GCS)", 12, 19, 12, "backup_upload_bytes" + GCS, "{{host}} {{service}}", "bytes"),
        panel("state-timeline", "Run result over time", 0, 27, 24, 6,
              [{"expr": f"backup_last_run_success{LABEL_FILTER}", "legendFormat": "{{host}} {{service}}", "range": True}],
              fieldConfig={"defaults": {"mappings": ok_map, "color": {"mode": "thresholds"},
                  "thresholds": {"mode": "absolute", "steps": [{"color": "red", "value": None}, {"color": "green", "value": 1}]}}, "overrides": []},
              options={"showValue": "never", "mergeValues": True, "rowHeight": 0.8}),
        ts("Backup timer exit status", 0, 33, 24,
           'systemd_timer_last_run_exit_status{unit=~"backup-.*"}', "{{instance}} {{unit}}", "none"),
    ]

    # Storage and cost, from the inventory of the bucket (backup_gcs_*, modules/backup): what the bucket
    # really holds, per host and service. last_over_time bridges a failed inventory run, which exports no
    # object metrics; the freshness stat shows when the numbers are old. The projection is a forecast, not
    # a measurement: it assumes one run a day, the last good archive times the retention in days.
    STORED = f"last_over_time(backup_gcs_bytes{LABEL_FILTER}[1d])"
    PROJECTED = f"backup_size_bytes{LABEL_FILTER} * on(host, service) group_left backup_retention_days{GCS}"
    PER_GIB_MONTH = "/ 2^30 * $gcs_price"
    INVENTORY_STALE_AFTER_SECONDS = 12 * 3600  # the timer runs every 6 hours
    panels.append({"id": 100, "type": "row", "title": "Storage and cost (GCS)", "collapsed": False,
                   "gridPos": {"x": 0, "y": 41, "w": 24, "h": 1}, "panels": []})
    panels += [
        stat("Stored in GCS", 0, f"sum({STORED})", unit="bytes", y=42, w=4,
             desc="Bytes in the bucket at the last inventory, all storage classes"),
        stat("Cost per month now", 4, f"sum({STORED}) {PER_GIB_MONTH}", unit="currencyUSD", y=42, w=4,
             desc="Stored bytes times the price variable (USD per GiB-month); storage only, no operations"),
        stat("Stored at full retention", 8, f"sum({PROJECTED})", unit="bytes", y=42, w=4,
             desc="Forecast: last good archive of each job times its retention in days, the steady state with daily runs"),
        stat("Cost per month at full retention", 12, f"sum({PROJECTED}) {PER_GIB_MONTH}", unit="currencyUSD", y=42, w=4),
        stat("Inventory age", 16, "time() - max(backup_gcs_inventory_timestamp_seconds)", unit="dtdurations", y=42, w=4,
             steps=[{"color": "green", "value": None}, {"color": "red", "value": INVENTORY_STALE_AFTER_SECONDS}],
             desc="Time since the last successful listing of the bucket; the stored numbers are as old"),
        stat("Last inventory", 20, "min(backup_gcs_inventory_success) or vector(0)", y=42, w=4, mappings=ok_map,
             steps=[{"color": "red", "value": None}, {"color": "green", "value": 1}],
             desc="Whether the last listing of the bucket worked; no data counts as failed"),
        ts("Stored in GCS per service", 0, 46, 8, f"sum by (service) ({STORED})", "{{service}}", "bytes"),
        ts("Stored in GCS per storage class", 8, 46, 8, f"sum by (storage_class) ({STORED})", "{{storage_class}}", "bytes"),
        ts("Estimated cost per month per service", 16, 46, 8, f"sum by (service) ({STORED}) {PER_GIB_MONTH}", "{{service}}", "currencyUSD"),
    ]

    def var(name, expr):
        return {"name": name, "label": name, "type": "query", "datasource": DS, "query": {"query": expr, "refId": name},
                "definition": expr, "refresh": 2, "multi": True, "includeAll": True, "allValue": ".*",
                "current": {"selected": True, "text": ["All"], "value": ["$__all"]}, "sort": 1}

    dash = {"uid": "backups", "title": "Backups", "tags": ["backup"], "timezone": "browser", "schemaVersion": 39,
            "refresh": "5m", "time": {"from": "now-7d", "to": "now"},
            "templating": {"list": [var("host", "label_values(backup_last_run_timestamp_seconds, host)"),
                                    var("service", 'label_values(backup_last_run_timestamp_seconds{host=~"$host"}, service)'),
                                    {"name": "gcs_price", "label": "USD per GiB-month", "type": "textbox", "query": GCS_PRICE,
                                     "current": {"text": GCS_PRICE, "value": GCS_PRICE}, "hide": 0,
                                     "description": "Storage price of the bucket's class and region (Standard ~0.02, Coldline ~0.004)"}]},
            "panels": panels}
    return dash
