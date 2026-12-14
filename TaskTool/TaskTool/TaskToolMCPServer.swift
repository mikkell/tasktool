//
//  TaskToolMCPServer.swift
//  TaskTool
//

import Foundation

/// Minimal JSON-RPC 2.0 Model Context Protocol (MCP) server over stdio for TaskTool workspaces.
public final class TaskToolMCPServer {
    public let workspace: TaskWorkspace

    public init(workspace: TaskWorkspace) {
        self.workspace = workspace
    }

    public func runStdio() {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8) else { continue }
            if let responseData = handleMessageData(data),
               let output = String(data: responseData, encoding: .utf8) {
                FileHandle.standardOutput.write(Data((output + "\n").utf8))
            }
        }
    }

    /// Processes a single JSON-RPC 2.0 request/notification payload and returns a JSON response payload (or nil for notifications).
    public func handleMessageData(_ data: Data) -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = json["method"] as? String else {
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": NSNull(),
                "error": ["code": -32700, "message": "Parse error"]
            ])
        }

        let id = json["id"]
        let params = json["params"] as? [String: Any] ?? [:]

        // Notifications have no "id" and must not receive a response.
        if id == nil {
            return nil
        }

        switch method {
        case "initialize":
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": [
                    "protocolVersion": "2024-11-05",
                    "capabilities": ["tools": [:]],
                    "serverInfo": ["name": "tasktool", "version": "1.0.0"]
                ]
            ])

        case "ping":
            return encodeJSON(["jsonrpc": "2.0", "id": id!, "result": [:]])

        case "tools/list":
            return encodeJSON([
                "jsonrpc": "2.0",
                "id": id!,
                "result": ["tools": Self.toolDefinitions]
            ])

        case "tools/call":
            guard let name = params["name"] as? String else {
                return encodeError(id: id!, code: -32602, message: "Missing tool name")
            }
            let args = params["arguments"] as? [String: Any] ?? [:]
            do {
                let text = try executeTool(name: name, arguments: args)
                return encodeJSON([
                    "jsonrpc": "2.0",
                    "id": id!,
                    "result": [
                        "content": [["type": "text", "text": text]],
                        "isError": false
                    ]
                ])
            } catch {
                return encodeJSON([
                    "jsonrpc": "2.0",
                    "id": id!,
                    "result": [
                        "content": [["type": "text", "text": error.localizedDescription]],
                        "isError": true
                    ]
                ])
            }

        default:
            return encodeError(id: id!, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func executeTool(name: String, arguments args: [String: Any]) throws -> String {
        switch name {
        case "list_plans":
            return try prettyJSON(workspace.listPlans())

        case "list_tasks":
            let tasks = try workspace.listTasks(
                plan: args["plan"] as? String,
                status: args["status"] as? String,
                assignee: args["assignee"] as? String,
                agentState: args["agent_state"] as? String,
                priority: args["priority"] as? String,
                tag: args["tag"] as? String,
                waitingOnOnly: (args["waiting_on_only"] as? Bool) ?? false,
                query: args["query"] as? String,
                includeArchived: (args["include_archived"] as? Bool) ?? false
            )
            return try prettyJSON(tasks)

        case "get_task":
            guard let id = args["id"] as? String else { throw TaskWorkspaceError("Missing required parameter 'id'.") }
            return try prettyJSON(workspace.getTask(idOrPrefix: id))

        case "create_task":
            guard let plan = args["plan"] as? String, let title = args["title"] as? String else {
                throw TaskWorkspaceError("Missing required parameters 'plan' and 'title'.")
            }
            let created = try workspace.createTask(
                plan: plan,
                title: title,
                status: args["status"] as? String,
                priority: args["priority"] as? String,
                recurrence: args["recurrence"] as? String,
                dueDate: args["due_date"] as? String,
                tags: args["tags"] as? [String] ?? [],
                waitingOn: args["waiting_on"] as? String,
                stakeholders: args["stakeholders"] as? [String] ?? [],
                assignee: args["assignee"] as? String,
                agentState: args["agent_state"] as? String,
                blockedBy: args["blocked_by"] as? [String] ?? [],
                links: args["links"] as? [String] ?? [],
                body: args["body"] as? String ?? ""
            )
            return try prettyJSON(created)

        case "update_task":
            guard let id = args["id"] as? String else { throw TaskWorkspaceError("Missing required parameter 'id'.") }
            let updated = try workspace.updateTask(
                idOrPrefix: id,
                title: args["title"] as? String,
                plan: args["plan"] as? String,
                status: args["status"] as? String,
                priority: args["priority"] as? String,
                recurrence: args["recurrence"] as? String,
                dueDate: args["due_date"] as? String,
                tags: args["tags"] as? [String],
                waitingOn: args["waiting_on"] as? String,
                stakeholders: args["stakeholders"] as? [String],
                assignee: args["assignee"] as? String,
                agentState: args["agent_state"] as? String,
                blockedBy: args["blocked_by"] as? [String],
                addLinks: args["add_links"] as? [String] ?? [],
                body: args["body"] as? String
            )
            return try prettyJSON(updated)

        case "claim_task":
            guard let id = args["id"] as? String, let assignee = args["assignee"] as? String else {
                throw TaskWorkspaceError("Missing required parameters 'id' and 'assignee'.")
            }
            let claimed = try workspace.claimTask(
                idOrPrefix: id,
                assignee: assignee,
                status: args["status"] as? String,
                note: args["note"] as? String
            )
            return try prettyJSON(claimed)

        case "add_worklog":
            guard let id = args["id"] as? String,
                  let author = args["author"] as? String,
                  let note = args["note"] as? String else {
                throw TaskWorkspaceError("Missing required parameters 'id', 'author', and 'note'.")
            }
            let updated = try workspace.appendWorklog(
                idOrPrefix: id,
                author: author,
                note: note,
                links: args["links"] as? [String] ?? [],
                agentState: args["agent_state"] as? String
            )
            return try prettyJSON(updated)

        case "log_followup":
            guard let id = args["id"] as? String, let note = args["note"] as? String else {
                throw TaskWorkspaceError("Missing required parameters 'id' and 'note'.")
            }
            let updated = try workspace.logFollowUp(
                idOrPrefix: id,
                person: args["person"] as? String,
                channel: args["channel"] as? String,
                note: note
            )
            return try prettyJSON(updated)

        case "validate_workspace":
            let issues = try workspace.validateAll()
            return try prettyJSON(issues)

        case "generate_agents_md":
            let url = try workspace.writeAgentsMarkdown()
            return try prettyJSON(["path": url.path, "status": "ok"])

        default:
            throw TaskWorkspaceError("Unknown tool '\(name)'.")
        }
    }

    private func prettyJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private func encodeJSON(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func encodeError(id: Any, code: Int, message: String) -> Data? {
        encodeJSON([
            "jsonrpc": "2.0",
            "id": id,
            "error": ["code": code, "message": message]
        ])
    }

    private static var toolDefinitions: [[String: Any]] {
        [
            tool("list_plans", "List all Kanban plans and their valid status columns.", properties: [:]),
            tool("list_tasks", "List and filter tasks across plans.", properties: [
                "plan": str("Filter by plan name"),
                "status": str("Filter by exact status column name"),
                "assignee": str("Filter by assignee name"),
                "agent_state": str("Filter by agent_state: ready, in_progress, needs_review, blocked"),
                "priority": str("Filter by priority: low, medium, high"),
                "tag": str("Filter by tag"),
                "waiting_on_only": ["type": "boolean", "description": "Only return tasks waiting on someone"],
                "query": str("Case-insensitive search text across title, body, tags, stakeholders, assignee"),
                "include_archived": ["type": "boolean", "description": "Include archived tasks"]
            ]),
            tool("get_task", "Fetch full details and body of a single task by full UUID or prefix.", properties: [
                "id": str("Task UUID or prefix (e.g. first 8 characters)")
            ], required: ["id"]),
            tool("create_task", "Create a new task in a plan with schema-valid frontmatter.", properties: [
                "plan": str("Target plan name"),
                "title": str("Task title"),
                "status": str("Status column name (defaults to first column in plan)"),
                "priority": str("low, medium, or high"),
                "due_date": str("YYYY-MM-DD or ISO8601 date"),
                "tags": strArray("Tags"),
                "waiting_on": str("Person or team blocking the task"),
                "stakeholders": strArray("Stakeholder names"),
                "assignee": str("Human or agent assignee"),
                "agent_state": str("ready, in_progress, needs_review, or blocked"),
                "blocked_by": strArray("UUIDs of blocking tasks"),
                "links": strArray("Related URLs, PRs, commits, or branches"),
                "body": str("Markdown body content")
            ], required: ["plan", "title"]),
            tool("update_task", "Update fields, move status/plan, or edit body of an existing task.", properties: [
                "id": str("Task UUID or prefix"),
                "title": str("New title"),
                "plan": str("Move task to another plan"),
                "status": str("Move task to another status column"),
                "priority": str("low, medium, or high"),
                "due_date": str("YYYY-MM-DD or ISO8601 date"),
                "tags": strArray("Replacement tags list"),
                "waiting_on": str("Person or team blocking the task"),
                "stakeholders": strArray("Replacement stakeholders list"),
                "assignee": str("Human or agent assignee"),
                "agent_state": str("ready, in_progress, needs_review, or blocked"),
                "blocked_by": strArray("Replacement blocking task UUIDs"),
                "add_links": strArray("Links/PRs/commits to append"),
                "body": str("Replacement Markdown body")
            ], required: ["id"]),
            tool("claim_task", "Assign a task to an agent/human, set agent_state to in_progress, and append a worklog entry.", properties: [
                "id": str("Task UUID or prefix"),
                "assignee": str("Agent or human name claiming the task"),
                "status": str("Optional status column to move the task into"),
                "note": str("Optional worklog note")
            ], required: ["id", "assignee"]),
            tool("add_worklog", "Append a structured worklog entry (and optional links / agent_state transition, e.g. needs_review).", properties: [
                "id": str("Task UUID or prefix"),
                "author": str("Author name (human or agent)"),
                "note": str("Progress summary or handoff note"),
                "links": strArray("Optional URLs/PRs/commits to attach"),
                "agent_state": str("Optional new agent_state: ready, in_progress, needs_review, blocked")
            ], required: ["id", "author", "note"]),
            tool("log_followup", "Log a human follow-up entry on a task.", properties: [
                "id": str("Task UUID or prefix"),
                "person": str("Person contacted"),
                "channel": str("email, teams, slack, meeting, call, or other"),
                "note": str("Follow-up note")
            ], required: ["id", "note"]),
            tool("validate_workspace", "Validate all task, plan, and settings files against TaskTool Git sync rules.", properties: [:]),
            tool("generate_agents_md", "Regenerate AGENTS.md in the workspace root from current plans, statuses, and settings.", properties: [:])
        ]
    }

    private static func tool(
        _ name: String,
        _ description: String,
        properties: [String: Any],
        required: [String] = []
    ) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { schema["required"] = required }
        return ["name": name, "description": description, "inputSchema": schema]
    }

    private static func str(_ description: String) -> [String: Any] {
        ["type": "string", "description": description]
    }

    private static func strArray(_ description: String) -> [String: Any] {
        ["type": "array", "items": ["type": "string"], "description": description]
    }
}
