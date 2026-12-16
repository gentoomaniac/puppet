#!/usr/bin/env python3
"""Back up and publish the Grafana dashboards and alert rules of grafana.srv.gentoomaniac.net.

  export               save every dashboard to dashboards/<uid>.json (the backup in this repo)
  build NAME           write dashboards/<uid>.json of a dashboard built in code (backups, dns-zones, pixel, truenas, vault)
  push FILE...         create or overwrite dashboards from saved JSON files
  export-alerts        save every alert rule group to alerts/<folder>/<group>.json
  push-alerts FILE...  replace alert rule groups with saved JSON files (rules missing from a file are deleted)

The token is a Grafana service-account token (Editor) from $GRAFANA_TOKEN or ~/.grafana_sa.
"""

import argparse
import json
import os
import pathlib
import sys
import urllib.parse
import urllib.request

import backups_dashboard
import dns_dashboard
import pixel_dashboard
import truenas_dashboard
import vault_dashboard

GRAFANA_URL = os.environ.get('GRAFANA_URL', 'https://grafana.srv.gentoomaniac.net')
DASHBOARD_DIR = pathlib.Path(__file__).resolve().parent / 'dashboards'
# instance-specific fields that change on every save; left out so diffs show real changes
VOLATILE_FIELDS = ('id', 'version', 'iteration')
ALERT_DIR = pathlib.Path(__file__).resolve().parent / 'alerts'
# set by Grafana per rule; left out like VOLATILE_FIELDS
VOLATILE_RULE_FIELDS = ('id', 'orgID', 'updated', 'provenance')
BUILT_DASHBOARDS = {'backups': backups_dashboard, 'dns-zones': dns_dashboard, 'pixel': pixel_dashboard,
                    'truenas': truenas_dashboard, 'vault': vault_dashboard}


def token():
    if os.environ.get('GRAFANA_TOKEN'):
        return os.environ['GRAFANA_TOKEN']
    return pathlib.Path('~/.grafana_sa').expanduser().read_text().strip()


def api(path, body=None, method=None):
    # X-Disable-Provenance: rules written through the API stay editable in the Grafana UI
    request = urllib.request.Request(
        GRAFANA_URL + path,
        data=None if body is None else json.dumps(body).encode(),
        headers={'Authorization': f'Bearer {token()}', 'Content-Type': 'application/json',
                 'X-Disable-Provenance': 'true'},
        method=method or ('GET' if body is None else 'POST'))
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def save(dashboard):
    for field in VOLATILE_FIELDS:
        dashboard.pop(field, None)
    path = DASHBOARD_DIR / f"{dashboard['uid']}.json"
    path.write_text(json.dumps(dashboard, indent=2, sort_keys=True) + '\n')
    return path


def export(_args):
    DASHBOARD_DIR.mkdir(exist_ok=True)
    query = urllib.parse.urlencode({'type': 'dash-db', 'limit': 5000})
    for hit in api(f'/api/search?{query}'):
        path = save(api(f"/api/dashboards/uid/{hit['uid']}")['dashboard'])
        print(f"{hit['title']}: {path.relative_to(DASHBOARD_DIR.parent)}")


def build(args):
    print(save(BUILT_DASHBOARDS[args.name].build()).relative_to(DASHBOARD_DIR.parent))


def push(args):
    for file in args.files:
        dashboard = json.loads(pathlib.Path(file).read_text())
        result = api('/api/dashboards/db', {'dashboard': dashboard, 'overwrite': True,
                                            'message': f'pushed from {pathlib.Path(file).name}'})
        print(f"{dashboard['title']}: {GRAFANA_URL}{result['url']} (version {result['version']})")


def group_path(group):
    return f"/api/v1/provisioning/folder/{group['folderUid']}/rule-groups/{urllib.parse.quote(group['title'], safe='')}"


def export_alerts(_args):
    folders = {folder['uid']: folder['title'] for folder in api('/api/folders')}
    groups = sorted({(rule['folderUID'], rule['ruleGroup']) for rule in api('/api/v1/provisioning/alert-rules')})
    for folder_uid, title in groups:
        group = api(group_path({'folderUid': folder_uid, 'title': title}))
        for rule in group['rules']:
            for field in VOLATILE_RULE_FIELDS:
                rule.pop(field, None)
        group['rules'].sort(key=lambda rule: rule['title'])
        path = ALERT_DIR / folders.get(folder_uid, folder_uid) / f'{title}.json'
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(group, indent=2, sort_keys=True) + '\n')
        print(f"{len(group['rules'])} rules: {path.relative_to(ALERT_DIR.parent)}")


def push_alerts(args):
    for file in args.files:
        group = json.loads(pathlib.Path(file).read_text())
        result = api(group_path(group), group, method='PUT')
        print(f"{group['title']}: {len(result['rules'])} rules, every {result['interval']}s")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(required=True)
    commands.add_parser('export', help='save every dashboard as JSON').set_defaults(run=export)
    build_parser = commands.add_parser('build', help='write the JSON of a dashboard built in code')
    build_parser.add_argument('name', choices=BUILT_DASHBOARDS)
    build_parser.set_defaults(run=build)
    push_parser = commands.add_parser('push', help='create or overwrite dashboards from JSON files')
    push_parser.add_argument('files', nargs='+')
    push_parser.set_defaults(run=push)
    commands.add_parser('export-alerts', help='save every alert rule group as JSON').set_defaults(run=export_alerts)
    push_alerts_parser = commands.add_parser('push-alerts', help='replace alert rule groups from JSON files')
    push_alerts_parser.add_argument('files', nargs='+')
    push_alerts_parser.set_defaults(run=push_alerts)
    args = parser.parse_args()
    args.run(args)


if __name__ == '__main__':
    sys.exit(main())
