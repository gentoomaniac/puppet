"""The TrueNAS dashboard (truenas_* metrics of the graphite-exporter on sto-grafana-b1), built in code.

The metrics come from the Netdata exporter of TrueNAS SCALE; hiera/roles/grafana.yaml maps them.
"""

DS = {"type": "prometheus", "uid": "bdx83b2uusrgga"}  # the Prometheus datasource on grafana.srv
TOP_SERIES = 10  # services and cgroups shown per panel; the rest is noise
DISK_TEMPERATURE_WARNING_CELSIUS = 45
DISK_TEMPERATURE_CRITICAL_CELSIUS = 55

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
        return panel("timeseries", title, x, y, 12, 8,
                     [{"expr": expr, "legendFormat": legend, "range": True} for expr, legend in targets], description=desc,
                     fieldConfig={"defaults": {"unit": unit, "custom": custom, **defaults}, "overrides": []},
                     options={"legend": {"displayMode": "list", "placement": "bottom"}, "tooltip": {"mode": "multi", "sort": "desc"}})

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
