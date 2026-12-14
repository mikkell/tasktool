//
//  Task.swift
//  TaskTool
//
//  Created by Mikkel Lund Lindemark on 22/01/2026.
//

import Foundation

enum TaskPriority: String, Codable, CaseIterable, Hashable, Comparable {
    case low
    case medium
    case high

    var displayName: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }

    var colorName: String {
        switch self {
        case .low: return "gray"
        case .medium: return "orange"
        case .high: return "red"
        }
    }

    var symbolName: String {
        switch self {
        case .low: return "arrow.down"
        case .medium: return "minus"
        case .high: return "exclamationmark"
        }
    }

    private var rank: Int {
        switch self {
        case .low: return 1
        case .medium: return 2
        case .high: return 3
        }
    }

    static func < (lhs: TaskPriority, rhs: TaskPriority) -> Bool {
        lhs.rank < rhs.rank
    }
}

enum TaskRecurrence: String, Codable, CaseIterable, Hashable {
    case daily
    case weekdays
    case weekly
    case biweekly
    case monthly
    case yearly

    var displayName: String {
        switch self {
        case .daily: return "Daily"
        case .weekdays: return "Weekdays"
        case .weekly: return "Weekly"
        case .biweekly: return "Every 2 Weeks"
        case .monthly: return "Monthly"
        case .yearly: return "Yearly"
        }
    }

    /// Computes the next due date after `referenceDate` according to this recurrence cadence.
    func nextDueDate(from referenceDate: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .daily:
            return calendar.date(byAdding: .day, value: 1, to: referenceDate) ?? referenceDate
        case .weekdays:
            // Advance at least 1 day, skipping Saturday (7) and Sunday (1) in Gregorian calendar.
            var candidate = calendar.date(byAdding: .day, value: 1, to: referenceDate) ?? referenceDate
            while calendar.isDateInWeekend(candidate) {
                guard let next = calendar.date(byAdding: .day, value: 1, to: candidate) else { break }
                candidate = next
            }
            return candidate
        case .weekly:
            return calendar.date(byAdding: .day, value: 7, to: referenceDate) ?? referenceDate
        case .biweekly:
            return calendar.date(byAdding: .day, value: 14, to: referenceDate) ?? referenceDate
        case .monthly:
            return calendar.date(byAdding: .month, value: 1, to: referenceDate) ?? referenceDate
        case .yearly:
            return calendar.date(byAdding: .year, value: 1, to: referenceDate) ?? referenceDate
        }
    }
}

enum FollowUpChannel: String, Codable, CaseIterable, Hashable {
    case email
    case teams
    case slack
    case meeting
    case call
    case other

    var displayName: String {
        switch self {
        case .email: return "Email"
        case .teams: return "Teams"
        case .slack: return "Slack"
        case .meeting: return "Meeting"
        case .call: return "Call"
        case .other: return "Other"
        }
    }

    var symbolName: String {
        switch self {
        case .email: return "envelope"
        case .teams: return "bubble.left.and.bubble.right"
        case .slack: return "number"
        case .meeting: return "person.2"
        case .call: return "phone"
        case .other: return "bell.badge"
        }
    }
}

struct FollowUpEntry: Codable, Hashable, Identifiable {
    var date: Date
    var person: String?
    var channel: FollowUpChannel?
    var note: String

    var id: String {
        "\(date.timeIntervalSince1970)|\(person ?? "")|\(channel?.rawValue ?? "")|\(note)"
    }

