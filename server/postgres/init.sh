#!/usr/bin/env bash
# Runs once, when the postgres container starts with an empty volume: makes the database and its owner.
# The owner isn't a superuser. It may make our roles (createrole), one of which skips Row Level Security, and
# Postgres lets only a role that skips it itself (bypassrls) make such a one.
# POSTGRES_PASSWORD becomes the owner's password. The superuser is left without one, so it can only be used
# from inside the container: docker compose exec -u postgres postgres psql merinde
set -euo pipefail

psql -v ON_ERROR_STOP=1 -v password="$POSTGRES_PASSWORD" --username postgres --dbname postgres <<'SQL'
set log_min_error_statement to panic; -- a failing statement would put the password in the log
create role merinde login createrole bypassrls password :'password';
create database merinde owner merinde;
alter role postgres password null;
SQL
