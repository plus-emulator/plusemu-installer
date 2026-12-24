#!/usr/bin/env python3
"""Build the hotel files pack (hotel-files.tar.gz + SHA256SUMS) from the plusemu-assets bucket.

The pack holds every file the installed client can load from /hotel-files/: furniture, clothing,
effects and pets (.hab), catalogue and badge images, gamedata texts, sounds and icons. It leaves out
the client build itself (shipped by the Volt release), the CMS screenshots, the .nitro copies of the
libraries (the client loads .hab) and stray editor files.

    python3 tools/hotel-files.py build --out dist      # list, download and pack
    python3 tools/hotel-files.py list objects.json      # only the bucket listing
    python3 tools/hotel-files.py check                  # compare the bucket with the published pack

Listing the bucket needs R2 keys that may read it: R2_ACCESS_KEY_ID and R2_SECRET_ACCESS_KEY (an
R2 API token with "Object Read only" on this bucket), or a Cloudflare API token with R2 read access in
CLOUDFLARE_API_TOKEN (or in the file named by CLOUDFLARE_API_TOKEN_FILE). Downloads use the public
CDN and need no keys.
"""
import argparse
import concurrent.futures
import datetime
import gzip
import hashlib
import hmac
import io
import json
import os
import pathlib
import posixpath
import re
import sys
import tarfile
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ElementTree

ACCOUNT = '3fdff0e3dfbd383625477d7bfd7e5b7d'
BUCKET = 'plusemu-assets'
S3_HOST = f'{ACCOUNT}.r2.cloudflarestorage.com'
CDN = 'https://assets.plusemu.dev/'
PUBLISHED = 'https://github.com/plus-emulator/plusemu-installer/releases/download/hotel-files/'
PACK = 'hotel-files.tar.gz'

# What the pack keeps, as path rules. Every key must match an include and no exclude.
INCLUDE_PREFIXES = ('assets/', 'c_images/', 'gamedata/', 'images/', 'sounds/', 'habbicons/')
EXCLUDE_SUFFIXES = ('.nitro', '.pdn', '.rar', '.zip', '.sql')
EXCLUDE_NAMES = ('Thumbs.db', 'desktop.ini')
# Windows cannot store these names, and one of them makes the whole unpack fail there.
WINDOWS_REFUSES = re.compile(r'[\x00-\x1f<>:"\\|?*]|[. ](/|$)|(^|/)(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|/|$)', re.IGNORECASE)


def wanted(key):
    if not key.startswith(INCLUDE_PREFIXES):
        return False
    # Files directly under assets/ are the client's own hashed bundles, not hotel files.
    if key.startswith('assets/') and key.count('/') == 1:
        return False
    if WINDOWS_REFUSES.search(key):
        return False
    name = posixpath.basename(key)
    return not key.endswith(EXCLUDE_SUFFIXES) and name not in EXCLUDE_NAMES


def credentials():
    """R2 keys (key id, secret) from R2_ACCESS_KEY_ID and R2_SECRET_ACCESS_KEY, or made from a Cloudflare API token."""
    key_id, secret = os.environ.get('R2_ACCESS_KEY_ID'), os.environ.get('R2_SECRET_ACCESS_KEY')
    if key_id and secret:
        return key_id, secret
    token = os.environ.get('CLOUDFLARE_API_TOKEN')
    if not token and os.environ.get('CLOUDFLARE_API_TOKEN_FILE'):
        token = pathlib.Path(os.environ['CLOUDFLARE_API_TOKEN_FILE']).read_text().strip()
    if not token:
        sys.exit('Set R2_ACCESS_KEY_ID and R2_SECRET_ACCESS_KEY (or CLOUDFLARE_API_TOKEN) to list the bucket.')
    # R2 accepts an API token as S3 keys: the token id and the SHA-256 of the token value.
    request = urllib.request.Request('https://api.cloudflare.com/client/v4/user/tokens/verify',
                                     headers={'Authorization': 'Bearer ' + token})
    with urllib.request.urlopen(request, timeout=60) as response:
        data = json.load(response)
    if not data.get('success'):
        sys.exit(f'The Cloudflare API token was refused: {data.get("errors")}')
    return data['result']['id'], hashlib.sha256(token.encode()).hexdigest()


