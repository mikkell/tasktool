//
//  main.swift
//  tasktool
//

import Foundation
import TaskToolCore

struct CLIParser {
    let args: [String]

    func flag(_ names: String...) -> Bool {
        args.contains(where: { names.contains($0) })
    }

    func option(_ names: String...) -> String? {
        for i in 0..<args.count {
            if names.contains(args[i]), i + 1 < args.count {
                return args[i + 1]
            }
        }
        return nil
    }

    func multiOption(_ names: String...) -> [String] {
        var values: [String] = []
        var i = 0
        while i < args.count {
            if names.contains(args[i]), i + 1 < args.count {
                values.append(args[i + 1])
                i += 2
            } else {
                i += 1
            }
        }
        return values
    }

    func positionalArgs(consumingValueFlags: Set<String>) -> [String] {
        var result: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            if consumingValueFlags.contains(arg) {
                i += 2
            } else if arg.hasPrefix("-") {
                i += 1
            } else {
                result.append(arg)
                i += 1
            }
        }
        return result
    }
}

private let valueFlags: Set<String> = [
    "--dir", "-d", "--plan", "--status", "--title", "--priority", "--recurrence",
    "--due", "--tag", "--waiting", "--stakeholder", "--assignee", "--agent-state",
    "--blocked-by", "--link", "--body", "--author", "--note", "--person", "--channel", "--query"
]

func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(value)
    if let text = String(data: data, encoding: .utf8) {
        print(text)
    }
}

func printHelp() {
    print("""
    tasktool — CLI & MCP server for TaskTool Markdown/YAML Kanban workspaces

    USAGE:
      tasktool <command> [options]

    GLOBAL OPTIONS:
      --dir, -d <path>    Workspace folder (defaults to $TASKTOOL_DIR or current directory)
      --json              Output machine-readable JSON

    COMMANDS:
      plans               List plans and their valid status columns
      list                List and filter tasks (--plan, --status, --assignee, --agent-state, --priority, --tag, --waiting, --query, --archived)
      show <id>           Show full details for a task by UUID or prefix
      create              Create a task (--plan, --title, [--status, --priority, --due, --tag, --assignee, --agent-state, --link, --body])
      update <id>         Update a task's fields or body
      move <id>           Move a task (--status S [--plan P])
      claim <id>          Claim a task (--assignee A [--status S] [--note N])
      worklog <id>        Append a worklog entry (--author A --note N [--link URL] [--agent-state S])
      followup <id>       Log a follow-up (--note N [--person P] [--channel C])
      validate            Validate all workspace files against Git sync rules
      agents-md           Generate or refresh AGENTS.md in the workspace root
      mcp                 Start the JSON-RPC 2.0 stdio MCP server
    """)
}

func resolveWorkspaceURL(_ parser: CLIParser) -> URL {
    let raw = parser.option("--dir", "-d")
        ?? ProcessInfo.processInfo.environment["TASKTOOL_DIR"]
        ?? FileManager.default.currentDirectoryPath
    return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL
}

