"""Review lifecycle with fake Arc and editor commands. No mount, build or desktop access."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

path = Path(__file__).resolve().parents[1] / "home/.agents/skills/nvim-control/scripts/review.py"
spec = importlib.util.spec_from_file_location("review", path)
review = importlib.util.module_from_spec(spec)
spec.loader.exec_module(review)


class Review(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        home = Path(temp.name).resolve()
        self.root = home / "checkout"
        self.state = home / "state"
        (self.root / ".arc").mkdir(parents=True)
        (self.root / ".arc/HEAD").touch()
        (self.root / "service").mkdir()
        (self.root / "library").mkdir()
        (self.root / "service/main.cpp").touch()
        self.editors = []
        self.calls = []
        self.name = "pr-12345678-i3"
        self.base, self.merge = "a"*40, "b"*40
        self.head = self.merge
        self.dirty = ""
        self.args = ["open", "--pr", "12345678", "--iteration", "3", "--diff-id", "45",
                     "--base", self.base, "--merge", self.merge, "--folder", "service",
                     "--folder", "library", "--file", "service/main.cpp"]
        self.addCleanup(patch.stopall)
        patch.object(review, "STATE", self.state).start()
        patch.object(review, "run", self.run_command).start()
        self.build = patch.object(review.subprocess, "run").start()

    def run_command(self, *args, cwd=None):
        args = tuple(map(str, args))
        self.calls.append(args)
        if args[:3] == ("ya", "tool", "arc-wt"):
            if args[3] == "add":
                self.assertEqual(args[4:8], (self.name, "--base", self.merge, "--no-hooks"))
                self.owner = args[args.index("--lease-owner")+1]
                return "{}"
            if args[3:] == ("list", "--porcelain"):
                return f"name {self.name}" if hasattr(self, "owner") else ""
            if args[3] == "list":
                return (f"worktree {self.root}\nname {self.name}\nbranch {self.name}\nbase {self.merge}\n"
                        f"pre-remove-hook none\nlease-owner {self.owner}\nlease-renewed stamp")
            self.assertIn(args[3], ["lease", "remove"])
            return ""
        if args[0] == "arc":
            self.assertEqual(cwd, self.root)
            return self.head if args[1] == "rev-parse" else self.dirty
        self.assertEqual(args[:2], ("nvim-ctl", "--json"))
        if args[-2:] == ("lsp", "status"):
            return json.dumps([dict(name="clangd", initialized=True, database=str(self.root / "service"))])
        if args[2] == "list":
            return json.dumps(self.editors)
        if args[2] == "launch":
            self.editors.append(dict(pid=33, instance="abc", name=self.name, cwd=str(self.root/"service"),
                                     workspace={"roots":[]}, buffers=[]))
        return json.dumps(self.editors[0])

    def invoke(self, *args):
        with patch.object(review.sys, "argv", ["review.py", *args]), patch.object(review.os, "umask"):
            return review.main()

    def test_pinned_resume_cleanup(self):
        self.invoke(*self.args)
        self.assertIn(("nvim-ctl","--json","--target","33","diff","base",self.base), self.calls)
        roots = (str(self.root/"service"), str(self.root/"library"))
        self.assertIn(("nvim-ctl","--json","--target","33","workspace","set",*roots), self.calls)
        self.invoke(*self.args)
        self.assertEqual(sum(cmd[2] == "launch" for cmd in self.calls), 1)
        with self.assertRaisesRegex(ValueError, "Close"):
            self.invoke("remove", self.name)
        self.editors.clear()
        self.invoke("resume", self.name)
        launches = [cmd[-2:] for cmd in self.calls if cmd[2] == "launch"]
        self.assertEqual(launches, [("--zellij", "tab")] * 2)
        self.editors.clear()
        self.dirty = "M changed"
        with self.assertRaisesRegex(ValueError, "contains changes"):
            self.invoke("remove", self.name)
        self.dirty = ""
        self.invoke("remove", self.name)
        self.assertEqual(self.calls[-1][3:], ("remove", self.name, "--at-pinned-base", "--lease-owner",
                                              self.owner, "--lease-renewed", "stamp"))
        self.assertEqual(self.invoke("list"), [])

    def test_explicit_compdb(self):
        self.invoke(*self.args)
        self.build.assert_not_called()
        self.editors[0]["buffers"] = [{"path": str(self.root / "service/main.cpp")}]
        with self.assertRaisesRegex(ValueError, "No ya.make"):
            self.invoke("compdb", self.name, "library")
        self.build.assert_not_called()
        with patch.object(Path, "is_file", return_value=True):
            result = self.invoke("compdb", self.name, "service")
        self.assertEqual(self.build.call_args.args[0], ["arc-compdb", self.root / "service"])
        self.assertEqual(result["active"], result["generated"])
        self.assertEqual(self.calls[-2][-3:], ("lsp", "restart", "clangd"))

    def test_guardrails(self):
        self.head = "f"*40
        with self.assertRaisesRegex(ValueError, "Wrong revision"):
            self.invoke(*self.args)
        self.head = self.merge
        with self.assertRaisesRegex(ValueError, "Different snapshot"):
            self.invoke(*self.args, "--diff-id", "46")
        with self.assertRaisesRegex(ValueError, "Outside checkout"):
            self.invoke(*self.args, "--folder", "../")
        self.owner = "other"
        with self.assertRaisesRegex(ValueError, "Unexpected worktree"):
            self.invoke("resume", self.name)
        self.assertEqual(self.editors, [])


if __name__ == "__main__":
    unittest.main()
