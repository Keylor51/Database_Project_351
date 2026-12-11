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

## Build, tests, concurrency

Coming in Milestone 2 / Final: `build.sh`, `sql/`, `concurrency/`, `perf/`.

## Demo video

To be added for the final submission.
