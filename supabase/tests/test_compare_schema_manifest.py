"""Pruebas sintéticas del contrato V2; nunca leen manifiestos reales."""
import copy
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name('compare_schema_manifest.py')
COUNTS = {'tables': 8, 'columns': 75, 'constraints': 56, 'indexes': 16,
          'policies': 9, 'functions': 10, 'triggers': 1}
SECRETS = ('CUERPO_FUNCION_CONFIDENCIAL', 'EXPRESION_RLS_CONFIDENCIAL')


def manifest():
    data = {'format_version': 1}
    for section, count in COUNTS.items():
        rows = []
        for i in range(count):
            row = {'name': f'{section}_{i}', 'definition': f'def_{i}'}
            if section != 'tables':
                row['parent'] = f'table_{i % 8}'
            if section == 'functions':
                row.pop('parent')
                row['arguments'] = 'integer'
                row['definition'] = SECRETS[0]
            if section == 'policies':
                row['using_expr'] = SECRETS[1]
            if section == 'tables':
                row['rls'] = True
            rows.append(row)
        data[section] = rows
    return data


class ComparatorTests(unittest.TestCase):
    def run_case(self, change=None, expected=0, raw=None):
        source = manifest()
        target = copy.deepcopy(source)
        if change:
            change(target)
        with tempfile.TemporaryDirectory() as tmp:
            a = pathlib.Path(tmp) / 'expected.json'
            b = pathlib.Path(tmp) / 'restored.json'
            a.write_text(json.dumps(source), encoding='utf-8')
            b.write_text(raw if raw is not None else json.dumps(target), encoding='utf-8')
            result = subprocess.run([sys.executable, str(SCRIPT), str(a), str(b)],
                                    capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        for secret in SECRETS:
            self.assertNotIn(secret, result.stdout + result.stderr)

    def test_identical(self): self.run_case()
    def test_column_changed(self): self.run_case(lambda x: x['columns'][0].update(data_type='bigint'), 1)
    def test_policy_removed(self): self.run_case(lambda x: x['policies'].pop(), 1)
    def test_function_changed(self): self.run_case(lambda x: x['functions'][0].update(definition='cambio secreto'), 1)
    def test_index_added(self): self.run_case(lambda x: x['indexes'].append({'parent':'table_0','name':'extra','definition':'CREATE INDEX'}), 1)
    def test_duplicate(self): self.run_case(lambda x: x['columns'].append(copy.deepcopy(x['columns'][0])), 2)
    def test_invalid_json(self): self.run_case(expected=2, raw='{mal')
    def test_missing_section(self): self.run_case(lambda x: x.pop('triggers'), 2)
    def test_empty_inventory(self): self.run_case(lambda x: x['tables'].clear(), 1)
    def test_reordered(self): self.run_case(lambda x: [x[k].reverse() for k in COUNTS], 0)
    def test_sensitive_policy_and_function(self):
        self.run_case(lambda x: (x['functions'][0].update(definition='otra funcion'),
                                 x['policies'][0].update(using_expr='otra expresion')), 1)


if __name__ == '__main__': unittest.main()
