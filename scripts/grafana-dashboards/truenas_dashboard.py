"""The TrueNAS dashboard, built in code.

Pool, vdev and disk state come from truenas-exporter (job truenas-api, the TrueNAS API); the
performance metrics from the Netdata exporter of TrueNAS SCALE through the graphite-exporter on
sto-grafana-b1 (hiera/roles/grafana.yaml maps them).
"""

DS = {"type": "prometheus", "uid": "bdx83b2uusrgga"}  # the Prometheus datasource on grafana.srv
TOP_SERIES = 10  # services and cgroups shown per panel; the rest is noise
DISK_TEMPERATURE_WARNING_CELSIUS = 45
DISK_TEMPERATURE_CRITICAL_CELSIUS = 55
# the same limits as the TrueNASPoolFilling / TrueNASPoolFull alert rules (Grafana only: folder Alerts,
# group truenas)
POOL_USED_WARNING = 0.8
POOL_USED_CRITICAL = 0.9
POOLS_HEIGHT = 19  # the pool row sits between the stats and the performance panels

# The table merge joins rows on equal label columns, so every query of a table carries the same labels:
# each value is multiplied by the status series (value 1), which brings its labels along.
POOL_STATUS = "max by (pool, status) (truenas_pool_status == 1)"
DISK_STATUS = "max by (pool, vdev, disk, status) (truenas_disk_status == 1)"


def with_pool_status(expr):
    return f"max by (pool) ({expr}) * on (pool) group_right () {POOL_STATUS}"


def with_disk_status(expr):
    """group_right: an in-use hot spare is listed under two vdevs, and each gets the disk's errors."""
    return f"max by (pool, disk) ({expr}) * on (pool, disk) group_right () {DISK_STATUS}"

# Netdata reports KiB/s and MiB, Grafana's IEC units want bytes
KIB_TO_BYTES = " * 1024"
MIB_TO_BYTES = " * 1024 * 1024"

MEMORY_USED = "truenas_memory_total_bytes - truenas_memory_available_bytes"
# hits / (hits + misses); the ARC serves data and metadata requests separately
ARC_HIT_RATIO = ('sum by (type) (truenas_arc_requests_per_second{type=~"data|metadata", result="hit"})'
                 ' / sum by (type) (truenas_arc_requests_per_second{type=~"data|metadata", result=~"hit|miss"})')
ARC_HIT_RATIO_TOTAL = ('sum(truenas_arc_requests_per_second{type=~"data|metadata", result="hit"})'
                       ' / sum(truenas_arc_requests_per_second{type=~"data|metadata", result=~"hit|miss"})')


