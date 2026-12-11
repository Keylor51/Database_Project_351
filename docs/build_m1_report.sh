#!/usr/bin/env bash
# Builds docs/M1_REPORT.pdf from the Markdown sources (needs pandoc, graphviz, node + playwright).
set -euo pipefail
export LANG=C.UTF-8 LC_ALL=C.UTF-8
cd "$(dirname "$0")"
python3 er/make_er.py
dot -Tpdf er/ER.dot -o ER.pdf
dot -Tpng -Gdpi=110 er/ER.dot -o er/ER.png
python3 -c "from PIL import Image; Image.open('er/ER.png').rotate(90, expand=True).save('/tmp/ER_rot.png')"

{
  printf '%% Project 03 — S4 Event Ticketing (Ladin Tickets)\n%% Milestone 1 report — Yusuf Selim\n%% CMPE 351\n\n'
  cat requirements.md
  printf '\n\n<div class="pb"></div>\n\n# ER diagram v1\n\n<img src=\"/tmp/ER_rot.png\" style=\"height:232mm;display:block;margin:auto\" alt=\"ER diagram\">\n\n*ER diagram v1, rotated to fit the page. Full-size vector version: docs/ER.pdf.*\n\n<div class=\"pb\"></div>\n\n'
  sed '1d' er_notes.md
  printf '\n\n<div class="pb"></div>\n\n'
  cat normalization.md
  printf '\n\n## AI tools used\n\nGemini (reading the project rules and planning) and Claude (drafting the requirements, ER notes and normalization text, and writing the SQL check scripts). All results were checked by running the scripts on PostgreSQL 16, and reviewed by the author.\n'
} > /tmp/m1_report.md

pandoc /tmp/m1_report.md -s --toc --toc-depth=2 --resource-path=. \
  --metadata title="Project 03 — S4 Event Ticketing (Ladin Tickets): Milestone 1" \
  -c /dev/null -H <(cat <<'CSS'
<style>
body{font-family:Helvetica,Arial,sans-serif;font-size:10.5pt;line-height:1.4;max-width:none;margin:0;color:#111}
h1{font-size:17pt;border-bottom:2px solid #345;padding-bottom:3px;margin-top:22px}
h2{font-size:13.5pt;margin-top:18px;color:#234} h3{font-size:11.5pt;color:#234}
table{border-collapse:collapse;width:100%;margin:8px 0;font-size:9pt;page-break-inside:auto}
th,td{border:1px solid #999;padding:3px 5px;vertical-align:top;text-align:left} th{background:#e6ecf5}
tr{page-break-inside:avoid}
code{font-size:8.8pt;background:#f3f3f3;padding:0 2px} pre{background:#f5f5f5;padding:6px;font-size:8.5pt;white-space:pre-wrap;border:1px solid #ddd}
pre code{background:none}
img{max-width:100%} figure{margin:0} figcaption{font-size:9pt;color:#555;text-align:center}
.pb{page-break-after:always} header#title-block-header{text-align:center;margin-bottom:10px}
nav#TOC{font-size:9.5pt} .title{font-size:20pt}
</style>
CSS
) -o /tmp/m1_report.html
cp er/ER.png /tmp/ 2>/dev/null; mkdir -p /tmp/er && cp er/ER.png /tmp/er/ER.png

node -e '
const { chromium } = require("playwright");
(async () => {
  const b = await chromium.launch(); const p = await b.newPage();
  await p.goto("file:///tmp/m1_report.html", { waitUntil: "load" });
  await p.pdf({ path: process.argv[1], format: "A4", margin: { top: "16mm", bottom: "16mm", left: "14mm", right: "14mm" },
    displayHeaderFooter: true, headerTemplate: "<span></span>",
    footerTemplate: "<div style=\"font-size:8px;width:100%;text-align:center\">S4 Event Ticketing — M1 — page <span class=pageNumber></span>/<span class=totalPages></span></div>" });
  await b.close();
})();' "$(pwd)/M1_REPORT.pdf"
echo "written docs/M1_REPORT.pdf"
