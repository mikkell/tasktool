//
//  TaskWorkspace.swift
//  TaskTool
//

import Foundation
#if !SWIFT_PACKAGE && canImport(TaskToolCore)
import TaskToolCore
#endif

public struct TaskWorkspaceError: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }

    public init(_ message: String) {
        self.message = message
    }
}

public struct PlanSummaryDTO: Codable, Equatable {
    public let id: String
    public let name: String
    public let color: String
    public let description: String
    public let order: Int
    public let statuses: [String]
}

public struct WorklogEntryDTO: Codable, Equatable {
    public let date: String
    public let author: String
    public let note: String
}

public struct FollowUpEntryDTO: Codable, Equatable {
    public let date: String
    public let person: String?
    public let channel: String?
    public let note: String
}

public struct TaskRecordDTO: Codable, Equatable {
    public let id: String
    public let shortId: String
    public let path: String
    public let title: String
    public let plan: String
    public let status: String
    public let order: Int
    public let priority: String?
    public let recurrence: String?
    public let dueDate: String?
    public let tags: [String]
    public let waitingOn: String?
    public let stakeholders: [String]
    public let assignee: String?
    public let agentState: String?
    public let blockedBy: [String]
    public let links: [String]
    public let worklog: [WorklogEntryDTO]
    public let followUps: [FollowUpEntryDTO]
    public let created: String
    public let updated: String
    public let completedAt: String?
    public let body: String
}

public struct WorkspaceValidationIssueDTO: Codable, Equatable {
    public let path: String
    public let reason: String
}

/// Headless file-system workspace engine shared by the `tasktool` CLI and `tasktool mcp` server.
public final class TaskWorkspace {
    public let rootURL: URL
    private let fileManager: FileManager
    private static let iso8601 = ISO8601DateFormatter()

    public init(rootURL: URL, fileManager: FileManager = .default) {
        self.rootURL = rootURL
        self.fileManager = fileManager
    }

    // MARK: - Loading

    func loadSettings() -> Settings {
        let url = rootURL.appendingPathComponent("settings.yaml")
        guard let content = try? String(contentsOf: url, encoding: .utf8),
              let settings = try? MarkdownParser.parseSettings(from: content) else {
            return Settings()
        }
        return settings
    }

    func saveSettings(_ settings: Settings) throws {
        let url = rootURL.appendingPathComponent("settings.yaml")
        let content = MarkdownParser.serializeSettings(settings)
        try content.write(to: url, atomically: false, encoding: .utf8)
    }

    func loadPlans() throws -> [Plan] {
        let settings = loadSettings()
        let contents = try fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        var plans: [Plan] = []
        for url in contents {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let planFile = url.appendingPathComponent("plan.yaml")
            guard fileManager.fileExists(atPath: planFile.path),
                  let raw = try? String(contentsOf: planFile, encoding: .utf8),
                  var plan = try? MarkdownParser.parsePlan(from: raw, name: url.lastPathComponent) else {
                continue
            }
            if let idx = settings.planOrder.firstIndex(of: plan.name) {
                plan.order = idx
            } else {
                plan.order = settings.planOrder.count + plans.count
            }
            plans.append(plan)
        }
        return plans.sorted { $0.order < $1.order }
    }

    public func listPlans() throws -> [PlanSummaryDTO] {
        try loadPlans().map { plan in
            PlanSummaryDTO(
                id: plan.id.uuidString,
                name: plan.name,
                color: plan.color,
                description: plan.description,
                order: plan.order,
                statuses: plan.statuses.sorted { $0.order < $1.order }.map(\.name)
            )
        }
    }

    struct LoadedTask {
        var task: Task
        var relativePath: String
        var fileURL: URL
    }

