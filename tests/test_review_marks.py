"""Isolated Git/Arc fixtures for the Neovim review worker."""
import concurrent.futures
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
SCRIPT = REPO / "home/.config/nvim/review_marks.py"


class Reviews(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.tmp = Path(temp.name).resolve()
        self.directory = self.tmp / "marks"
        self.root = self.tmp / "checkout"
        self.env = dict(os.environ, XDG_STATE_HOME=str(self.tmp), PATH=str(self.tmp)+":"+os.environ["PATH"])

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, text=True).strip()

    def check(self, files, *selected, vcs="git", clear=False, errors=False, **opts):
        group = dict(root=str(self.root), vcs=vcs, files=files, selected=selected, **opts)
        request = dict(dir=str(self.directory), groups=[group], clear=clear)
        data = json.loads(subprocess.check_output([sys.executable, SCRIPT], env=self.env,
                                                 input=json.dumps(request).encode(), timeout=10))
        self.assertEqual(bool(data["errors"]), errors, data)
        return {os.path.relpath(f, self.root) for f in data["verified"]}

    def test_git(self):
        subprocess.check_call(["git", "clone", "-q", "--local", REPO, self.root])
        name, binary, gone = "README.md", "binary [1]", ".gitignore"
        (self.root / name).write_bytes(b"stage1")
        self.git("add", name)
        (self.root / name).write_bytes(b"working")
        (self.root / binary).write_bytes(b"a\0b")
        (self.root / gone).unlink()
        files = {name: "MM", binary: "??", gone: " D"}
        with concurrent.futures.ThreadPoolExecutor(3) as pool:
            list(pool.map(lambda p: self.check({p: files[p]}, p), files))
        (self.root / name).touch()
        self.assertEqual(self.check(files), set(files))
        (self.root / name).write_bytes(b"stage2")
        self.git("add", name)
        (self.root / name).write_bytes(b"working")
        self.assertEqual(self.check(files), {binary, gone})
        (self.root / binary).write_bytes(b"a\0c")
        self.assertEqual(self.check(files), {gone})
        self.assertEqual(self.check(files, gone, clear=True), set())
        self.check(files, name)
        branch = self.git("branch", "--show-current")
        self.git("branch", "another-review")
        self.git("symbolic-ref", "HEAD", "refs/heads/another-review")
        self.assertEqual(self.check(files), set())
        self.git("symbolic-ref", "HEAD", "refs/heads/" + branch)
        self.assertEqual(self.check(files), {name})
        self.check({}, prefixes=[""])
        self.assertFalse(self.check(files))
        self.check(files, name)
        # A corrupt record cannot grant a check or erase the broken file.
        for f in self.directory.glob("*.json"):
            f.write_text("{")
        self.assertFalse(self.check(files, errors=True))

    def test_moving_base(self):
        subprocess.check_call(["git", "clone", "-q", "--local", REPO, self.root])
        names = {"README.md": " M", ".gitignore": " M"}
        original = self.git("rev-parse", "HEAD")
        (self.root / "README.md").write_text("new baseline")
        self.git("add", "README.md")
        moved = self.git("write-tree")
        for p in names:
            (self.root / p).write_text("working")
        self.check(names, *names, base=original, target="main")
        self.assertEqual(self.check(names, base=moved, target="main"), {".gitignore"})
        self.assertFalse(self.check(names, base=original))

    def test_arc_iteration(self):
        arc = self.tmp / "arc"
        arc.write_text("""#!/bin/sh
case "$1" in
 info) printf '{"branch":"%s"}' "${PWD##*/}" ;;
 rev-parse) echo merge ;;
 ls-tree) cat baseline ;;
 *) exit 1 ;;
esac
""")
        arc.chmod(0o700)
        records = self.tmp / "nvim-control/reviews"
        records.mkdir(parents=True)
        files = {"same": " M", "edited": " M", "base-changed": " D"}
        for n in (1, 2):
            name = f"pr-123-i{n}"
            self.root = self.tmp / name
            self.root.mkdir()
            (records / (name + ".json")).write_text(json.dumps(
                dict(root=str(self.root), name=name, base=str(n), merge="merge")))
            (self.root / "baseline").write_text(json.dumps([
                dict(name=p, mode="100644", hash=str(n) if p == "base-changed" else "blob") for p in files]))
            (self.root / "same").write_text("same")
            (self.root / "edited").write_text(str(n))
            if n == 1:
                self.assertEqual(self.check(files, *files, vcs="arc", base="1"), set(files))
            else:
                self.assertEqual(self.check(files, vcs="arc", base="2"), {"same"})
                self.assertFalse(self.check(files, "same", vcs="arc", base="2", clear=True))
                self.assertFalse(self.check(files, vcs="arc", base="2"))
        self.root = self.tmp / "pr-123-i1"
        self.assertEqual(self.check(files, vcs="arc", base="1"), set(files))


if __name__ == "__main__":
    unittest.main()
