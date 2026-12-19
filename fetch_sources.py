#!/usr/bin/env python3
"""Download all build inputs with TLS and checksum verification.

Runs in the fetch stage (Debian's Python 3). The build stage has no network
and no OpenSSL headers, so everything it needs must come from here.

    fetch_sources.py --out /dist \
        --file URL NAME SHA256 [--file ...] \
        --pypi requirements-py2.txt

--file: SHA256 may be empty; the computed hash is then printed and recorded
        in SHA256SUMS so you can pin it on the next build.
--pypi: name==version lines; the sdist (or a py2-compatible wheel if there is
        no sdist) is fetched via the PyPI JSON API and checked against the
        sha256 PyPI publishes.
"""
import argparse
import hashlib
import json
import os
import sys
import urllib.request

UA = {'User-Agent': 'moin19-docker-fetch/1.0'}


def download(url, dest, expected_sha256=''):
    req = urllib.request.Request(url, headers=UA)
    h = hashlib.sha256()
    tmp = dest + '.part'
    with urllib.request.urlopen(req, timeout=120) as resp, open(tmp, 'wb') as f:
        while True:
            chunk = resp.read(1 << 16)
            if not chunk:
                break
            h.update(chunk)
            f.write(chunk)
    digest = h.hexdigest()
    if expected_sha256 and digest != expected_sha256.lower():
        os.unlink(tmp)
        sys.exit('sha256 mismatch for %s:\n  expected %s\n  got      %s'
                 % (url, expected_sha256, digest))
    os.rename(tmp, dest)
    print('%s  %s%s' % (digest, os.path.basename(dest),
                        '' if expected_sha256 else '   (NOT PINNED)'))
    return digest


def pick_pypi_file(name, version):
    url = 'https://pypi.org/pypi/%s/%s/json' % (name, version)
    with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=60) as r:
        meta = json.load(r)
    files = meta.get('urls', [])
    sdists = [f for f in files if f['packagetype'] == 'sdist']
    if sdists:
        return sdists[0]
    wheels = [f for f in files if f['packagetype'] == 'bdist_wheel'
              and ('py2' in f['python_version'] or 'py2' in f['filename'])
              and f['filename'].endswith('-none-any.whl')]
    if wheels:
        return wheels[0]
    sys.exit('no sdist or py2 wheel on PyPI for %s==%s' % (name, version))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', required=True)
    ap.add_argument('--file', nargs=3, action='append', default=[],
                    metavar=('URL', 'NAME', 'SHA256'))
    ap.add_argument('--pypi', help='requirements file with name==version lines')
    args = ap.parse_args()

    os.makedirs(os.path.join(args.out, 'pypi'), exist_ok=True)
    sums = []

    for url, name, sha in args.file:
        sums.append((download(url, os.path.join(args.out, name), sha), name))

    if args.pypi:
        with open(args.pypi) as f:
            for line in f:
                line = line.split('#', 1)[0].strip()
                if not line:
                    continue
                if '==' not in line:
                    sys.exit('requirement must be pinned with ==: %r' % line)
                name, version = (s.strip() for s in line.split('==', 1))
                info = pick_pypi_file(name, version)
                rel = os.path.join('pypi', info['filename'])
                download(info['url'], os.path.join(args.out, rel), info['digests']['sha256'])
                sums.append((info['digests']['sha256'], rel))

    with open(os.path.join(args.out, 'SHA256SUMS'), 'w') as f:
        for digest, name in sums:
            f.write('%s  %s\n' % (digest, name))


if __name__ == '__main__':
    main()
