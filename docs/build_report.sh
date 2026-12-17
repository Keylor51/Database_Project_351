#!/usr/bin/env bash
# Builds docs/REPORT.pdf from docs/REPORT.md (needs pandoc, graphviz, python3 + Pillow, Node.js + playwright).
#   bash docs/build_report.sh
set -euo pipefail
export LANG=C.UTF-8 LC_ALL=C.UTF-8
cd "$(dirname "$0")"
python3 er/make_er.py
dot -Tpdf er/ER.dot -o ER.pdf
dot -Tpng -Gdpi=110 er/ER.dot -o er/ER.png
python3 -c "from PIL import Image; Image.open('er/ER.png').rotate(90, expand=True).save('er/ER_rot.png')"

pandoc REPORT.md -s --resource-path=. -o _report.html -H <(cat <<'CSS'
<style>
body{font-family:Helvetica,Arial,sans-serif;font-size:9.6pt;line-height:1.33;max-width:none;margin:0;color:#111}
header#title-block-header{text-align:center;margin:0 0 6px} .title{font-size:17pt;margin:0} .subtitle{font-size:10.5pt;color:#444;margin:2px 0 0}
h1{font-size:13pt;border-bottom:1.5px solid #345;padding-bottom:2px;margin:14px 0 6px;color:#123}
p{margin:4px 0} ul{margin:4px 0;padding-left:18px}
table{border-collapse:collapse;width:100%;margin:6px 0;font-size:8.3pt}
th,td{border:1px solid #9aa;padding:2px 4px;vertical-align:top;text-align:left} th{background:#e6ecf5}
tr{page-break-inside:avoid}
code{font-size:8pt;background:#f2f2f2;padding:0 2px;border-radius:2px}
.pb{page-break-after:always}
img.er{height:262mm;display:block;margin:0 auto}
</style>
CSS
)
node -e '
const { chromium } = require("playwright");
(async () => {
  const b = await chromium.launch(); const p = await b.newPage();
  await p.goto("file://" + process.argv[2], { waitUntil: "load" });
  await p.pdf({ path: process.argv[1], format: "A4",
    margin: { top: "13mm", bottom: "14mm", left: "13mm", right: "13mm" },
    displayHeaderFooter: true, headerTemplate: "<span></span>",
    footerTemplate: "<div style=\"font-size:7.5px;width:100%;text-align:center;color:#555\">S4 Event Ticketing (Ladin Tickets) — final report — page <span class=pageNumber></span> / <span class=totalPages></span></div>" });
  await b.close();
})();' "$(pwd)/REPORT.pdf" "$(pwd)/_report.html"
rm -f _report.html
echo "written docs/REPORT.pdf"
