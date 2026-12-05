"""Offline unit tests for the optional public NVD metadata collector."""
import importlib.util
from pathlib import Path
import unittest
from datetime import timedelta
from unittest.mock import patch
from contextlib import redirect_stdout
from io import StringIO
import json

path = Path(__file__).resolve().parents[2] / 'skills/software-supply-chain-security/scripts/nvd_daily.py'
spec = importlib.util.spec_from_file_location('nvd_daily', path)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
START = m.parse_time('2026-12-03T00:00:00Z')
END = m.parse_time('2026-12-03T23:59:59Z')


def row(i=1, **kw):
    return {'cve': dict({'id': f'CVE-2026-{i:04d}', 'published': '2026-12-03T01:00:00', 'lastModified': '2026-12-03T02:00:00', 'vulnStatus': 'Analyzed'}, **kw)}


def page(rows, offset=0, total=None, **kw):
    return dict({'startIndex': offset, 'resultsPerPage': len(rows), 'totalResults': len(rows) if total is None else total, 'timestamp': '2026-12-04T00:00:00', 'vulnerabilities': rows}, **kw)


class Collector(unittest.TestCase):
    def run_pages(self, *pages, mode='published'):
        iterator = iter(pages)
        calls = []
        def get(params):
            calls.append(params)
            item = next(iterator)
            if isinstance(item, Exception):
                raise item
            return item
        result = m.collect(mode, START, END, get_page=get, pause=lambda x: None)
        return result, calls

    def test_zero(self):
        result, calls = self.run_pages(page([]))
        self.assertEqual(result['count'], 0)
        self.assertEqual(result['status'], 'complete_traversal')
    def test_multiple_pages(self):
        result, calls = self.run_pages(page([row()], total=3), page([row(2), row(3, vulnStatus='Rejected')], offset=1, total=3))
        self.assertEqual(result['count'], 2)
        self.assertEqual([x['startIndex'] for x in calls], [0, 1])
        # A rejected record is not a new CVE and is reported apart from the valid ones.
        self.assertEqual(result['rejected_count'], 1)
        self.assertEqual([r['id'] for r in result['records']], ['CVE-2026-0001', 'CVE-2026-0002'])
    def test_modified(self):
        result, calls = self.run_pages(page([row(published='2025-01-01T00:00:00')]), mode='modified')
        self.assertIn('lastModStartDate', calls[0])
        self.assertEqual(result['count'], 1)
    def test_duplicate(self):
        result, calls = self.run_pages(page([row()], total=2), page([row()], offset=1, total=2))
        self.assertEqual(result['anomalies']['duplicate_ids'], 1)
        self.assertEqual(result['count'], 1)
    def test_total_changes(self):
        result, calls = self.run_pages(page([row()], total=2), page([row(2)], offset=1, total=3), page([row(3)], offset=2, total=3))
        self.assertEqual(result['anomalies']['total_changed'], 1)
        self.assertEqual(result['count'], 3)
    def test_empty_early(self):
        with self.assertRaises(ValueError): self.run_pages(page([], total=1))
    def test_wrong_offset(self):
        with self.assertRaises(ValueError): self.run_pages(page([row()], offset=1, total=2))
    def test_length_mismatch(self):
        with self.assertRaises(ValueError): self.run_pages(page([row()], resultsPerPage=2))
    def test_bad_time(self):
        result, calls = self.run_pages(page([row(published='2024-01-01T00:00:00')]))
        self.assertEqual(result['anomalies']['outside_interval'], 1)
        self.assertEqual(result['count'], 0)
    def test_network_failure(self):
        with self.assertRaises(TimeoutError): self.run_pages(page([row()], total=2), TimeoutError())
    def test_bad_id(self):
        with self.assertRaises(ValueError): self.run_pages(page([row(id='not a CVE')]))
    def test_untrusted_description_omitted(self):
        result, _ = self.run_pages(page([row(descriptions=[{'value':'untrusted text'}], vulnStatus='unexpected')]))
        self.assertNotIn('untrusted text', json.dumps(result))
        self.assertEqual(result['records'][0]['nvd_status'], 'unknown')
    def test_naive_input(self):
        with self.assertRaises(ValueError): m.parse_time('2026-12-03T00:00:00')
    def test_submillisecond_input(self):
        with self.assertRaises(ValueError): m.parse_time('2026-12-03T00:00:00.000001Z')
    def test_interval_cap(self):
        with self.assertRaises(ValueError): m.collect('published', START, START+timedelta(days=3), get_page=lambda _: self.fail('unexpected fetch'))
    def test_redirect_denied(self):
        self.assertIsNone(m.NoRedirect().redirect_request(None, None, 302, '', {}, 'https://example.com'))
    def test_page_cap(self):
        with patch.object(m,'MAX_PAGES',1):
            with self.assertRaises(ValueError): self.run_pages(page([row()], total=2))
    def test_cli_partial_is_nonzero(self):
        with patch.object(m, 'collect', side_effect=TimeoutError('untrusted remote text')):
            with redirect_stdout(StringIO()) as output:
                rc=m.main(['--live','--mode','published','--start','2025-01-01T00:00:00Z','--end','2025-01-01T01:00:00Z'])
        self.assertEqual(rc,1)
        self.assertEqual(json.loads(output.getvalue())['status'],'unavailable_or_partial')
        self.assertNotIn('untrusted remote text',output.getvalue())

if __name__ == '__main__': unittest.main()
