#!/usr/bin/env python3
"""Optional public NVD metadata query. No inventory, credentials, or persistent state.
Only run with approved network access. No guarantee of an atomic feed snapshot.
"""
import argparse
from datetime import datetime, timedelta, timezone
import json
import re
import sys
import time
from urllib.parse import urlencode
from urllib.request import HTTPRedirectHandler, Request, build_opener

URL = 'https://services.nvd.nist.gov/rest/json/cves/2.0'
MAX_BYTES = 16 * 1024 * 1024
PAGE_SIZE = 2000
MAX_PAGES = 20
# Fixed vocabulary; any other value reported by the feed collapses to 'unknown'.
STATUSES = ('Received', 'Awaiting Analysis', 'Undergoing Analysis', 'Analyzed', 'Modified', 'Deferred', 'Rejected', 'Not Scheduled', 'Modified After Enrichment')


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def parse_time(value):
    result = datetime.fromisoformat(value.replace('Z', '+00:00'))
    if result.tzinfo is None or result.utcoffset() is None:
        raise ValueError('explicit UTC offset required')
    if result.microsecond % 1000:
        raise ValueError('input precision must be milliseconds or coarser')
    return result.astimezone(timezone.utc)


def record_time(value):
    # NVD response timestamps can omit the offset; the API documents UTC.
    if not isinstance(value, str):
        raise ValueError('invalid record timestamp')
    result = datetime.fromisoformat(value.replace('Z', '+00:00'))
    if result.tzinfo is None:
        result = result.replace(tzinfo=timezone.utc)
    return result.astimezone(timezone.utc)


def fmt(value):
    return value.isoformat(timespec='milliseconds')


def fetch(params):
    req = Request(URL + '?' + urlencode(params), headers={'Accept': 'application/json', 'User-Agent': 'agent-security-nvd-metadata/4.0'})
    with build_opener(NoRedirect()).open(req, timeout=15) as response:
        raw = response.read(MAX_BYTES + 1)
    if len(raw) > MAX_BYTES:
        raise ValueError('response exceeds byte limit')
    return json.loads(raw)


def collect(mode, start, end, get_page=fetch, pause=time.sleep):
    if mode not in {'published', 'modified'} or not timedelta(0) < end-start <= timedelta(days=2):
        raise ValueError('invalid mode or interval; maximum 48 hours')
    prefix = 'pub' if mode == 'published' else 'lastMod'
    field = 'published' if mode == 'published' else 'lastModified'
    offset, expected, seen, rejected, pages, timestamps = 0, None, {}, {}, 0, []
    # Boundary artifacts are reported, not fatal: an otherwise valid traversal survives them.
    anomalies = {'outside_interval': 0, 'duplicate_ids': 0, 'total_changed': 0}
    while True:
        if pages >= MAX_PAGES:
            raise ValueError('page limit reached; query a shorter interval')
        if pages:
            pause(6.1)
        params = {prefix+'StartDate': fmt(start), prefix+'EndDate': fmt(end), 'startIndex': offset, 'resultsPerPage': PAGE_SIZE}
        page = get_page(params)
        pages += 1
        total, index, size = (page[key] for key in ('totalResults', 'startIndex', 'resultsPerPage'))
        if any(type(x) is not int or x < 0 for x in (total, index, size)) or index != offset or size > PAGE_SIZE:
            raise ValueError('invalid pagination metadata')
        if expected is not None and total != expected:
            anomalies['total_changed'] += 1
        expected = total
        rows = page['vulnerabilities']
        if not isinstance(rows, list) or len(rows) != size:
            raise ValueError('inconsistent page length')
        if offset+len(rows) > total:
            # The reported total shrank below the cursor; end the traversal at the page end.
            anomalies['total_changed'] += 1
            total = offset+len(rows)
        timestamps.append(fmt(record_time(page['timestamp'])))
        for item in rows:
            cve = item['cve']
            cve_id = cve['id']
            if not isinstance(cve_id, str) or not re.fullmatch(r'CVE-[0-9]{4}-[0-9]{4,}', cve_id):
                raise ValueError('invalid CVE identifier')
            if cve_id in seen or cve_id in rejected:
                anomalies['duplicate_ids'] += 1
                continue
            status = cve.get('vulnStatus', 'unknown')
            # Keep arbitrary external strings out of the result; use a fixed vocabulary.
            if status not in STATUSES:
                status = 'unknown'
            record = {'id': cve_id, 'published': fmt(record_time(cve['published'])), 'modified': fmt(record_time(cve['lastModified'])), 'nvd_status': status}
            if not start <= record_time(cve[field]) <= end:
                anomalies['outside_interval'] += 1
                continue
            # A rejected record is not a new CVE; keep it out of the valid count.
            if status == 'Rejected':
                rejected[cve_id] = record
            else:
                seen[cve_id] = record
        offset += len(rows)
        if offset >= total:
            break
        if not rows:
            raise ValueError('empty page before end')
    return {'status': 'complete_traversal', 'source': URL, 'mode': mode, 'start_utc': fmt(start), 'end_utc': fmt(end), 'page_timestamps_utc': timestamps, 'pages': pages, 'count': len(seen), 'records': [seen[key] for key in sorted(seen)], 'rejected_count': len(rejected), 'rejected_records': [rejected[key] for key in sorted(rejected)], 'anomalies': anomalies, 'limitations': 'NVD metadata only; not an atomic snapshot, canonical CVE publication list, exploitation feed or project applicability assessment. Most records carry no NVD enrichment (CPE, CVSS, CWE) under the enrichment policy effective 2026-04-15. Rejected records are reported separately and are not new CVEs; reported anomalies are traversal boundary artifacts and need reconciliation.'}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--live', action='store_true', required=True, help='explicitly authorize public HTTPS query; host permission still required')
    parser.add_argument('--mode', choices=['published', 'modified'], required=True)
    parser.add_argument('--start', required=True)
    parser.add_argument('--end', required=True)
    args = parser.parse_args(argv)
    try:
        start, end = parse_time(args.start), parse_time(args.end)
        if end > datetime.now(timezone.utc):
            raise ValueError('end is in the future')
        result = collect(args.mode, start, end)
        result['retrieved_at_utc'] = fmt(datetime.now(timezone.utc))
        print(json.dumps(result, indent=2))
        return 0
    except Exception as exc:
        # Never echo remote text, arbitrary exception content, secrets or partial data.
        print(json.dumps({'status': 'unavailable_or_partial', 'source': URL, 'error_type': type(exc).__name__, 'instruction': 'Do not interpret as zero matches. Verify interval, connectivity and API policy; use an approved alternative or reconcile later.'}))
        return 1


if __name__ == '__main__':
    sys.exit(main())
