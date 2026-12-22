"""Batch Git/Arc review fingerprints off the Neovim event loop. JSON over stdin/stdout."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile


def digest(data):
    return hashlib.sha256(data).hexdigest()


def working(path):
    try:
        mode = path.lstat().st_mode
    except FileNotFoundError:
        return None
    if stat.S_ISLNK(mode):
        return ["link", digest(os.readlink(bytes(path)))]
    if not stat.S_ISREG(mode):
        raise ValueError(f"Unsupported file type: {path}")
    sha = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 256), b""):
            sha.update(chunk)
    return [mode & 0o111, sha.hexdigest()]


def read(path):
    data = json.loads(path.read_bytes())
    if not isinstance(data, dict):
        raise ValueError(f"Invalid record: {path}")
    return data


def store(path, marks):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(json.dumps(marks).encode())
    os.replace(f.name, path)


class Checkout:
    def __init__(self, group):
        self.root = Path(group["root"])
        self.vcs = group["vcs"]
        self.base = group.get("base")
        self.target = group.get("target")
        self.files = group["files"]

    def run(self, *args):
        return subprocess.check_output([self.vcs, *args], cwd=self.root, timeout=15, stderr=subprocess.PIPE)

    def identity(self, directory):
        mode = ["merge", self.target] if self.target else ["revision", self.base] if self.base else ["working"]
        if self.vcs == "git":
            branch = self.run("branch", "--show-current").decode().strip()
            if not branch:
                branch = self.run("rev-parse", "HEAD").decode().strip()
        else:
            info = json.loads(self.run("info", "--json"))
            branch = info.get("branch") or info["hash"]
            if self.base and not self.target and re.fullmatch(r"pr-[0-9]+-i[0-9]+", branch):
                state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
                path = state / "nvim-control/reviews" / (branch + ".json")
                if path.exists():
                    pr = read(path)
                    if pr.get("root") == str(self.root) and pr.get("base") == self.base and pr.get("name") == branch:
                        if self.run("rev-parse", "HEAD").decode().strip() != pr["merge"]:
                            raise ValueError(f"Wrong HEAD for {branch}")
                        return directory / (branch + ".json")
        key = json.dumps([self.vcs, str(self.root), branch, mode])
        return directory / (digest(key.encode()) + ".json")

    def git_versions(self, paths):
        left, index = {}, {}
        # New repositories have an index but no HEAD yet.
        ref = self.base or "HEAD"
        if not self.base:
            try:
                self.run("rev-parse", "--verify", "HEAD")
            except subprocess.CalledProcessError:
                if any(self.files[p][0] not in "A?" for p in paths):
                    raise
                ref = None
        for start in range(0, len(paths), 128):
            batch = paths[start:start + 128]
            for dest, args in [(left, ["ls-tree", "-z", ref]), (index, ["ls-files", "-s", "-z"])]:
                if (dest is left and not ref) or (dest is index and self.base):
                    continue
                for row in self.run("--literal-pathspecs", *args, "--", *batch).split(b"\0"):
                    if row:
                        metadata, path = row.split(b"\t", 1)
                        dest[os.fsdecode(path)] = metadata.decode()
        return left, index

    def arc_versions(self, paths):
        left, index, parents = {}, {}, set()
        for path in paths:
            status = self.files[path]
            if status == "??":
                continue
            if (status[1] if self.base else status[0]) != "A":
                parents.add(os.path.dirname(path) or ".")
            # Unstaged files have the same baseline and index. Arc ls-files
            # has no --stage, so only fetch blobs with a staged change.
            if not self.base and status[0] not in " D":
                index[path] = digest(self.run("show", ":" + path))
        for parent in parents:
            rows = json.loads(self.run("ls-tree", "--json", self.base or "HEAD", parent + "/"))
            for row in rows:
                left[row["name"]] = [row["mode"], row["hash"]]
        return left, index

    def apply(self, marks, selected, errors):
        paths = [p for p in self.files if p in marks or p in selected]
        if not paths:
            return []
        left, index = self.git_versions(paths) if self.vcs == "git" else self.arc_versions(paths)
        verified = []
        for p in paths:
            status = self.files[p]
            try:
                if status in ("UU", "AA", "DD", "AU", "UA", "DU", "UD"):
                    raise ValueError(f"Unresolved conflict: {p}")
                right = working(self.root / p)
                if right is None and "D" not in status:
                    raise ValueError(f"Missing file: {p}")
                if self.vcs == "git" and not self.base and status != "??" and status[0] != "D" and p not in index:
                    raise ValueError(f"Missing index entry: {p}")
                if p not in left and status != "??" and (status[1] if self.base else status[0]) != "A":
                    raise ValueError(f"Missing baseline: {p}")
                stamp = [status, left.get(p), index.get(p), right]
                if p in selected:
                    marks[p] = stamp
                elif marks.get(p) != stamp:
                    marks.pop(p, None)
                if p in marks:
                    verified.append(str(self.root / p))
            except (OSError, ValueError) as e:
                errors.append(str(e))
        return verified


def previous(path):
    match = re.fullmatch(r"(pr-\d+-i)(\d+)", path.stem)
    if match:
        prefix, n = match.groups()
        older = {int(p.stem[len(prefix):]): p for p in path.parent.glob(prefix + "*.json")
                 if p.stem[len(prefix):].isdigit() and int(p.stem[len(prefix):]) < int(n)}
        if older:
            return read(older[max(older)])
    return {}


def run(request):
    directory = Path(request["dir"])
    if not directory.exists() and not any(g.get("selected") for g in request["groups"]):
        return dict(verified=[], errors=[])
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    verified, errors = [], []
    for group in request["groups"]:
        try:
            checkout = Checkout(group)
            path = checkout.identity(directory)
            if not path.exists() and not group.get("selected") and not path.stem.startswith("pr-"):
                continue
            # Serialize only this comparison. Readers of older PR iterations
            # see an atomic snapshot, never a partially written set of marks.
            with path.with_suffix(".lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                original = read(path) if path.exists() else None
                marks = original.copy() if original is not None else previous(path)
                selected = set(group.get("selected", []))
                # A clean file can later become dirty again with identical bytes.
                # Forget it only inside the folders included in this full refresh.
                if not selected:
                    for p in list(marks):
                        if p not in checkout.files and any(p.startswith(prefix) for prefix in group.get("prefixes", [])):
                            del marks[p]
                if request.get("clear"):
                    for p in selected:
                        marks.pop(p, None)
                    selected = set()
                checked = checkout.apply(marks, selected, errors)
                if marks != original and (original is not None or marks or path.stem.startswith("pr-")):
                    store(path, marks)
                verified.extend(checked)
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as e:
            errors.append(str(e))
    return dict(verified=verified, errors=errors)


if __name__ == "__main__":
    os.umask(0o077)
    print(json.dumps(run(json.load(sys.stdin))))
