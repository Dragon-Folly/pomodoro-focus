# Pomodoro (WIP)

A personal macOS focus and journaling app, written as a single SwiftUI file. Work in progress.

## What's in it

- **Garden journal** — every day gets a plot. Write a note or mark the day productive / unproductive and a flower grows; the hours you worked (timer sessions plus hours logged by hand) grow a tomato that ripens or molds with how the day went. Days roll over at 4 AM by default, so late-night journaling counts for the day you're finishing.
- **Focus timer** — pomodoro cycles with presets and quick starts, plus *uninterrupted* sessions that just count up until you finish.
- **Statistics** — the garden by month or year, journal and productive streaks, hours, pomodoros, tasks and distractions.
- **Notes** — a simple Notes-style list and editor.
- **Tasks and calendar** — quick-entry tasks with subtasks, projects, tags and reminders, and a draggable day / week / month calendar with events.
- **Coin flip** — work or rest, decided by a coin (it very occasionally lands on its edge).
- Focus helpers: ambient noise, app and website blocking, distraction log, menu bar timer, focus mode.

## Build

Requires macOS 14+ and the Xcode command line tools.

```sh
./build.sh
```

This compiles `Pomodoro.swift`, bundles `build/Pomodoro.app`, signs it ad hoc and installs it to `~/Applications`.

Icons are [Lucide](https://lucide.dev) (ISC license, see `icons/LICENSE`), bundled as SVGs in `icons/`.

Data is stored locally in `~/Library/Application Support/Pomodoro/` (or a folder you pick in Settings ▸ Data).
