# task_timer

A lightweight, native macOS local task timer that tracks the exact time (down to the second) you invest across projects—both manually and automatically when working with AI coding/creative agents.

Built with Swift & SwiftUI with zero external package dependencies.

## Features

- **Project-Based Cumulative Tracking (`HH:MM:SS`) & Unlimited Scaling**:
  - Track total time invested per project with no project count cap; active and most recently used projects automatically float to the top of both the menu bar and dashboard.
  - Sort projects by recently used, cumulative time, or name, filter instantly with search, and compare relative share via inline progress bars.
  - Combines a 16-color curated palette + golden-angle HSL color generation with hover-highlight charts, initial badges, and scrollable labeled horizontal bars so dozens of projects stay distinguishable without omitting any project.
- **Concurrent & Switching Workflows**: Run multiple projects simultaneously (e.g., an AI coding session on Project A while working on Project B—1 minute each counts as 1 minute per project and 2 minutes total) or switch exclusively with one click.
- **AI Agent Integration (Hooks + MCP)**:
  - Automatically triggers and matches projects from workspace directories, git roots, or prompt keywords.
  - Starts a pending session when context is ambiguous, then seamlessly reassigns initial elapsed seconds once the AI resolves an existing or new project via the built-in stdio MCP server (`task-timer mcp`).
  - Keeps counting while the AI is actively thinking or running tools, even when you are not touching the keyboard/mouse.
- **Date-Based Log Management & Bullet-Point Task Summaries**:
  - View **Daily / Weekly (7-day) / Monthly / All-Time** stacked bar charts and scrollable full-project horizontal bar comparisons with accurate midnight-crossing session splits and hover-highlight legends.
  - Automatically capture bullet-point task summaries from AI prompts, `git commit -m`, `gh pr create --title`, and `gh repo create`, or append/edit bullets via UI, CLI (`task-timer summarize`), or MCP (`add_session_summary`).
  - Inspect individual sessions (start/end time, trigger source, stop reason, bullet summaries) and manually add, edit, or delete session logs.
- **Smart Auto-Stop & Comfort Auto-Resume**:
  - Automatically stops after configurable inactivity (default **5 minutes**) and **subtracts the idle period** so recorded time reflects actual work.
  - Stops immediately on macOS sleep (`willSleepNotification` / `screensDidSleepNotification`) and screen lock (`com.apple.screenIsLocked`).
  - **Auto-Resume on Return** (configurable): Automatically resumes paused projects when you return within the configured gap window (with a one-click **Undo** action in the notification/banner), or prompts with a confirmation notification beyond the window.
  - **Associated App Auto-Resume**: Link macOS apps (e.g., `Xcode`, `Logic Pro`) to a project so bringing that app to the foreground automatically resumes the project.
  - Persists AI conversation-to-project mappings in SQLite so returning to an existing AI session resumes the right project even after app restarts.
- **Crash-Safe Local SQLite + GitHub Private Repo Sync**:
  - Data is stored locally at `~/Library/Application Support/TaskTimer/task_timer.sqlite` with periodic checkpoints.
  - Optionally back up and sync `projects.json`, monthly `sessions/YYYY-MM.json`, and `deleted.json` (tombstones) to your own private GitHub repository using your existing `git` / `gh` Keychain credentials—no tokens stored in the app.
  - Migrate to a new Mac in one command: `task-timer sync --repo <your-username>/<private-data-repo>`.

## Requirements

- macOS 14.0+
- Xcode / Swift 6.0+

## Build & Run

```bash
# Run unit & integration tests
swift test

# Build release TaskTimer.app bundle and task-timer CLI into ./dist/
bash scripts/build-app.sh

# Launch the menu bar app
open dist/TaskTimer.app
```

Optionally copy the built artifacts into standard locations:

```bash
ditto dist/TaskTimer.app /Applications/TaskTimer.app
install -m 755 dist/task-timer /usr/local/bin/task-timer
```

### Launch at Login (Autostart)

Enable or disable automatic launch on macOS login via LaunchAgents:

```bash
bash scripts/autostart.sh enable
bash scripts/autostart.sh status
bash scripts/autostart.sh disable
```

## CLI Usage

```bash
task-timer status
task-timer projects
task-timer logs --today
task-timer logs --days 7
task-timer logs --date 2026-11-28
task-timer logs --all
task-timer summarize "MyProject" "PR: Add log summaries" "Refined idle auto-stop"
task-timer sync --repo "your-username/task-timer-data"
task-timer sync
task-timer sync --status
task-timer start "MyProject"
task-timer start "FocusTask" --exclusive
task-timer stop "MyProject"
task-timer stop --all
```

## AI Agent Integration (Antigravity CLI / Generic)

`task_timer` exposes a localhost-only HTTP API (`http://127.0.0.1:17420`), CLI hook handlers, and a stdio MCP server (`task-timer mcp`).

### Antigravity CLI (`agy`)

Inspect the planned configuration changes with `--dry-run`:

```bash
python3 integrations/agy/install.py \
  --cli-path /path/to/task-timer \
  --app-path /path/to/TaskTimer.app \
  --dry-run
```

Apply the configuration (merges cleanly under the `"task-timer"` key without modifying other hooks/MCP servers):

```bash
python3 integrations/agy/install.py \
  --cli-path /path/to/task-timer \
  --app-path /path/to/TaskTimer.app
```

See `integrations/agy/hooks.sample.json` and `integrations/agy/mcp.sample.json` for manual setup or adapting to other AI agents.

## Environment Variables

- `TASK_TIMER_PORT`: Override local HTTP API port (default: `17420`)
- `TASK_TIMER_DATA_DIR`: Override SQLite database directory (default: `~/Library/Application Support/TaskTimer`)
- `TASK_TIMER_IDLE_SECONDS`: Override inactivity auto-stop timeout in seconds (default: `300`)
- `TASK_TIMER_APP_PATH`: Explicit path to `TaskTimer.app` used by CLI auto-launch

## License

MIT License. See [LICENSE](LICENSE).
