#!/usr/bin/env python3
"""Open a pinned Arc review in Neovim. Run from an Arc checkout outside the review worktree."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import uuid

STATE = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "nvim-control/reviews"


def run(*cmd, cwd=None):
    return subprocess.check_output(cmd, cwd=cwd, text=True, timeout=180).strip()


def wt(*args):
    return run("ya", "tool", "arc-wt", *args)


def ctl(*args):
    return json.loads(run("nvim-ctl", "--json", *args))


def require(condition, message):
    if not condition:
        raise ValueError(message)


def store(record):
    path = STATE / (record["name"] + ".json")
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(record, indent=2) + "\n")
    tmp.replace(path)


def inspect(record):
    rows = wt("list", "--porcelain", "--verbose", record["name"]).splitlines()
    fields = {line.partition(" ")[0]: line.partition(" ")[2] for line in rows}
    require(fields.get("name") == record["name"] and fields.get("branch") == record["name"]
            and fields.get("lease-owner") == record["owner"] and fields.get("base") == record["merge"]
            and fields.get("pre-remove-hook") == "none", "Unexpected worktree, lease, base or hooks")
    root = Path(fields["worktree"])
    require(root.is_absolute() and str(root) == record.get("root", str(root)), "Worktree path changed")
    return root, fields


def verify(record, remount=False):
    root, fields = inspect(record)
    if "unmounted" in fields and remount:
        wt("remount", record["name"], "--lease-owner", record["owner"])
        root, fields = inspect(record)
    require("unmounted" not in fields and (root / ".arc/HEAD").is_file(), "Worktree is unmounted")
    require(run("arc", "rev-parse", "HEAD", cwd=root) == record["merge"], "Wrong revision in worktree")
    return root, fields


def inside(root, path):
    return root in Path(path).resolve().parents or Path(path).resolve() == root


def resolve(root, relative):
    path = (root / relative).resolve()
    require(not Path(relative).is_absolute() and root in path.parents, f"Outside checkout or too broad: {relative}")
    return path


def editor(record):
    matches = [e for e in ctl("list") if e["name"] == record["name"]]
    if not matches:
        return None
    require(len(matches) == 1 and not matches[0].get("unavailable"), "Ambiguous or busy review editor")
    match = matches[0]
    require(inside(Path(record["root"]), match["cwd"]) and
            match["instance"] == record.get("instance", match["instance"]), "Editor identity changed")
    return match


def open_editor(record, mode):
    root, _ = verify(record, remount=True)
    record["root"] = str(root)
    folders = [resolve(root, item) for item in record["folders"]]
    require(all(p.is_dir() for p in folders), "Missing workspace directory, correct --folder and retry open")
    file = resolve(root, record["file"]) if record.get("file") else None
    if file:
        require(file.is_file() and any(parent in file.parents for parent in folders), "Invalid initial --file")
    wt("lease", "renew", record["name"], "--owner", record["owner"])
    current = editor(record)
    if current and record.get("ready"):
        return current  # Keep the user's view and edits on a repeated request.
    if not current:
        current = ctl("launch", folders[0], "--name", record["name"], "--zellij", mode)
    record.update(instance=current["instance"], ready=False)
    store(record)
    target = ("--target", str(current["pid"]))
    ctl(*target, "workspace", "set", *folders)
    ctl(*target, "diff", "base", record["base"])
    if file:
        ctl(*target, "open", file)
    ctl(*target, "explorer")
    record["ready"] = True
    store(record)
    return ctl(*target, "status")


def generate(target):
    # This command runs a build. Keep it separate from opening or resuming a review.
    subprocess.run(["arc-compdb", target], stdout=sys.stderr, check=True)


def compdb(record, targets):
    root, _ = verify(record)
    directories = list(dict.fromkeys(resolve(root, t) for t in targets))
    for folder in directories:
        require((folder / "ya.make").is_file(), f"No ya.make in {folder}")
    wt("lease", "renew", record["name"], "--owner", record["owner"])
    for folder in directories:
        generate(folder)
        require((folder / "compile_commands.json").is_file(), f"No database in {folder}")
    result = {"generated": list(map(str, directories)), "active": []}
    current = editor(record)
    if not current:
        return result
    target = ("--target", str(current["pid"]))
    status = ctl(*target, "status")
    if not any(Path(buf["path"]).suffix.lower() in {".c", ".cpp", ".cc", ".cxx", ".h", ".hpp", ".hh", ".hxx"}
               for buf in status["buffers"]):
        return result
    ctl(*target, "lsp", "restart", "clangd")
    # Clients attach asynchronously. Unopened projects may have no client yet.
    deadline = time.monotonic() + 8
    while True:
        clients = ctl(*target, "lsp", "status")
        result["active"] = sorted({c["database"] for c in clients
                                   if c["name"] == "clangd" and c.get("initialized") and c.get("database")})
        if set(result["generated"]) <= set(result["active"]) or time.monotonic() >= deadline:
            return result
        time.sleep(.4)


def remove(record):
    root, fields = verify(record)
    require(not inside(root, Path.cwd()), "Run cleanup outside this checkout")
    for e in ctl("list"):
        require(not e.get("unavailable"), "Cannot check a busy editor, retry after it responds")
        status = ctl("--target", str(e["pid"]), "status")
        paths = [status["cwd"], *status["workspace"]["roots"]]
        paths.extend(buf["path"] for buf in status["buffers"] if buf["path"])
        require(status["name"] != record["name"] and not any(inside(root, p) for p in paths),
                f"Close worktree buffers and editor {status['name']} before cleanup")
    require(not run("arc", "status", "-s", "-u", "all", cwd=root), "Worktree contains changes")
    wt("remove", record["name"], "--at-pinned-base", "--lease-owner", record["owner"],
       "--lease-renewed", fields["lease-renewed"])
    (STATE / (record["name"] + ".json")).unlink()
    return {"removed": record["name"]}


def manage(args, name):
    create = args.action == "open"
    path = STATE / (name + ".json")
    if create:
        require(args.diff_id > 0 and all(re.fullmatch(r"[a-f0-9]{40}(?:[a-f0-9]{24})?", h)
                for h in (args.base, args.merge)), "Supply full base and merge commit hashes and diff ID")
        snapshot = dict(pr=args.pr, iteration=args.iteration, diff_id=args.diff_id, base=args.base, merge=args.merge)
        if path.exists():
            record = json.loads(path.read_text())
            require(all(record[k] == v for k, v in snapshot.items()), "Different snapshot already owns this name")
            record.update(folders=args.folder, file=args.file)
        else:
            record = dict(snapshot, name=name, owner=str(uuid.uuid4()), folders=args.folder, file=args.file)
        # A previous add may have failed or lost its reply. Never issue add again
        # for a registered entry. Verification below checks ownership and HEAD.
        if "root" not in record and f"name {name}" not in wt("list", "--porcelain").splitlines():
            store(record)
            print(f"Creating {name}. State: {path}", file=sys.stderr)
            wt("add", name, "--base", args.merge, "--no-hooks", "--lease-owner", record["owner"],
               "--lease-reason", name, "--json")
    else:
        record = json.loads(path.read_text())
    require(record["name"] == name, "Inconsistent review metadata")
    if args.action == "compdb":
        return compdb(record, args.targets)
    if args.action == "remove":
        return remove(record)
    return open_editor(record, args.zellij)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    new = sub.add_parser("open")
    for key in ("pr", "iteration", "diff-id"):
        new.add_argument("--" + key, type=int, required=True)
    for key in ("base", "merge"):
        new.add_argument("--" + key, required=True)
    new.add_argument("--folder", action="append", required=True, help="Checkout-relative, primary service first")
    new.add_argument("--file", help="Checkout-relative first file")
    resume = sub.add_parser("resume")
    resume.add_argument("name")
    for command in (new, resume):
        command.add_argument("--zellij", choices=["tab", "window", "auto"], default="tab",
                             help="Open a new tab in Codex's Zellij session by default")
    build = sub.add_parser("compdb", help="Explicitly build sources and generate databases for selected targets")
    build.add_argument("name")
    build.add_argument("targets", nargs="+", help="Checkout-relative directories containing ya.make")
    sub.add_parser("remove").add_argument("name")
    sub.add_parser("list")
    args = parser.parse_args()
    os.umask(0o077)
    STATE.mkdir(parents=True, exist_ok=True)
    if args.action == "list":
        return [json.loads(p.read_text()) for p in sorted(STATE.glob("pr-*.json"))]
    name = f"pr-{args.pr}-i{args.iteration}" if args.action == "open" else args.name
    require(re.fullmatch(r"pr-[1-9][0-9]*-i[1-9][0-9]*", name), "Expected pr-N-iN")
    with (STATE / (name + ".lock")).open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return manage(args, name)


if __name__ == "__main__":
    try:
        print(json.dumps(main(), ensure_ascii=False))
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as err:
        sys.exit(str(err))
