#!/usr/bin/env bash
# Builds a throwaway database from scratch, applies the shim, every migration
# in order, then runs every *.test.sql file. Any failed ASSERT aborts the run.
set -euo pipefail
cd "$(dirname "$0")/.."

ADMIN_URL="${ADMIN_URL:-postgresql://postgres:postgres@localhost:5432/postgres}"
DB="${TEST_DB:-nexus_test}"
BASE="${ADMIN_URL%/*}"
PSQL=(psql -X -q -v ON_ERROR_STOP=1)

"${PSQL[@]}" "$ADMIN_URL" -c "drop database if exists $DB with (force)" -c "create database $DB"
URL="$BASE/$DB"

"${PSQL[@]}" "$URL" -f tests/shim.sql
for f in migrations/*.sql; do
  echo "migrate  $f"
  "${PSQL[@]}" "$URL" -f "$f"
done
for f in tests/*.test.sql; do
  echo "test     $f"
  "${PSQL[@]}" "$URL" -f "$f"
done
echo "ALL PASSED"
