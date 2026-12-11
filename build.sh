#!/usr/bin/env bash
# build.sh — rebuilds the whole "ticket" schema in an EXISTING (empty) database.
#
# Usage:   ./build.sh [database]          (default: $PGDATABASE, else ladin_tickets)
# Connection settings come from the usual libpq variables: PGHOST, PGPORT, PGUSER, PGPASSWORD.
# Run it as a superuser (e.g. postgres): 00_reset.sql drops and creates cluster-wide roles.
#
# Windows: run it from Git Bash, with the PostgreSQL bin folder on PATH, e.g.
#   export PATH="/c/Program Files/PostgreSQL/16/bin:$PATH"
#   ./build.sh ladin_tickets
set -euo pipefail

DB="${1:-${PGDATABASE:-ladin_tickets}}"
cd "$(dirname "$0")"

FILES=(
    sql/00_reset.sql        # drops only schema ticket and the project roles
    sql/01_schema.sql       # tables, keys, constraints
    sql/02_functions.sql    # functions and procedures            (Final)
    sql/03_triggers.sql     # triggers                            (Final)
    sql/04_views.sql        # views
    sql/05_security.sql     # roles and privileges                (Final)
    sql/06_seed.sql         # sample data for 2026
    sql/07_indexes.sql      # indexes                             (Final)
    sql/08_view_demo.sql    # WITH CHECK OPTION demo (changes nothing)
)

start=$(date +%s)
for f in "${FILES[@]}"; do
    if [[ -f "$f" ]]; then
        echo ">> $f"
        psql -X -q -v ON_ERROR_STOP=1 -d "$DB" -f "$f"
    else
        echo "-- $f not written yet, skipped"
    fi
done
echo "Build finished in $(( $(date +%s) - start )) s."
