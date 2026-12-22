"""Integration with isolated Neovim servers, using a local stand-in for Zellij."""
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import unittest

HOME = Path(__file__).resolve().parents[1] / "home"
CLI = HOME / ".local/bin/nvim-ctl"


class Control(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.env = dict(os.environ, XDG_STATE_HOME=str(self.root), XDG_CONFIG_HOME=str(HOME / ".config"),
                        ZELLIJ_SESSION_NAME="test", PATH=str(self.root) + ":" + os.environ["PATH"])
        for key in ["NVIM", "NVIM_APPNAME", "CODEX_DRAFT_SERVER", "NVIM_CTL_INSTANCE", "CODEX_THREAD_ID"]:
            self.env.pop(key, None)
        self.init = self.root / "init.lua"
        self.init.write_text("""
vim.opt.rtp:prepend(vim.fn.stdpath("config"))
vim.opt.rtp:prepend(vim.fn.stdpath("data") .. "/lazy/snacks.nvim")
require("snacks").setup({})
vim.api.nvim_buf_set_lines(0,0,-1,false,{"preserve me"})
require("config.control").register()
""")
        (self.root / "папка X").mkdir()
        (self.root / "lib").mkdir()
        (self.root / "папка X/a b.lua").write_text("one\nтекст\n")
        self.registry = self.root / "nvim/nvim-ctl"

    def start(self, name):
        p = subprocess.Popen(["nvim", "--headless", "-i", "NONE", "-n", "-u", self.init],
                             env=dict(self.env, NVIM_CTL_NAME=name), stdin=subprocess.DEVNULL,
                             cwd=self.root, stderr=subprocess.PIPE)
        def stop():
            if p.poll() is None:
                p.kill()
            p.wait()
            p.stderr.close()
        self.addCleanup(stop)
        for _ in range(100):
            if (self.registry / f"{p.pid}.json").exists():
                return p
            time.sleep(.025)
        stop_error = p.poll()
        self.fail(p.stderr.read() if stop_error is not None else "server startup timeout")

    def cli(self, *args, fail=False, data=None, **extra):
        result = subprocess.run([CLI, "--json", *args], env=dict(self.env, **extra), cwd=self.root,
                                input=data or "", capture_output=True, text=True, timeout=22)
        self.assertEqual(result.returncode, int(fail), result.stderr or result.stdout)
        return json.loads(result.stderr if fail else result.stdout)

    def test_select(self):
        p = self.start("first")
        self.start("second")
        self.assertIn("Ambiguous", self.cli("status", fail=True)["error"])
        first = self.cli("--target", str(p.pid), "status")
        self.assertEqual(first["name"], "first")
        self.assertEqual(self.cli("status", CODEX_DRAFT_SERVER=first["socket"])["pid"], p.pid)
        self.assertEqual(self.cli("status", NVIM=first["socket"])["pid"], p.pid)
        os.kill(p.pid, signal.SIGSTOP)
        try:
            self.assertTrue(any(x.get("unavailable") for x in self.cli("list")))
        finally:
            os.kill(p.pid, signal.SIGCONT)
        p.kill()
        p.wait()
        self.assertEqual([x["name"] for x in self.cli("list")], ["second"])

    def test_open_replaces_startup_dashboard(self):
        with self.init.open("a") as out:
            out.write("""
vim.bo.modified = false
Snacks.dashboard.open({buf = 0, win = 0, sections = {{text = "Welcome"}}})
""")
        self.start("dashboard")
        socket = self.cli("status")["socket"]

        def layout():
            expr = "json_encode([win_getid(), winnr('$'), &filetype])"
            return json.loads(subprocess.check_output(
                ["nvim", "--server", socket, "--remote-expr", expr],
                cwd=self.root, env=self.env, stderr=subprocess.STDOUT, text=True, timeout=5))

        before = layout()
        self.assertEqual(before[2], "snacks_dashboard")
        self.cli("workspace", "set", "папка X", "lib")
        self.cli("open", "папка X/a b.lua")
        self.assertEqual(layout()[:2], [before[0], 1])
        self.cli("explorer")
        self.assertTrue(self.cli("status")["current"]["path"].endswith("a b.lua"))

    def test_workspace_history_shared(self):
        self.start("first")
        self.start("second")
        for editor in ["first", "second"]:
            self.cli("--target", editor, "workspace", "set", "lib")
        (self.root / "more").mkdir()
        self.cli("--target", "first", "workspace", "add", "папка X")
        self.cli("--target", "second", "workspace", "add", "more")
        entries = list((self.root / "nvim/workspaces/entries").glob("*.json"))
        self.assertEqual(len(entries), 1)
        folders = json.loads(entries[0].read_text())["folders"]
        self.assertEqual([Path(f["path"]).name for f in folders], ["lib", "папка X", "more"])

    def test_workspace(self):
        self.start("sample")
        def workspace(*args, **kw):
            return self.cli("workspace", *args, "--target", "sample", **kw)
        self.assertEqual(workspace("set", "lib", "lib")["roots"], [str(self.root / "lib")])
        workspace("set", "lib", "missing", fail=True)
        self.assertEqual(self.cli("--target", str(self.root / "lib"), "status")["name"], "sample")
        workspace("save", "test")
        saved = self.root / "test.code-workspace"
        previous = saved.read_text()
        workspace("add", "папка X", fail=True)
        self.cli("reveal", "папка X", fail=True)
        self.assertEqual(saved.read_text(), previous)
        self.assertEqual(len(workspace("add", "папка X", "--persist")["roots"]), 2)
        workspace("remove", "lib", "--persist")
        self.assertEqual(workspace("open", str(saved))["roots"], [str(self.root / "папка X")])
        pos = self.cli("open", "папка X/a b.lua:2:2", "--vsplit")
        self.assertEqual((pos["line"], pos["byte_column"]), (2, 3))
        self.assertTrue(any(b["modified"] for b in self.cli("status")["buffers"]))
        self.assertEqual(self.cli("lsp", "status"), [])
        self.cli("lsp", "restart", "nonexistent", fail=True)
        rows = [{"path":"папка X/a b.lua","line":2,"text":"check"}]
        qf = self.cli("quickfix", "load", "--stdin", data=json.dumps(rows))
        self.assertEqual(qf["size"], 1)
        self.cli("quickfix", "load", "--stdin", data="{}", fail=True)
        self.cli("explorer")
        self.cli("explorer")
        self.cli("reveal", "папка X")

    def test_diff_and_lsp(self):
        (self.root / ".arc").mkdir()
        (self.root / ".arc/HEAD").touch()
        arc = self.root / "arc"
        arc.write_text('#!/bin/sh\n[ "$1" = rev-parse ] || exit 1\necho "$2"\n')
        arc.chmod(0o755)
        with self.init.open("a") as out:
            out.write("""
local calls = {}
vim.lsp.is_enabled = function(name) return name == "clangd" end
vim.lsp.enable = function(name, enabled)
  assert(name == "clangd")
  table.insert(calls, enabled)
end
vim.lsp.get_clients = function()
  assert(vim.deep_equal(calls, {false, true}))
  return {{ name="clangd", id=7, initialized=true,
    config={ init_options={ compilationDatabasePath=vim.fn.getcwd() } } }}
end
""")
        self.start("diff")
        self.cli("diff", "base", "trunk", fail=True)
        self.assertEqual(self.cli("diff", "base", "a" * 40)["hash"], "a" * 40)
        self.assertNotIn("hash", self.cli("diff", "clear"))
        self.cli("lsp", "restart", "clangd")
        self.assertEqual(self.cli("lsp", "status")[0]["database"], str(self.root))

    def test_window(self):
        # Replace macOS Launch Services before loading the real CLI.
        wrapper = self.root / "window.lua"
        wrapper.write_text("""
local system = vim.system
vim.uv.os_uname = function() return {sysname="Darwin"} end
vim.system = function(cmd, opts)
  if cmd[1] == "/usr/bin/open" then
    assert(cmd[6] == "terminal" and cmd[7] == "--standalone")
    assert(cmd[8] == "--working-directory" and cmd[9] == vim.uv.cwd())
    assert(cmd[11] == "--" and cmd[12] == "/usr/bin/env")
    assert(vim.startswith(cmd[13], "NVIM_CTL_NAME="))
    return system({"sh", "-c", "exit 17"}, opts)
  end
  return system(cmd, opts)
end
dofile(vim.fn.stdpath("config") .. "/control.lua")
""")
        env = self.env.copy()
        env.pop("ZELLIJ_SESSION_NAME")
        for args, message in [([], "No attached Zellij"), (["--zellij", "auto"], "Zellij launch failed"),
                              (["--zellij", "window"], "Zellij launch failed")]:
            result = subprocess.run(["nvim", "-u", "NONE", "-i", "NONE", "-l", wrapper,
                                     "--json", "launch", ".", *args],
                                    cwd=self.root, env=env, capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 1)
            self.assertIn(message, json.loads(result.stderr)["error"])

    def test_codex_session(self):
        self.env.update(CODEX_HOME=str(self.root), CODEX_THREAD_ID="thread", ZELLIJ_SESSION_NAME="old")
        (self.root / "session_index.jsonl").write_text(
            '{"id":"thread","thread_name":"Previous"}\n{"id":"thread","thread_name":"Ревью"}\n')
        fake = self.root / "zellij"
        fake.write_text("""#!/bin/sh
set -eu
if [ "$1" = list-sessions ]; then
    echo 'old [Created 2h ago]'
    echo 'work session [Created 1h ago]'
    echo 'gone [Created 3h ago] (EXITED - attach to resurrect)'
elif [ "$4" = list-panes ]; then
    if [ "$2" = old ] && [ -z "${DUPLICATE:-}" ]; then
        echo '[{"title":"Ревью | project","pane_command":"nvim"},{"title":"Ревью 2","pane_command":"codex"}]'
    else
        echo '[{"title":"Ревью | project","pane_command":"/bin/codex resume"}]'
    fi
elif [ "$4" = list-clients ]; then
    echo '1 terminal_0'
elif [ "$4" = new-tab ]; then
    echo "$2" >&2
    exit 1
fi
""")
        fake.chmod(0o755)
        self.assertIn("Zellij launch failed: work session", self.cli("launch", ".", fail=True)["error"])
        self.assertIn("multiple Zellij sessions", self.cli("launch", ".", DUPLICATE="1", fail=True)["error"])

    def test_tab(self):
        fake = self.root / "zellij"
        fake.write_text("""#!/bin/sh
set -eu
if [ "$4" = list-clients ]; then
    [ "$2" = test ] && echo '1 terminal_0'
    exit 0
fi
[ "$2" = test ] && [ "$4" = new-tab ] || exit 2
cd "$6"
while [ "$1" != -- ]; do shift; done
shift
"$@" --headless -i NONE -n -u "$INIT" </dev/null >log 2>&1 &
echo $! > pid
""")
        fake.chmod(0o755)
        self.assertIn("No attached Zellij", self.cli("launch", "lib", ZELLIJ_SESSION_NAME="detached", fail=True)["error"])
        try:
            editor = self.cli("launch", "lib", "--name", "pr-test", INIT=str(self.init))
            self.assertEqual(editor["cwd"], str(self.root / "lib"))
            self.assertEqual(editor["name"], "pr-test")
            self.cli("launch", "lib", "--name", "pr-test", fail=True)
        finally:
            pid = self.root / "lib/pid"
            if pid.exists():
                os.kill(int(pid.read_text()), signal.SIGKILL)


if __name__ == "__main__":
    unittest.main()
