# syntax=docker/dockerfile:1
#
# MoinMoin 1.9 on Debian 13 with a self-built Python 2.7 (ActiveState fork,
# linked against Debian's OpenSSL 3), Xapian 1.4 Python 2 bindings and gunicorn.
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
# 2. build: offline. Python links against Debian's OpenSSL 3 (libssl-dev here,
#    libssl3t64 at runtime), so _ssl and _hashlib come from the system library.
# ---------------------------------------------------------------------------
FROM ${DEBIAN} AS build

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential xz-utils zlib1g-dev libbz2-dev uuid-dev libssl-dev \
 && rm -rf /var/lib/apt/lists/*

COPY --from=fetch /dist /dist
ENV PREFIX=/opt/python2.7 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1

# --- Python 2.7 -------------------------------------------------------------
# GCC 14 turns some old-C warnings into errors; downgrade them for this tree.
# The ActiveState fork's setup.py looks for OpenSSL only under
# $AS_DEPENDENCIES_DIR/usr/{include,lib} (their bundled build), never in the
# system dirs. Point it at Debian's headers and multiarch libdir via symlinks.
WORKDIR /build/python
RUN tar xf /dist/python2.tar.gz --strip-components=1 \
 && mkdir -p /build/ssl-deps/usr \
 && ln -s /usr/include /build/ssl-deps/usr/include \
 && ln -s "/usr/lib/$(gcc -print-multiarch)" /build/ssl-deps/usr/lib \
 && ./configure --prefix="$PREFIX" --enable-shared --enable-unicode=ucs4 \
      --with-ensurepip=install \
      LDFLAGS="-Wl,-rpath,$PREFIX/lib" \
      CFLAGS="-std=gnu11 -Wno-error=implicit-function-declaration -Wno-error=incompatible-pointer-types -Wno-error=int-conversion" \
 && export AS_DEPENDENCIES_DIR=/build/ssl-deps \
 && make -j"$(nproc)" \
 && LD_LIBRARY_PATH=. ./python -c 'import _ssl, _hashlib' \
 && make install

RUN "$PREFIX/bin/python" - <<'EOF'
import hashlib, zlib, bz2, ssl, _hashlib, sys
for h in ('md5', 'sha1', 'sha224', 'sha256', 'sha384', 'sha512'):
    getattr(hashlib, h)('x').hexdigest()
assert ssl.HAS_SNI and ssl.HAS_TLSv1_3, 'ssl lacks SNI or TLS 1.3'
ssl.create_default_context()
print 'python ok:', sys.version.replace('\n', ' ')
print 'ssl:', ssl.OPENSSL_VERSION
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
      libssl3t64 ca-certificates \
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