def build():
    """Return the dashboard model (uid "ruU9VdNMk", the id the old FreeNAS dashboard had)."""
    pid = 0

    def panel(kind, title, x, y, w, h, targets, **kw):
        nonlocal pid
        pid += 1
        p = {"id": pid, "type": kind, "title": title, "datasource": DS,
             "gridPos": {"x": x, "y": y, "w": w, "h": h},
             "targets": [dict(datasource=DS, refId=chr(65 + i), **t) for i, t in enumerate(targets)]}
        p.update(kw)
        return p

    def stat(title, x, expr, unit="none", steps=None, desc=""):
        return panel("stat", title, x, 0, 4, 4, [{"expr": expr, "instant": True, "range": False}], description=desc,
            fieldConfig={"defaults": {"unit": unit, "color": {"mode": "thresholds"},
                "thresholds": {"mode": "absolute", "steps": steps or [{"color": "green", "value": None}]}}, "overrides": []},
            options={"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                     "colorMode": "background", "graphMode": "none", "textMode": "value", "orientation": "vertical"})

    def ts(title, x, y, targets, unit="none", desc="", stack=False, **defaults):
        """A time series of (expr, legend) pairs; defaults are merged into the field defaults."""
        custom = {"lineInterpolation": "linear", "fillOpacity": 30 if stack else 10, "showPoints": "never",
                  "stacking": {"mode": "normal" if stack else "none"}}
        # y counts from the top of the performance panels, below the pool row
        return panel("timeseries", title, x, y + POOLS_HEIGHT, 12, 8,
                     [{"expr": expr, "legendFormat": legend, "range": True} for expr, legend in targets], description=desc,
                     fieldConfig={"defaults": {"unit": unit, "custom": custom, **defaults}, "overrides": []},
                     options={"legend": {"displayMode": "list", "placement": "bottom"}, "tooltip": {"mode": "multi", "sort": "desc"}})

    def table(title, x, y, w, h, targets, overrides, rename, desc="", sort=None):
        """A table merged from instant queries by their common labels; rename maps field -> header, in
        column order.

        The first query is the status one: its value is always 1, so its column is hidden.
        """
        exclude = {"Time": True, "job": True, "instance": True, "host": True, "Value #A": True}
        return panel("table", title, x, y, w, h,
                     [{"expr": expr, "format": "table", "instant": True, "range": False} for expr in targets],
                     description=desc,
                     fieldConfig={"defaults": {"custom": {"align": "auto"}}, "overrides": overrides},
                     options={"showHeader": True, "cellHeight": "sm", "sortBy": sort or []},
                     transformations=[{"id": "merge", "options": {}},
                                      {"id": "organize", "options": {"excludeByName": exclude, "renameByName": rename,
                                                                  "indexByName": {f: i for i, f in enumerate(rename)}}}])

    def column(name, unit):
        return {"matcher": {"id": "byName", "options": name}, "properties": [{"id": "unit", "value": unit}]}

    def status_column(name):
        """ONLINE green, DEGRADED orange, everything else (UNAVAIL, FAULTED, ...) red."""
        colors = {"ONLINE": "green", "AVAIL": "green", "INUSE": "blue", "DEGRADED": "orange"}
        return {"matcher": {"id": "byName", "options": name}, "properties": [
            {"id": "custom.cellOptions", "value": {"type": "color-background"}},
            {"id": "color", "value": {"mode": "fixed", "fixedColor": "red"}},
            {"id": "mappings", "value": [{"type": "value", "options": {
                v: {"color": c, "index": i} for i, (v, c) in enumerate(colors.items())}}]}]}

    used_steps = [{"color": "green", "value": None}, {"color": "orange", "value": POOL_USED_WARNING},
                  {"color": "red", "value": POOL_USED_CRITICAL}]

    panels = [
        stat("Uptime", 0, "truenas_uptime_seconds", unit="dtdurations"),
        stat("CPU", 4, 'truenas_cpu_usage_percent{cpu="total"}', unit="percent",
             steps=[{"color": "green", "value": None}, {"color": "orange", "value": 70}, {"color": "red", "value": 90}]),
        stat("Memory used", 8, f"({MEMORY_USED}) / truenas_memory_total_bytes", unit="percentunit",
             desc="Total minus available; the ZFS ARC counts as used here.",
             steps=[{"color": "green", "value": None}, {"color": "orange", "value": 0.8}, {"color": "red", "value": 0.95}]),
        stat("ARC size", 12, 'truenas_arc_bytes{type="size"}', unit="bytes"),
        stat("ARC hit ratio", 16, ARC_HIT_RATIO_TOTAL, unit="percentunit",
             desc="Demand data and metadata requests served from the ARC"),
        stat("Hottest disk", 20, "max(truenas_disk_temperature_celsius)", unit="celsius",
             steps=[{"color": "green", "value": None}, {"color": "orange", "value": DISK_TEMPERATURE_WARNING_CELSIUS},
                    {"color": "red", "value": DISK_TEMPERATURE_CRITICAL_CELSIUS}]),
    ]

    panels += [
        table("Pools", 0, 4, 12, 9, [
            POOL_STATUS,
            with_pool_status("truenas_pool_allocated_bytes / truenas_pool_size_bytes"),
            with_pool_status("truenas_pool_size_bytes"),
            with_pool_status("truenas_pool_free_bytes"),
            with_pool_status("time() - truenas_pool_scrub_last_end_timestamp_seconds"),
            with_pool_status("truenas_pool_scrub_errors"),
        ], [status_column("Status"),
            {"matcher": {"id": "byName", "options": "Used"}, "properties": [
                {"id": "unit", "value": "percentunit"}, {"id": "min", "value": 0}, {"id": "max", "value": 1},
                {"id": "thresholds", "value": {"mode": "absolute", "steps": used_steps}},
                {"id": "custom.cellOptions", "value": {"type": "gauge", "mode": "basic"}}]},
            column("Size", "bytes"), column("Free", "bytes"), column("Last scrub", "dtdurations"),
            column("Scrub errors", "none")],
            {"pool": "Pool", "status": "Status", "Value #B": "Used", "Value #C": "Size", "Value #D": "Free",
             "Value #E": "Last scrub", "Value #F": "Scrub errors"},
            desc="From the TrueNAS API. Last scrub is empty while a scrub runs or after a resilver.",
            sort=[{"displayName": "Pool", "desc": False}]),
        panel("timeseries", "Pool usage", 12, 4, 12, 9,
              [{"expr": "truenas_pool_allocated_bytes / truenas_pool_size_bytes", "legendFormat": "{{pool}}", "range": True}],
              description="The dashed lines are the alert limits",
              fieldConfig={"defaults": {"unit": "percentunit", "min": 0, "max": 1,
                                        "thresholds": {"mode": "absolute", "steps": used_steps},
                                        "custom": {"showPoints": "never", "fillOpacity": 0,
                                                   "thresholdsStyle": {"mode": "dashed"}}}, "overrides": []},
              options={"legend": {"displayMode": "list", "placement": "bottom"}, "tooltip": {"mode": "multi", "sort": "desc"}}),
        table("Disks", 0, 13, 24, 10, [
            DISK_STATUS,
            with_disk_status('truenas_disk_errors{kind="read"}'),
            with_disk_status('truenas_disk_errors{kind="write"}'),
            with_disk_status('truenas_disk_errors{kind="checksum"}'),
        ], [status_column("Status")],
            {"pool": "Pool", "vdev": "Vdev", "disk": "Disk", "status": "Status",
             "Value #B": "Read errors", "Value #C": "Write errors", "Value #D": "Checksum errors"},
            desc="Disks in pools. A long number as disk is the ZFS guid of a disk that is gone; single-disk vdevs "
                 "are named by their guid too. Error counts are since "
                 "the last zpool clear.",
            sort=[{"displayName": "Pool", "desc": False}]),
    ]

    panels += [
        ts("CPU usage", 0, 4, [("truenas_cpu_usage_percent", "{{cpu}}")], "percent", max=100,
           desc="cpu=total is the average over all cores"),
        ts("CPU temperature", 12, 4, [("truenas_cpu_temperature_celsius", "{{cpu}}")], "celsius",
           desc="cpu=total is the package"),

        ts("Memory", 0, 12, [(MEMORY_USED, "used"), ("truenas_memory_total_bytes", "total"),
                             ('truenas_arc_bytes{type="size"}', "ARC")], "bytes"),
        ts("ARC hit ratio", 12, 12, [(ARC_HIT_RATIO, "{{type}}")], "percentunit", max=1,
           desc="hits / (hits + misses) of demand requests"),

        ts("ARC requests", 0, 20, [("truenas_arc_requests_per_second", "{{type}} {{result}}")], "reqps"),
        ts("ARC memory", 12, 20, [("truenas_arc_bytes", "{{type}}")], "bytes"),

        ts("Disk read", 0, 28, [('truenas_disk_io_kibibytes_per_second{direction="read"}' + KIB_TO_BYTES, "{{disk}}")], "binBps"),
        ts("Disk write", 12, 28, [('truenas_disk_io_kibibytes_per_second{direction="write"}' + KIB_TO_BYTES, "{{disk}}")], "binBps"),

        ts("Disk operations", 0, 36, [("truenas_disk_operations_per_second", "{{disk}} {{direction}}")], "iops"),
        ts("Disk busy", 12, 36, [("truenas_disk_busy_percent", "{{disk}}")], "percent"),

        ts("Disk temperature", 0, 44, [("truenas_disk_temperature_celsius", "{{disk}}")], "celsius"),
        ts("Network traffic", 12, 44,
           [('abs(truenas_network_traffic_kilobits_per_second{interface=~"$interface"}) * 1000', "{{interface}} {{direction}}")], "bps",
           desc="Netdata reports sent traffic as negative values; shown as absolute values"),

        ts("Network packets", 0, 52,
           [('abs(truenas_network_packets_per_second{interface=~"$interface"})', "{{interface}} {{direction}}")], "pps"),
        ts("Network drops", 12, 52,
           [('abs(truenas_network_dropped_packets_per_second{interface=~"$interface"})', "{{interface}} {{direction}}")], "pps"),

        ts("NFS throughput", 0, 60, [("abs(truenas_nfsd_io_kibibytes_per_second)" + KIB_TO_BYTES, "{{direction}}")], "binBps"),
        ts("NFS calls", 12, 60, [("truenas_nfsd_rpc_calls_per_second", "rpc calls"),
                                 (f"topk({TOP_SERIES}, truenas_nfsd_procedure_calls_per_second > 0)", "nfsv{{version}} {{procedure}}")], "reqps"),

        ts("Service CPU", 0, 68, [(f"topk({TOP_SERIES}, truenas_service_cpu_percent)", "{{service}}")], "percent"),
        ts("Service memory", 12, 68, [(f"topk({TOP_SERIES}, truenas_service_memory_mebibytes{MIB_TO_BYTES})", "{{service}}")], "bytes"),

        ts("VM and container CPU", 0, 76, [(f"topk({TOP_SERIES}, sum by (cgroup) (truenas_cgroup_cpu_percent))", "{{cgroup}}")], "percent",
           desc="Docker containers show their container id, VMs qemu_<name>"),
        ts("VM and container memory", 12, 76,
           [(f"topk({TOP_SERIES}, sum by (cgroup) (truenas_cgroup_memory_mebibytes{MIB_TO_BYTES}))", "{{cgroup}}")], "bytes",
           desc="RAM plus swap"),
    ]

    interface = {"name": "interface", "label": "Interface", "type": "query", "datasource": DS, "refresh": 2, "sort": 1,
                 "query": {"query": "label_values(truenas_network_traffic_kilobits_per_second, interface)", "refId": "interface"},
                 "includeAll": True, "allValue": ".*", "multi": True, "current": {"text": "All", "value": "$__all"}}

    return {"uid": "ruU9VdNMk", "title": "TrueNAS dashboard", "tags": ["truenas"], "timezone": "browser", "schemaVersion": 39,
            "refresh": "1m", "time": {"from": "now-6h", "to": "now"},
            "annotations": {"list": []}, "templating": {"list": [interface]}, "panels": panels}
