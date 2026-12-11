#!/usr/bin/env python3
"""Runs every query of sql/10_queries.sql on its own and compares the row count with the
"Expected rows: N" comment above it.

    python3 tools/check_queries.py [database]          (uses psql; PG* variables for the connection)
    python3 tools/check_queries.py [database] --fix    (rewrites the Expected rows comments)
"""
import re
import subprocess
import sys
from pathlib import Path

db = next((a for a in sys.argv[1:] if not a.startswith("--")), "ladin_tickets")
fix = "--fix" in sys.argv
path = Path(__file__).resolve().parent.parent / "sql" / "10_queries.sql"
text = path.read_text(encoding="utf-8")

# a query block starts at a "-- Qn." comment and ends before the next one
starts = [m.start() for m in re.finditer(r"^-- Q\d+[ab]?\. ", text, re.M)]
blocks = [text[s:e] for s, e in zip(starts, starts[1:] + [len(text)])]
ok = True
new_text = text[:starts[0]]
for block in blocks:
    name = re.match(r"-- (Q\d+[ab]?)\.", block).group(1)
    exp = re.search(r"-- Expected rows: (\d+)", block)
    sql = "SET search_path = ticket;\n" + block
    r = subprocess.run(["psql", "-X", "-q", "-A", "-t", "-v", "ON_ERROR_STOP=1", "-d", db,
                        "-c", "SET search_path = ticket", "-c",
                        f"SELECT count(*) FROM ({block.strip().rstrip(';')}) q"],
                       capture_output=True, text=True)
    if r.returncode != 0:
        print(f"{name}: ERROR {r.stderr.strip()}")
        ok = False
        new_text += block
        continue
    n = int(r.stdout.strip().splitlines()[-1])
    e = int(exp.group(1)) if exp else None
    status = "OK " if n == e else "DIFF"
    if n != e:
        ok = False
    print(f"{status} {name}: {n} rows (comment says {e})")
    new_text += block.replace(exp.group(0), f"-- Expected rows: {n}") if (fix and exp) else block

if fix:
    path.write_text(new_text, encoding="utf-8")
    print("comments updated")
sys.exit(0 if ok or fix else 1)
