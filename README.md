Scenario: S4 — Event Ticketing

# Database_Project_351 — Ladin Tickets (schema `ticket`)

CMPE 351 · Project 03 · Yusuf Selim

## Milestone 1 (tag `m1`)

| Deliverable | File |
|---|---|
| Requirements (actors, tasks, assumptions, BR1–BR12 enforcement) | `docs/requirements.md` |
| ER diagram v1 | `docs/ER.pdf` (notes: `docs/er_notes.md`, source: `docs/er/make_er.py`) |
| Part B2 + B3 normalization | `docs/normalization.md` |
| Checks for B2/B3 on PostgreSQL | `docs/normalization/b2_check.sql`, `docs/normalization/b3_check.sql` |
| Everything above in one PDF | `docs/M1_REPORT.pdf` |

Run the normalization checks (they use their own schemas `m1_b2`, `m1_b3`, not part of the build):

```bash
psql -v ON_ERROR_STOP=1 -d <database> -f docs/normalization/b2_check.sql
psql -v ON_ERROR_STOP=1 -d <database> -f docs/normalization/b3_check.sql
```

Rebuild the ER diagram and the M1 report: `bash docs/build_m1_report.sh`
(needs pandoc, graphviz, Node.js with Playwright).

## Milestone 2 (tag `m2`)

| Deliverable | File |
|---|---|
| B1 ER-to-relational mapping | `docs/mapping.md` |
| B4 four own tables in BCNF | `docs/b4.md` |
| Reset (drops only schema `ticket` and the project roles) | `sql/00_reset.sql` |
| Schema: 25 tables, keys, FKs, constraints | `sql/01_schema.sql` |
| Build script | `build.sh` |

## Build

Create an empty database once, then run the build as a superuser (e.g. `postgres`):

```bash
createdb ladin_tickets
./build.sh ladin_tickets
```

`build.sh` runs `sql/00_reset.sql` … `sql/07_indexes.sql` in order with `psql -v ON_ERROR_STOP=1`
and skips files that do not exist yet. It can be run again at any time; it rebuilds from scratch.

* **Windows (Git Bash):** `export PATH="/c/Program Files/PostgreSQL/16/bin:$PATH"` first, then
  `./build.sh ladin_tickets`.
* **pgAdmin only:** open a Query Tool on the database, then open and run (F5) the files in the
  same order: `sql/00_reset.sql`, `sql/01_schema.sql`, … Afterwards refresh *Schemas → ticket*.

## Tests, concurrency

Coming in the Final: `sql/20_tests.sql`, `sql/21_security_tests.sql`, `concurrency/`, `perf/`.

## Demo video

To be added for the final submission.
