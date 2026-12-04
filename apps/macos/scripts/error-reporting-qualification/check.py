"""Evidence checks for scenario.zsh. python3 check.py <command> <file>...; exits 1 on failure.

summary <state.json>       prints consent, queue and collector files; requires a successful Keychain read
clean <state.json>         no raw crash report, native report or queued projection
off <state.json>           consent is off
queued <state.json>        consent is on and a report is queued
forward <requests.jsonl>   captures carry exactly the field table's native-crash fields
cancelled <requests.jsonl> prints how many held captures closed before the 10 s request timeout
scan <requests.jsonl> <requests.log>  no injected value in any request, even an interrupted one;
                                      none blocked
"""

import json
import sys

SENSITIVE = [
    'alex@example.invalid',
    'CAF4qualification',
    '/Users/alex',
    'mail.example.invalid',
    'boathouse',
    's3cr3t',
]


def require(condition, message):
    if not condition:
        sys.exit(message)


def state(path):
    value = json.load(open(path))
    if value.get('keychainStatus') != 0:
        sys.exit(f'Keychain read failed: {value.get("keychainStatus")}')
    return value, json.loads(value.get('document') or '{}')


def requests(path):
    return [json.loads(line) for line in open(path) if line.strip()]


def captures(path):
    return [
        json.loads(entry['body'])
        for entry in requests(path)
        if entry.get('url') == '/api/error-reporting/capture'
    ]


def raw(value):
    return [f for f in value['errorReportingFiles'] if '/Reports/' in f or '/envelopes/' in f]


def forward(path):
    bodies = captures(path)
    reports = [report for body in bodies for report in body['reports']]
    for body in bodies:
        require(
            set(body) == {'credential', 'generation', 'installationId', 'metadata', 'reports'},
            f'capture fields {sorted(body)}',
        )
        require(
            set(body['metadata'])
            == {'appNamespace', 'platform', 'appVersion', 'build', 'osVersion', 'channel'},
            f'metadata fields {sorted(body["metadata"])}',
        )
        require(body['metadata']['appNamespace'] == 'dev.unwired.mail', 'app namespace')
    for report in reports:
        require(
            set(report) == {'breadcrumbs', 'causes', 'code', 'createdAt', 'frames', 'id', 'name'},
            f'report fields {sorted(report)}',
        )
        require(report['breadcrumbs'] == [] and report['causes'] == [], 'breadcrumbs or causes')
        for frame in report['frames']:
            require(
                set(frame) == {'address', 'imageAddress', 'imageUuid', 'kind'}
                and frame['kind'] == 'native',
                f'frame {frame}',
            )
    require(
        any(r['code'] == 'native-crash' and r['name'] == 'NSInvalidArgumentException' for r in reports),
        'no native crash report',
    )


def scan(path, log):
    text = open(log).read()
    require(' blocked' not in text, f'a request outside the receiver:\n{text}')
    for entry in requests(path):
        text += json.dumps(entry)
        if entry.get('body'):
            text += json.dumps(json.loads(entry['body']), ensure_ascii=False)
        text += entry.get('partial', '').replace('\\/', '/')
    for value in SENSITIVE:
        require(value not in text, f'a request carried {value}')


command, *files = sys.argv[1:]
if command == 'summary':
    value, document = state(files[0])
    print(json.dumps({
        'enabled': value.get('enabled'),
        'generation': value.get('generation'),
        'native': len(value.get('native', [])),
        'queue': len(document.get('queue', [])),
        'files': value['errorReportingFiles'],
    }))
elif command == 'clean':
    value, document = state(files[0])
    sys.exit(1 if raw(value) or value.get('native') or document.get('queue') else 0)
elif command == 'off':
    sys.exit(0 if state(files[0])[0].get('enabled') is False else 1)
elif command == 'queued':
    value, document = state(files[0])
    sys.exit(0 if value.get('enabled') and (value.get('native') or document.get('queue')) else 1)
elif command == 'forward':
    forward(files[0])
elif command == 'cancelled':
    print(sum(
        1 for entry in requests(files[0])
        if entry.get('closed') == '/api/error-reporting/capture' and entry['heldMs'] < 9_000
    ))
elif command == 'scan':
    scan(*files)
else:
    sys.exit(f'unknown command {command}')
