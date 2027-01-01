#!/usr/bin/env python3
"""Compare two PostgreSQL schema manifests; fail closed and keep definitions private."""
import argparse
import hashlib
import json
import pathlib
import sys
from collections import Counter

SECTIONS = ('tables', 'columns', 'constraints', 'indexes', 'policies', 'functions', 'triggers')
BASELINE = {'tables': 8, 'columns': 75, 'constraints': 56, 'indexes': 16,
            'policies': 9, 'functions': 10, 'triggers': 1}
KEYS = {
    'tables': ('name',),
    'columns': ('parent', 'name'),
    'constraints': ('parent', 'name'),
    'indexes': ('parent', 'name'),
    'policies': ('parent', 'name'),
    'functions': ('name', 'arguments'),
    'triggers': ('parent', 'name'),
}


def canonical(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':'))


def digest(value):
    return hashlib.sha256(canonical(value).encode('utf-8')).hexdigest()[:16]


def load(path, label):
    raw = pathlib.Path(path).read_bytes()
    data = json.loads(raw)
    if not isinstance(data, dict) or data.get('format_version') != 1:
        raise ValueError(f'{label}: invalid format_version')
    if set(data) != set(SECTIONS) | {'format_version'}:
        raise ValueError(f'{label}: missing or unexpected sections')
    for section in SECTIONS:
        values = data[section]
        if not isinstance(values, list) or not all(isinstance(v, dict) for v in values):
            raise ValueError(f'{label}: invalid section {section}')
        seen = set()
        for entry in values:
            if not all(isinstance(entry.get(k), str) and (entry[k] or (section == 'functions' and k == 'arguments')) for k in KEYS[section]):
                raise ValueError(f'{label}: invalid object identity in {section}')
            key = tuple(entry[k] for k in KEYS[section])
            if key in seen:
                raise ValueError(f'{label}: duplicate object identity in {section}')
            seen.add(key)
    return data, hashlib.sha256(raw).hexdigest()


def compare(expected, restored):
    differences = []
    for section in SECTIONS:
        keys = KEYS[section]
        left = {tuple(e[k] for k in keys): e for e in expected[section]}
        right = {tuple(e[k] for k in keys): e for e in restored[section]}
        for identity in sorted(left.keys() | right.keys()):
            if identity not in right:
                kind = 'missing'
            elif identity not in left:
                kind = 'unexpected'
            elif left[identity] != right[identity]:
                kind = 'modified'
            else:
                continue
            differences.append((section, kind, digest(identity)))
    return differences


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('expected')
    parser.add_argument('restored')
    args = parser.parse_args()
    expected, expected_sha = load(args.expected, 'expected')
    restored, restored_sha = load(args.restored, 'restored')
    print('Expected SHA256:', expected_sha)
    print('Restored SHA256:', restored_sha)
    for section in SECTIONS:
        print(f'{section}: expected={len(expected[section])} restored={len(restored[section])}')
        if len(expected[section]) != BASELINE[section]:
            print(f'FAIL: unapproved baseline inventory in {section}', file=sys.stderr)
            return 2
    if not all(x.get('rls') is True for x in expected['tables']):
        print('FAIL: baseline has tables without RLS', file=sys.stderr)
        return 2
    differences = compare(expected, restored)
    if differences:
        print(f'FAIL: {len(differences)} schema differences')
        for section, kind, key_hash in differences[:100]:
            print(f'{section}: {kind}, object-id-sha256-prefix={key_hash}')
        return 1
    print('PASS: schema manifests match by object identity and definition')
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError, ValueError, TypeError, json.JSONDecodeError) as exc:
        print('ERROR: invalid or unreadable manifest', file=sys.stderr)
        sys.exit(2)
