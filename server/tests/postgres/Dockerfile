# Postgres as we run it, plus pgTAP. Only for scripts/check-server.sh.
FROM postgres:17-bookworm
RUN apt-get update \
  && apt-get install -y --no-install-recommends postgresql-17-pgtap libtap-parser-sourcehandler-pgtap-perl \
  && rm -rf /var/lib/apt/lists/*
COPY postgres/init.sh /docker-entrypoint-initdb.d/10-merinde.sh
# The Go tests make their own databases, and drop them while a connection may still be closing.
RUN echo 'alter role merinde createdb; grant pg_signal_backend to merinde;' > /docker-entrypoint-initdb.d/20-tests.sql
