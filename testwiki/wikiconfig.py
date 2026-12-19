# -*- coding: utf-8 -*-
# Minimal wiki used only by the image's smoke test. Mount your real
# wikiconfig.py + data under /srv/wiki for production.
from MoinMoin.config import multiconfig


class Config(multiconfig.DefaultConfig):
    sitename = u'Moin 1.9 smoke test'
    data_dir = '/srv/testwiki/data/'
    data_underlay_dir = '/srv/testwiki/underlay/'
    page_front_page = u'SmokeTest'

    # the settings the production wiki relies on
    xapian_search = True
    xapian_stemming = True
    editor_force = True
    editor_default = 'text'

    superuser = []
    surge_action_limits = None  # the smoke test hits the wiki in quick succession
