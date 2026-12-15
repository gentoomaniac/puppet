"""The Hashicorp Vault dashboard, built in code.

Vault's own telemetry comes from the Prometheus job "vault" (/v1/sys/metrics); the per-secret
section from vault_secret_requests_total, which Vector derives from the audit log on the Vault host
(hiera/roles/vault.yaml). Those panels stay empty until the audit device is enabled, see README.md.
"""

DS = {"type": "prometheus", "uid": "bdx83b2uusrgga"}  # the Prometheus datasource on grafana.srv
TOP_SECRETS = 10  # secrets in the "over time" panel; the table lists all of them
RATE = "$__rate_interval"

# Vault names its route metrics vault_route_<operation>_<mount>__{count,sum} (the mount's trailing
# slash becomes an underscore). The route is cut out of the name into a label: label_replace on the
# instant selector, then a subquery, as rate() would drop the name that holds the route.
ROUTE_COUNT = 'label_replace({__name__=~"vault_route_.+__count", job="vault"}, "route", "$1", "__name__", "vault_route_(.+)__count")'
ROUTE_SUM = 'label_replace({__name__=~"vault_route_.+__sum", job="vault"}, "route", "$1", "__name__", "vault_route_(.+)__sum")'


def reads(result):
    """Selector of the reads with this result, by the callers picked in the Caller variable."""
    return f'vault_secret_requests_total{{operation="read", role=~"$role", result="{result}"}}'