func run() -> Int32 {
    let rawArgs = Array(CommandLine.arguments.dropFirst())
    guard let command = rawArgs.first, command != "help", command != "--help", command != "-h" else {
        printHelp()
        return 0
    }

    let parser = CLIParser(args: Array(rawArgs.dropFirst()))
    let asJSON = parser.flag("--json")
    let workspace = TaskWorkspace(rootURL: resolveWorkspaceURL(parser))
    let positionals = parser.positionalArgs(consumingValueFlags: valueFlags)

    do {
        switch command {
        case "mcp":
            let server = TaskToolMCPServer(workspace: workspace)
            server.runStdio()
            return 0

        case "plans":
            let plans = try workspace.listPlans()
            if asJSON {
                try printJSON(plans)
            } else {
                for p in plans {
                    print("\(p.name)  [\(p.statuses.joined(separator: " | "))]")
                }
            }
            return 0

        case "list":
            let tasks = try workspace.listTasks(
                plan: parser.option("--plan"),
                status: parser.option("--status"),
                assignee: parser.option("--assignee"),
                agentState: parser.option("--agent-state"),
                priority: parser.option("--priority"),
                tag: parser.option("--tag"),
                waitingOnOnly: parser.flag("--waiting"),
                query: parser.option("--query"),
                includeArchived: parser.flag("--archived")
            )
            if asJSON {
                try printJSON(tasks)
            } else if tasks.isEmpty {
                print("No matching tasks.")
            } else {
                for t in tasks {
                    let meta = [
                        t.plan,
                        t.status,
                        t.assignee.map { "@\($0)" },
                        t.agentState.map { "agent:\($0)" },
                        t.priority.map { "!\($0)" }
                    ].compactMap { $0 }.joined(separator: " · ")
                    print("\(t.shortId)  \(t.title)  (\(meta))")
                }
            }
            return 0

        case "show":
            guard let id = positionals.first else {
                fputs("Error: missing task ID.\n", stderr)
                return 2
            }
            let task = try workspace.getTask(idOrPrefix: id)
            if asJSON {
                try printJSON(task)
            } else {
                print("# \(task.title)")
                print("ID: \(task.id)  Path: \(task.path)")
                print("Plan: \(task.plan)  Status: \(task.status)")
                if let assignee = task.assignee { print("Assignee: \(assignee)") }
                if let state = task.agentState { print("Agent State: \(state)") }
                if let due = task.dueDate { print("Due: \(due)") }
                if !task.links.isEmpty { print("Links: \(task.links.joined(separator: ", "))") }
                if !task.worklog.isEmpty {
                    print("\nWorklog:")
                    for entry in task.worklog {
                        print("  - [\(entry.date)] \(entry.author): \(entry.note)")
                    }
                }
                if !task.body.isEmpty {
                    print("\n\(task.body)")
                }
            }
            return 0

        case "create":
            guard let plan = parser.option("--plan"), let title = parser.option("--title") else {
                fputs("Error: --plan and --title are required.\n", stderr)
                return 2
            }
            let created = try workspace.createTask(
                plan: plan,
                title: title,
                status: parser.option("--status"),
                priority: parser.option("--priority"),
                recurrence: parser.option("--recurrence"),
                dueDate: parser.option("--due"),
                tags: parser.multiOption("--tag"),
                waitingOn: parser.option("--waiting"),
                stakeholders: parser.multiOption("--stakeholder"),
                assignee: parser.option("--assignee"),
                agentState: parser.option("--agent-state"),
                blockedBy: parser.multiOption("--blocked-by"),
                links: parser.multiOption("--link"),
                body: parser.option("--body") ?? ""
            )
            if asJSON { try printJSON(created) }
            else { print("Created \(created.shortId): \(created.path)") }
            return 0

        case "update":
            guard let id = positionals.first else {
                fputs("Error: missing task ID.\n", stderr)
                return 2
            }
            let tags = parser.multiOption("--tag")
            let stakeholders = parser.multiOption("--stakeholder")
            let blockedBy = parser.multiOption("--blocked-by")
            let updated = try workspace.updateTask(
                idOrPrefix: id,
                title: parser.option("--title"),
                plan: parser.option("--plan"),
                status: parser.option("--status"),
                priority: parser.option("--priority"),
                recurrence: parser.option("--recurrence"),
                dueDate: parser.option("--due"),
                tags: tags.isEmpty ? nil : tags,
                waitingOn: parser.option("--waiting"),
                stakeholders: stakeholders.isEmpty ? nil : stakeholders,
                assignee: parser.option("--assignee"),
                agentState: parser.option("--agent-state"),
                blockedBy: blockedBy.isEmpty ? nil : blockedBy,
                addLinks: parser.multiOption("--link"),
                body: parser.option("--body")
            )
            if asJSON { try printJSON(updated) }
            else { print("Updated \(updated.shortId): \(updated.path)") }
            return 0

        case "move":
            guard let id = positionals.first, let status = parser.option("--status") else {
                fputs("Error: task ID and --status are required.\n", stderr)
                return 2
            }
            let moved = try workspace.updateTask(idOrPrefix: id, plan: parser.option("--plan"), status: status)
            if asJSON { try printJSON(moved) }
            else { print("Moved \(moved.shortId) -> \(moved.plan) / \(moved.status)") }
            return 0

        case "claim":
            guard let id = positionals.first, let assignee = parser.option("--assignee") else {
                fputs("Error: task ID and --assignee are required.\n", stderr)
                return 2
            }
            let claimed = try workspace.claimTask(
                idOrPrefix: id,
                assignee: assignee,
                status: parser.option("--status"),
                note: parser.option("--note")
            )
            if asJSON { try printJSON(claimed) }
            else { print("Claimed \(claimed.shortId) for \(assignee)") }
            return 0

        case "worklog":
            guard let id = positionals.first,
                  let author = parser.option("--author"),
                  let note = parser.option("--note") else {
                fputs("Error: task ID, --author, and --note are required.\n", stderr)
                return 2
            }
            let updated = try workspace.appendWorklog(
                idOrPrefix: id,
                author: author,
                note: note,
                links: parser.multiOption("--link"),
                agentState: parser.option("--agent-state")
            )
            if asJSON { try printJSON(updated) }
            else { print("Logged work on \(updated.shortId)") }
            return 0

        case "followup":
            guard let id = positionals.first, let note = parser.option("--note") else {
                fputs("Error: task ID and --note are required.\n", stderr)
                return 2
            }
            let updated = try workspace.logFollowUp(
                idOrPrefix: id,
                person: parser.option("--person"),
                channel: parser.option("--channel"),
                note: note
            )
            if asJSON { try printJSON(updated) }
            else { print("Logged follow-up on \(updated.shortId)") }
            return 0

        case "validate":
            let issues = try workspace.validateAll()
            if asJSON {
                try printJSON(issues)
            } else if issues.isEmpty {
                print("Workspace valid (0 issues).")
            } else {
                for issue in issues {
                    print("INVALID  \(issue.path): \(issue.reason)")
                }
            }
            return issues.isEmpty ? 0 : 1

        case "agents-md":
            let url = try workspace.writeAgentsMarkdown()
            if asJSON { try printJSON(["path": url.path]) }
            else { print("Wrote \(url.path)") }
            return 0

        default:
            fputs("Unknown command '\(command)'. Run 'tasktool --help'.\n", stderr)
            return 2
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        return 1
    }
}

exit(run())