def sign(host, path, query, key_id, secret, now, region='auto'):
    """The query string and headers of a signed S3 GET request (AWS Signature Version 4)."""
    stamp = now.strftime('%Y%m%dT%H%M%SZ')
    day = stamp[:8]
    query_string = '&'.join(f"{urllib.parse.quote(str(k), safe='-_.~')}={urllib.parse.quote(str(v), safe='-_.~')}"
                            for k, v in sorted(query.items()))
    empty = hashlib.sha256(b'').hexdigest()
    headers = {'host': host, 'x-amz-content-sha256': empty, 'x-amz-date': stamp}
    signed = ';'.join(sorted(headers))
    canonical = '\n'.join(['GET', path, query_string, ''.join(f'{k}:{headers[k]}\n' for k in sorted(headers)), signed, empty])
    scope = f'{day}/{region}/s3/aws4_request'
    to_sign = f'AWS4-HMAC-SHA256\n{stamp}\n{scope}\n{hashlib.sha256(canonical.encode()).hexdigest()}'
    key = ('AWS4' + secret).encode()
    for part in (day, region, 's3', 'aws4_request'):
        key = hmac.new(key, part.encode(), hashlib.sha256).digest()
    signature = hmac.new(key, to_sign.encode(), hashlib.sha256).hexdigest()
    headers['authorization'] = f'AWS4-HMAC-SHA256 Credential={key_id}/{scope}, SignedHeaders={signed}, Signature={signature}'
    return query_string, headers


def list_bucket():
    """Every object in the bucket: key, size, etag, last_modified."""
    key_id, secret = credentials()
    path = '/' + BUCKET
    names = {'s3': 'http://s3.amazonaws.com/doc/2006-03-01/'}
    objects, cursor = [], None
    while True:
        query = {'list-type': 2, 'max-keys': 1000}
        if cursor:
            query['continuation-token'] = cursor
        query_string, headers = sign(S3_HOST, path, query, key_id, secret, datetime.datetime.now(datetime.timezone.utc))
        request = urllib.request.Request(f'https://{S3_HOST}{path}?{query_string}', headers=headers)
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                result = ElementTree.fromstring(response.read())
        except urllib.error.HTTPError as error:
            sys.exit(f'Listing the bucket failed: HTTP {error.code} {error.read()[:300]!r}')
        for item in result.findall('s3:Contents', names):
            objects.append({'key': item.findtext('s3:Key', namespaces=names),
                            'size': int(item.findtext('s3:Size', namespaces=names)),
                            'etag': item.findtext('s3:ETag', namespaces=names),
                            'last_modified': item.findtext('s3:LastModified', namespaces=names)})
        if result.findtext('s3:IsTruncated', namespaces=names) != 'true':
            break
        cursor = result.findtext('s3:NextContinuationToken', namespaces=names)
        if not cursor:
            sys.exit('Listing the bucket failed: a page says more follow but gives no continuation token.')
    return objects


def fetch(url, attempts=5):
    for attempt in range(attempts):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': 'plusemu-hotel-files'}), timeout=120) as r:
                return r.read()
        except (urllib.error.URLError, TimeoutError, ConnectionError) as error:
            if attempt == attempts - 1:
                raise
            time.sleep(2 ** attempt)
            last = error
    raise last


def download(obj, root):
    """Download one object to root/<key>, unless the local copy already matches."""
    key, size, etag = obj['key'], obj['size'], obj['etag'].strip('"')
    target = root / key
    if target.exists() and target.stat().st_size == size and ('-' in etag or hashlib.md5(target.read_bytes()).hexdigest() == etag):
        return False
    data = fetch(CDN + urllib.parse.quote(key))
    if len(data) != size:
        raise RuntimeError(f'{key}: got {len(data)} bytes, the bucket says {size}')
    # Single-part uploads carry their md5 as the etag; multipart etags end in "-<parts>" and are not checked.
    if '-' not in etag and hashlib.md5(data).hexdigest() != etag:
        raise RuntimeError(f'{key}: content does not match the bucket etag')
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(data)
    return True


