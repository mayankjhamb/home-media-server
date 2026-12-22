"""Sort a messy media disk into the folders Jellyfin expects.

  python organize.py scan
  python organize.py apply  <plan file>
  python organize.py undo   <journal file>
  python organize.py status
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import report
from journal import MoveError, apply_plan, journal_state, undo_journal
from planner import Planner, plan_hash
from scanner import SettingsError, build_settings, is_inside, read_config, walk

DEFAULT_CONFIG = Path(__file__).resolve().parent.parent / "config" / "settings.json"


def parse_args(argv):
    parser = argparse.ArgumentParser(description="Sort films and shows into the Jellyfin folder layout. Never deletes or overwrites.")
    sub = parser.add_subparsers(dest="command", required=True)

    def add_settings(p):
        p.add_argument("--config", type=Path, help=f"settings file (default: {DEFAULT_CONFIG})")
        p.add_argument("--journal-dir")

    scan = sub.add_parser("scan", help="look at the disk and write a plan; moves nothing")
    add_settings(scan)
    scan.add_argument("--scan-root", action="append", help="folder to scan (can be given more than once)")
    scan.add_argument("--movies-dir")
    scan.add_argument("--shows-dir")
    scan.add_argument("--home-media-dir", action="append", help="folder with home videos/photos (more than once is fine)")
    scan.add_argument("--review-dir")
    scan.add_argument("--exclude", action="append", help="folder to leave out (more than once is fine)")
    scan.add_argument("--min-movie-mb", type=float, help="without a year, smaller files are 'unsure' (default 300)")
    scan.add_argument("--min-age-seconds", type=float, help="ignore files changed more recently (default 60)")
    scan.add_argument("--move-unsure", action="store_true", default=None, help="also plan to move unsure videos into reviewDir")

    apply = sub.add_parser("apply", help="run a plan made by scan")
    apply.add_argument("plan", type=Path)
    apply.add_argument("--dry-run", action="store_true", help="check and show everything, move nothing")
    apply.add_argument("--skip", default="", help="move numbers to leave out, e.g. --skip 4,17")
    apply.add_argument("--yes", action="store_true", help="do not ask")
    apply.add_argument("--journal-dir", help="default: the folder used by the scan")

    undo = sub.add_parser("undo", help="put everything from one apply back")
    undo.add_argument("journal", type=Path)
    undo.add_argument("--dry-run", action="store_true")
    undo.add_argument("--yes", action="store_true", help="do not ask")

    status = sub.add_parser("status", help="show the last journals")
    add_settings(status)
    return parser.parse_args(argv)


def load_config(args) -> dict:
    if args.config:
        return read_config(args.config)
    if DEFAULT_CONFIG.exists():
        return read_config(DEFAULT_CONFIG)
    return {}  # everything can come from flags; build_settings says what is missing


def confirm(word: str) -> bool:
    try:
        return input(f"Type {word} to continue: ").strip() == word
    except EOFError:
        return False


def cmd_scan(args) -> int:
    settings = build_settings(load_config(args), args)
    print("Scanning... (nothing will be moved)")
    folders, problems = walk(settings)
    planner = Planner(settings, folders)
    items = planner.build()
    paths = report.write_reports(settings.journal_dir, settings, items, planner.moves, problems)

    info = report.summary(items, planner.moves)
    print(f"\n{info['files']} files found")
    for name, count in sorted(info["types"].items()):
        print(f"  {name:<12}{count:>7}")
    print("\nPlan")
    for action in report.ORDER:
        if count := info["actions"].get(action):
            print(f"  {action:<12}{count:>7}   {report.MEANING[action]}")
    print(f"\nNeed review: {info['actions'].get('unsure', 0)}")
    for p in problems[:10]:
        print(f"WARNING: {p}")
    if len(problems) > 10:
        print(f"WARNING: {len(problems) - 10} more folders/files could not be read (see the HTML report)")
    print(f"\nReport: {paths['html']}\n        {paths['csv']}\nPlan:   {paths['json']}")
    if planner.moves:
        print(f'\nRead the report first. Then run:\n  python organize.py apply "{paths["json"]}"')
    return 0


def load_plan(path: Path) -> dict:
    try:
        plan = json.loads(path.read_text(encoding="utf-8-sig"))
        moves = plan["moves"]
        if plan["tool"] != "home-media-organizer" or plan["version"] != 1:
            raise KeyError("version")
        ok = plan["hash"] == plan_hash(moves)
    except (OSError, ValueError, KeyError, TypeError) as e:
        raise SettingsError(f"Cannot read plan file {path}: {e!r}")
    # A plan edited by hand could contain a typo that sends files to a wrong place.
    if not ok:
        raise SettingsError("The plan file was changed after the scan. Run scan again (use --skip to leave out moves).")
    targets = [Path(t) for t in plan["allowed_targets"]]
    for move in moves:
        dst = Path(move["dst"])
        if ".." in dst.parts or not any(is_inside(dst, t) for t in targets):
            raise SettingsError(f"The plan has a destination outside the media folders: {dst}")
    return plan


def cmd_apply(args) -> int:
    plan = load_plan(args.plan)
    try:
        skip = {int(n) for n in args.skip.replace(" ", ",").split(",") if n}
    except ValueError:
        raise SettingsError("--skip needs numbers from the report, e.g. --skip 4,17")
    unknown = skip - {m["id"] for m in plan["moves"]}
    if unknown:  # a typo here would move a file the user wanted to keep
        raise SettingsError(f"--skip: no such move number: {sorted(unknown)}")
    if not plan["moves"]:
        print("Nothing to move.")
        return 0
    if not args.dry_run and not args.yes:
        print(f"{len(plan['moves']) - len(skip)} files will be moved (plan from {plan['created']}). Nothing is deleted.")
        if not confirm("MOVE"):
            print("Cancelled. Nothing was moved.")
            return 1
    result = apply_plan(plan, Path(args.journal_dir or plan["journal_dir"]), skip, args.dry_run)
    print(f"\n{'Would move' if args.dry_run else 'Moved'}: {result['moved']}   not moved: {result['skipped']}")
    if result["journal"]:
        print(f'To undo:\n  python organize.py undo "{result["journal"]}"')
    return 1 if result["skipped"] > len(skip) else 0


def cmd_undo(args) -> int:
    state = journal_state(args.journal)
    print(f"Journal from {state['time']}: {state['moved']} moved, {state['undone']} already undone, status: {state['status']}")
    if not args.dry_run and not args.yes and not confirm("UNDO"):
        print("Cancelled. Nothing was changed.")
        return 1
    result = undo_journal(args.journal, args.dry_run)
    print(f"\n{'Would restore' if args.dry_run else 'Restored'}: {result['restored']}   problems: {result['problems']}")
    return 1 if result["problems"] else 0


def cmd_status(args) -> int:
    folder = args.journal_dir or load_config(args).get("media", {}).get("journalDir")
    if not folder:
        raise SettingsError("'journalDir' is missing (settings file or --journal-dir)")
    journals = sorted(Path(folder).glob("journal-*.jsonl"), reverse=True)[:10]
    if not journals:
        print(f"No journals in {folder}. Nothing was moved yet.")
    for path in journals:
        try:
            s = journal_state(path)
        except (MoveError, OSError) as e:
            print(f"{path}\n  cannot be read: {e}")
            continue
        print(f"{path}\n  {s['time']}  {s['status']}: {s['moved']} of {s['planned']} moved, {s['undone']} undone"
              + (f", {s['unclear']} unclear (undo checks the disk)" if s["unclear"] else ""))
    return 0


def main(argv=None) -> int:
    for stream in (sys.stdout, sys.stderr):
        # An old Windows console cannot print Hindi names; do not crash on them mid-apply.
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(errors="replace")
    args = parse_args(argv)
    try:
        return {"scan": cmd_scan, "apply": cmd_apply, "undo": cmd_undo, "status": cmd_status}[args.command](args)
    except (SettingsError, MoveError, OSError) as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        print("\nStopped. Every finished move is in the journal; see: python organize.py status", file=sys.stderr)
        return 130


if __name__ == "__main__":
    sys.exit(main())