    func loadTaskEntries(planFilter: String? = nil, includeArchived: Bool = false) throws -> [LoadedTask] {
        let plans = try loadPlans()
        var results: [LoadedTask] = []
        for plan in plans {
            if let planFilter, plan.name.caseInsensitiveCompare(planFilter) != .orderedSame {
                continue
            }
            let planFolder = rootURL.appendingPathComponent(plan.folderName)
            let files = (try? fileManager.contentsOfDirectory(
                at: planFolder,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for file in files where file.pathExtension == "md" {
                guard let raw = try? String(contentsOf: file, encoding: .utf8),
                      let task = try? MarkdownParser.parseTask(from: raw, plan: plan.name) else {
                    continue
                }
                results.append(LoadedTask(
                    task: task,
                    relativePath: "\(plan.folderName)/\(file.lastPathComponent)",
                    fileURL: file
                ))
            }
            if includeArchived {
                let archiveFolder = planFolder.appendingPathComponent("Archived")
                if let enumerator = fileManager.enumerator(
                    at: archiveFolder,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for case let file as URL in enumerator where file.pathExtension == "md" {
                        guard let raw = try? String(contentsOf: file, encoding: .utf8),
                              let task = try? MarkdownParser.parseTask(from: raw, plan: plan.name) else {
                            continue
                        }
                        let basePath = rootURL.resolvingSymlinksInPath().path + "/"
                        let rel = file.resolvingSymlinksInPath().path.replacingOccurrences(of: basePath, with: "")
                        results.append(LoadedTask(task: task, relativePath: rel, fileURL: file))
                    }
                }
            }
        }
        return results.sorted {
            if $0.task.plan != $1.task.plan { return $0.task.plan < $1.task.plan }
            if $0.task.status != $1.task.status { return $0.task.status < $1.task.status }
            if $0.task.order != $1.task.order { return $0.task.order < $1.task.order }
            return $0.task.title.localizedCaseInsensitiveCompare($1.task.title) == .orderedAscending
        }
    }

    public func listTasks(
        plan: String? = nil,
        status: String? = nil,
        assignee: String? = nil,
        agentState: String? = nil,
        priority: String? = nil,
        tag: String? = nil,
        waitingOnOnly: Bool = false,
        query: String? = nil,
        includeArchived: Bool = false
    ) throws -> [TaskRecordDTO] {
        let entries = try loadTaskEntries(planFilter: plan, includeArchived: includeArchived)
        let needle = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return entries.compactMap { entry -> TaskRecordDTO? in
            let task = entry.task
            if let status, task.status.caseInsensitiveCompare(status) != .orderedSame { return nil }
            if let assignee {
                guard let current = task.assignee, current.caseInsensitiveCompare(assignee) == .orderedSame else { return nil }
            }
            if let agentState {
                guard let current = task.agentState, current.rawValue.caseInsensitiveCompare(agentState) == .orderedSame else { return nil }
            }
            if let priority {
                guard let current = task.priority, current.rawValue.caseInsensitiveCompare(priority) == .orderedSame else { return nil }
            }
            if let tag {
                guard task.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) else { return nil }
            }
            if waitingOnOnly && (task.waitingOn == nil || task.waitingOn?.isEmpty == true) {
                return nil
            }
            if let needle, !needle.isEmpty {
                let haystack = [
                    task.title,
                    task.body,
                    task.plan,
                    task.status,
                    task.assignee ?? "",
                    task.waitingOn ?? "",
                    task.tags.joined(separator: " "),
                    task.stakeholders.joined(separator: " ")
                ].joined(separator: " ").lowercased()
                guard haystack.contains(needle) else { return nil }
            }
            return makeDTO(entry)
        }
    }

    public func getTask(idOrPrefix: String) throws -> TaskRecordDTO {
        let entry = try resolveTask(idOrPrefix: idOrPrefix)
        return makeDTO(entry)
    }

    // MARK: - Mutations

    public func createTask(
        plan planName: String,
        title: String,
        status statusName: String? = nil,
        priority priorityRaw: String? = nil,
        recurrence recurrenceRaw: String? = nil,
        dueDate dueDateString: String? = nil,
        tags: [String] = [],
        waitingOn: String? = nil,
        stakeholders: [String] = [],
        assignee: String? = nil,
        agentState agentStateRaw: String? = nil,
        blockedBy: [String] = [],
        links: [String] = [],
        body: String = ""
    ) throws -> TaskRecordDTO {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { throw TaskWorkspaceError("Task title cannot be empty.") }

        let plans = try loadPlans()
        guard let plan = plans.first(where: { $0.name.caseInsensitiveCompare(planName) == .orderedSame }) else {
            let valid = plans.map(\.name).joined(separator: ", ")
            throw TaskWorkspaceError("Unknown plan '\(planName)'. Available plans: \(valid)")
        }

        let resolvedStatus: String
        if let statusName, !statusName.isEmpty {
            guard let matched = plan.statuses.first(where: { $0.name.caseInsensitiveCompare(statusName) == .orderedSame }) else {
                let valid = plan.statuses.sorted { $0.order < $1.order }.map(\.name).joined(separator: ", ")
                throw TaskWorkspaceError("Invalid status '\(statusName)' for plan '\(plan.name)'. Valid statuses: \(valid)")
            }
            resolvedStatus = matched.name
        } else {
            resolvedStatus = plan.statuses.sorted { $0.order < $1.order }.first?.name ?? "To Do"
        }

        let priority = try parseEnum(priorityRaw, as: TaskPriority.self, field: "priority")
        let recurrence = try parseEnum(recurrenceRaw, as: TaskRecurrence.self, field: "recurrence")
        let agentState = try parseEnum(agentStateRaw, as: AgentState.self, field: "agent_state")
        let dueDate = try parseOptionalDate(dueDateString, field: "due_date")
        let blockedUUIDs = try parseUUIDList(blockedBy, field: "blocked_by")

        let existing = try loadTaskEntries(planFilter: plan.name)
        let nextOrder = (existing
            .filter { $0.task.status == resolvedStatus }
            .map(\.task.order)
            .max() ?? -1) + 1

        let now = Date()
        let task = Task(
            title: trimmedTitle,
            plan: plan.name,
            status: resolvedStatus,
            priority: priority,
            recurrence: recurrence,
            dueDate: dueDate,
            tags: tags,
            waitingOn: waitingOn,
            stakeholders: stakeholders,
            assignee: assignee,
            agentState: agentState,
            blockedBy: blockedUUIDs,
            links: links,
            created: now,
            updated: now,
            body: body,
            order: nextOrder
        )

        let planFolder = rootURL.appendingPathComponent(plan.folderName)
        let fileURL = uniqueFileURL(in: planFolder, for: task)
        let content = MarkdownParser.serializeTask(task)
        try content.write(to: fileURL, atomically: false, encoding: .utf8)

        try registerMetadataIfNeeded(tags: tags, stakeholders: stakeholders, waitingOn: waitingOn)

        return makeDTO(LoadedTask(
            task: task,
            relativePath: "\(plan.folderName)/\(fileURL.lastPathComponent)",
            fileURL: fileURL
        ))
    }

    public func updateTask(
        idOrPrefix: String,
        title: String? = nil,
        plan newPlanName: String? = nil,
        status newStatusName: String? = nil,
        priority priorityRaw: String? = nil,
        clearPriority: Bool = false,
        recurrence recurrenceRaw: String? = nil,
        clearRecurrence: Bool = false,
        dueDate dueDateString: String? = nil,
        clearDueDate: Bool = false,
        tags: [String]? = nil,
        waitingOn: String? = nil,
        clearWaitingOn: Bool = false,
        stakeholders: [String]? = nil,
        assignee: String? = nil,
        clearAssignee: Bool = false,
        agentState agentStateRaw: String? = nil,
        clearAgentState: Bool = false,
        blockedBy: [String]? = nil,
        addLinks: [String] = [],
        body: String? = nil
    ) throws -> TaskRecordDTO {
        var entry = try resolveTask(idOrPrefix: idOrPrefix)
        let plans = try loadPlans()

        let targetPlan: Plan
        if let newPlanName, !newPlanName.isEmpty {
            guard let matched = plans.first(where: { $0.name.caseInsensitiveCompare(newPlanName) == .orderedSame }) else {
                throw TaskWorkspaceError("Unknown plan '\(newPlanName)'.")
            }
            targetPlan = matched
        } else if let current = plans.first(where: { $0.name == entry.task.plan }) {
            targetPlan = current
        } else {
            throw TaskWorkspaceError("Plan '\(entry.task.plan)' not found.")
        }

        let oldPlan = entry.task.plan
        let oldTitle = entry.task.title

        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw TaskWorkspaceError("Task title cannot be empty.") }
            entry.task.title = trimmed
        }
        entry.task.plan = targetPlan.name