    init(
        date: Date = Date(),
        person: String? = nil,
        channel: FollowUpChannel? = nil,
        note: String = ""
    ) {
        self.date = date
        let trimmedPerson = person?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.person = (trimmedPerson?.isEmpty == false) ? trimmedPerson : nil
        self.channel = channel
        self.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum AgentState: String, Codable, CaseIterable, Hashable {
    case ready
    case inProgress = "in_progress"
    case needsReview = "needs_review"
    case blocked

    var displayName: String {
        switch self {
        case .ready: return "Ready for Agent"
        case .inProgress: return "Agent Working"
        case .needsReview: return "Needs Human Review"
        case .blocked: return "Blocked"
        }
    }

    var shortLabel: String {
        switch self {
        case .ready: return "Ready"
        case .inProgress: return "Working"
        case .needsReview: return "Needs Review"
        case .blocked: return "Blocked"
        }
    }

    var symbolName: String {
        switch self {
        case .ready: return "sparkles"
        case .inProgress: return "gearshape.2"
        case .needsReview: return "eye.circle"
        case .blocked: return "hand.raised"
        }
    }

    var colorName: String {
        switch self {
        case .ready: return "blue"
        case .inProgress: return "purple"
        case .needsReview: return "orange"
        case .blocked: return "red"
        }
    }
}

struct WorklogEntry: Codable, Hashable, Identifiable {
    var date: Date
    var author: String
    var note: String

    var id: String {
        "\(date.timeIntervalSince1970)|\(author)|\(note)"
    }

    init(date: Date = Date(), author: String, note: String) {
        self.date = date
        let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        self.author = trimmedAuthor.isEmpty ? "unknown" : trimmedAuthor
        self.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct Task: Identifiable, Codable, Hashable {
    let id: UUID
    var title: String
    var plan: String
    var status: String  // Changed from TaskStatus enum to String
    var priority: TaskPriority?
    var recurrence: TaskRecurrence?
    var dueDate: Date?
    var tags: [String]
    var waitingOn: String?
    var stakeholders: [String]
    var assignee: String?
    var agentState: AgentState?
    var blockedBy: [UUID]
    var links: [String]
    var worklog: [WorklogEntry]
    var created: Date
    var updated: Date
    var completedAt: Date?
    var pingHistory: [Date]?
    var followUps: [FollowUpEntry]
    var body: String
    /// IDs of tasks bundled inside this task, when this task acts as a bundle "container" card
    /// created by drag-dropping one task onto another. Empty for ordinary, non-bundle tasks.
    var bundledTaskIDs: [UUID]
    /// The bundle container task's ID, if this task currently lives inside a bundle. Bundled
    /// tasks are hidden from the Kanban board (only their container card is shown) and share
    /// the container's `plan`/`status` — see `TaskStore.bundleTask(_:onto:)`.
    var parentBundleID: UUID?
    /// Manual sort position within this task's plan/status column, lowest first. Defaults to 0
    /// for tasks that haven't been explicitly reordered yet — ties are broken by array order
    /// (stable sort), which for newly created tasks means "most recently added last". Only
    /// tasks within the same plan/status are compared against each other; see
    /// `TaskStore.reorderTask(_:before:)`.
    var order: Int

    /// True when this task is a bundle container (holds one or more other tasks).
    var isBundle: Bool { !bundledTaskIDs.isEmpty }
    var lastPingAt: Date? {
        let dates = (pingHistory ?? []) + followUps.map(\.date)
        return dates.max()
    }
    var latestFollowUp: FollowUpEntry? {
        let legacyEntries = (pingHistory ?? []).map { FollowUpEntry(date: $0) }
        return (followUps + legacyEntries).max(by: { $0.date < $1.date })
    }

    init(
        id: UUID = UUID(),
        title: String,
        plan: String,
        status: String = "todo",  // Default status
        priority: TaskPriority? = nil,
        recurrence: TaskRecurrence? = nil,
        dueDate: Date? = nil,
        tags: [String] = [],
        waitingOn: String? = nil,
        stakeholders: [String] = [],
        assignee: String? = nil,
        agentState: AgentState? = nil,
        blockedBy: [UUID] = [],
        links: [String] = [],
        worklog: [WorklogEntry] = [],
        created: Date = Date(),
        updated: Date = Date(),
        completedAt: Date? = nil,
        pingHistory: [Date]? = nil,
        followUps: [FollowUpEntry] = [],
        body: String = "",
        bundledTaskIDs: [UUID] = [],
        parentBundleID: UUID? = nil,
        order: Int = 0
    ) {
        self.id = id
        self.title = title
        self.plan = plan
        self.status = status
        self.priority = priority
        self.recurrence = recurrence
        self.dueDate = dueDate
        self.tags = tags
        let trimmedWaiting = waitingOn?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.waitingOn = (trimmedWaiting?.isEmpty == false) ? trimmedWaiting : nil
        self.stakeholders = stakeholders
        let trimmedAssignee = assignee?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.assignee = (trimmedAssignee?.isEmpty == false) ? trimmedAssignee : nil
        self.agentState = agentState
        self.blockedBy = blockedBy
        self.links = links
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        self.worklog = worklog
        self.created = created
        self.updated = updated
        self.completedAt = completedAt
        self.pingHistory = pingHistory
        self.followUps = followUps
        self.body = body
        self.bundledTaskIDs = bundledTaskIDs
        self.parentBundleID = parentBundleID
        self.order = order
    }
    
    // Precompiled once and reused across all `fileName` computations — NSRegularExpression
    // compilation is non-trivial and `replacingOccurrences(options: .regularExpression)`
    // would otherwise recompile the pattern on every single call.
    private static let nonSlugCharsRegex = try! NSRegularExpression(pattern: "[^a-z0-9-]")
    private static let repeatedDashesRegex = try! NSRegularExpression(pattern: "-+")

    var fileName: String {
        let lowered = title.lowercased().replacingOccurrences(of: " ", with: "-")

        let noSpecialCharsRange = NSRange(lowered.startIndex..., in: lowered)
        let noSpecialChars = Task.nonSlugCharsRegex.stringByReplacingMatches(
            in: lowered, options: [], range: noSpecialCharsRange, withTemplate: ""
        )

        let collapsedRange = NSRange(noSpecialChars.startIndex..., in: noSpecialChars)
        let collapsed = Task.repeatedDashesRegex.stringByReplacingMatches(
            in: noSpecialChars, options: [], range: collapsedRange, withTemplate: "-"
        )

        let slug = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        // Fall back to a portion of the UUID so the file is never named ".md" (hidden)
        let safeSlug = slug.isEmpty ? id.uuidString.lowercased().prefix(8).description : slug
        return "\(safeSlug).md"
    }
}
