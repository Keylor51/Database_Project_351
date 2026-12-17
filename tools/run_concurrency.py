#!/usr/bin/env python3
"""Runs the concurrency experiments with two real database sessions and writes their timelines.

    python3 tools/run_concurrency.py [database]           (needs: pip install psycopg2-binary)

For each experiment g2_N it runs concurrency/00_setup.sql, then the steps of
concurrency/g2_N_session_a.sql and g2_N_session_b.sql in STEP order, each in its own connection
(session A, session B), then concurrency/99_cleanup.sql. A step that has to wait for a lock is left
running in its session's thread; the next step goes on in the other session, exactly like typing in
two windows. Output: concurrency/RESULTS.md (two-column timelines with the real output).
Connection settings come from PGHOST, PGPORT, PGUSER, PGPASSWORD.
"""
import os
import re
import sys
import threading
import queue
import time
from pathlib import Path

import psycopg2

DB = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("PGDATABASE", "ladin_tickets")
ROOT = Path(__file__).resolve().parent.parent / "concurrency"
WAIT = 2.5            # seconds a step may take before it counts as "waiting" (deadlock_timeout = 1 s)

TITLES = {
    1: "G2.1 Lost update (READ COMMITTED), fixed with SELECT ... FOR UPDATE and with an atomic UPDATE ... WHERE",
    2: "G2.2 The same read-modify-write under REPEATABLE READ",
    3: "G2.3 Deadlock, removed by locking rows in a consistent order",
    4: "G2.4 Write skew on a promo code (BR5): READ COMMITTED, SERIALIZABLE, REPEATABLE READ, our trigger",
}


def connect(name):
    c = psycopg2.connect(dbname=DB, application_name=name)
    c.autocommit = True            # transactions are controlled by the scripts' BEGIN / COMMIT
    return c


def run_file(path):
    c = connect("setup")
    with c.cursor() as cur:
        cur.execute(path.read_text(encoding="utf-8"))
    c.close()


def parse_steps(path, session):
    steps = {}
    cur_no, cur_desc, buf = None, "", []
    for line in path.read_text(encoding="utf-8").splitlines():
        m = re.match(r"--\s*STEP\s+(\d+)\s*:?\s*(.*)", line)
        if m:
            if cur_no is not None:
                steps[cur_no] = (session, cur_desc, "\n".join(buf).strip())
            cur_no, cur_desc, buf = int(m.group(1)), m.group(2).strip(), []
        elif cur_no is not None:
            if line.startswith("-- =====") or (line.startswith("--") and not buf and False):
                continue
            if line.startswith("--"):
                if buf:                     # comment after the statement: keep as part of description
                    cur_desc += (" " if cur_desc else "") + line.lstrip("- ").strip()
                else:
                    cur_desc += (" " if cur_desc else "") + line.lstrip("- ").strip()
                continue
            if line.strip():
                buf.append(line)
    if cur_no is not None:
        steps[cur_no] = (session, cur_desc, "\n".join(buf).strip())
    return steps


def fmt_result(cur, conn, err):
    out = []
    notices = [n.strip() for n in conn.notices]
    del conn.notices[:]
    for n in notices:
        out.append(n.replace("\n", " "))
    if err is not None:
        msg = (err.pgerror or str(err)).strip().splitlines()
        out.append("ERROR: " + msg[0].replace("ERROR:", "").strip())
        for extra in msg[1:]:
            if extra.startswith(("DETAIL", "HINT")):
                out.append(extra.strip())
        return out
    if cur.description:
        cols = [d.name for d in cur.description]
        rows = cur.fetchall()
        out.append(" | ".join(cols))
        for r in rows[:6]:
            out.append(" | ".join("NULL" if v is None else str(v) for v in r))
        out.append(f"({len(rows)} row{'s' if len(rows) != 1 else ''})")
    else:
        out.append(cur.statusmessage or "OK")
    return out


class Session:
    def __init__(self, name):
        self.name = name
        self.conn = connect(f"session_{name}")
        self.q = queue.Queue()
        self.done = queue.Queue()
        self.t = threading.Thread(target=self.loop, daemon=True)
        self.t.start()

    def loop(self):
        while True:
            item = self.q.get()
            if item is None:
                return
            step, sql = item
            cur = self.conn.cursor()
            err = None
            t0 = time.time()
            try:
                cur.execute(sql)
            except psycopg2.Error as e:
                err = e
            self.done.put((step, fmt_result(cur, self.conn, err), time.time() - t0))

    def close(self):
        self.q.put(None)
        try:
            self.conn.close()
        except Exception:
            pass


