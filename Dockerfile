# syntax=docker/dockerfile:1
#
# MoinMoin 1.9 on Debian 13 with a self-built Python 2.7 (ActiveState fork,
# no ssl module), Xapian 1.4 Python 2 bindings and gunicorn.
#
#   docker build -t moin19 .
#   docker run --rm -p 8000:8000 -v /srv/wiki:/srv/wiki moin19
#
# The build fails unless the smoke test in the final stage passes.

ARG DEBIAN=debian:13

# ---------------------------------------------------------------------------
# 1. fetch: the only stage with network access and TLS (Debian's Python 3).
# ---------------------------------------------------------------------------
FROM ${DEBIAN} AS fetch

RUN apt-get update \
 && apt-get install -y --no-install-recommends python3 ca-certificates \
 && rm -rf /var/lib/apt/lists/*

# ActiveState's maintained Python 2.7 fork. Pin PY2_SHA256 after the first
# build (the fetch step prints the hash; it is also in /dist/SHA256SUMS).
ARG PY2_TAG=2.7.18.17
ARG PY2_SHA256=
# Xapian 1.4 is the last series with Python 2 bindings (2.0 dropped them).
# Checksums from the 1.4.32 release announcement.
ARG XAPIAN_VERSION=1.4.32
ARG XAPIAN_CORE_SHA256=c4fd64e81127311756adf5579268d14a79f285ce8ac4ead0930c96195897aece
ARG XAPIAN_BINDINGS_SHA256=8434a307c16c264e93674dd360da7d2c2ffc00fa05440383c2e4ae971940b778

COPY fetch_sources.py requirements-py2.txt /fetch/
RUN python3 /fetch/fetch_sources.py --out /dist \
      --file "https://github.com/ActiveState/cpython/archive/refs/tags/${PY2_TAG}.tar.gz" \
             python2.tar.gz "${PY2_SHA256}" \
      --file "https://oligarchy.co.uk/xapian/${XAPIAN_VERSION}/xapian-core-${XAPIAN_VERSION}.tar.xz" \
             xapian-core.tar.xz "${XAPIAN_CORE_SHA256}" \
      --file "https://oligarchy.co.uk/xapian/${XAPIAN_VERSION}/xapian-bindings-${XAPIAN_VERSION}.tar.xz" \
             xapian-bindings.tar.xz "${XAPIAN_BINDINGS_SHA256}" \
      --pypi /fetch/requirements-py2.txt \
 && cp /fetch/requirements-py2.txt /dist/

# ---------------------------------------------------------------------------
# 2. build: offline, deliberately WITHOUT libssl-dev so Python builds no _ssl
#    and uses its built-in md5/sha1/sha256/sha512 implementations.
# ---------------------------------------------------------------------------
FROM ${DEBIAN} AS build

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential xz-utils zlib1g-dev libbz2-dev uuid-dev \
 && rm -rf /var/lib/apt/lists/* \
 && if dpkg -s libssl-dev >/dev/null 2>&1; then \
      echo "libssl-dev is installed; Python would pick up OpenSSL" >&2; exit 1; fi

COPY --from=fetch /dist /dist
ENV PREFIX=/opt/python2.7 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1

# --- Python 2.7 -------------------------------------------------------------
# GCC 14 turns some old-C warnings into errors; downgrade them for this tree.
# Without OpenSSL, hashlib needs Python's own md5/sha1/sha2 modules. Request
# them via Setup.local so make builds them unconditionally (and fails loudly
# if they don't compile) instead of leaving it to setup.py's detection.
# They are built in statically: under *shared*, makesetup names the files
# Modules/_md5module.so etc., which neither import as _md5 nor get installed,
# while setup.py skips them because Setup lists them.
WORKDIR /build/python
RUN tar xf /dist/python2.tar.gz --strip-components=1 \
 && printf '%s\n' \
      '_md5 md5module.c md5.c' \
      '_sha shamodule.c' \
      '_sha256 sha256module.c' \
      '_sha512 sha512module.c' > Modules/Setup.local \
 && ./configure --prefix="$PREFIX" --enable-shared --enable-unicode=ucs4 \
      --with-ensurepip=install \
      LDFLAGS="-Wl,-rpath,$PREFIX/lib" \
      CFLAGS="-std=gnu11 -Wno-error=implicit-function-declaration -Wno-error=incompatible-pointer-types -Wno-error=int-conversion" \
 && make -j"$(nproc)" \
 && LD_LIBRARY_PATH=. ./python -c 'import _md5, _sha, _sha256, _sha512, hashlib; hashlib.sha256("x").hexdigest(); hashlib.sha512("x").hexdigest(); print "builtin hashes ok"' \
 && make install

RUN "$PREFIX/bin/python" - <<'EOF'
import hashlib, zlib, bz2
for h in ('md5', 'sha1', 'sha256', 'sha512'):
    getattr(hashlib, h)('x').hexdigest()
try:
    import _ssl
except ImportError:
    pass
else:
    raise SystemExit('_ssl was built, but this image is meant to have no OpenSSL')
import sys
print 'python ok:', sys.version.replace('\n', ' ')
EOF
RUN "$PREFIX/bin/pip" --version

# --- Xapian core + Python 2 bindings ------------------------------------------
WORKDIR /build/xapian-core
RUN tar xf /dist/xapian-core.tar.xz --strip-components=1 \
 && ./configure --prefix="$PREFIX" LDFLAGS="-Wl,-rpath,$PREFIX/lib" \
 && make -j"$(nproc)" \
 && make install

# The Python 2 bindings want Sphinx under Python 2.7: configure checks for
# sphinx.main() and make builds the HTML docs unconditionally (they are not
# shipped prebuilt). Nobody needs those docs in this image, so skip the
# configure check, build with an empty sphinxdocs target, and give
# install-data-local an empty docs/html to copy.
WORKDIR /build/xapian-bindings
RUN tar xf /dist/xapian-bindings.tar.xz --strip-components=1 \
 && grep -qF "\$PYTHON2 -c 'import sphinx;print(repr(sphinx.main))'" configure \
 && sed -i "s/\$PYTHON2 -c 'import sphinx;print(repr(sphinx.main))'/true/" configure \
 && ./configure --with-python \
      PYTHON2="$PREFIX/bin/python" \
      XAPIAN_CONFIG="$PREFIX/bin/xapian-config" \
      LDFLAGS="-Wl,-rpath,$PREFIX/lib" \
 && mkdir -p python/docs/html \
 && make -j"$(nproc)" sphinxdocs= \
 && make install sphinxdocs= \
 && "$PREFIX/bin/python" -c 'import xapian; print "xapian", xapian.version_string()'

# --- Moin + PyPI dependencies (offline, hash-checked in the fetch stage) ----
RUN "$PREFIX/bin/pip" install --no-index --find-links=/dist/pypi --no-build-isolation \
      -r /dist/requirements-py2.txt \
 && "$PREFIX/bin/python" -c 'import MoinMoin, werkzeug, pygments, passlib, parsedatetime, docutils, gunicorn; print "moin", MoinMoin.__file__'

# ---------------------------------------------------------------------------
# 3. runtime
# ---------------------------------------------------------------------------
FROM ${DEBIAN}

RUN apt-get update \
 && apt-get install -y --no-install-recommends zlib1g libbz2-1.0 libuuid1 libstdc++6 \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --system --home-dir /srv/wiki --shell /usr/sbin/nologin wiki

COPY --from=build /opt/python2.7 /opt/python2.7
ENV PATH=/opt/python2.7/bin:$PATH

# Smoke-test wiki from Moin's own data/underlay templates.
COPY testwiki/ /srv/testwiki/
COPY smoke_test.py /usr/local/lib/moin-smoke-test.py
RUN set -e; share=/opt/python2.7/share/moin; \
    cp -a "$share/data" /srv/testwiki/data; \
    if [ -d "$share/underlay" ]; then cp -a "$share/underlay" /srv/testwiki/underlay; \
    elif [ -f "$share/underlay.tar" ]; then tar xf "$share/underlay.tar" -C /srv/testwiki; \
    else echo "no underlay found in $share" >&2; exit 1; fi; \
    chown -R wiki:wiki /srv/testwiki

USER wiki
RUN python /usr/local/lib/moin-smoke-test.py

# Production: mount a directory containing wikiconfig.py, moin_wsgi.py (as in
# testwiki/) and the data/underlay dirs at /srv/wiki.
WORKDIR /srv/wiki
EXPOSE 8000
CMD ["gunicorn", "--chdir", "/srv/wiki", "--bind", "0.0.0.0:8000", \
     "--workers", "8", "--timeout", "120", \
     "--max-requests", "10000", "--max-requests-jitter", "1000", "--graceful-timeout", "60", \
     "moin_wsgi:application"]
