import XCTest
@testable import TaskToolCore

final class AgentWorkflowTests: XCTestCase {
    private var tempDir: URL!
    private var workspace: TaskWorkspace!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tasktool-agent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let plan = Plan(name: "Engineering", color: "blue", description: "Build & ship", statuses: Plan.defaultStatuses(), order: 0)
        let planDir = tempDir.appendingPathComponent(plan.folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: planDir, withIntermediateDirectories: true)
        try MarkdownParser.serializePlan(plan).write(
            to: planDir.appendingPathComponent("plan.yaml"),
            atomically: false,
            encoding: .utf8
        )
        let settings = Settings(planOrder: ["Engineering"], availableTags: ["backend"], availableStakeholders: ["Alice"])
        try MarkdownParser.serializeSettings(settings).write(
            to: tempDir.appendingPathComponent("settings.yaml"),
            atomically: false,
            encoding: .utf8
        )

        workspace = TaskWorkspace(rootURL: tempDir)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testAgentFieldsRoundTripAndConcurrentWorklogLinksMergeCleanly() throws {
        let blockerID = UUID()
        let t1 = Date(timeIntervalSince1970: 1_760_000_000)
        let t2 = Date(timeIntervalSince1970: 1_760_000_100)
        let t3 = Date(timeIntervalSince1970: 1_760_000_200)

        let base = Task(
            title: "Ship MCP Server",
            plan: "Engineering",
            status: "To Do",
            assignee: "copilot",
            agentState: .ready,
            blockedBy: [blockerID],
            links: ["https://github.com/mikkell/tasktool/issues/1"],
            worklog: [WorklogEntry(date: t1, author: "human", note: "Queued for agent")],
            created: t1,
            updated: t1
        )

        let serialized = MarkdownParser.serializeTask(base)
        let parsed = try MarkdownParser.parseTask(from: serialized, plan: "Engineering")
        XCTAssertEqual(parsed.assignee, "copilot")
        XCTAssertEqual(parsed.agentState, .ready)
        XCTAssertEqual(parsed.blockedBy, [blockerID])
        XCTAssertEqual(parsed.links, base.links)
        XCTAssertEqual(parsed.worklog, base.worklog)

        // Concurrent append to worklog & links on local and remote should merge without conflict
        var local = base
        local.links.append("https://github.com/mikkell/tasktool/pull/10")
        local.worklog.append(WorklogEntry(date: t2, author: "copilot", note: "Implemented stdio server"))
        local.updated = t2

        var remote = base
        remote.links.append("https://github.com/mikkell/tasktool/commit/abc123")
        remote.worklog.append(WorklogEntry(date: t3, author: "human", note: "Reviewed plan"))
        remote.updated = t3

        let path = "Engineering/ship-mcp-server.md"
        let result = try TaskSyncMerge.reconcile(
            base: [TaskSyncSnapshot(task: base, path: path)],
            local: [TaskSyncSnapshot(task: local, path: path)],
            remote: [TaskSyncSnapshot(task: remote, path: path)]
        )
        XCTAssertTrue(result.conflicts.isEmpty)
        let mergedTask = try XCTUnwrap(result.snapshots.first?.task)
        XCTAssertEqual(mergedTask.links.count, 3)
        XCTAssertEqual(mergedTask.worklog.count, 3)
    }

    func testWorkspaceClaimWorklogValidateAndAgentsMarkdown() throws {
        let created = try workspace.createTask(
            plan: "Engineering",
            title: "Add CLI subcommands",
            priority: "high",
            tags: ["cli"],
            agentState: "ready",
            body: "- [ ] Implement parser"
        )
        XCTAssertEqual(created.agentState, "ready")
        XCTAssertEqual(created.status, "To Do")

        let claimed = try workspace.claimTask(
            idOrPrefix: created.shortId,
            assignee: "copilot",
            status: "In Progress",
            note: "Picking this up"
        )
        XCTAssertEqual(claimed.assignee, "copilot")
        XCTAssertEqual(claimed.agentState, "in_progress")
        XCTAssertEqual(claimed.status, "In Progress")
        XCTAssertEqual(claimed.worklog.count, 1)

        let reviewed = try workspace.appendWorklog(
            idOrPrefix: created.shortId,
            author: "copilot",
            note: "Opened PR #7",
            links: ["https://github.com/mikkell/tasktool/pull/7"],
            agentState: "needs_review"
        )
        XCTAssertEqual(reviewed.agentState, "needs_review")
        XCTAssertEqual(reviewed.links, ["https://github.com/mikkell/tasktool/pull/7"])
        XCTAssertEqual(reviewed.worklog.count, 2)

        XCTAssertTrue(try workspace.validateAll().isEmpty)

        let agentsURL = try workspace.writeAgentsMarkdown()
        let agentsText = try String(contentsOf: agentsURL, encoding: .utf8)
        XCTAssertTrue(agentsText.contains("`Engineering/`"))
        XCTAssertTrue(agentsText.contains("`To Do` → `In Progress` → `Done`"))
        XCTAssertTrue(agentsText.contains("`cli`"))
        XCTAssertTrue(agentsText.contains("`Alice`"))
    }

    func testMCPServerInitializeListAndCallTools() throws {
        let server = TaskToolMCPServer(workspace: workspace)

        let initReq = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#.utf8)
        let initResp = try XCTUnwrap(server.handleMessageData(initReq))
        let initObj = try XCTUnwrap(JSONSerialization.jsonObject(with: initResp) as? [String: Any])
        let initResult = try XCTUnwrap(initObj["result"] as? [String: Any])
        XCTAssertEqual(initResult["protocolVersion"] as? String, "2024-11-05")

        let createReq = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"create_task","arguments":{"plan":"Engineering","title":"MCP Created Task","agent_state":"ready"}}}"#.utf8)
        let createResp = try XCTUnwrap(server.handleMessageData(createReq))
        let createObj = try XCTUnwrap(JSONSerialization.jsonObject(with: createResp) as? [String: Any])
        let createResult = try XCTUnwrap(createObj["result"] as? [String: Any])
        XCTAssertEqual(createResult["isError"] as? Bool, false)

        let listed = try workspace.listTasks(agentState: "ready")
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed[0].title, "MCP Created Task")
    }

    func testDiagnoseAndAutoRepairPlanMismatch() throws {
        let created = try workspace.createTask(plan: "Engineering", title: "Broken Plan Header")
        let fileURL = tempDir.appendingPathComponent(created.path)
        let original = try String(contentsOf: fileURL, encoding: .utf8)
        let corrupted = original.replacingOccurrences(of: "plan: Engineering", with: "plan: OldPlan")
        try corrupted.write(to: fileURL, atomically: false, encoding: .utf8)

        let issues = try workspace.validateAll()
        XCTAssertEqual(issues.count, 1)
        XCTAssertTrue(issues[0].reason.contains("OldPlan"))
        XCTAssertTrue(issues[0].reason.contains("Engineering/"))

        XCTAssertTrue(GitSyncFiles.repairPlanMismatchIfPossible(at: tempDir, relativePath: created.path))
        XCTAssertTrue(try workspace.validateAll().isEmpty)
    }
}