def download_all(objects, root, threads):
    done = fresh = 0
    with concurrent.futures.ThreadPoolExecutor(threads) as pool:
        for was_new in pool.map(lambda o: download(o, root), objects):
            done += 1
            fresh += was_new
            if done % 2000 == 0:
                print(f'  {done}/{len(objects)} files ({fresh} downloaded)', file=sys.stderr)
    return fresh


def pack(objects, root, out_dir):
    """A reproducible tar.gz: sorted entries, owner root, times from the bucket, gzip without a timestamp."""
    out_dir.mkdir(parents=True, exist_ok=True)
    pack_path = out_dir / PACK
    with open(pack_path, 'wb') as raw, gzip.GzipFile(filename='', mode='wb', fileobj=raw, compresslevel=6, mtime=0) as gz, \
            tarfile.open(fileobj=gz, mode='w', format=tarfile.PAX_FORMAT) as tar:
        for obj in sorted(objects, key=lambda o: o['key']):
            key = obj['key']
            info = tarfile.TarInfo(key)
            info.size = obj['size']
            info.mtime = 0  # a fixed time, so the pack's checksum changes only when the content changes
            info.mode = 0o644
            info.uid = info.gid = 0
            info.uname = info.gname = 'root'
            with open(root / key, 'rb') as f:
                tar.addfile(info, f)
    digest = hashlib.sha256(pack_path.read_bytes()).hexdigest()
    (out_dir / 'SHA256SUMS').write_text(f'{digest}  {PACK}\n')
    return digest


def published_digest():
    try:
        sums = fetch(PUBLISHED + 'SHA256SUMS').decode()
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise
    for line in sums.splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1].lstrip('*') == PACK:
            return parts[0]
    return None


def published_keys():
    """The paths inside the published pack, read from its tar index (the whole archive is downloaded)."""
    data = fetch(PUBLISHED + PACK)
    with tarfile.open(fileobj=io.BytesIO(data), mode='r:gz') as tar:
        return {m.name for m in tar.getmembers() if m.isfile()}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest='command', required=True)
    listing = commands.add_parser('list', help='write the bucket listing as JSON')
    listing.add_argument('output')
    build = commands.add_parser('build', help='list, download and pack')
    build.add_argument('--out', default='dist', help='where hotel-files.tar.gz and SHA256SUMS are written')
    build.add_argument('--cache', default='hotel-files-cache', help='download folder, reused between builds')
    build.add_argument('--objects', help='reuse a listing written by "list" instead of listing again')
    build.add_argument('--threads', type=int, default=32)
    commands.add_parser('check', help='compare the bucket with the published pack')
    args = parser.parse_args()

    if args.command == 'list':
        objects = list_bucket()
        pathlib.Path(args.output).write_text(json.dumps(objects))
        print(f'{len(objects)} objects')
        return

    if args.command == 'check':
        objects = [o for o in list_bucket() if wanted(o['key'])]
        keys = {o['key'] for o in objects}
        published = published_keys()
        missing = sorted(keys - published)
        gone = sorted(published - keys)
        print(f'bucket: {len(keys)} hotel files, published pack: {len(published)} files')
        print(f'missing from the pack: {len(missing)}')
        for key in missing[:50]:
            print('  ' + key)
        if len(missing) > 50:
            print(f'  ... and {len(missing) - 50} more')
        print(f'in the pack but no longer in the bucket: {len(gone)}')
        for key in gone[:20]:
            print('  ' + key)
        sys.exit(1 if missing else 0)

    if args.objects:
        objects = json.loads(pathlib.Path(args.objects).read_text())
    else:
        objects = list_bucket()
    objects = [o for o in objects if wanted(o['key'])]
    total = sum(o['size'] for o in objects)
    print(f'{len(objects)} hotel files, {total / 1e6:.0f} MB', file=sys.stderr)
    cache = pathlib.Path(args.cache)
    fresh = download_all(objects, cache, args.threads)
    print(f'downloaded {fresh} new or changed files', file=sys.stderr)
    digest = pack(objects, cache, pathlib.Path(args.out))
    published = published_digest()
    print(f'{PACK} sha256 {digest} ({"same as published" if digest == published else "new content"})')
    pathlib.Path(args.out, 'changed').write_text('false\n' if digest == published else 'true\n')


if __name__ == '__main__':
    main()
