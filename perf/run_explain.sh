#!/usr/bin/env bash
# run_explain.sh — loads the performance data into a COPY of the database and records the
# EXPLAIN (ANALYZE, BUFFERS) measurements in perf/results/explain_output.txt.
#   bash perf/run_explain.sh [database]        (default ladin_tickets; the copy is <database>_perf)
# The copy keeps the main database small and the query results of sql/10_queries.sql unchanged;
# it is dropped at the end. To keep it, comment out the last line.
set -euo pipefail
DB="${1:-${PGDATABASE:-ladin_tickets}}"
COPY="${DB}_perf"
cd "$(dirname "$0")/.."
mkdir -p perf/results
dropdb --if-exists "$COPY"
createdb -T "$DB" "$COPY"
echo ">> loading performance data into $COPY"
psql -X -q -v ON_ERROR_STOP=1 -d "$COPY" -f perf/generate_perf_data.sql
echo ">> measuring"
psql -X -v ON_ERROR_STOP=1 -d "$COPY" -f perf/explain_indexes.sql > perf/results/explain_output.txt 2>&1
echo "written perf/results/explain_output.txt"
dropdb "$COPY"                # the copy uses the project roles; removing it keeps 00_reset.sql simple
