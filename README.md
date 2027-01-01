# Pomodoro (WIP)

A personal macOS focus and journaling app, written as a single SwiftUI file. Work in progress.

## What's in it

- **Garden journal** — every day gets a plot. Write a note or mark the day productive / unproductive and a flower grows; the hours you worked (timer sessions plus hours logged by hand) grow a tomato that ripens or molds with how the day went. Days roll over at 4 AM by default, so late-night journaling counts for the day you're finishing.
- **Focus timer** — pomodoro cycles with presets and quick starts, plus *uninterrupted* sessions that just count up until you finish.
- **Statistics** — the garden by month or year, journal and productive streaks, hours, pomodoros, tasks and distractions.
- **Notes** — a simple Notes-style list and editor.
- **Tasks and calendar** — quick-entry tasks with subtasks, tags and reminders, organised into colour-coded groups (a grid of bubbles). Drag tasks to reorder, between groups, onto sidebar lists or onto the calendar; shift-click to move several at once; ⌘Z undoes it.
- **Side by side** — drag any sidebar item to the right edge to open it next to the current view.
- **Study sessions** — mark any task as a planned study session (green strip) instead of a due date (red strip); right-click a due date ▸ Add Study Session to block out time before it.
- **Duplicate** — right-click a task or calendar card ▸ Duplicate (the copy is named "Task (2)" and lands right after the original), or hold ⌥ while dropping on the calendar to place a copy.
- **Assistant** — a chat (sidebar ▸ Assistant, or the ✦ button on task lists to open it beside them) that moves, splits, renames and plans tasks. Plain commands ("move essay to tomorrow 3pm", "split essay into 3") run locally for free; anything else goes to Claude (default Claude Haiku 5.5, low effort) with your API key from Settings ▸ Assistant, stored in the Keychain.
- **Coin flip** — work or rest, decided by a coin (it very occasionally lands on its edge).
- Focus helpers: ambient noise, app and website blocking, distraction log, menu bar timer, focus mode.

See [CHANGELOG.md](CHANGELOG.md) for what changed in each version.

## Build

Requires macOS 14+ and the Xcode command line tools.

```sh
./build.sh
```

This compiles `Pomodoro.swift`, bundles `build/Pomodoro.app`, signs it ad hoc and installs it to `~/Applications`.

Icons are [Lucide](https://lucide.dev) (ISC license, see `icons/LICENSE`), bundled as SVGs in `icons/`. The typeface is [Familjen Grotesk](https://fonts.google.com/specimen/Familjen+Grotesk) (SIL Open Font License, see `fonts/OFL.txt`).

## Code map

- `Pomodoro.swift` — the app: models, `AppState`, and every page.
- `Assistant.swift` — the AI assistant. The comment at the top maps the pipeline: `AssistantQuickCommands` (free, local) → `AssistantClient` (Claude) → `AssistantActions.apply` (one undoable step).

Data is stored locally in `~/Library/Application Support/Pomodoro/` (or a folder you pick in Settings ▸ Data).
