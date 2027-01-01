#!/usr/bin/env python3
"""Compare canonical PostgreSQL object manifests. Exit nonzero on any difference."""
import argparse, hashlib, json, pathlib, sys

def load(path):
    raw = pathlib.Path(path).read_bytes()
    obj = json.loads(raw)
    required = {'tables','columns','constraints','indexes','policies','functions','triggers'}
    if not isinstance(obj, dict) or obj.get('format_version') != 1 or not required.issubset(obj):
        raise ValueError('Invalid manifest format')
    return obj, hashlib.sha256(raw).hexdigest()

def canon(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':'))

def compare(a,b):
    diffs=[]
    for section in ('tables','columns','constraints','indexes','policies','functions','triggers'):
        aa={canon(x) for x in a[section]}; bb={canon(x) for x in b[section]}
        for x in sorted(aa-bb): diffs.append(f'{section}: missing in restored: {x}')
        for x in sorted(bb-aa): diffs.append(f'{section}: unexpected in restored: {x}')
    return diffs

def main():
    p=argparse.ArgumentParser()
    p.add_argument('expected'); p.add_argument('restored')
    args=p.parse_args()
    expected,h1=load(args.expected); restored,h2=load(args.restored)
    print('Expected SHA256:',h1,'Restored SHA256:',h2)
    counts={k:len(expected[k]) for k in ('tables','columns','constraints','indexes','policies','functions','triggers')}
    print('Expected counts:',counts)
    if counts['tables']!=8 or counts['functions']!=10 or counts['policies']!=9:
        print('FAIL: source inventory differs from expected baseline',file=sys.stderr); return 2
    diffs=compare(expected,restored)
    if diffs:
        print(f'FAIL: {len(diffs)} differences')
        for d in diffs[:100]: print('Difference SHA256:', hashlib.sha256(d.encode()).hexdigest(), 'section:', d.split(':',1)[0])
        return 1
    print('PASS: all compared object definitions match')
    return 0
if __name__=='__main__':
    try: sys.exit(main())
    except (ValueError, OSError, json.JSONDecodeError) as e:
        print('ERROR:',e,file=sys.stderr); sys.exit(2)
