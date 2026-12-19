# -*- coding: utf-8 -*-
"""Smoke test for the Moin 1.9 image (runs under the image's Python 2.7).

Creates a page, builds the Xapian index, starts gunicorn and checks that
pages, the underlay, static files, Xapian full-text search and the forced
text editor work. Exits non-zero on failure.
"""
from __future__ import print_function

import os
import re
import socket
import subprocess
import sys
import time
import urllib2

PREFIX = '/opt/python2.7'
WIKI = '/srv/testwiki'
PORT = 8099
BASE = 'http://127.0.0.1:%d' % PORT
MARKER = 'zebrafishes'
failures = []


def check(cond, what):
    print('%s  %s' % ('ok  ' if cond else 'FAIL', what))
    if not cond:
        failures.append(what)


def get(path):
    try:
        r = urllib2.urlopen(BASE + path, timeout=60)
        return r.getcode(), r.read()
    except urllib2.HTTPError as e:
        return e.code, e.read()


def make_page(name, text):
    pdir = os.path.join(WIKI, 'data', 'pages', name)
    os.makedirs(os.path.join(pdir, 'revisions'))
    with open(os.path.join(pdir, 'revisions', '00000001'), 'w') as f:
        f.write(text)
    with open(os.path.join(pdir, 'current'), 'w') as f:
        f.write('00000001\n')


def main():
    try:
        run_checks()
    except Exception as e:
        check(False, 'unexpected %s: %s' % (type(e).__name__, e))
    if failures:
        print('\n%d check(s) failed' % len(failures))
        sys.exit(1)
    print('\nall checks passed')


def run_checks():
    import xapian
    check(True, 'import xapian (%s)' % xapian.version_string())

    make_page('SmokeTest', '#format wiki\n#language en\n= Smoke test =\n'
                           'Several %s were seen in the aquarium.\n' % MARKER)

    moin = [os.path.join(PREFIX, 'bin', 'moin'), '--config-dir=' + WIKI,
            '--wiki-url=http://127.0.0.1/']
    # Moin 1.9's "index build --mode=add/update" only sets the mode and never
    # indexes anything; "rebuild" builds index.new and moves it into place.
    rc = subprocess.call(moin + ['index', 'build', '--mode=rebuild'])
    check(rc == 0, 'moin index build --mode=rebuild (exit %d)' % rc)
    idx = os.path.join(WIKI, 'data', 'cache', 'xapian')
    nfiles = sum(len(f) for _, _, f in os.walk(idx)) if os.path.isdir(idx) else 0
    check(nfiles > 0, 'xapian index files in %s (%d)' % (idx, nfiles))

    gunicorn = subprocess.Popen([os.path.join(PREFIX, 'bin', 'gunicorn'),
                                 '--chdir', WIKI, '--bind', '127.0.0.1:%d' % PORT,
                                 '--workers', '2', '--timeout', '120',
                                 'moin_wsgi:application'])
    try:
        for _ in range(60):
            try:
                socket.create_connection(('127.0.0.1', PORT), 1).close()
                break
            except socket.error:
                time.sleep(0.5)
        else:
            check(False, 'gunicorn listening on port %d (exit status %r)'
                  % (PORT, gunicorn.poll()))
            return

        code, body = get('/SmokeTest')
        check(code == 200 and MARKER in body, 'GET /SmokeTest -> %d, page content rendered' % code)

        # Moin 1.9's underlay ships only LanguageSetup and BadContent; the help
        # pages come as language packs that LanguageSetup installs.
        code, _ = get('/LanguageSetup')
        check(code == 200, 'GET /LanguageSetup (underlay) -> %d' % code)

        m = re.search(r'(/moin_static[0-9]*/[^"\']+\.css)', body)
        if m:
            code, _ = get(m.group(1))
            check(code == 200, 'GET %s (static) -> %d' % (m.group(1), code))
        else:
            check(False, 'static CSS link found in page')

        code, body = get('/?action=fullsearch&context=180&fullsearch=Text&value=' + MARKER)
        check(code == 200 and 'SmokeTest' in body, 'full-text search finds SmokeTest -> %d' % code)

        code, body = get('/?action=fullsearch&context=180&fullsearch=Text&value=zebrafish')
        print('info  stemmed search "zebrafish" %s SmokeTest'
              % ('finds' if 'SmokeTest' in body else 'does NOT find'))

        code, body = get('/SmokeTest?action=edit')
        check(code == 200 and '<textarea' in body, 'edit action uses the text editor -> %d' % code)
    finally:
        if gunicorn.poll() is None:
            gunicorn.terminate()
        gunicorn.wait()


if __name__ == '__main__':
    main()
