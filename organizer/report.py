"""Write the scan report: CSV, a self-contained HTML page and the plan file."""
from __future__ import annotations

import csv
import datetime
import html
import json
from collections import Counter
from pathlib import Path

from planner import plan_hash

COLUMNS = ["move #", "action", "type", "file", "new place", "reason", "size MB"]
ORDER = ["move", "unsure", "refused", "duplicate", "ok", "left"]
MEANING = {"move": "will be moved", "unsure": "please look, not moved", "refused": "not possible, not moved",
           "duplicate": "second copy, not moved", "ok": "already in the right place", "left": "stays where it is"}
HTML_LIMIT = 500  # photos can be 100,000 rows; the browser would hang


def rows(items):
    for i in sorted(items, key=lambda i: (ORDER.index(i.action), i.move_id or 0, str(i.path))):
        yield [i.move_id or "", i.action, i.category, str(i.path), str(i.dst or ""), i.reason, f"{i.info.size / 1048576:.1f}"]


def summary(items, moves) -> dict:
    return {"files": len(items), "types": dict(Counter(i.category for i in items)),
            "actions": dict(Counter(i.action for i in items)), "moves": len(moves)}


def write_reports(folder: Path, settings, items, moves, problems) -> dict[str, Path]:
    folder.mkdir(parents=True, exist_ok=True)
    now = datetime.datetime.now()
    stamp, n = f"{now:%Y%m%d-%H%M%S}", 1
    while (folder / f"plan-{stamp}.json").exists():
        n += 1
        stamp = f"{now:%Y%m%d-%H%M%S}-{n}"
    paths = {k: folder / f"{name}-{stamp}.{k}" for k, name in (("csv", "report"), ("html", "report"), ("json", "plan"))}
    table = list(rows(items))

    # utf-8-sig, so Excel shows Hindi names and accents correctly.
    # surrogateescape names cannot be written as UTF-8, hence errors="replace".
    with paths["csv"].open("x", encoding="utf-8-sig", errors="replace", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(COLUMNS)
        writer.writerows(table)
    with paths["html"].open("x", encoding="utf-8", errors="replace") as f:
        f.write(_html(table, problems, now))
    plan = {"tool": "home-media-organizer", "version": 1, "created": now.isoformat(timespec="seconds"),
            "hash": plan_hash(moves), "allowed_targets": [str(settings.movies_dir), str(settings.shows_dir)]
            + ([str(settings.review_dir)] if settings.move_unsure else []),
            "journal_dir": str(folder), "summary": summary(items, moves), "moves": moves}
    with paths["json"].open("x", encoding="utf-8") as f:
        json.dump(plan, f, indent=1)
    return paths


def _html(table, problems, now) -> str:
    out = ["""<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Media organizer report</title><style>
body{font:15px system-ui,sans-serif;margin:24px;color:#222;background:#fff}h2{margin-top:32px}
table{border-collapse:collapse;width:100%}th,td{border-bottom:1px solid #ddd;padding:6px 8px;text-align:left;vertical-align:top;overflow-wrap:anywhere}
th{background:#f3f3f3;position:sticky;top:0}th,td:first-child,td:last-child{white-space:nowrap;overflow-wrap:normal}
input{font-size:16px;padding:8px;width:100%;max-width:480px}</style></head><body>"""]
    out.append(f"<h1>Media organizer report</h1><p>{now:%d %b %Y %H:%M}. The scan moved nothing. This is only a plan.</p>")
    out.append('<input id="q" placeholder="Type to filter, for example a film name">')
    if problems:
        out.append("<h2>Could not be read</h2><ul>" + "".join(f"<li>{html.escape(p)}</li>" for p in problems) + "</ul>")
    for action in ORDER:
        part = [r for r in table if r[1] == action]
        if not part:
            continue
        out.append(f"<h2>{action} ({len(part)}): {MEANING[action]}</h2>")
        if len(part) > HTML_LIMIT and action in ("left", "ok"):
            out.append(f"<p>Only the first {HTML_LIMIT} are shown here. The CSV file has all of them.</p>")
            part = part[:HTML_LIMIT]
        columns = [c for c in range(len(COLUMNS)) if c != 1 and (action == "move" or c not in (0, 4))]
        out.append("<table><thead><tr>" + "".join(f"<th>{COLUMNS[c]}</th>" for c in columns) + "</tr></thead><tbody>")
        for r in part:
            out.append("<tr>" + "".join(f"<td>{html.escape(str(r[c]))}</td>" for c in columns) + "</tr>")
        out.append("</tbody></table>")
    out.append("""<script>document.getElementById("q").oninput=e=>{const q=e.target.value.toLowerCase();
document.querySelectorAll("tbody tr").forEach(r=>r.hidden=!r.textContent.toLowerCase().includes(q))}</script></body></html>""")
    return "\n".join(out)
