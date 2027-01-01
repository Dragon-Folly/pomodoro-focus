# Changelog

Newest first. Each entry is labelled **New**, **Improved** or **Fixed**.

## v0.2.1 — 2027-01-01

### Calendar performance
- **Fixed** — Typing in the calendar's quick-add box lagged badly: every keystroke made the whole calendar lay itself out again (about a third of a second per key). The quick-add row now floats above a fixed slot, so typing never touches the grid below — about 13× less work per keystroke.
- **Improved** — Calendar cards lay out in one pass: a fixed time line (start time in week columns, full range on the day timeline) instead of trying two layouts each time.
- **Improved** — Word-safe card titles are decided during layout with nothing stored between passes; in very narrow columns a title ends in "…" rather than splitting a word.
- **Improved** — The natural-language date reader ("next friday") is created once instead of on every keystroke.

## v0.2.0 — 2027-01-01

### Study sessions
- **New** — Every task or calendar item is a **Due date** (black card, red strip), a **Study session** (black card, green strip) or an **Event** (tinted card).
- **New** — Right-click ▸ *Make Study Session* / *Make Due Date*; a *Task / Study / Event* switch in the calendar's quick-add bar and in the task editor.
- **New** — Right-click a due date ▸ *Add Study Session*: a green "Study: …" block the day before it.
- **New** — The assistant understands study sessions ("make chem test a study session" runs free on-device).

### Calendar
- **Fixed** — Card titles in narrow week columns no longer split words mid-word; a too-long word shrinks to fit instead.

### AI assistant (`Assistant.swift`)
- **New** — A chat page (sidebar ▸ Assistant, or ✦ beside any task list) that adds, moves, renames, resizes, splits and duplicates tasks.
- **New** — Free on-device commands first ("move essay to tomorrow 3pm", "split essay into 3", chainable with `;`); only open-ended requests go to Claude — Claude Haiku 5.5 at low effort by default.
- **New** — Each reply is one undoable step with its own *Undo* button.
- **New** — Settings ▸ Assistant: API key, model, effort, token and cost totals.
- **Security** — The API key is kept in the macOS Keychain (this device only, never synced, never in settings or data files); requests go only to `api.anthropic.com` over an ephemeral, no-redirect connection. Only open task titles, times, lengths and groups are sent.

### Duplicating
- **New** — Right-click ▸ *Duplicate*, or hold ⌥ while dropping on the calendar. Copies are numbered "(2)", "(3)", land right after the original and glow briefly.

### Look and feel
- **New** — Familjen Grotesk typeface throughout.
- **New** — One calm header row per page (title left, a few soft controls right); no title bar, with the native window buttons kept.
- **New** — Sidebar ledge with fixed corner controls, a tile-style icons-only mode, and a short launch animation.
- **Improved** — Decluttered: planned-pomodoro counters, the calendar list mode, hint text and noisy per-task counts removed; unified margins and rounded controls; quieter timer controls (today's sessions moved into a header popover).
- **Fixed** — Notes and Timer sit cleanly under their headers; scrolled content no longer shows behind page titles.

### Organising
- **New** — Projects became **groups**: colour-coded bubbles in a grid that open in place (one at a time); ungrouped tasks live in "No group". Existing projects were migrated automatically.
- **New** — Drag and drop everywhere: reorder by hand ("Your order"), move between groups, onto sidebar lists (which open on hover) or onto the calendar. Shift-click to move several at once.
- **New** — Side-by-side views: drag any sidebar item to the right edge; swap or close it from its header.
- **Fixed** — Sidebar clicks are never lost to an accidental drag (6 pt click-vs-drag threshold).
- **Fixed** — ⌘Z no longer crashes on stale text-field history; task moves, deletes, completions and group changes are undoable.

## v0.1.0 — 2026-12-18
- **New** — First version: Garden journal, focus timer with uninterrupted sessions, statistics garden, notes, tasks and calendar, coin flip, Lucide icons.
