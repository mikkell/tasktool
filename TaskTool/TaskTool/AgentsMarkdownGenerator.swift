//
//  AgentsMarkdownGenerator.swift
//  TaskTool
//

import Foundation

/// Generates a deterministic, LLM-friendly `AGENTS.md` inside a TaskTool workspace
/// documenting valid plans, exact status columns, tags, stakeholders, and frontmatter rules.
public enum AgentsMarkdownGenerator {
    public static let fileName = "AGENTS.md"

    static func generate(plans: [Plan], settings: Settings) -> String {
        let orderedPlans = plans.sorted { $0.order < $1.order }

        var lines: [String] = [
            "# TaskTool Workspace Guide for AI Agents",
            "",
            "This folder is a **TaskTool** Kanban workspace stored as plain-text Markdown + YAML files.",
            "Prefer using the `tasktool` CLI or `tasktool mcp` server when available so frontmatter, UUIDs, timestamps, and filenames stay valid for Git sync.",
            "",
            "## Plans & Valid Status Columns",
            ""
        ]

        if orderedPlans.isEmpty {
            lines.append("_No plans yet. Create a plan folder containing `plan.yaml`._")
        } else {
            for plan in orderedPlans {
                let statuses = plan.statuses
                    .sorted { $0.order < $1.order }
                    .map { "`\($0.name)`" }
                    .joined(separator: " → ")
                let desc = plan.description.trimmingCharacters(in: .whitespacesAndNewlines)
                if desc.isEmpty {
                    lines.append("- **`\(plan.name)/`** — Statuses: \(statuses)")
                } else {
                    lines.append("- **`\(plan.name)/`** — \(desc). Statuses: \(statuses)")
                }
            }
        }

        if !settings.availableTags.isEmpty {
            lines.append("")
            lines.append("## Available Tags")
            lines.append("")
            lines.append(settings.availableTags.sorted().map { "`\($0)`" }.joined(separator: ", "))
        }

        if !settings.availableStakeholders.isEmpty {
            lines.append("")
            lines.append("## Known Stakeholders")
            lines.append("")
            lines.append(settings.availableStakeholders.sorted().map { "`\($0)`" }.joined(separator: ", "))
        }

        lines.append(contentsOf: [
            "",
            "## Task File Format & Sync Rules",
            "",
            "- Every active task lives at `<PlanFolder>/<slug>.md` with YAML frontmatter delimited by `---`.",
            "- **Required frontmatter keys**: `id` (unique UUID), `type: task`, `plan` (MUST exactly match the top-level `<PlanFolder>` name), `status` (MUST match one of the plan's valid status columns above), `created` (ISO8601 UTC), `updated` (ISO8601 UTC).",
            "- **Optional frontmatter keys**:",
            "  - `order`: integer column sort position",
            "  - `priority`: `low` | `medium` | `high`",
            "  - `recurrence`: `daily` | `weekdays` | `weekly` | `biweekly` | `monthly` | `yearly`",
            "  - `due_date`, `completed_at`: ISO8601 UTC timestamps",
            "  - `tags`: list of strings",
            "  - `waiting_on`: string (person/team blocking progress)",
            "  - `stakeholders`: list of strings",
            "  - `assignee`: string (human or agent name, e.g. `copilot`)",
            "  - `agent_state`: `ready` | `in_progress` | `needs_review` | `blocked`",
            "  - `blocked_by`: list of task UUIDs",
            "  - `links`: list of URLs, PRs, commits, or branch references",
            "  - `worklog`: append-only list of `{ date, author, note }` entries (merges cleanly across concurrent edits)",
            "  - `follow_ups`: list of `{ date, person, channel, note }` where `channel` is `email` | `teams` | `slack` | `meeting` | `call` | `other`",
            "- Do **not** add arbitrary unknown YAML keys — Git sync enforces a strict schema allowlist.",
            "",
            "## CLI & MCP Usage",
            "",
            "```bash",
            "# List tasks as JSON",
            "tasktool list --dir . --json",
            "",
            "# Create a task",
            "tasktool create --dir . --plan \"Next Actions\" --title \"Implement API\" --priority high --agent-state ready",
            "",
            "# Claim a task as an agent",
            "tasktool claim <task-id> --dir . --assignee copilot --note \"Starting implementation\"",
            "",
            "# Append a worklog update & mark for human review",
            "tasktool worklog <task-id> --dir . --author copilot --note \"Opened PR #42\" --link \"https://github.com/org/repo/pull/42\" --agent-state needs_review",
            "",
            "# Validate all files against Git sync rules",
            "tasktool validate --dir .",
            "",
            "# Run as a stdio MCP server",
            "tasktool mcp --dir .",
            "```",
            ""
        ])

        return lines.joined(separator: "\n")
    }
}