        if let newStatusName, !newStatusName.isEmpty {
            guard let matched = targetPlan.statuses.first(where: { $0.name.caseInsensitiveCompare(newStatusName) == .orderedSame }) else {
                let valid = targetPlan.statuses.sorted { $0.order < $1.order }.map(\.name).joined(separator: ", ")
                throw TaskWorkspaceError("Invalid status '\(newStatusName)' for plan '\(targetPlan.name)'. Valid statuses: \(valid)")
            }
            entry.task.status = matched.name
        } else if !targetPlan.statuses.contains(where: { $0.name == entry.task.status }) {
            entry.task.status = targetPlan.statuses.sorted { $0.order < $1.order }.first?.name ?? "To Do"
        }

        if clearPriority { entry.task.priority = nil }
        else if let priorityRaw { entry.task.priority = try parseEnum(priorityRaw, as: TaskPriority.self, field: "priority") }

        if clearRecurrence { entry.task.recurrence = nil }
        else if let recurrenceRaw { entry.task.recurrence = try parseEnum(recurrenceRaw, as: TaskRecurrence.self, field: "recurrence") }

        if clearDueDate { entry.task.dueDate = nil }
        else if let dueDateString { entry.task.dueDate = try parseOptionalDate(dueDateString, field: "due_date") }

