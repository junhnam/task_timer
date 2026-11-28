#!/usr/bin/env python3
"""Safely merges the task-timer hook and MCP entries into Antigravity CLI user config
without touching any other existing entries.
"""
import argparse
import json
import os
import shutil

HOME = os.path.expanduser("~")
HOOKS_PATH = os.path.join(HOME, ".gemini", "config", "hooks.json")
MCP_PATH = os.path.join(HOME, ".gemini", "config", "mcp_config.json")


def load_json(path):
    if not os.path.exists(path):
        return {}
    with open(path, encoding="utf-8") as f:
        text = f.read().strip()
        return json.loads(text) if text else {}


def save_json(path, data, dry_run):
    content = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    if dry_run:
        print(f"[dry-run] Would write {path}:")
        print(content)
        return
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(content)
    os.replace(tmp, path)
    print(f"Updated {path}")


def main():
    parser = argparse.ArgumentParser(description="Install task-timer hooks and MCP into Antigravity CLI config.")
    parser.add_argument("--cli-path", default=shutil.which("task-timer") or "/usr/local/bin/task-timer",
                        help="Absolute path to the task-timer CLI binary")
    parser.add_argument("--app-path", default="/Applications/TaskTimer.app",
                        help="Absolute path to TaskTimer.app")
    parser.add_argument("--uninstall", action="store_true", help="Remove task-timer entries")
    parser.add_argument("--dry-run", action="store_true", help="Print planned changes without writing")
    args = parser.parse_args()

    hooks = load_json(HOOKS_PATH)
    mcp = load_json(MCP_PATH)

    if args.uninstall:
        hooks.pop("task-timer", None)
        if isinstance(mcp.get("mcpServers"), dict):
            mcp["mcpServers"].pop("task-timer", None)
        mcp.pop("task-timer", None)
        save_json(HOOKS_PATH, hooks, args.dry_run)
        save_json(MCP_PATH, mcp, args.dry_run)
        return

    cli = os.path.abspath(args.cli_path)
    app = os.path.abspath(args.app_path)
    prefix = f'TASK_TIMER_APP_PATH="{app}" "{cli}"'

    hooks["task-timer"] = {
        "enabled": True,
        "SessionStart": [{"type": "command", "command": f"{prefix} hook session-start", "timeout": 5}],
        "PreInvocation": [{"type": "command", "command": f"{prefix} hook pre-invocation", "timeout": 5}],
        "PostToolUse": [
            {
                "matcher": "*",
                "hooks": [{"type": "command", "command": f"{prefix} hook tool-use", "timeout": 5}],
            }
        ],
        "Stop": [{"type": "command", "command": f"{prefix} hook stop", "timeout": 5}],
    }

    target_mcp = mcp.get("mcpServers") if isinstance(mcp.get("mcpServers"), dict) else mcp
    target_mcp["task-timer"] = {
        "command": cli,
        "args": ["mcp"],
        "env": {"TASK_TIMER_APP_PATH": app},
    }

    save_json(HOOKS_PATH, hooks, args.dry_run)
    save_json(MCP_PATH, mcp, args.dry_run)


if __name__ == "__main__":
    main()