def run_experiment(n):
    a = parse_steps(ROOT / f"g2_{n}_session_a.sql", "A")
    b = parse_steps(ROOT / f"g2_{n}_session_b.sql", "B")
    steps = {**a, **b}
    run_file(ROOT / "99_cleanup.sql")
    run_file(ROOT / "00_setup.sql")
    sess = {"A": Session("A"), "B": Session("B")}
    pending = {}                       # session -> step number still running
    rows = []                          # (step, session, desc, sql)
    events = {}                        # step -> (output, seconds)
    finished_after = {}                # waiting step -> step after which it finished
    last = [None]                      # last step that was typed

    def collect(timeout):
        """collect finished steps from both sessions"""
        end = time.time() + timeout
        while True:
            got = False
            for s in sess.values():
                try:
                    step, out, dur = s.done.get_nowait()
                except queue.Empty:
                    continue
                got = True
                events[step] = (out, dur)
                if step != last[0]:
                    finished_after[step] = last[0]
                if pending.get(s.name) == step:
                    del pending[s.name]
            if not got and time.time() >= end:
                return
            if not got:
                time.sleep(0.05)

    for no in sorted(steps):
        s_name, desc, sql = steps[no]
        if s_name in pending:
            raise RuntimeError(f"step {no}: session {s_name} is still waiting for step {pending[s_name]}")
        sess[s_name].q.put((no, sql))
        pending[s_name] = no
        last[0] = no
        t0 = time.time()
        while no not in events and time.time() - t0 < WAIT:
            collect(0.1)
        if no not in events:
            events.setdefault(no, None)        # still waiting
        rows.append((no, s_name, desc, sql))
        collect(0.3)                           # a step of the other session may have finished now
    # wait for anything left
    t0 = time.time()
    while pending and time.time() - t0 < 10:
        collect(0.2)
    for s in sess.values():
        s.close()
    run_file(ROOT / "99_cleanup.sql")
    return rows, events, finished_after


def md_cell(text):
    return text.replace("|", "\\|").replace("\n", "<br>")


def main():
    global PG_VERSION
    c = psycopg2.connect(dbname=DB)
    with c.cursor() as cur:
        cur.execute("SHOW server_version")
        PG_VERSION = cur.fetchone()[0]
    c.close()
    out = ["# Concurrency experiments — real output", "",
           "Generated by `python3 tools/run_concurrency.py` on PostgreSQL "
           + PG_VERSION + " (two connections, A and B). "
           "Each row is one step, in the order it was typed. A step marked *waits* was blocked by a lock; "
           "its result is shown in the row where it finished.", ""]
    for n in (1, 2, 3, 4):
        rows, events, finished_after = run_experiment(n)
        out += [f"## {TITLES[n]}", "",
                f"Scripts: `concurrency/g2_{n}_session_a.sql`, `concurrency/g2_{n}_session_b.sql`", "",
                "| Step | Session A | Session B |", "|---:|---|---|"]
        late = {}                                   # row step -> [(waiting step, session)]
        for st, after in finished_after.items():
            late.setdefault(after, []).append(st)
        sess_of = {r[0]: r[1] for r in rows}

        def show(lines):
            return "<br>".join(f"**{x}**" if x.startswith(("ERROR", "NOTICE", "WARNING", "DETAIL", "HINT"))
                               else f"`{x}`" for x in lines)

        for no, s_name, desc, sql in rows:
            cells = {"A": "", "B": ""}
            text = (f"*{desc}*<br>" if desc else "") + f"`{sql}`<br>"
            if no in finished_after:
                text += "*waits for a lock ...*"
            else:
                text += show(events[no][0])
            cells[s_name] = text
            for st in late.get(no, []):
                o, dur = events[st]
                cells[sess_of[st]] += (f"*(step {st} continues after {dur:.1f} s)*<br>" + show(o))
            out.append(f"| {no} | {md_cell(cells['A'])} | {md_cell(cells['B'])} |")
        out.append("")
    (ROOT / "RESULTS.md").write_text("\n".join(out) + "\n", encoding="utf-8")
    print("written concurrency/RESULTS.md")


if __name__ == "__main__":
    main()