        if let tags { entry.task.tags = tags }

        if clearWaitingOn { entry.task.waitingOn = nil }
        else if let waitingOn {
            let trimmed = waitingOn.trimmingCharacters(in: .whitespacesAndNewlines)
            entry.task.waitingOn = trimmed.isEmpty ? nil : trimmed
        }

        if let stakeholders { entry.task.stakeholders = stakeholders }

        if clearAssignee { entry.task.assignee = nil }
        else if let assignee {
            let trimmed = assignee.trimmingCharacters(in: .whitespacesAndNewlines)
            entry.task.assignee = trimmed.isEmpty ? nil : trimmed
        }

        if clearAgentState { entry.task.agentState = nil }
        else if let agentStateRaw { entry.task.agentState = try parseEnum(agentStateRaw, as: AgentState.self, field: "agent_state") }

        if let blockedBy { entry.task.blockedBy = try parseUUIDList(blockedBy, field: "blocked_by") }

        for link in addLinks {
            let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !entry.task.links.contains(trimmed) {
                entry.task.links.append(trimmed)
            }
        }

        if let body { entry.task.body = body }
        entry.task.updated = Date()

        let destinationFolder = rootURL.appendingPathComponent(targetPlan.folderName)
        let targetURL: URL
        if oldPlan != targetPlan.name || oldTitle != entry.task.title {
            targetURL = uniqueFileURL(in: destinationFolder, for: entry.task, excluding: entry.fileURL)
        } else {
            targetURL = entry.fileURL
        }

        let serialized = MarkdownParser.serializeTask(entry.task)
        try serialized.write(to: targetURL, atomically: false, encoding: .utf8)
        if targetURL != entry.fileURL {
            try? fileManager.removeItem(at: entry.fileURL)
            entry.fileURL = targetURL
            entry.relativePath = "\(targetPlan.folderName)/\(targetURL.lastPathComponent)"
        }

        try registerMetadataIfNeeded(
            tags: entry.task.tags,
            stakeholders: entry.task.stakeholders,
            waitingOn: entry.task.waitingOn
        )

