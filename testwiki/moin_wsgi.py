# -*- coding: utf-8 -*-
# WSGI entry point for gunicorn: gunicorn --chdir <wikidir> moin_wsgi:application
# The directory containing wikiconfig.py must be on sys.path.
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from MoinMoin.web.serving import make_application

# shared=True: Moin serves its own static files (/moin_static...); in
# production Apache can serve them instead. Behind a reverse proxy, pass
# trusted_proxies=['127.0.0.1'] so Moin uses X-Forwarded-For.
application = make_application(shared=True)
