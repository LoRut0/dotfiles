"""Apply the dotfiles shortcuts through Codex's user-config writer."""

import json
import subprocess


def request(server, request_id, method, params):
    message = {"id": request_id, "method": method, "params": params}
    server.stdin.write(json.dumps(message) + "\n")
    server.stdin.flush()
    for line in server.stdout:
        reply = json.loads(line)
        if reply.get("id") == request_id:
            if "error" in reply:
                raise SystemExit(reply["error"]["message"])
            return
    raise SystemExit(f"Codex closed before replying to {method}")


def main():
    bindings = {
        "tui.keymap.global.open_external_editor": "ctrl-e",
        "tui.keymap.editor.move_line_end": "end",
    }
    with subprocess.Popen(
        ["codex", "app-server", "--stdio"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
    ) as server:
        request(server, 1, "initialize", {"clientInfo": {"name": "dotfiles", "version": "1"}})
        request(server, 2, "config/batchWrite", {
            "edits": [
                {"keyPath": key, "value": value, "mergeStrategy": "replace"}
                for key, value in bindings.items()
            ]
        })


if __name__ == "__main__":
    main()
