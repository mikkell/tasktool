//
//  MarkdownParser.swift
//  TaskTool
//
//  Created by Mikkel Lund Lindemark on 22/01/2026.
//

import Foundation
import Yams

struct MarkdownParser {

    // Shared across all parse/serialize calls — ISO8601DateFormatter is relatively expensive
    // to instantiate and is not mutated after creation, so a single instance is safe to reuse.
    private static let iso8601Formatter = ISO8601DateFormatter()
    private static let fractionalISO8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func parseTask(from content: String, plan: String) throws -> Task {
        let components = splitFrontmatter(content)
        guard let frontmatter = components.frontmatter else {
            throw ParsingError.missingFrontmatter
        }
        
        // Use Yams to parse frontmatter
        guard let metadata = try? Yams.load(yaml: frontmatter) as? [String: Any] else {
            throw ParsingError.invalidFormat
        }
        
        let title = extractTitle(from: components.body)
        let (body, legacyPingHistory) = extractLegacyPingHistory(from: extractBody(from: components.body))
        
        let id = metadata["id"] as? String ?? UUID().uuidString
        let status = metadata["status"] as? String ?? "To Do"
        let priority = (metadata["priority"] as? String).flatMap { TaskPriority(rawValue: $0.lowercased()) }
        let recurrence = (metadata["recurrence"] as? String).flatMap { TaskRecurrence(rawValue: $0.lowercased()) }
        let tags = metadata["tags"] as? [String] ?? []
        let rawWaitingOn = (metadata["waiting_on"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let waitingOn = (rawWaitingOn?.isEmpty == false) ? rawWaitingOn : nil
        let stakeholders = (metadata["stakeholders"] as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let rawAssignee = (metadata["assignee"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let assignee = (rawAssignee?.isEmpty == false) ? rawAssignee : nil
        let agentState = (metadata["agent_state"] as? String).flatMap { AgentState(rawValue: $0.lowercased()) }
        let blockedBy = (metadata["blocked_by"] as? [String] ?? []).compactMap { UUID(uuidString: $0) }
        let links = (metadata["links"] as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let bundledTaskIDs = (metadata["bundled_task_ids"] as? [String] ?? []).compactMap { UUID(uuidString: $0) }
        let parentBundleID = (metadata["parent_bundle_id"] as? String).flatMap { UUID(uuidString: $0) }
        let order = metadata["order"] as? Int ?? 0
        
        let dateFormatter = iso8601Formatter
        // Yams may parse ISO8601 timestamps as native Date objects rather than Strings.
        // The helper handles both cases so date fields round-trip correctly.
        func parseDate(_ key: String, fallback: Date = Date()) -> Date {
            if let s = metadata[key] as? String { return dateFormatter.date(from: s) ?? fallback }
            if let d = metadata[key] as? Date   { return d }
            return fallback
        }
        func parseDateOptional(_ key: String) -> Date? {
            if let s = metadata[key] as? String { return dateFormatter.date(from: s) }
            if let d = metadata[key] as? Date   { return d }
            return nil
        }
        let created = parseDate("created")
        let updated = parseDate("updated")
        let dueDate = parseDateOptional("due_date")
        let completedAt = parseDateOptional("completed_at")
        let storedPingHistory = (metadata["ping_history"] as? [Any] ?? []).compactMap { value -> Date? in
            if let string = value as? String {
                return parsePingTimestamp(string)
            }
            return value as? Date
        }
        let pingHistory = (storedPingHistory + legacyPingHistory).sorted()
        let followUps = (metadata["follow_ups"] as? [[String: Any]] ?? []).compactMap { entry -> FollowUpEntry? in
            let parsedDate: Date?
            if let dateString = entry["date"] as? String {
                parsedDate = parsePingTimestamp(dateString)
            } else if let dateValue = entry["date"] as? Date {
                parsedDate = dateValue
            } else {
                parsedDate = nil
            }
            guard let date = parsedDate else { return nil }
            let person = entry["person"] as? String
            let channel = (entry["channel"] as? String).flatMap { FollowUpChannel(rawValue: $0.lowercased()) }
            let note = entry["note"] as? String ?? ""
            return FollowUpEntry(date: date, person: person, channel: channel, note: note)
        }.sorted { $0.date < $1.date }
        let worklog = (metadata["worklog"] as? [[String: Any]] ?? []).compactMap { entry -> WorklogEntry? in
            let parsedDate: Date?
            if let dateString = entry["date"] as? String {
                parsedDate = parsePingTimestamp(dateString)
            } else if let dateValue = entry["date"] as? Date {
                parsedDate = dateValue
            } else {
                parsedDate = nil
            }
            guard let date = parsedDate else { return nil }
            let author = entry["author"] as? String ?? "unknown"
            let note = entry["note"] as? String ?? ""
            return WorklogEntry(date: date, author: author, note: note)
        }.sorted { $0.date < $1.date }
        
        return Task(
            id: UUID(uuidString: id) ?? UUID(),
            title: title,
            plan: plan,
            status: status,
            priority: priority,
            recurrence: recurrence,
            dueDate: dueDate,
            tags: tags,
            waitingOn: waitingOn,
            stakeholders: stakeholders,
            assignee: assignee,
            agentState: agentState,
            blockedBy: blockedBy,
            links: links,
            worklog: worklog,
            created: created,
            updated: updated,
            completedAt: completedAt,
            pingHistory: pingHistory.isEmpty ? nil : pingHistory,
            followUps: followUps,
            body: body,
            bundledTaskIDs: bundledTaskIDs,
            parentBundleID: parentBundleID,
            order: order
        )
    }
    
    static func serializeTask(_ task: Task) -> String {
        let dateFormatter = iso8601Formatter
        
        var frontmatter = """
        ---
        id: \(task.id.uuidString)
        type: task
        plan: \(yamlQuote(task.plan))
        status: \(yamlQuote(task.status))
        order: \(task.order)
        """
        
        if let priority = task.priority {
            frontmatter += "\npriority: \(priority.rawValue)"
        }

        if let recurrence = task.recurrence {
            frontmatter += "\nrecurrence: \(recurrence.rawValue)"
        }

        if let dueDate = task.dueDate {
            frontmatter += "\ndue_date: \(dateFormatter.string(from: dueDate))"
        }

        if let completedAt = task.completedAt {
            frontmatter += "\ncompleted_at: \(dateFormatter.string(from: completedAt))"
        }

        if let pingHistory = task.pingHistory, !pingHistory.isEmpty {
            frontmatter += "\nping_history:"
            for pingDate in pingHistory.sorted() {
                frontmatter += "\n  - \(yamlQuote(fractionalISO8601Formatter.string(from: pingDate)))"
            }
        }

        if !task.followUps.isEmpty {
            frontmatter += "\nfollow_ups:"
            for entry in task.followUps.sorted(by: { $0.date < $1.date }) {
                frontmatter += "\n  - date: \(yamlQuote(fractionalISO8601Formatter.string(from: entry.date)))"
                if let person = entry.person, !person.isEmpty {
                    frontmatter += "\n    person: \(yamlQuote(person))"
                }
                if let channel = entry.channel {
                    frontmatter += "\n    channel: \(channel.rawValue)"
                }
                if !entry.note.isEmpty {
                    frontmatter += "\n    note: \(yamlQuote(entry.note))"
                }
            }
        }

        if let waitingOn = task.waitingOn, !waitingOn.isEmpty {
            frontmatter += "\nwaiting_on: \(yamlQuote(waitingOn))"
        }

        if !task.stakeholders.isEmpty {
            frontmatter += "\nstakeholders:"
            for person in task.stakeholders {
                frontmatter += "\n  - \(yamlQuote(person))"
            }
        }

        if let assignee = task.assignee, !assignee.isEmpty {
            frontmatter += "\nassignee: \(yamlQuote(assignee))"
        }

        if let agentState = task.agentState {
            frontmatter += "\nagent_state: \(agentState.rawValue)"
        }

        if !task.blockedBy.isEmpty {
            frontmatter += "\nblocked_by:"
            for depID in task.blockedBy {
                frontmatter += "\n  - \(depID.uuidString)"
            }
        }

        if !task.links.isEmpty {
            frontmatter += "\nlinks:"
            for link in task.links {
                frontmatter += "\n  - \(yamlQuote(link))"
            }
        }

        if !task.worklog.isEmpty {
            frontmatter += "\nworklog:"
            for entry in task.worklog.sorted(by: { $0.date < $1.date }) {
                frontmatter += "\n  - date: \(yamlQuote(fractionalISO8601Formatter.string(from: entry.date)))"
                frontmatter += "\n    author: \(yamlQuote(entry.author))"
                if !entry.note.isEmpty {
                    frontmatter += "\n    note: \(yamlQuote(entry.note))"
                }
            }
        }
        
        if !task.tags.isEmpty {
            frontmatter += "\ntags:"
            for tag in task.tags {
                frontmatter += "\n  - \(yamlQuote(tag))"
            }
        }
        
        if !task.bundledTaskIDs.isEmpty {
            frontmatter += "\nbundled_task_ids:"
            for bundledID in task.bundledTaskIDs {
                frontmatter += "\n  - \(bundledID.uuidString)"
            }
        }
        
        if let parentBundleID = task.parentBundleID {
            frontmatter += "\nparent_bundle_id: \(parentBundleID.uuidString)"
        }
        
        frontmatter += """
        
        created: \(dateFormatter.string(from: task.created))
        updated: \(dateFormatter.string(from: task.updated))
        ---
        """
        
        return frontmatter + "\n# \(task.title)\n\n\(task.body)"
    }
    
    static func parsePlan(from content: String, name: String) throws -> Plan {
        // Use Yams to parse plan YAML
        guard let metadata = try? Yams.load(yaml: content) as? [String: Any] else {
            throw ParsingError.invalidFormat
        }
        
        let id = (metadata["id"] as? String).flatMap { UUID(uuidString: $0) } ?? UUID()
        let color = metadata["color"] as? String ?? "blue"
        let description = metadata["description"] as? String ?? ""
        
        let dateFormatter = iso8601Formatter
        let created: Date
        if let s = metadata["created"] as? String { created = dateFormatter.date(from: s) ?? Date() }
        else if let d = metadata["created"] as? Date { created = d }
        else { created = Date() }
        
        // Parse statuses
        var statuses: [Plan.TaskStatus] = []
        if let statusesArray = metadata["statuses"] as? [[String: Any]] {
            for (index, statusDict) in statusesArray.enumerated() {
                let statusId = (statusDict["id"] as? String).flatMap { UUID(uuidString: $0) } ?? UUID()
                let statusName = statusDict["name"] as? String ?? "Status"
                let statusColor = statusDict["color"] as? String ?? "gray"
                let statusOrder = statusDict["order"] as? Int ?? index
                
                statuses.append(Plan.TaskStatus(
                    id: statusId,
                    name: statusName,
                    color: statusColor,
                    order: statusOrder
                ))
            }
        } else {
            statuses = Plan.defaultStatuses()
        }
        
        return Plan(
            id: id,
            name: name,
            color: color,
            created: created,
            description: description,
            statuses: statuses,
            order: 0  // Default order, will be overridden by settings.yaml
        )
    }
    
    static func serializePlan(_ plan: Plan) -> String {
        let dateFormatter = iso8601Formatter
        
        var yaml = """
        # Plan: \(plan.name)
        id: \(plan.id.uuidString)
        name: \(yamlQuote(plan.name))
        color: \(plan.color)
        created: \(dateFormatter.string(from: plan.created))
        description: \(yamlQuote(plan.description))
        statuses:
        
        """
        // Don't write order to file - it's managed in settings.yaml
        
        for status in plan.statuses.sorted(by: { $0.order < $1.order }) {
            yaml += """
              - id: \(status.id.uuidString)
                name: \(yamlQuote(status.name))
                color: \(status.color)
                order: \(status.order)
            
            """
        }
        
        return yaml
    }
    
    // MARK: - Private Helpers
    
    private static func splitFrontmatter(_ content: String) -> (frontmatter: String?, body: String) {
        let pattern = #"^---\s*\n(.*?)\n---\s*\n(.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)) else {
            return (nil, content)
        }
        
        let frontmatter = String(content[Range(match.range(at: 1), in: content)!])
        let body = String(content[Range(match.range(at: 2), in: content)!])
        
        return (frontmatter, body)
    }
    
    private static func extractTitle(from body: String) -> String {
        let lines = body.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                return String(trimmed.dropFirst(2))
            }
        }
        return "Untitled Task"
    }
    
    private static func extractBody(from body: String) -> String {
        let lines = body.components(separatedBy: .newlines)
        var foundTitle = false
        var bodyLines: [String] = []
        
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("# ") {
                foundTitle = true
                continue
            }
            if foundTitle {
                bodyLines.append(line)
            }
        }
        
        return bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func containsLegacyPingRecords(in content: String) -> Bool {
        let components = splitFrontmatter(content)
        guard components.frontmatter != nil else { return false }
        return !extractLegacyPingHistory(from: extractBody(from: components.body)).history.isEmpty
    }

    private static func extractLegacyPingHistory(from body: String) -> (body: String, history: [Date]) {
        let legacyFormatter = DateFormatter()
        legacyFormatter.locale = Locale(identifier: "en_US_POSIX")
        legacyFormatter.calendar = Calendar(identifier: .gregorian)
        legacyFormatter.timeZone = TimeZone(secondsFromGMT: 0)!
        legacyFormatter.dateFormat = "yyyy-MM-dd HH:mm"

        var remainingLines: [String] = []
        var history: [Date] = []
        let marker = "Reminder sent: "

        for line in body.components(separatedBy: .newlines) {
            guard line.hasPrefix(marker),
                  let date = parsePingTimestamp(String(line.dropFirst(marker.count)), legacyFormatter: legacyFormatter) else {
                remainingLines.append(line)
                continue
            }
            history.append(date)
        }

        let cleanedBody = remainingLines
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleanedBody, history)
    }

    private static func parsePingTimestamp(_ string: String, legacyFormatter: DateFormatter? = nil) -> Date? {
        fractionalISO8601Formatter.date(from: string)
            ?? iso8601Formatter.date(from: string)
            ?? legacyFormatter?.date(from: string)
    }
    
    /// Wraps a string in double quotes if it contains characters that would break YAML parsing.
    /// Escapes any existing double-quotes inside the string.
    private static func yamlQuote(_ value: String) -> String {
        let needsQuoting = value.isEmpty
            || value.contains(":")
            || value.contains("#")
            || value.contains("\"")
            || value.hasPrefix(" ")
            || value.hasSuffix(" ")
            || value.hasPrefix("-")
            || value.hasPrefix("{")
            || value.hasPrefix("[")
        guard needsQuoting else { return value }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
    
    enum ParsingError: Error {
        case missingFrontmatter
        case invalidFormat
    }
    
    // MARK: - Settings Parsing
    
    static func parseSettings(from content: String) throws -> Settings {
        // Use Yams to parse settings YAML
        guard let metadata = try? Yams.load(yaml: content) as? [String: Any] else {
            throw ParsingError.invalidFormat
        }
        let planOrder = metadata["plan_order"] as? [String] ?? []
        let availableTags = metadata["available_tags"] as? [String] ?? []
        let availableStakeholders = metadata["available_stakeholders"] as? [String] ?? []
        let overviewSelectedPlanNames = metadata["overview_selected_plan_names"] as? [String]
        let overviewFocusDate: String?
        if let string = metadata["overview_focus_date"] as? String {
            overviewFocusDate = string
        } else if let date = metadata["overview_focus_date"] as? Date {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyy-MM-dd"
            overviewFocusDate = formatter.string(from: date)
        } else {
            overviewFocusDate = nil
        }
        let overviewFocusNote = metadata["overview_focus_note"] as? String ?? ""
        let overviewFocusTaskIDs = metadata["overview_focus_task_ids"] as? [String] ?? []
        let habits = (metadata["habits"] as? [[String: Any]] ?? []).compactMap { entry -> Habit? in
            guard let name = entry["name"] as? String, !name.isEmpty else { return nil }
            let id = entry["id"] as? String ?? UUID().uuidString
            let dates = (entry["completed_dates"] as? [Any] ?? []).compactMap { value -> String? in
                if let string = value as? String { return string }
                if let date = value as? Date {
                    let formatter = DateFormatter()
                    formatter.calendar = Calendar(identifier: .gregorian)
                    formatter.timeZone = TimeZone(secondsFromGMT: 0)
                    formatter.dateFormat = "yyyy-MM-dd"
                    return formatter.string(from: date)
                }
                return nil
            }
            return Habit(id: id, name: name, completedDates: dates)
        }
        let overviewReminders = (metadata["overview_reminders"] as? [[String: Any]] ?? []).compactMap { entry -> OverviewReminder? in
            guard let title = entry["title"] as? String, !title.isEmpty else { return nil }
            let id = entry["id"] as? String ?? UUID().uuidString
            let dateString: String?
            if let string = entry["date"] as? String, !string.isEmpty {
                dateString = string
            } else if let date = entry["date"] as? Date {
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "yyyy-MM-dd"
                dateString = formatter.string(from: date)
            } else {
                dateString = nil
            }
            let notes = entry["notes"] as? String ?? ""
            return OverviewReminder(id: id, title: title, date: dateString, notes: notes)
        }
        
        return Settings(
            planOrder: planOrder,
            availableTags: availableTags,
            availableStakeholders: availableStakeholders,
            overviewSelectedPlanNames: overviewSelectedPlanNames,
            overviewFocusDate: overviewFocusDate,
            overviewFocusNote: overviewFocusNote,
            overviewFocusTaskIDs: overviewFocusTaskIDs,
            habits: habits,
            overviewReminders: overviewReminders
        )
    }
    
    static func serializeSettings(_ settings: Settings) -> String {
        var yaml = "# TaskTool Settings\n"
        yaml += "plan_order:\n"
        
        for planName in settings.planOrder {
            yaml += "  - \(yamlQuote(planName))\n"
        }
        
        yaml += "available_tags:\n"
        
        for tag in settings.availableTags {
            yaml += "  - \(yamlQuote(tag))\n"
        }

        if !settings.availableStakeholders.isEmpty {
            yaml += "available_stakeholders:\n"
            for person in settings.availableStakeholders {
                yaml += "  - \(yamlQuote(person))\n"
            }
        }

        if let selectedPlanNames = settings.overviewSelectedPlanNames {
            if selectedPlanNames.isEmpty {
                yaml += "overview_selected_plan_names: []\n"
            } else {
                yaml += "overview_selected_plan_names:\n"
                for planName in selectedPlanNames {
                    yaml += "  - \(yamlQuote(planName))\n"
                }
            }
        }

        if let focusDate = settings.overviewFocusDate {
            yaml += "overview_focus_date: \(focusDate)\n"
        }
        if !settings.overviewFocusNote.isEmpty {
            let normalizedNote = settings.overviewFocusNote
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
            if normalizedNote.contains("\n") {
                yaml += "overview_focus_note: |-\n"
                for line in normalizedNote.components(separatedBy: "\n") {
                    yaml += "  \(line)\n"
                }
            } else {
                yaml += "overview_focus_note: \(yamlQuote(normalizedNote))\n"
            }
        }
        if !settings.overviewFocusTaskIDs.isEmpty {
            yaml += "overview_focus_task_ids:\n"
            for taskID in settings.overviewFocusTaskIDs {
                yaml += "  - \(yamlQuote(taskID))\n"
            }
        }
        if !settings.habits.isEmpty {
            yaml += "habits:\n"
            for habit in settings.habits {
                yaml += "  - id: \(yamlQuote(habit.id))\n"
                yaml += "    name: \(yamlQuote(habit.name))\n"
                if habit.completedDates.isEmpty {
                    yaml += "    completed_dates: []\n"
                } else {
                    yaml += "    completed_dates:\n"
                    // Quoted so Yams keeps day keys as strings instead of Date values.
                    for date in habit.completedDates.sorted() {
                        yaml += "      - \"\(date)\"\n"
                    }
                }
            }
        }
        if !settings.overviewReminders.isEmpty {
            yaml += "overview_reminders:\n"
            for reminder in settings.overviewReminders {
                yaml += "  - id: \(yamlQuote(reminder.id))\n"
                yaml += "    title: \(yamlQuote(reminder.title))\n"
                if let date = reminder.date, !date.isEmpty {
                    yaml += "    date: \"\(date)\"\n"
                }
                if !reminder.notes.isEmpty {
                    let normalizedNotes = reminder.notes
                        .replacingOccurrences(of: "\r\n", with: "\n")
                        .replacingOccurrences(of: "\r", with: "\n")
                    if normalizedNotes.contains("\n") {
                        yaml += "    notes: |-\n"
                        for line in normalizedNotes.components(separatedBy: "\n") {
                            yaml += "      \(line)\n"
                        }
                    } else {
                        yaml += "    notes: \(yamlQuote(normalizedNotes))\n"
                    }
                }
            }
        }
        
        return yaml
    }
}