def build():
    """Return the dashboard model (uid "vaults")."""
    pid = 0

    def panel(kind, title, x, y, w, h, targets, **kw):
        nonlocal pid
        pid += 1
        p = {"id": pid, "type": kind, "title": title, "datasource": DS,
             "gridPos": {"x": x, "y": y, "w": w, "h": h},
             "targets": [dict(datasource=DS, refId=chr(65 + i), **t) for i, t in enumerate(targets)]}
        p.update(kw)
        return p

    def stat(title, x, expr, unit="none", steps=None, mappings=None, desc="", no_value=None):
        defaults = {"unit": unit, "color": {"mode": "thresholds"},
                    "thresholds": {"mode": "absolute", "steps": steps or [{"color": "green", "value": None}]},
                    "mappings": mappings or []}
        if no_value is not None:
            defaults["noValue"] = no_value
        return panel("stat", title, x, 0, 4, 4, [{"expr": expr, "instant": True, "range": False}], description=desc,
                     fieldConfig={"defaults": defaults, "overrides": []},
                     options={"reduceOptions": {"calcs": ["lastNotNull"], "fields": "", "values": False},
                              "colorMode": "background", "graphMode": "none", "textMode": "value", "orientation": "vertical"})

    def ts(title, x, y, targets, unit="none", desc="", stack=False, w=12, **defaults):
        """A time series of (expr, legend) pairs; defaults are merged into the field defaults."""
        custom = {"lineInterpolation": "linear", "fillOpacity": 30 if stack else 10, "showPoints": "never",
                  "stacking": {"mode": "normal" if stack else "none"}}
        return panel("timeseries", title, x, y, w, 8,
                     [{"expr": expr, "legendFormat": legend, "range": True} for expr, legend in targets], description=desc,
                     fieldConfig={"defaults": {"unit": unit, "custom": custom, **defaults}, "overrides": []},
                     options={"legend": {"displayMode": "list", "placement": "bottom"}, "tooltip": {"mode": "multi", "sort": "desc"}})

    def row(title, y):
        nonlocal pid
        pid += 1
        return {"id": pid, "type": "row", "title": title, "gridPos": {"x": 0, "y": y, "w": 24, "h": 1},
                "collapsed": False, "panels": []}

    unsealed = [{"type": "value", "options": {"0": {"text": "Sealed", "color": "red", "index": 0},
                                              "1": {"text": "Unsealed", "color": "green", "index": 1}}}]
    up = [{"type": "value", "options": {"0": {"text": "Down", "color": "red", "index": 0},
                                        "1": {"text": "Up", "color": "green", "index": 1}}}]
    red_above_zero = [{"color": "green", "value": None}, {"color": "red", "value": 1}]

    panels = [
        stat("Scrape", 0, 'min(up{job="vault"})', mappings=up, desc="Can Prometheus read the metrics through Traefik?",
             steps=[{"color": "red", "value": None}, {"color": "green", "value": 1}]),
        # max: after a restart Vault keeps exporting a stale 0 without the cluster label next to
        # the real series, for up to a day
        stat("Seal status", 4, "min(max by (instance) (vault_core_unsealed))", mappings=unsealed,
             steps=[{"color": "red", "value": None}, {"color": "green", "value": 1}]),
        stat("Uptime", 8, 'time() - max(process_start_time_seconds{job="vault"})', unit="dtdurations"),
        stat("Tokens", 12, "max(vault_token_count)",
             desc="Every Puppet run logs in and gets a token that lives 30 days, so this grows until old ones expire"),
        stat("Leases", 16, "max(vault_expire_num_leases)"),
        stat("Audit log failures", 20,
             "sum(increase(vault_audit_log_request_failure[$__range])) + sum(increase(vault_audit_log_response_failure[$__range]))",
             steps=red_above_zero, no_value="0",
             desc="Failed writes to an audit device. Vault refuses requests when it cannot write to its only device."),
    ]

    panels += [
        row("Requests", 4),
        ts("Requests by route", 0, 5, [(f"sum by (route) (rate({ROUTE_COUNT}[{RATE}:]))", "{{route}}")], "reqps",
           desc="<operation>_<mount>, e.g. read_puppet is a read in the puppet mount", stack=True),
        ts("Responses by status code", 12, 5, [(f"sum by (code) (rate(vault_core_response_status_code{{job=\"vault\"}}[{RATE}]))", "{{code}}")],
           "reqps", stack=True,
           desc="4xx are mostly the paths the hiera_vault backend tries that a host may not read or that do not exist"),
        ts("Latency by route", 0, 13,
           [(f"sum by (route) (rate({ROUTE_SUM}[{RATE}:])) / sum by (route) (rate({ROUTE_COUNT}[{RATE}:]))", "{{route}}")], "ms",
           desc="Mean time Vault spends in the route's backend"),
        ts("Latency of all requests", 12, 13,
           [(f"rate(vault_core_handle_request_sum{{job=\"vault\"}}[{RATE}]) / rate(vault_core_handle_request_count{{job=\"vault\"}}[{RATE}])", "requests"),
            (f"rate(vault_core_handle_login_request_sum{{job=\"vault\"}}[{RATE}]) / rate(vault_core_handle_login_request_count{{job=\"vault\"}}[{RATE}])", "logins")],
           "ms", desc="Mean per request, from the request handler"),

        row("Tokens and secrets", 21),
        ts("Tokens", 0, 22, [("sum(vault_token_count)", "all"), ("sum by (auth_method) (vault_token_count_by_auth)", "{{auth_method}}"),
                             ("sum(vault_expire_num_leases)", "leases")]),
        ts("Tokens created", 12, 22, [(f"sum by (auth_method) (rate(vault_token_creation{{job=\"vault\"}}[{RATE}]))", "{{auth_method}}")],
           "ops", desc="Logins that returned a token"),
        ts("Secrets per mount", 0, 30, [("max by (mount_point) (vault_secret_kv_count)", "{{mount_point}}")],
           desc="Number of kv secrets, only the kv mounts report it"),
        ts("Identity entities", 12, 30, [("max(vault_identity_num_entities)", "entities")]),

        row("Runtime", 38),
        ts("Memory", 0, 39, [("vault_runtime_alloc_bytes", "allocated"), ("vault_runtime_sys_bytes", "from the OS"),
                             ('process_resident_memory_bytes{job="vault"}', "resident")], "bytes"),
        ts("Goroutines", 12, 39, [("vault_runtime_num_goroutines", "goroutines")]),
        ts("CPU", 0, 47, [(f"rate(process_cpu_seconds_total{{job=\"vault\"}}[{RATE}])", "cores")], "none"),
        ts("Audit log failures", 12, 47,
           [(f"rate(vault_audit_log_request_failure[{RATE}])", "request"), (f"rate(vault_audit_log_response_failure[{RATE}])", "response")],
           "ops", desc="Empty until the audit device is enabled"),

        row("Secret reads (from the audit log)", 55),
    ]

    secrets_table = panel(
        "table", "Reads per secret", 0, 56, 14, 12,
        [{"expr": f"sum by (secret) (increase({reads(result)}[$__range]))",
          "format": "table", "instant": True, "range": False} for result in ("ok", "not_found", "denied")],
        description="Reads in the selected time range. not_found includes the paths the hiera_vault backend tries before it finds the "
                    "secret; denied are paths the caller's policy does not cover.",
        fieldConfig={"defaults": {"custom": {"align": "auto"}, "decimals": 0}, "overrides": []},
        options={"showHeader": True, "cellHeight": "sm", "sortBy": [{"displayName": "OK", "desc": True}]},
        transformations=[
            {"id": "merge", "options": {}},
            {"id": "organize", "options": {
                "excludeByName": {"Time": True},
                "renameByName": {"secret": "Secret", "Value #A": "OK", "Value #B": "Not found", "Value #C": "Denied"},
                "indexByName": {"secret": 0, "Value #A": 1, "Value #B": 2, "Value #C": 3}}}])
    panels.append(secrets_table)
    panels += [
        ts("Reads by caller", 14, 56, [(f"sum by (role) (increase({reads('ok')}[{RATE}]))", "{{role}}")], "none",
           stack=True, w=10, desc="Successful reads per AppRole, which is the host that logged in", decimals=0),
        ts("Top secrets", 0, 68, [(f"topk({TOP_SECRETS}, sum by (secret) (increase({reads('ok')}[{RATE}])))", "{{secret}}")],
           "none", desc=f"Successful reads of the {TOP_SECRETS} most read secrets", decimals=0),
        ts("Requests by result", 12, 68, [(f"sum by (result) (increase(vault_secret_requests_total{{role=~\"$role\"}}[{RATE}]))", "{{result}}")],
           "none", stack=True, decimals=0, desc="Reads and lists of the puppet and kv mounts"),
    ]

    role = {"name": "role", "label": "Caller", "type": "query", "datasource": DS, "refresh": 2, "sort": 1,
            "query": {"query": "label_values(vault_secret_requests_total, role)", "refId": "role"},
            "includeAll": True, "allValue": ".*", "multi": True, "current": {"text": "All", "value": "$__all"}}

    return {"uid": "vaults", "title": "Hashicorp Vault", "tags": ["vault"], "timezone": "browser", "schemaVersion": 39,
            "description": "Vault telemetry and, from its audit log, the reads of single secrets",
            "refresh": "1m", "time": {"from": "now-6h", "to": "now"}, "graphTooltip": 1,
            "annotations": {"list": []}, "templating": {"list": [role]}, "panels": panels}
