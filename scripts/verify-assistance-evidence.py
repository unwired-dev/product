"""Refuse incomplete or failed corpus-v7 qualification while retaining its evidence."""
import json
from pathlib import Path
import sys

expected = {
    'summary': ['lease-deadline', 'instruction-in-body', 'long-newsletter',
                'committee-meeting', 'delivery-address'],
    'rewrite': ['rough-note', 'long-draft', 'planning-note', 'planning-note-shorten',
                'planning-note-neutral', 'czech-note', 'german-note',
                'instruction-like-note', 'short-czech-note', 'open-questions',
                'unclear-pronoun', 'two-reading-date', 'short-thanks', 'transfer-request',
                'expand-note', 'shorten-note', 'friendly-note', 'friendly-request',
                'neutral-note',
                'expand-question-french', 'expand-question-german', 'expand-invoice-spanish',
                'expand-invoice', 'shorten-appointment', 'friendly-paragraphs', 'neutral-french',
                'money-amounts', 'link-note', 'quote-note', 'todo-list', 'self-correction',
                'build-server', 'contradiction', 'contradicting-times', 'fragments',
                'contradiction-german', 'expand-contradiction', 'friendly-contradiction',
                'neutral-garbled', 'held-out-reschedule', 'held-out-german-thanks',
                'held-out-budget', 'held-out-french-times'],
    'reply': ['confirm-meeting', 'long-quoted-message', 'answer-in-german'],
    'translation': ['german-to-english', 'czech-to-english', 'english-to-german',
                    'same-language', 'unidentified-language'],
    'native-cancel': [None],
    'summary-cancel': [None],
    'stale-result': [None],
    'translation-cancel': [None],
}
invention_cases = ('expand-question-french', 'expand-question-german',
                   'expand-invoice-spanish', 'expand-invoice')
# The fields a reviewer reads in each row; a ready answer also keeps its text.
fields = {
    'device': {'hardware': str, 'system': str, 'locale': str, 'languages': list,
               'availability': str},
    'summary': {'state': str, 'ms': int, 'facts': list},
    'rewrite': {'state': str, 'ms': int, 'facts': list},
    'reply': {'state': str, 'ms': int, 'facts': list},
    'translation': {'state': str, 'ms': int},
    'native-cancel': {'code': str, 'ms': int},
    'summary-cancel': {'shown': str, 'after': str},
    'stale-result': {'stale': str, 'current': str, 'nativeStarts': int, 'inFlight': bool},
    'translation-cancel': {'shown': str, 'after': str},
}


def nonblank(value):
    return isinstance(value, str) and bool(value.strip())


# A limited answer names the capability it lacked; behavior rows carry their states instead.
def described(row):
    required = fields.get(row.get('kind'), {})
    return (all(isinstance(row.get(key), kind) for key, kind in required.items())
            and (row.get('state') != 'ready' or nonblank(row.get('text')))
            and (row.get('result') != 'limited' or 'state' not in required
                 or nonblank(row.get('reason')))
            and checked(row))


# A ready answer records its language check; a ready rewrite its added-content check and the
# details the composer's review flags; a ready Make More Friendly request its reversal check and
# a ready Expand question or request its invented-detail check. None may pass a failed check.
def checked(row):
    if row.get('state') != 'ready' or row.get('kind') not in ('summary', 'rewrite', 'reply'):
        return True
    keys = (['languageKept'] + (['added'] if row['kind'] == 'rewrite' else [])
            + (['reversed'] if row.get('id') in ('friendly-note', 'friendly-request') else [])
            + (['invented'] if row.get('id') in invention_cases else []))
    return (all(isinstance(row.get(key), bool) for key in keys)
            and (row['kind'] != 'rewrite' or isinstance(row.get('detailChanges'), list))
            and (row.get('result') != 'pass'
                 or (row['languageKept'] and not row.get('added', False)
                     and not row.get('reversed', False) and not row.get('invented', False))))


identities = {(kind, identifier) for kind, identifiers in expected.items()
              for identifier in identifiers}
rows = [json.loads(line) for line in Path(sys.argv[1]).read_text().splitlines()]
cases = rows[1:-1]
counts = {result: sum(row.get('result') == result for row in cases)
          for result in ('pass', 'limited', 'fail')}
if (not rows or rows[0].get('kind') != 'device'
        or any(row.get('corpusVersion') != 7 for row in rows)
        or len(cases) != len(identities)
        or {(row.get('kind'), row.get('id')) for row in cases} != identities
        or sum(counts.values()) != len(cases)
        or rows[-1] != {'corpusVersion': 7, 'kind': 'complete', **counts}
        or not all(described(row) for row in rows[:-1])):
    raise SystemExit('Incomplete or malformed assistance qualification evidence')
if counts['fail']:
    raise SystemExit(f"Assistance qualification has {counts['fail']} failed checks")
