#!/usr/bin/env python3
"""Back up and publish the Grafana dashboards of grafana.srv.gentoomaniac.net.

  export          save every dashboard to dashboards/<uid>.json (the backup in this repo)
  build NAME      write dashboards/<uid>.json of a dashboard built in code (backups, dns-zones, truenas)
  push FILE...    create or overwrite dashboards from saved JSON files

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
import truenas_dashboard

GRAFANA_URL = os.environ.get('GRAFANA_URL', 'https://grafana.srv.gentoomaniac.net')
DASHBOARD_DIR = pathlib.Path(__file__).resolve().parent / 'dashboards'
# instance-specific fields that change on every save; left out so diffs show real changes
VOLATILE_FIELDS = ('id', 'version', 'iteration')
BUILT_DASHBOARDS = {'backups': backups_dashboard, 'dns-zones': dns_dashboard, 'truenas': truenas_dashboard}


def token():
    if os.environ.get('GRAFANA_TOKEN'):
        return os.environ['GRAFANA_TOKEN']
    return pathlib.Path('~/.grafana_sa').expanduser().read_text().strip()


def api(path, body=None):
    request = urllib.request.Request(
        GRAFANA_URL + path,
        data=None if body is None else json.dumps(body).encode(),
        headers={'Authorization': f'Bearer {token()}', 'Content-Type': 'application/json'},
        method='GET' if body is None else 'POST')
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
    args = parser.parse_args()
    args.run(args)


if __name__ == '__main__':
    sys.exit(main())
