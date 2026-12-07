# TaskTool

A powerful, file-based task management application for macOS that stores all data as markdown and YAML files. Perfect for developers, CLI enthusiasts, and anyone who wants their task data in plain text format that's LLM-friendly and git-compatible.

![macOS](https://img.shields.io/badge/macOS-26.2+-blue.svg)
![Swift](https://img.shields.io/badge/Swift-5.0-orange.svg)
![SwiftUI](https://img.shields.io/badge/SwiftUI-native-green.svg)
![License](https://img.shields.io/badge/license-MIT-lightgrey.svg)

## ✨ Features

- 📊 **Kanban Board Interface** — Visual task management with drag-and-drop between customisable status columns
- 🧭 **Overview Dashboard** — Cross-plan daily workspace with **Daily Focus**, **Needs Attention** (priority & upcoming/overdue due dates), **Waiting On & Follow-Ups**, **Notes & Reminders**, and **Habits**
- 🚀 **Getting Things Done (GTD) Onboarding** — On first launch with no folder mapped, optionally scaffold a complete GTD folder structure (`Inbox`, `Next Actions`, `Waiting For`, `Projects`, `Someday Maybe`) with tailored columns and context tags
- 📁 **File-Based Storage** — All data stored as markdown and YAML files; no database, no lock-in
- 🔄 **Embedded Git Sync & Live File Watching** — 3-way semantic GitHub sync with a live bottom status bar (tasks remain readable during sync; 15-minute poll, 60-second post-edit debounce) plus debounced local file watching for external editors and cloud folders
- 🎨 **Custom Plans, Statuses & Plan Duplication** — Color-coded plans with configurable columns; duplicate any plan with all its settings/columns or use an existing plan as a template when creating a new one
- ⚡ **Priorities & Recurring Tasks** — Set `High` / `Medium` / `Low` priority and `Daily` / `Weekdays` / `Weekly` / `Monthly` recurrence that auto-spawns the next task on completion
- 🤝 **Stakeholder & Follow-Up Tracking** — Track `Waiting on` owners, tag stakeholders, and record a structured **Follow-Up Log** (channel, person, timestamp, notes)
- 📸 **Global Screenshot-to-Task (`⌃⌥S`)** — Capture any screen region from anywhere on macOS; Vision OCR extracts a concise title and notes and saves straight to `Inbox` with a non-activating confirmation toast (or via the optional Quick Capture HUD and menu bar extra)
- 🔎 **Command Palette (`⌘K`) & Board Filters (`⌘⇧F`)** — Instant search across titles, descriptions, tags, and stakeholders, plus live filtering by priority, due date, tag, stakeholder, and Waiting On
- 🏷️ **Tagging System** — Global tag registry with inline pills, autocomplete, and bulk rename/delete in Settings
- 📅 **Due Dates & Notifications** — Optional per-task due dates with calendar picker and macOS reminder notifications
- 🌗 **Light & Dark Mode** — System, Light, or Dark appearance selectable in Settings
- 🧩 **Task Bundling & Reordering** — Quick-drop onto another card to reorder; hold for 3 seconds to bundle into a group card with per-child due dates (surface earliest due date on the board)
- 📦 **Archive** — Move completed tasks into a named subfolder under `Archived/` (defaults to today's date) for later review
- ✉️ **Outlook Capture** — Drag an email from Outlook onto the Overview drop target to create a task in `Inbox` tagged `E-Mail`
- 💻 **CLI-Friendly & Obsidian Compatible** — Plain text YAML 1.2 frontmatter via [Yams](https://github.com/jpsim/Yams), safe for OneDrive and Git workflows

## 📋 Table of Contents

- [Installation](#installation)
- [Quick Start](#quick-start)
- [Technical Architecture](#technical-architecture)
- [Data Storage Format](#data-storage-format)
- [Usage](#usage)
- [CLI Integration](#cli-integration)
- [Development](#development)
- [Testing](#testing)
- [Troubleshooting](#troubleshooting)
- [Contributing](#contributing)
- [License](#license)

## 🚀 Installation

### Requirements

- macOS 26.2 or later
- Xcode 16.0 or later (for building from source)

### Building from Source

```bash
# Clone the repository
git clone https://github.com/yourusername/tasktool.git
cd tasktool/TaskTool

# Open in Xcode
open TaskTool.xcodeproj

# Build and run (⌘R in Xcode)
```

For signing on a physical device, create `TaskTool/LocalSigning.xcconfig` with
`DEVELOPMENT_TEAM = YOUR_TEAM_ID`. This file is ignored by Git and applies to
both app targets. Avoid selecting a team in Xcode's target signing settings,
which writes it back into the shared project. Simulator builds need no team.

## 🎯 Quick Start

1. **Launch TaskTool**
2. **Choose a storage folder** — On first launch, choose **Create with GTD Template** to scaffold a Getting Things Done folder structure (`Inbox`, `Next Actions`, `Waiting For`, `Projects`, `Someday Maybe`), or **Choose Empty or Existing Folder** to open any existing folder.
3. **Create or duplicate plans** — Click "Create Plan" in the sidebar (optionally copying settings from an existing plan), or right-click any plan → **Duplicate…**.
4. **Add tasks** — Press **⌘N**, click **+** in a column, or press **⌃⌥S** from anywhere on macOS to capture a screenshot straight into `Inbox`.

### Git sync and direct file access

On macOS, **Settings → Git Sync → Choose Checkout Parent Folder…** lets you
keep a new checkout outside the app container. TaskTool creates a folder named
after the repository inside the selected parent and remembers access across launches.
Use a local folder rather than OneDrive or iCloud Drive; Git handles device sync.

For an existing connection, use **Relocate Checkout…**. This copies the entire
checkout, including hidden Git history and unsynced files, then switches the app
to the new location. The old checkout remains a backup; edit only the new one.
Existing destination folders are never overwritten or merged. Relocation also
preserves files with invalid task metadata so they can be repaired externally.
An interrupted sync must be recovered before relocating.

Editors and AI agents can read and write Markdown/YAML directly in the new
checkout. Keep the task's `plan` field consistent with its top-level plan folder.
Pause external edits during relocation or sync, and do not run concurrent Git
operations against the app's checkout. The iPhone still uses app-managed storage.

Your storage folder will look like this after setup:

```
~/Documents/TaskTool/
├── settings.yaml          # Plan order and global settings
├── Work/
│   ├── plan.yaml          # Plan metadata and status columns
│   ├── update-website.md  # Task file
│   └── fix-bug.md
└── Personal/
    ├── plan.yaml
    └── grocery-shopping.md
```

## 🏗 Technical Architecture

### Technology Stack

| Layer | Technology |
|-------|-----------|
| Framework | SwiftUI (native macOS) |
| Language | Swift 5.0 |
| Architecture | MVVM |
| Data layer | File system (Markdown + YAML) |
| YAML parser | [Yams](https://github.com/jpsim/Yams) 5.4.0 |
| Concurrency | Swift `@MainActor` |
| File watching | `DispatchSourceFileSystemObject` with 1.5 s debounce |

### Project Structure

```
TaskTool/
├── Package.swift                        # SwiftPM package for TaskToolCore & sync tests
├── TaskTool/
│   ├── TaskToolApp.swift                # App entry point, global hotkey & MenuBarExtra
│   ├── ContentView.swift                # Kanban UI, onboarding, sheets, drag-drop, detail view
│   ├── OverviewView.swift               # Daily dashboard (Focus, Needs Attention, Waiting On, Reminders, Habits)
│   ├── SettingsView.swift               # General, Quick Capture, Appearance, Tags, Shortcuts, Git Sync
│   ├── CommandPaletteView.swift         # ⌘K fuzzy search & quick actions
│   ├── BoardFilterBar.swift             # ⌘⇧F inline board filters
│   ├── TaskBoardFilter.swift            # Filter state & matching logic
│   ├── ScreenshotQuickCaptureManager.swift # Global ⌃⌥S capture, Vision OCR, toast & HUD
│   ├── ScreenshotTitleExtractor.swift   # Pure OCR title/body ranking & formatting
│   ├── Task.swift                       # Task model, Priority, Recurrence, FollowUpEntry
│   ├── Plan.swift                       # Plan model & TaskStatus subtype
│   ├── Settings.swift                   # Global settings, habits & overview reminders
│   ├── TaskStore.swift                  # @MainActor state manager, file I/O & GTD template
│   ├── MarkdownParser.swift             # Markdown/YAML serialization (Yams)
│   ├── MarkdownPreview.swift            # Rendered Markdown description preview
│   ├── GitSyncFiles.swift               # Strict YAML schema validation & 3-way reconciliation
│   ├── TaskSyncMerge.swift              # Field-level 3-way merge for tasks
│   ├── RepositorySyncMerge.swift        # Repository-level 3-way merge
│   ├── EmbeddedGitRepository.swift      # Embedded Git operations
│   ├── AutoSyncScheduler.swift          # Foreground auto-sync scheduler (15 min poll, 60 s debounce)
│   ├── GitSyncStatusBar.swift           # Bottom sync status bar
│   ├── GitSyncSettingsTab.swift         # Git Sync settings UI
│   ├── TaskNotificationManager.swift    # Local macOS due-date notifications
│   ├── OutlookEmailDrop.swift           # Outlook email drop parsing
│   └── Assets.xcassets/
├── TaskToolTests/                       # macOS app unit tests
├── TaskToolSyncTests/                   # SwiftPM TaskToolCore & Git sync tests
└── TaskToolUITests/                     # UI tests
```

### Core Components

#### Task (`Task.swift`)

```swift
struct Task: Identifiable, Codable, Hashable {
    let id: UUID          // Stable identity across file renames
    var title: String
    var plan: String      // Plan folder name
    var status: String    // Matches a Plan.TaskStatus.name
    var dueDate: Date?
    var tags: [String]
    var created: Date
    var updated: Date     // Set automatically on every save
    var body: String      // Full markdown body content
}
```

`Task.fileName` slugifies the title into a safe filesystem name. Titles that produce an empty slug (emoji-only, special-characters-only) fall back to the first 8 characters of the UUID so a hidden `.md` file is never created.

#### Plan (`Plan.swift`)

```swift
struct Plan: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String        // Also the folder name on disk
    var color: String       // "blue" | "green" | "red" | "orange" | "purple" | "yellow" | "gray"
    var created: Date
    var description: String
    var statuses: [TaskStatus]   // Ordered status columns
    var order: Int               // Derived from settings.yaml, not stored in plan.yaml

    struct TaskStatus: Identifiable, Codable, Hashable {
        var id: UUID
        var name: String
        var color: String
        var order: Int
    }
}
```

#### TaskStore (`TaskStore.swift`)

The central coordinator — an `@MainActor ObservableObject` that owns all in-memory state and marshals every file operation.

| Responsibility | Detail |
|---|---|
| CRUD | `createPlan`, `updatePlan`, `deletePlan`, `renamePlan`, `createTask`, `updateTask`, `deleteTask`, `archiveDoneTasks` |
| Persistence | Reads/writes markdown and YAML on every operation; reloads on startup |
| File watching | `DispatchSourceFileSystemObject` on the storage root, debounced 1.5 s |
| Conflict prevention | `markSaving()` suppresses file-watcher reloads for 2.5 s after any write |
| Security bookmarks | Persists access to the user-selected folder across launches; auto-refreshes stale bookmarks |
| Safe task moves | Writes destination file first, then deletes source — no data loss if the second step fails |
| Collision guard | If two tasks produce the same filename a UUID suffix is appended to the second |

#### MarkdownParser (`MarkdownParser.swift`)

Static serialization/deserialisation utility powered by [Yams](https://github.com/jpsim/Yams).

Notable behaviours:
- **Yams date handling**: ISO8601 timestamps may be deserialised as native `Date` objects by Yams; the parser handles both `String` and `Date` types transparently.
- **YAML quoting**: Values containing `:`, `#`, `"`, leading/trailing spaces, `-`, `{`, or `[` are automatically double-quoted on serialisation.
- **Phantom plan guard**: `loadAllData` only treats a directory as a plan if it contains a `plan.yaml` — stray folders (`.git`, backups, `Archived/`, etc.) are silently skipped.

### Data Flow

```
┌────────────────────────┐
│      ContentView       │  SwiftUI views + drag-drop handlers
└───────────┬────────────┘
            │ @EnvironmentObject
            ▼
┌────────────────────────┐
│       TaskStore        │  @MainActor — single source of truth
│   @Published state     │  file watching · CRUD · bookmarks
└───────────┬────────────┘
            │
            ▼
┌────────────────────────┐
│    MarkdownParser      │  Stateless serialisation via Yams
└───────────┬────────────┘
            │
            ▼
┌────────────────────────┐
│      File System       │  tasks → *.md
│   (plain text files)   │  plans → plan.yaml
│                        │  settings → settings.yaml
└────────────────────────┘
```

## 💾 Data Storage Format

### Task File (Markdown + YAML frontmatter)

```markdown
---
id: 550e8400-e29b-41d4-a716-446655440000
type: task
plan: Work
status: In Progress
priority: high
recurrence: weekly
due_date: 2026-02-15T00:00:00Z
tags:
  - web
  - launch
waiting_on: Alex
stakeholders:
  - Alex
  - Design Team
follow_ups:
  - date: 2026-02-02T10:15:00Z
    person: Alex
    channel: slack
    note: Confirmed hero copy will be ready Friday
created: 2026-01-22T09:47:00Z
updated: 2026-02-02T10:30:00Z
---
# Update website homepage

- [x] Design new hero section
- [ ] Implement responsive layout
- [ ] Add testimonials

## Description
Coordinate with design team on final assets.
```

Both inline and multiline tag formats are supported:

```yaml
tags: [work, urgent, priority]   # inline (Obsidian-style)
tags:                             # multiline
  - work
  - urgent
```

### Plan File (`plan.yaml`)

```yaml
# Plan: Work
id: 728b8416-f28b-4322-a899-4a3f80dd1580
name: Work
color: blue
created: 2026-01-15T08:00:00Z
description: Work projects and deliverables
statuses:
  - id: 24bdb7d7-aca7-4c3c-b03d-509828d343e7
    name: To Do
    color: gray
    order: 0
  - id: 26b9e1c0-63f1-467d-83b0-8a90fd74d6b5
    name: In Progress
    color: blue
    order: 1
  - id: b75d72f7-994a-480e-b63a-f1fdb7da6c9f
    name: Done
    color: green
    order: 2
```

> Plan display order is managed centrally in `settings.yaml`, not in individual `plan.yaml` files.

### Settings File (`settings.yaml`)

```yaml
# TaskTool Settings
plan_order:
  - Inbox
  - Next Actions
  - Waiting For
  - Projects
  - Someday Maybe
available_tags:
  - "@calls"
  - "@computer"
  - bug
  - sales
available_stakeholders:
  - Alex
  - Design Team
overview_reminders:
  - id: 9c1b2a4e-1234-4a5b-8c9d-0123456789ab
    title: Q46 Go-Live
    date: 2026-12-15
    notes: Final readiness check with delivery leads
```

> `available_tags` and `available_stakeholders` are global registries auto-populated whenever new tags or stakeholders are used on tasks. Tags can be renamed or deleted across all tasks from **Settings → Tags**.

### File Naming

| File | Convention |
|------|-----------|
| Task | Title slugified to lowercase-hyphenated (e.g., `update-website.md`). Falls back to first 8 chars of UUID if slug is empty. |
| Plan | Always `plan.yaml` inside the plan's folder |
| Settings | Always `settings.yaml` in the storage root |

If two tasks produce the same filename, the second receives a UUID suffix: `duplicate-task-a1b2c3d4.md`.

## 📖 Usage

### Plans

| Action | How |
|--------|-----|
| Create | Sidebar → "Create Plan" (optionally pick **Copy settings from** to base columns/color on an existing plan) |
| Duplicate with settings | Right-click plan → **Duplicate…** (copies columns, colors, and description without tasks) |
| Edit name / colour / description | Right-click plan → "Edit…" (renaming updates active and archived tasks automatically) |
| Reorder | Drag plans in the sidebar |
| Delete | Right-click → "Delete" (confirms before deleting all tasks) |
| Customise statuses | Toolbar → "Edit Statuses" |

### Tasks

| Action | How |
|--------|-----|
| Create | **⌘N**, toolbar "New Task" button, or **+** in any column header (supports selecting Status, Due Date, Priority, Repeat, and Tags inline) |
| Screenshot to Task | Press **⌃⌥S** anywhere on macOS (or use the menu bar icon) to capture a screen region; Vision OCR extracts a title and notes and saves to `Inbox` automatically (toggle instant-save vs. Quick Capture HUD in **Settings → General**) |
| Edit | Click a task card to open the detail sheet (readable even while Git sync is running) |
| Log a follow-up | Open task detail → **Log Follow-Up** (records timestamp, person, channel, and note in the Follow-Up Log; surfaces in Overview's **Waiting On & Follow-Ups**) |
| Move status / plan | Drag task card to a column or sidebar plan, or use the **Plan** / **Status** selectors at the top of the task detail sheet |
| Reorder within a column | Drag a task card and drop it directly onto another card (released before the 3-second bundle hold) |
| Bundle tasks | Drag a task card onto another card and hold for 3 seconds (shown with a "+" badge once armed) to group them; click the bundle card to view/rename/unbundle or set per-child due dates |
| Filter & Search | Press **⌘⇧F** for board filters (priority, due date, tags, stakeholders, Waiting On) or **⌘K** for the Command Palette |
| Delete | Open task detail → "Delete Task" |
| Archive done tasks | Toolbar → "Archive Done" → prompts for a subfolder name (defaults to today's date) → moves all Done-status tasks to `{plan}/Archived/{folder}/` |

### Keyboard Shortcuts

| Shortcut | Action |
|----------|--------|
| **⌘N** | New task in the selected plan |
| **⌘K** | Open Command Palette (fuzzy search across tasks & quick actions) |
| **⌘⇧F** | Toggle Board Filter Bar |
| **⌃⌥S** | Global Screenshot-to-Task capture (works from any app) |
| **⌘1–⌘9** | Switch directly to plans 1–9 in the sidebar |
| **⌘S** | Save task (inside the task editor) |
| **Esc** | Cancel / close current sheet |

### Capture from Outlook

Drag an email from Outlook onto the drop area at the top of the Overview dashboard. Outlook supplies a file URL for the dragged message; TaskTool reads its subject, sender, date, and readable text body to create a task in the `Inbox` plan, automatically tagged `E-Mail`. Plain text is preferred; HTML is converted to text when needed. Attachments are excluded, and the body is capped at 20,000 characters. If an Inbox plan does not exist, TaskTool creates one and uses its first non-completed status. This does not require Automator or permission to control Outlook.

## 💻 CLI Integration

```bash
# Navigate to your storage folder
cd ~/Documents/TaskTool

# List all plans
ls -d */

# Read a task
cat Work/update-website.md

# Create a new task from the shell
cat > Work/new-task.md << EOF
---
id: $(uuidgen | tr '[:upper:]' '[:lower:]')
type: task
plan: Work
status: To Do
created: $(date -u +"%Y-%m-%dT%H:%M:%SZ")
updated: $(date -u +"%Y-%m-%dT%H:%M:%SZ")
---
# New task title

Task body content
EOF

# Search all tasks
grep -r "priority" .

# Find all in-progress tasks
grep -rl "status: In Progress" .

# Update a task status in-place
sed -i '' 's/status: To Do/status: Done/' Work/update-website.md
```

### Git version control

```bash
cd ~/Documents/TaskTool
git init
git add .
git commit -m "Initial task snapshot"

# View history of a single task
git log --oneline Work/update-website.md
git diff HEAD~1 Work/update-website.md
```

## 🧪 Development

### Prerequisites

- macOS 26.2+
- Xcode 16.0+
- Swift 5.0+

### Building

```bash
xcodebuild -project TaskTool.xcodeproj \
           -scheme TaskTool \
           -configuration Debug \
           build
```

### Dependencies (Swift Package Manager)

| Package | Version | Purpose |
|---------|---------|---------|
| [Yams](https://github.com/jpsim/Yams) | 5.4.0 | YAML 1.2 parsing |

## ✅ Testing

### Running Tests

```bash
# macOS app unit tests (from TaskTool/)
xcodebuild test \
  -project TaskTool.xcodeproj \
  -scheme TaskTool \
  -destination 'platform=macOS' \
  -only-testing:TaskToolTests

# Specific Xcode test class
xcodebuild test \
  -project TaskTool.xcodeproj \
  -scheme TaskTool \
  -destination 'platform=macOS' \
  -only-testing:TaskToolTests/TaskStoreTests

# Core & Git sync tests via SwiftPM (from TaskTool/)
swift test
```

### Test Suites

| Suite | Target | What is covered |
|-------|--------|-----------------|
| `TaskStoreTests` | `TaskToolTests` | Plan/task CRUD, plan duplication, GTD template, rename (active + archived), cross-plan move, bundling, reordering, archive, tags, reload & collision guards |
| `FeatureTests` | `TaskToolTests` | Priority, recurrence, board filters, Overview reminders, stakeholders & follow-ups, Vision OCR title extraction |
| `MarkdownParserTests` | `TaskToolTests` | Parse/serialize tasks, plans & settings, roundtrips, YAML quoting, Yams native `Date` handling |
| `TaskCreationTests` | `TaskToolTests` | Task routing to correct plan folder and custom status defaults |
| `TaskTests` / `PlanTests` / `ColorExtensionTests` | `TaskToolTests` | Model properties, filename slug & UUID fallback, status defaults, color helpers |
| `TaskToolSyncTests` | SwiftPM (`swift test`) | `GitSyncFiles` strict schema validation, 3-way merge (`TaskSyncMerge`, `RepositorySyncMerge`), `AutoSyncScheduler`, `EmbeddedGitRepository`, `MobileTaskStore` |

> **Note for contributors**: Unit tests set `taskStore.storageURL` directly rather than calling `setStorageLocation()`. This is intentional — `setStorageLocation` requires a security-scoped resource (only valid in the sandboxed production app).

## 🔧 Troubleshooting

### Files not loading
- Ensure the storage folder has read/write permissions.
- Each plan folder must contain a `plan.yaml` — folders without one are skipped.
- Confirm `settings.yaml` exists in the root of the storage folder (it is created automatically on first launch).

### Changes not appearing after external edits
- The file watcher monitors only the root storage directory. Wait ~2 s after saving externally for the debounced reload to fire.
- Files must have a `.md` extension — other extensions are ignored.
- Validate YAML frontmatter syntax at [yamllint.com](http://www.yamllint.com/).

### Using TaskTool with OneDrive or other cloud folders

TaskTool is designed to work safely with cloud-synced folders:

- **No atomic/temp-file writes** — files are written directly to avoid conflicts when OneDrive has the target file locked during upload.
- **`isSaving` guard (2.5 s)** — suppresses file-watcher reloads after any write, giving OneDrive time to finish syncing before the app re-reads the folder.
- **Debounced watcher (1.5 s)** — rapid sync events are coalesced into a single reload, preventing UI flicker.
- **Safe task moves** — when moving a task between plans the destination file is written first; the source is only deleted after a successful write.

If tasks revert after a status change on a very slow connection, the OneDrive upload may be taking longer than the 2.5 s guard window. This is rare and will self-correct on the next file-system event.

### Plan name collisions
Plan names must be unique (case-insensitive). The app prevents duplicates when creating or renaming a plan.

### YAML special characters
Values containing `:`, `#`, `"`, or leading/trailing spaces are automatically quoted by the serialiser. You do not need to quote them manually when editing files in a text editor.

## 🤝 Contributing

1. Fork the repository
2. Create a feature branch (`git checkout -b feature/amazing-feature`)
3. Add unit tests for new functionality
4. Ensure all 106 tests pass
5. Commit with a descriptive message
6. Open a Pull Request

### Code style guidelines
- Follow Swift API Design Guidelines
- Keep business logic in `TaskStore`, UI logic in views (MVVM)
- Call `markSaving()` before every file write so the watcher doesn't reload mid-operation
- Use `atomically: false` for all `String.write(to:)` calls (required for cloud-folder compatibility)
- Add `@testable import TaskTool` and write unit tests for new model or store methods

## 📄 License

This project is licensed under the MIT License — see the [LICENSE](LICENSE) file for details.

## 🙏 Acknowledgments

- [Yams](https://github.com/jpsim/Yams) — YAML parser for Swift
- [Obsidian](https://obsidian.md) — Inspiration for the YAML frontmatter format

---

*Made with ❤️ and SwiftUI*