        return makeDTO(entry)
    }

    public func claimTask(
        idOrPrefix: String,
        assignee: String,
        status: String? = nil,
        note: String? = nil
    ) throws -> TaskRecordDTO {
        var entry = try resolveTask(idOrPrefix: idOrPrefix)
        let trimmedAssignee = assignee.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAssignee.isEmpty else { throw TaskWorkspaceError("Assignee cannot be empty.") }

        entry.task.assignee = trimmedAssignee
        entry.task.agentState = .inProgress
        if let status, !status.isEmpty {
            let plans = try loadPlans()
            if let plan = plans.first(where: { $0.name == entry.task.plan }) {
                guard let matched = plan.statuses.first(where: { $0.name.caseInsensitiveCompare(status) == .orderedSame }) else {
                    throw TaskWorkspaceError("Invalid status '\(status)' for plan '\(plan.name)'.")
                }
                entry.task.status = matched.name
            }
        }
        let logNote = (note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? note!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "Claimed task"
        entry.task.worklog.append(WorklogEntry(date: Date(), author: trimmedAssignee, note: logNote))
        entry.task.updated = Date()

        try MarkdownParser.serializeTask(entry.task).write(to: entry.fileURL, atomically: false, encoding: .utf8)
        return makeDTO(entry)
    }

    public func appendWorklog(
        idOrPrefix: String,
        author: String,
        note: String,
        links: [String] = [],
        agentState agentStateRaw: String? = nil
    ) throws -> TaskRecordDTO {
        var entry = try resolveTask(idOrPrefix: idOrPrefix)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedNote.isEmpty else { throw TaskWorkspaceError("Worklog note cannot be empty.") }

        entry.task.worklog.append(WorklogEntry(date: Date(), author: author, note: trimmedNote))
        for link in links {
            let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !entry.task.links.contains(trimmed) {
                entry.task.links.append(trimmed)
            }
        }
        if let agentStateRaw {
            entry.task.agentState = try parseEnum(agentStateRaw, as: AgentState.self, field: "agent_state")
        }
        entry.task.updated = Date()

        try MarkdownParser.serializeTask(entry.task).write(to: entry.fileURL, atomically: false, encoding: .utf8)
        return makeDTO(entry)
    }

    public func logFollowUp(
        idOrPrefix: String,
        person: String?,
        channel channelRaw: String?,
        note: String
    ) throws -> TaskRecordDTO {
        var entry = try resolveTask(idOrPrefix: idOrPrefix)
        let channel = try parseEnum(channelRaw, as: FollowUpChannel.self, field: "channel")
        entry.task.followUps.append(FollowUpEntry(date: Date(), person: person, channel: channel, note: note))
        entry.task.updated = Date()

        try MarkdownParser.serializeTask(entry.task).write(to: entry.fileURL, atomically: false, encoding: .utf8)
        if let person, !person.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try registerMetadataIfNeeded(tags: [], stakeholders: [person], waitingOn: nil)
        }
        return makeDTO(entry)
    }

    @discardableResult
    public func writeAgentsMarkdown() throws -> URL {
        let plans = try loadPlans()
        let settings = loadSettings()
        let content = AgentsMarkdownGenerator.generate(plans: plans, settings: settings)
        let url = rootURL.appendingPathComponent(AgentsMarkdownGenerator.fileName)
        if (try? String(contentsOf: url, encoding: .utf8)) != content {
            try content.write(to: url, atomically: false, encoding: .utf8)
        }
        return url
    }

    public func validateAll() throws -> [WorkspaceValidationIssueDTO] {
        var issues: [WorkspaceValidationIssueDTO] = []
        let resolvedRoot = rootURL.resolvingSymlinksInPath()
        let rootPrefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
        guard let enumerator = fileManager.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return issues
        }

        for case let fileURL as URL in enumerator {
            let isFile = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isFile else { continue }
            let resolvedPath = fileURL.resolvingSymlinksInPath().path
            guard resolvedPath.hasPrefix(rootPrefix) else { continue }
            let relativePath = String(resolvedPath.dropFirst(rootPrefix.count))
            guard relativePath == "settings.yaml"
                    || relativePath.hasSuffix("/plan.yaml")
                    || (relativePath.contains("/") && relativePath.hasSuffix(".md") && !relativePath.contains("/attachments/")) else {
                continue
            }
            guard let data = try? Data(contentsOf: fileURL) else {
                issues.append(WorkspaceValidationIssueDTO(path: relativePath, reason: "Could not read file"))
                continue
            }
            do {
                try GitSyncClient.validateFile(path: relativePath, data: data)
            } catch {
                let reason = GitSyncClient.diagnoseInvalidFile(path: relativePath, data: data) ?? error.localizedDescription
                issues.append(WorkspaceValidationIssueDTO(path: relativePath, reason: reason))
            }
        }

        return issues.sorted { $0.path < $1.path }
    }

    // MARK: - Helpers

    private func resolveTask(idOrPrefix: String) throws -> LoadedTask {
        let cleaned = idOrPrefix
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .lowercased()
        guard !cleaned.isEmpty else { throw TaskWorkspaceError("Task ID cannot be empty.") }

        let entries = try loadTaskEntries(includeArchived: false)
        let matches = entries.filter { $0.task.id.uuidString.lowercased().hasPrefix(cleaned) }
        if matches.isEmpty {
            throw TaskWorkspaceError("No active task found matching ID '\(idOrPrefix)'.")
        }
        if matches.count > 1 {
            throw TaskWorkspaceError("Ambiguous task ID prefix '\(idOrPrefix)' matched \(matches.count) tasks.")
        }
        return matches[0]
    }

    private func uniqueFileURL(in folder: URL, for task: Task, excluding currentURL: URL? = nil) -> URL {
        let baseName = task.fileName
        let defaultURL = folder.appendingPathComponent(baseName)
        if defaultURL == currentURL || !fileManager.fileExists(atPath: defaultURL.path) {
            return defaultURL
        }
        let stem = (baseName as NSString).deletingPathExtension
        let suffix = task.id.uuidString.lowercased().prefix(8)
        return folder.appendingPathComponent("\(stem)-\(suffix).md")
    }

    private func registerMetadataIfNeeded(tags: [String], stakeholders: [String], waitingOn: String?) throws {
        var settings = loadSettings()
        var changed = false
        for tag in tags {
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !settings.availableTags.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                settings.availableTags.append(trimmed)
                changed = true
            }
        }
        let allPeople = stakeholders + (waitingOn.map { [$0] } ?? [])
        for person in allPeople {
            let trimmed = person.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !settings.availableStakeholders.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                settings.availableStakeholders.append(trimmed)
                changed = true
            }
        }
        if changed {
            try saveSettings(settings)
        }
    }

    private func parseEnum<T: RawRepresentable>(_ raw: String?, as type: T.Type, field: String) throws -> T? where T.RawValue == String {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let value = T(rawValue: normalized) else {
            throw TaskWorkspaceError("Invalid \(field) '\(raw)'.")
        }
        return value
    }

    private func parseOptionalDate(_ raw: String?, field: String) throws -> Date? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let iso = Self.iso8601.date(from: trimmed) { return iso }
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        dayFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        if let day = dayFormatter.date(from: trimmed) { return day }
        throw TaskWorkspaceError("Invalid \(field) '\(raw)'. Use YYYY-MM-DD or ISO8601 format.")
    }

    private func parseUUIDList(_ values: [String], field: String) throws -> [UUID] {
        try values.map { raw in
            guard let uuid = UUID(uuidString: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw TaskWorkspaceError("Invalid UUID '\(raw)' in \(field).")
            }
            return uuid
        }
    }

    private func makeDTO(_ entry: LoadedTask) -> TaskRecordDTO {
        let task = entry.task
        return TaskRecordDTO(
            id: task.id.uuidString,
            shortId: String(task.id.uuidString.prefix(8)),
            path: entry.relativePath,
            title: task.title,
            plan: task.plan,
            status: task.status,
            order: task.order,
            priority: task.priority?.rawValue,
            recurrence: task.recurrence?.rawValue,
            dueDate: task.dueDate.map { Self.iso8601.string(from: $0) },
            tags: task.tags,
            waitingOn: task.waitingOn,
            stakeholders: task.stakeholders,
            assignee: task.assignee,
            agentState: task.agentState?.rawValue,
            blockedBy: task.blockedBy.map(\.uuidString),
            links: task.links,
            worklog: task.worklog.sorted { $0.date < $1.date }.map {
                WorklogEntryDTO(date: Self.iso8601.string(from: $0.date), author: $0.author, note: $0.note)
            },
            followUps: task.followUps.sorted { $0.date < $1.date }.map {
                FollowUpEntryDTO(
                    date: Self.iso8601.string(from: $0.date),
                    person: $0.person,
                    channel: $0.channel?.rawValue,
                    note: $0.note
                )
            },
            created: Self.iso8601.string(from: task.created),
            updated: Self.iso8601.string(from: task.updated),
            completedAt: task.completedAt.map { Self.iso8601.string(from: $0) },
            body: task.body
        )
    }
}
