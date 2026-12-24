#!/usr/bin/env python3
"""Exercise the bucket listing in tools/hotel-files.py without the network."""
import datetime
import hashlib
import importlib.util
import io
import json
import os
import pathlib
import unittest
import urllib.parse
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('hotel_files', ROOT / 'tools' / 'hotel-files.py')
tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tool)

NO_CREDENTIALS = {name: '' for name in ('R2_ACCESS_KEY_ID', 'R2_SECRET_ACCESS_KEY', 'CLOUDFLARE_API_TOKEN', 'CLOUDFLARE_API_TOKEN_FILE')}
R2_KEYS = {**NO_CREDENTIALS, 'R2_ACCESS_KEY_ID': 'key-id', 'R2_SECRET_ACCESS_KEY': 'key-secret'}


def page(objects, next_token=None):
    contents = ''.join(f'<Contents><Key>{key}</Key><LastModified>{modified}</LastModified><ETag>&quot;{etag}&quot;</ETag>'
                       f'<Size>{size}</Size></Contents>' for key, size, etag, modified in objects)
    more = f'<NextContinuationToken>{next_token}</NextContinuationToken>' if next_token else ''
    return (f'<?xml version="1.0" encoding="UTF-8"?><ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
            f'<Name>plusemu-assets</Name>{contents}<IsTruncated>{"true" if next_token else "false"}</IsTruncated>{more}'
            f'</ListBucketResult>').encode()


class HotelFilesListingTest(unittest.TestCase):
    def test_the_signature_matches_the_aws_list_objects_example(self):
        query, headers = tool.sign('examplebucket.s3.amazonaws.com', '/', {'max-keys': 2, 'prefix': 'J'},
                                   'AKIAIOSFODNN7EXAMPLE', 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
                                   datetime.datetime(2013, 5, 24, tzinfo=datetime.timezone.utc), region='us-east-1')
        self.assertEqual(query, 'max-keys=2&prefix=J')
        self.assertEqual(headers['authorization'],
                         'AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, '
                         'SignedHeaders=host;x-amz-content-sha256;x-amz-date, '
                         'Signature=34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7')

    def test_the_listing_follows_every_page(self):
        pages = [page([('assets/figure/Hair_F_Bob.hab', 15040, 'b8e5', '2026-10-09T12:43:11.394Z')], next_token='next+/=page'),
                 page([('gamedata/FigureMap.json', 99, 'c0ff-2', '2026-11-21T20:29:10.951Z')])]
        requests = []

        def urlopen(request, timeout=None):
            requests.append(request)
            return io.BytesIO(pages[len(requests) - 1])

        with mock.patch.dict(os.environ, R2_KEYS), mock.patch.object(tool.urllib.request, 'urlopen', urlopen):
            objects = tool.list_bucket()

        self.assertEqual(objects, [
            {'key': 'assets/figure/Hair_F_Bob.hab', 'size': 15040, 'etag': '"b8e5"', 'last_modified': '2026-10-09T12:43:11.394Z'},
            {'key': 'gamedata/FigureMap.json', 'size': 99, 'etag': '"c0ff-2"', 'last_modified': '2026-11-21T20:29:10.951Z'},
        ])
        self.assertEqual(len(requests), 2)
        first, second = (urllib.parse.urlsplit(r.full_url) for r in requests)
        self.assertEqual(first.netloc, f'{tool.ACCOUNT}.r2.cloudflarestorage.com')
        self.assertEqual(first.path, f'/{tool.BUCKET}')
        self.assertNotIn('continuation-token', urllib.parse.parse_qs(first.query))
        self.assertEqual(urllib.parse.parse_qs(second.query)['continuation-token'], ['next+/=page'])

    def test_the_secret_is_never_sent(self):
        requests = []

        def urlopen(request, timeout=None):
            requests.append(request)
            return io.BytesIO(page([]))

        with mock.patch.dict(os.environ, R2_KEYS), mock.patch.object(tool.urllib.request, 'urlopen', urlopen):
            tool.list_bucket()

        sent = requests[0].full_url + ''.join(f'{k}: {v}' for k, v in requests[0].header_items())
        self.assertIn('Credential=key-id/', sent)
        self.assertNotIn('key-secret', sent)

    def test_a_truncated_page_without_a_next_token_stops_the_run(self):
        broken = page([('gamedata/FigureMap.json', 99, 'c0ff', '2026-11-21T20:29:10.951Z')]).replace(
            b'<IsTruncated>false</IsTruncated>', b'<IsTruncated>true</IsTruncated>')
        with mock.patch.dict(os.environ, R2_KEYS), \
                mock.patch.object(tool.urllib.request, 'urlopen', lambda request, timeout=None: io.BytesIO(broken)), \
                self.assertRaises(SystemExit):
            tool.list_bucket()

    def test_without_credentials_the_error_names_the_secrets(self):
        with mock.patch.dict(os.environ, NO_CREDENTIALS), self.assertRaises(SystemExit) as stop:
            tool.list_bucket()
        self.assertIn('R2_ACCESS_KEY_ID', str(stop.exception.code))
        self.assertIn('R2_SECRET_ACCESS_KEY', str(stop.exception.code))

    def test_a_cloudflare_api_token_becomes_r2_keys(self):
        verify = json.dumps({'success': True, 'result': {'id': 'token-id', 'status': 'active'}}).encode()
        with mock.patch.dict(os.environ, {**NO_CREDENTIALS, 'CLOUDFLARE_API_TOKEN': 'token-value'}), \
                mock.patch.object(tool.urllib.request, 'urlopen', lambda request, timeout=None: io.BytesIO(verify)):
            key_id, secret = tool.credentials()
        self.assertEqual(key_id, 'token-id')
        self.assertEqual(secret, hashlib.sha256(b'token-value').hexdigest())


class HotelFilesNamesTest(unittest.TestCase):
    def test_names_that_windows_cannot_store_stay_out_of_the_pack(self):
        for name in ('looklike2\t.png', 'a?.png', 'a:b.png', 'a\\b.png', 'folder./a.png', 'a.png ', 'con.png', 'LPT1'):
            self.assertFalse(tool.wanted('c_images/Quests/' + name), name)

    def test_ordinary_names_stay_in_the_pack(self):
        for name in ('looklike2.png', 'a b.png', 'a..b.png', 'console.png', "it's (1) & more+.png"):
            self.assertTrue(tool.wanted('c_images/Quests/' + name), name)


if __name__ == '__main__':
    unittest.main()
