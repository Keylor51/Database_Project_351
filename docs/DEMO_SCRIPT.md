# Demo video — plan (max 8 minutes)

The rules ask for: run `build.sh` on an empty database, run the tests, show two procedures, one
concurrency experiment and one denied permission. Record the screen with sound (OBS Studio or the
Windows Game Bar, Win + Alt + R) and upload it as an **unlisted** YouTube or Google Drive video. Then
put the link in the README and in the classroom app.

Prepare before recording: PostgreSQL running, Git Bash open in the repository folder, pgAdmin open,
two psql windows ready for the experiment.

| Time | What to show | Commands / what to say |
|---|---|---|
| 0:00–0:30 | Introduction | "Scenario S4, Ladin Tickets, schema ticket." Show the repository and the README. |
| 0:30–1:30 | **Build on an empty database** | `dropdb --if-exists ladin_tickets` · `createdb ladin_tickets` · `./build.sh ladin_tickets` → *Build finished in 2 s*. In pgAdmin: Refresh → Schemas → ticket → 25 tables. |
| 1:30–2:30 | **Tests** | `psql -d ladin_tickets -f sql/20_tests.sql` → scroll the PASS lines, summary *54 passed, 0 failed, 12 business rules*. Mention: one transaction, rolled back. |
| 2:30–4:30 | **Two procedures** | In psql (as postgres), in one transaction (`BEGIN;`): `SELECT * FROM ticket.seat_map(120) LIMIT 5;` → `CALL ticket.create_booking(5, 120, 'ONLINE', NULL);` (note the booking id) → `CALL ticket.hold_seats(<id>, ARRAY[<two AVAILABLE seat ids>]);` → `CALL ticket.confirm_booking(<id>);` → `SELECT status, total FROM ticket.booking WHERE booking_id = <id>;`. Then show a rule: `CALL ticket.hold_seats(<another booking>, ARRAY[<one of the sold seats>]);` → *seat … is SOLD to booking …*. `ROLLBACK;` Performance 120 is on 31 Dec 2026, so `create_booking` only works before that date. After it, use the tests' output instead, or `move_booking` in `sql/20_tests.sql` (BR7). |
| 4:30–6:30 | **One concurrency experiment (G2.3 deadlock)** | Window 1: `psql -d ladin_tickets -f concurrency/00_setup.sql`. Then two psql windows, type steps 1–8 of `g2_3_session_a.sql` / `g2_3_session_b.sql` in STEP order → *ERROR: deadlock detected*. Then steps 9–15: `hold_seats` locks in seat_id order → B waits, then gets a clear error, no deadlock. Finally `99_cleanup.sql`. |
| 6:30–7:30 | **A denied permission** | `psql -d ladin_tickets -U demo_clerk` (password `demo_clerk_2026`) → `UPDATE ticket.seat_status SET status = 'AVAILABLE' WHERE performance_id = 22 AND seat_id = 1;` → *permission denied for table seat_status*. And `SELECT commission_rate FROM ticket.organizer;` → *permission denied* (BR12). Optionally `psql -f sql/21_security_tests.sql`. |
| 7:30–8:00 | Close | Report, ER diagram, `perf/results/explain_output.txt`, `concurrency/RESULTS.md`. |

Tips: make the terminal font big. Practise once without recording. Keep under 8 minutes. If
`psql -U demo_clerk` asks for a password on Windows, use `-h localhost`.
