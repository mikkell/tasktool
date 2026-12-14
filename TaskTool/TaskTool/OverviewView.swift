import SwiftUI
import Combine
import UniformTypeIdentifiers

private enum OverviewCalendar {
    static func calendar() -> Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .current
        return calendar
    }

    static func dayKey(for date: Date) -> String {
        let components = calendar().dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    static func date(fromDayKey key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar().date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

private enum OverviewUrgency: Int {
    case overdue
    case dueToday
    case blocked
    case dueSoon
    case inProgress

    var title: String {
        switch self {
        case .overdue: "Overdue"
        case .dueToday: "Due today"
        case .blocked: "Blocked / waiting"
        case .dueSoon: "Due soon"
        case .inProgress: "In progress"
        }
    }

    var color: Color {
        switch self {
        case .overdue: .red
        case .dueToday: .yellow
        case .blocked: .purple
        case .dueSoon: .blue
        case .inProgress: .green
        }
    }

    /// Legible text variant of `color` for use over the capsule's tinted background.
    var textColor: Color {
        switch self {
        case .overdue: .taskToolDanger
        case .dueToday: .taskToolWarning
        case .blocked: .taskToolBlocked
        case .dueSoon: .taskToolInfo
        case .inProgress: .taskToolSuccess
        }
    }
}

private struct RankedOverviewTask: Identifiable {
    let task: Task
    let priority: TaskPriority?
    let urgency: OverviewUrgency?
    let effectiveDueDate: Date?

    var id: UUID { task.id }
}

struct OverviewView: View {
    @EnvironmentObject private var taskStore: TaskStore
    @State private var currentDate = Date()
    @State private var focusNote = ""
    @State private var selectedFocusTaskIDs = Set<String>()
    @State private var taskToOpen: Task?
    @State private var taskForDueDate: Task?
    @State private var showingError = false
    @State private var errorMessage = ""
    @State private var isOutlookEmailDropTargeted = false
    @State private var newHabitName = ""
    @State private var quickReminderTitle = ""
    @State private var quickReminderHasDate = false
    @State private var quickReminderDate = Date()
    @State private var showingNewReminderSheet = false
    @State private var reminderToEdit: OverviewReminder?
    @State private var followUpTaskTarget: Task?
    @AppStorage("notificationsStalePingDays") private var stalePingDays = 3

    private var todayStart: Date {
        OverviewCalendar.calendar().startOfDay(for: currentDate)
    }

    private var todayKey: String {
        OverviewCalendar.dayKey(for: currentDate)
    }

    private var allPlanNames: Set<String> {
        Set(taskStore.plans.map(\.name))
    }

    private var selectedPlanNames: Set<String> {
        guard let savedNames = taskStore.settings.overviewSelectedPlanNames else {
            return allPlanNames
        }
        return Set(savedNames).intersection(allPlanNames)
    }

    private var filteredBoardTasks: [Task] {
        taskStore.tasks.filter {
            $0.parentBundleID == nil && selectedPlanNames.contains($0.plan)
        }
    }

    private var selectedArchivedTasks: [Task] {
        taskStore.archivedTasks.filter {
            $0.parentBundleID == nil && selectedPlanNames.contains($0.plan)
        }
    }

    private var openTaskCount: Int {
        filteredBoardTasks.filter { !taskStore.isDoneTask($0) }.count
    }

    private var overdueTaskCount: Int {
        filteredBoardTasks.filter { task in
            guard !taskStore.isDoneTask(task), let dueDate = task.dueDate else { return false }
            return OverviewCalendar.calendar().startOfDay(for: dueDate) < todayStart
        }.count
    }

    private var completedTodayCount: Int {
        let calendar = OverviewCalendar.calendar()
        let nextDay = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart
        return completedTasks().filter {
            guard let completedAt = $0.completedAt else { return false }
            return completedAt >= todayStart && completedAt < nextDay
        }.count
    }

    private var completedThisWeekCount: Int {
        guard let week = OverviewCalendar.calendar().dateInterval(of: .weekOfYear, for: currentDate) else {
            return 0
        }
        return completedTasks().filter {
            guard let completedAt = $0.completedAt else { return false }
            return completedAt >= week.start && completedAt < week.end
        }.count
    }

    private static let maxAttentionTasks = 5

    private var rankedTasks: [RankedOverviewTask] {
        let calendar = OverviewCalendar.calendar()
        let lastDueSoonDay = calendar.date(byAdding: .day, value: 7, to: todayStart) ?? todayStart

        return filteredBoardTasks.compactMap { task in
            guard !taskStore.isDoneTask(task) else { return nil }
            let effectiveDueDate = task.dueDate ?? (task.isBundle
                ? taskStore.childTasks(of: task).compactMap(\.dueDate).min()
                : nil)
            let dueDay = effectiveDueDate.map { calendar.startOfDay(for: $0) }
            let hasAttentionPriority = task.priority.map { $0 >= .medium } ?? false
            let isDueForAttention = dueDay.map { $0 <= lastDueSoonDay } ?? false
            guard hasAttentionPriority || isDueForAttention else { return nil }

            let urgency: OverviewUrgency?
            if let dueDay, dueDay < todayStart {
                urgency = .overdue
            } else if dueDay == todayStart {
                urgency = .dueToday
            } else if isBlockedOrWaiting(task.status) {
                urgency = .blocked
            } else if let dueDay, dueDay <= lastDueSoonDay {
                urgency = .dueSoon
            } else if isInProgress(task.status) {
                urgency = .inProgress
            } else {
                urgency = nil
            }

            return RankedOverviewTask(
                task: task,
                priority: task.priority,
                urgency: urgency,
                effectiveDueDate: effectiveDueDate
            )
        }
        .sorted { lhs, rhs in
            let lhsUrgency = lhs.urgency?.rawValue ?? Int.max
            let rhsUrgency = rhs.urgency?.rawValue ?? Int.max
            if lhsUrgency != rhsUrgency {
                return lhsUrgency < rhsUrgency
            }
            if lhs.priority != rhs.priority {
                switch (lhs.priority, rhs.priority) {
                case let (left?, right?):
                    return left > right
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    break
                }
            }
            switch (lhs.effectiveDueDate, rhs.effectiveDueDate) {
            case let (left?, right?) where left != right:
                return left < right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.task.title.localizedCaseInsensitiveCompare(rhs.task.title) == .orderedAscending
            }
        }
    }

    private var focusTaskChoices: [Task] {
        filteredBoardTasks
            .filter { !$0.isBundle && !taskStore.isDoneTask($0) }
            .sorted {
                if $0.plan != $1.plan { return $0.plan < $1.plan }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
    }

    private var selectedFocusTasks: [Task] {
        selectedFocusTaskIDs.compactMap { identifier in
            taskStore.tasks.first(where: { $0.id.uuidString == identifier })
                ?? taskStore.archivedTasks.first(where: { $0.id.uuidString == identifier })
        }
    }

    private var outlookEmailDropTarget: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text("Drop an Outlook email here")
                    .font(.headline)
                Text("TaskTool adds its subject to Inbox; sender and date are saved in the task description.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "envelope.badge")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(
            isOutlookEmailDropTargeted ? Color.accentColor.opacity(0.16) : Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isOutlookEmailDropTargeted ? Color.accentColor : Color.primary.opacity(0.1),
                    style: StrokeStyle(lineWidth: isOutlookEmailDropTargeted ? 2 : 1, dash: [6])
                )
        }
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                outlookEmailDropTarget
                header
                metrics
                dailyFocus
                remindersSection
                habitTracker
                priorityTasks
                agentReviewSection
                waitingOnSection
            }
            .padding(28)
            .frame(maxWidth: 1080, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .background(Color.taskToolBoardBackground)
        .onAppear(perform: refreshDailyFocus)
        .onChange(of: taskStore.canEditStorage) { _, canEdit in
            if canEdit {
                refreshDailyFocus()
            }
        }
        .onDrop(of: outlookEmailDropTypes, isTargeted: $isOutlookEmailDropTargeted) { providers in
            if let fileProvider = providers.first(where: {
                $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            }) {
                _ = fileProvider.loadFileRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { url, error in
                    guard let url else {
                        DispatchQueue.main.async {
                            taskStore.showOutlookEmailDropError(
                                error?.localizedDescription ?? "Outlook didn't provide a readable email file."
                            )
                        }
                        return
                    }

                    do {
                        let file = try FileHandle(forReadingFrom: url)
                        defer { try? file.close() }
                        guard let data = try file.read(upToCount: OutlookEmailMessage.maximumMessageBytes + 1) else {
                            throw OutlookEmailDropError.invalidEmailFile
                        }
                        DispatchQueue.main.async {
                            taskStore.captureOutlookEmail(data: data)
                        }
                    } catch {
                        DispatchQueue.main.async {
                            taskStore.showOutlookEmailDropError(
                                "TaskTool couldn't read Outlook's temporary email file: \(error.localizedDescription)"
                            )
                        }
                    }
                }
                return true
            }

            let emailTypes = outlookEmailDropTypes.dropFirst()
            guard let emailProvider = providers.first(where: { provider in
                emailTypes.contains(where: provider.hasItemConformingToTypeIdentifier)
            }),
            let emailType = emailTypes.first(where: emailProvider.hasItemConformingToTypeIdentifier) else {
                return false
            }
            _ = emailProvider.loadDataRepresentation(forTypeIdentifier: emailType) { data, error in
                DispatchQueue.main.async {
                    if let data {
                        taskStore.captureOutlookEmail(data: data)
                    } else {
                        taskStore.showOutlookEmailDropError(
                            error?.localizedDescription ?? "The dropped email couldn't be read."
                        )
                    }
                }

            }
            return true
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { date in
            let previousDay = todayKey
            currentDate = date
            if previousDay != OverviewCalendar.dayKey(for: date) {
                refreshDailyFocus()
            }
        }

        .task(id: focusNote) {
            do {
                try await _Concurrency.Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }
            guard taskStore.canEditStorage else { return }
            let dateKey = OverviewCalendar.dayKey(for: currentDate)
            let alreadySaved = taskStore.settings.overviewFocusDate == dateKey
                && taskStore.settings.overviewFocusNote == focusNote
                && Set(taskStore.settings.overviewFocusTaskIDs) == selectedFocusTaskIDs
            guard !alreadySaved else { return }
            saveDailyFocus()
        }
        .sheet(item: $taskToOpen) { task in
            if task.isBundle {
                BundleDetailView(bundle: task)
                    .modifier(DeferAutomaticSync())
            } else {
                TaskDetailView(task: task)
                    .modifier(DeferAutomaticSync())
            }
        }
        .sheet(item: $taskForDueDate) { task in
            OverviewDueDateSheet(task: task)
                .modifier(DeferAutomaticSync())
        }
        .sheet(isPresented: $showingNewReminderSheet) {
            OverviewReminderSheet(existing: nil) { reminder in
                saveReminder(reminder)
            }
            .modifier(DeferAutomaticSync())
        }
        .sheet(item: $reminderToEdit) { reminder in
            OverviewReminderSheet(existing: reminder) { updated in
                saveReminder(updated)
            }
            .modifier(DeferAutomaticSync())
        }
        .alert("Overview Error", isPresented: $showingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private var outlookEmailDropTypes: [String] {
        [
            UTType.fileURL.identifier,
            UTType.emailMessage.identifier,
            "com.apple.mail.email",
            "public.rfc822-message"
        ]
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Overview")
                    .font(.largeTitle)
                    .fontWeight(.bold)
                Text(currentDate.formatted(date: .complete, time: .omitted))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Menu {
                ForEach(taskStore.plans.sorted { $0.order < $1.order }) { plan in
                    Toggle(
                        plan.name,
                        isOn: Binding(
                            get: { selectedPlanNames.contains(plan.name) },
                            set: { setPlan(plan.name, selected: $0) }
                        )
                    )
                }
            } label: {
                Label("\(selectedPlanNames.count) of \(taskStore.plans.count) plans", systemImage: "line.3.horizontal.decrease.circle")
            }
            .menuStyle(.borderlessButton)
            .help("Filter Overview by plan")
        }
    }

    private var metrics: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            metricCard(title: "Completed", systemImage: "checkmark.circle.fill") {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(completedTodayCount)")
                        .font(.title2.bold())
                        .contentTransition(.numericText())
                    Text("today")
                        .font(.caption)
                        .foregroundStyle(Color.taskToolSecondaryText)
                    Spacer(minLength: 8)
                    Text("\(completedThisWeekCount)")
                        .font(.title2.bold())
                        .contentTransition(.numericText())
                    Text("this week")
                        .font(.caption)
                        .foregroundStyle(Color.taskToolSecondaryText)
                }
            }

            metricCard(title: "Open tasks", systemImage: "circle.dashed") {
                Text("\(openTaskCount)")
                    .font(.title2.bold())
                    .contentTransition(.numericText())
            }

            metricCard(title: "Overdue", systemImage: "calendar.badge.exclamationmark") {
                Text("\(overdueTaskCount)")
                    .font(.title2.bold())
                    .foregroundStyle(overdueTaskCount > 0 ? Color.taskToolDanger : Color.primary)
                    .contentTransition(.numericText())
            }
        }
    }

    private var dailyFocus: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Today's focus", systemImage: "checkmark.seal")
                    .font(.title2.bold())
                Spacer()
                Menu {
                    if focusTaskChoices.isEmpty {
                        Text("No open tasks in the selected plans")
                    } else {
                        ForEach(focusTaskChoices) { task in
                            Button {
                                toggleFocusTask(task)
                            } label: {
                                Label(
                                    "\(task.title) — \(task.plan)",
                                    systemImage: selectedFocusTaskIDs.contains(task.id.uuidString)
                                        ? "checkmark.circle.fill"
                                        : "circle"
                                )
                            }
                        }
                    }
                } label: {
                    Label("Choose tasks", systemImage: "plus")
                }
                .disabled(focusTaskChoices.isEmpty)
            }

            TextEditor(text: $focusNote)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 68, maxHeight: 110)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1)))
                .accessibilityLabel("Today's focus note")

            if !selectedFocusTasks.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(selectedFocusTasks) { task in
                        HStack(spacing: 8) {
                            Image(systemName: taskStore.archivedTasks.contains(where: { $0.id == task.id })
                                  ? "archivebox"
                                  : "circle")
                                .foregroundStyle(.secondary)
                            Text(task.title)
                                .lineLimit(1)
                            Text(task.plan)
                                .font(.caption)
                                .foregroundStyle(Color.taskToolSecondaryText)
                            Spacer()
                            Button {
                                selectedFocusTaskIDs.remove(task.id.uuidString)
                                saveDailyFocus()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Remove from today's focus")
                        }
                    }
                }
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private var sortedReminders: [OverviewReminder] {
        taskStore.settings.overviewReminders.sorted { lhs, rhs in
            switch (lhs.date, rhs.date) {
            case let (l?, r?) where l != r:
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }
    }

    private var remindersSection: some View {
        let reminders = sortedReminders

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Notes & Reminders", systemImage: "pin.circle")
                    .font(.title2.bold())
                Spacer()
                Button {
                    showingNewReminderSheet = true
                } label: {
                    Label("Add Detailed…", systemImage: "plus")
                }
                .disabled(!taskStore.canEditStorage)
            }

            if reminders.isEmpty {
                Text("Keep track of important milestones, timelines, or recurring reminders here.")
                    .font(.callout)
                    .foregroundStyle(Color.taskToolSecondaryText)
            } else {
                VStack(spacing: 0) {
                    ForEach(reminders) { reminder in
                        reminderRow(reminder)
                        if reminder.id != reminders.last?.id {
                            Divider()
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("Quick milestone, timeline, or note…", text: $quickReminderTitle)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addQuickReminder)
                    .disabled(!taskStore.canEditStorage)

                Toggle("Date", isOn: $quickReminderHasDate)
                    .toggleStyle(.checkbox)
                    .disabled(!taskStore.canEditStorage)

                if quickReminderHasDate {
                    DatePicker("", selection: $quickReminderDate, displayedComponents: .date)
                        .labelsHidden()
                        .disabled(!taskStore.canEditStorage)
                }

                Button("Add", action: addQuickReminder)
                    .disabled(
                        !taskStore.canEditStorage
                            || quickReminderTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private func reminderRow(_ reminder: OverviewReminder) -> some View {
        let targetDate = reminder.date.flatMap { OverviewCalendar.date(fromDayKey: $0) }
        let countdown = targetDate.map { reminderCountdown(for: $0) }

        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: targetDate != nil ? "flag.fill" : "note.text")
                .font(.body)
                .foregroundStyle(countdown?.color ?? Color.accentColor)
                .frame(width: 20)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(reminder.title)
                    .font(.body.weight(.medium))
                if !reminder.notes.isEmpty {
                    Text(reminder.notes)
                        .font(.callout)
                        .foregroundStyle(Color.taskToolSecondaryText)
                        .lineLimit(3)
                }
            }

            Spacer()

            if let targetDate, let countdown {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(countdown.label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(countdown.color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(countdown.color.opacity(0.14), in: Capsule())
                    Text(targetDate.formatted(date: .abbreviated, time: .omitted))
                        .font(.caption2)
                        .foregroundStyle(Color.taskToolSecondaryText)
                }
            }

            HStack(spacing: 8) {
                Button {
                    reminderToEdit = reminder
                } label: {
                    Image(systemName: "pencil")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!taskStore.canEditStorage)
                .help("Edit note / reminder")

                Button {
                    deleteReminder(reminder)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!taskStore.canEditStorage)
                .help("Delete note / reminder")
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 8)
    }

    private func reminderCountdown(for date: Date) -> (label: String, color: Color) {
        let calendar = OverviewCalendar.calendar()
        let targetDay = calendar.startOfDay(for: date)
        let days = calendar.dateComponents([.day], from: todayStart, to: targetDay).day ?? 0
        if days < 0 {
            let ago = -days
            return ("\(ago) day\(ago == 1 ? "" : "s") ago", .taskToolDanger)
        } else if days == 0 {
            return ("Today", .taskToolWarning)
        } else if days == 1 {
            return ("Tomorrow", .taskToolWarning)
        } else if days <= 7 {
            return ("In \(days) days", .taskToolWarning)
        } else if days <= 30 {
            return ("In \(days) days", .taskToolInfo)
        } else {
            return ("In \(days) days", .taskToolSecondaryText)
        }
    }

    private var habitTracker: some View {
        let days = habitDays

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Habits", systemImage: "flame")
                    .font(.title2.bold())
                Spacer()
                Text("Last 7 days")
                    .font(.caption)
                    .foregroundStyle(Color.taskToolSecondaryText)
            }

            if !taskStore.settings.habits.isEmpty {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Spacer()
                        ForEach(days, id: \.key) { day in
                            Text(day.date.formatted(.dateTime.weekday(.narrow)))
                                .font(.caption2)
                                .foregroundStyle(day.key == todayKey ? Color.accentColor : Color.taskToolSecondaryText)
                                .frame(width: 24)
                        }
                        Color.clear.frame(width: 96, height: 1)
                    }
                    .padding(.bottom, 6)

                    ForEach(taskStore.settings.habits) { habit in
                        habitRow(habit, days: days)
                        if habit.id != taskStore.settings.habits.last?.id {
                            Divider()
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("New habit", text: $newHabitName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addHabit)
                Button("Add", action: addHabit)
                    .disabled(newHabitName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private func habitRow(_ habit: Habit, days: [(key: String, date: Date)]) -> some View {
        let completed = Set(habit.completedDates)
        let streak = habitStreak(completed)

        return HStack(spacing: 10) {
            Text(habit.name)
                .lineLimit(1)
            Spacer()
            ForEach(days, id: \.key) { day in
                let isDone = completed.contains(day.key)
                Button {
                    toggleHabit(habit, dayKey: day.key)
                } label: {
                    Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isDone ? Color.taskToolSuccess : Color.secondary.opacity(0.6))
                }
                .buttonStyle(.plain)
                .frame(width: 24)
                .help(day.date.formatted(date: .complete, time: .omitted))
                .accessibilityLabel("\(habit.name), \(day.date.formatted(date: .complete, time: .omitted))")
                .accessibilityValue(isDone ? "Done" : "Not done")
            }
            HStack(spacing: 6) {
                Label("\(streak)", systemImage: "flame.fill")
                    .font(.caption.bold())
                    .foregroundStyle(streak > 0 ? Color.taskToolWarning : Color.taskToolSecondaryText)
                    .help("Current streak in days")
                Button {
                    deleteHabit(habit)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Delete habit")
            }
            .frame(width: 96, alignment: .trailing)
        }
        .padding(.vertical, 8)
    }

    private var priorityTasks: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Needs attention")
                    .font(.title2.bold())
                Spacer()
                Text("Across selected plans")
                    .font(.caption)
                    .foregroundStyle(Color.taskToolSecondaryText)
            }

            let attentionTasks = Array(rankedTasks.prefix(Self.maxAttentionTasks))

            if attentionTasks.isEmpty {
                ContentUnavailableView(
                    "Nothing needs attention",
                    systemImage: "checkmark.circle",
                    description: Text("No open overdue, due-soon, or high/medium priority tasks match this plan filter.")
                )
                .frame(maxWidth: .infinity, minHeight: 150, alignment: .center)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(attentionTasks.enumerated()), id: \.element.id) { index, item in
                        overviewTaskRow(item)
                        if index < attentionTasks.count - 1 {
                            Divider().padding(.leading, 12)
                        }
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var needsReviewTasks: [Task] {
        filteredBoardTasks
            .filter { !taskStore.isDoneTask($0) && $0.agentState == .needsReview }
            .sorted { $0.updated > $1.updated }
    }

    @ViewBuilder
    private var agentReviewSection: some View {
        let items = needsReviewTasks
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Needs Human Review", systemImage: "eye.circle.fill")
                        .font(.title2.bold())
                        .foregroundStyle(Color.taskToolWarning)
                    Spacer()
                    Text("\(items.count) task\(items.count == 1 ? "" : "s") handed off by agents")
                        .font(.caption)
                        .foregroundStyle(Color.taskToolSecondaryText)
                }

                VStack(spacing: 8) {
                    ForEach(items) { task in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(task.title)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                HStack(spacing: 8) {
                                    Text("\(task.plan) · \(task.status)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let assignee = task.assignee, !assignee.isEmpty {
                                        Text("@\(assignee)")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    if let latestNote = task.worklog.sorted(by: { $0.date > $1.date }).first?.note {
                                        Text("— \(latestNote)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            Spacer()
                            Button {
                                var approved = task
                                approved.agentState = nil
                                try? taskStore.updateTask(approved)
                            } label: {
                                Label("Clear Review", systemImage: "checkmark.circle")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!taskStore.canEditStorage)
                        }
                        .padding(12)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Color.taskToolWarning.opacity(0.35), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            taskToOpen = task
                        }
                    }
                }
            }
        }
    }

    private var waitingOnTasks: [Task] {
        let calendar = OverviewCalendar.calendar()
        let cutoff = calendar.date(byAdding: .day, value: -max(1, stalePingDays), to: currentDate) ?? currentDate

        return filteredBoardTasks
            .filter { task in
                guard !taskStore.isDoneTask(task) else { return false }
                let hasWaitingOn = task.waitingOn.map { !$0.isEmpty } ?? false
                let isStalePing = task.lastPingAt.map { $0 <= cutoff } ?? false
                return hasWaitingOn || isStalePing
            }
            .sorted { lhs, rhs in
                // Stalest follow-up first; tasks waiting with no ping yet come before recently pinged ones
                let lhsDate = lhs.lastPingAt ?? lhs.updated
                let rhsDate = rhs.lastPingAt ?? rhs.updated
                if lhsDate != rhsDate { return lhsDate < rhsDate }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }

    private var waitingOnSection: some View {
        let items = waitingOnTasks
        let calendar = OverviewCalendar.calendar()
        let cutoff = calendar.date(byAdding: .day, value: -max(1, stalePingDays), to: currentDate) ?? currentDate

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Waiting On & Follow-Ups", systemImage: "hourglass")
                    .font(.title2.bold())
                Spacer()
                Text("Waiting on someone or \(stalePingDays)+ days since last follow-up")
                    .font(.caption)
                    .foregroundStyle(Color.taskToolSecondaryText)
            }

            if items.isEmpty {
                ContentUnavailableView(
                    "No pending follow-ups",
                    systemImage: "person.2.circle",
                    description: Text("Tasks with a 'Waiting on' person or stale follow-ups appear here.")
                )
                .frame(maxWidth: .infinity, minHeight: 130, alignment: .center)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, task in
                        waitingOnRow(task, staleCutoff: cutoff)
                        if index < items.count - 1 {
                            Divider().padding(.leading, 12)
                        }
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func waitingOnRow(_ task: Task, staleCutoff: Date) -> some View {
        let latest = task.latestFollowUp
        let isStale = latest.map { $0.date <= staleCutoff } ?? false
        let daysSince: Int? = latest.flatMap {
            OverviewCalendar.calendar().dateComponents([.day], from: $0.date, to: currentDate).day
        }

        return HStack(spacing: 12) {
            Button {
                taskToOpen = task
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(task.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Text(task.plan)
                        if let latest {
                            Text("·")
                            Image(systemName: latest.channel?.symbolName ?? "bell.badge")
                                .font(.caption2)
                            if !latest.note.isEmpty {
                                Text(latest.note)
                                    .lineLimit(1)
                            } else {
                                Text("Last ping \(latest.date.formatted(date: .abbreviated, time: .omitted))")
                            }
                        } else {
                            Text("·")
                            Text("No follow-up logged yet")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(Color.taskToolSecondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let waitingOn = task.waitingOn, !waitingOn.isEmpty {
                Label(waitingOn, systemImage: "hourglass")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.indigo)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.indigo.opacity(0.14), in: Capsule())
            }

            if let daysSince {
                let badgeColor: Color = isStale ? .taskToolWarning : .taskToolSecondaryText
                Text(daysSince == 0 ? "Today" : "\(daysSince)d ago")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(badgeColor.opacity(0.12), in: Capsule())
            }

            Button {
                followUpTaskTarget = task
            } label: {
                Label("Follow Up", systemImage: "bell.badge")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!taskStore.canEditStorage)
            .popover(
                isPresented: Binding(
                    get: { followUpTaskTarget?.id == task.id },
                    set: { if !$0 { followUpTaskTarget = nil } }
                ),
                arrowEdge: .trailing
            ) {
                FollowUpLogPopover(
                    defaultPerson: task.waitingOn ?? task.stakeholders.first ?? "",
                    availableStakeholders: taskStore.settings.availableStakeholders
                ) { person, channel, note in
                    do {
                        try taskStore.recordFollowUp(for: task, person: person, channel: channel, note: note)
                    } catch {
                        showError("Couldn't log follow-up for '\(task.title)': \(error.localizedDescription)")
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func metricCard<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.subheadline)
                .foregroundStyle(Color.taskToolSecondaryText)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private func overviewTaskRow(_ item: RankedOverviewTask) -> some View {
        let task = item.task
        let plan = taskStore.plans.first(where: { $0.name == task.plan })
        let effectiveDueDate = item.effectiveDueDate

        return HStack(spacing: 12) {
            Button {
                taskToOpen = task
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(task.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Text(task.plan)
                        if let effectiveDueDate {
                            Text("·")
                            Text(effectiveDueDate, style: .date)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(Color.taskToolSecondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let urgency = item.urgency {
                Text(urgency.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(urgency.textColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(urgency.color.opacity(0.1), in: Capsule())
            }

            if let priority = item.priority {
                let priorityColor = Color.from(string: priority.colorName)
                Label(priority.displayName, systemImage: priority.symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(priorityColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(priorityColor.opacity(0.14), in: Capsule())
            }

            Menu {
                Button("Open task...") {
                    taskToOpen = task
                }
                if !task.isBundle, let doneStatus = plan?.statuses.first(where: { $0.isDoneStatus }) {
                    Button("Mark complete") {
                        updateStatus(task, to: doneStatus.name)
                    }
                    Menu("Change status") {
                        ForEach(plan?.statuses.sorted { $0.order < $1.order } ?? []) { status in
                            Button(status.name) {
                                updateStatus(task, to: status.name)
                            }
                            .disabled(status.name == task.status)
                        }
                    }
                }
                Button("Edit due date...") {
                    taskForDueDate = task
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton)
            .help("Quick actions")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func completedTasks() -> [Task] {
        filteredBoardTasks.filter { taskStore.isDoneTask($0) } + selectedArchivedTasks
    }

    private func isBlockedOrWaiting(_ status: String) -> Bool {
        let normalized = status.lowercased()
        return normalized.contains("blocked") || normalized.contains("waiting")
    }

    private func isInProgress(_ status: String) -> Bool {
        let normalized = status.lowercased()
        return normalized.contains("progress") || normalized.contains("doing")
    }

    private func setPlan(_ planName: String, selected: Bool) {
        var names = selectedPlanNames
        if selected {
            names.insert(planName)
        } else {
            names.remove(planName)
        }
        let savedNames = names == allPlanNames ? nil : names.sorted()
        updateSettings { $0.overviewSelectedPlanNames = savedNames }
    }

    private func refreshDailyFocus() {
        let dateKey = OverviewCalendar.dayKey(for: currentDate)
        guard taskStore.settings.overviewFocusDate == dateKey else {
            focusNote = ""
            selectedFocusTaskIDs = []
            guard taskStore.canEditStorage else { return }
            updateSettings {
                $0.overviewFocusDate = dateKey
                $0.overviewFocusNote = ""
                $0.overviewFocusTaskIDs = []
            }
            return
        }
        focusNote = taskStore.settings.overviewFocusNote
        selectedFocusTaskIDs = Set(taskStore.settings.overviewFocusTaskIDs)
    }

    private func toggleFocusTask(_ task: Task) {
        let taskID = task.id.uuidString
        if selectedFocusTaskIDs.contains(taskID) {
            selectedFocusTaskIDs.remove(taskID)
        } else {
            selectedFocusTaskIDs.insert(taskID)
        }
        saveDailyFocus()
    }

    private func saveDailyFocus() {
        let dateKey = OverviewCalendar.dayKey(for: currentDate)
        updateSettings {
            $0.overviewFocusDate = dateKey
            $0.overviewFocusNote = focusNote
            $0.overviewFocusTaskIDs = selectedFocusTaskIDs.sorted()
        }
    }

    /// Last seven days ending today, oldest first.
    private var habitDays: [(key: String, date: Date)] {
        let calendar = OverviewCalendar.calendar()
        return (0..<7).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { return nil }
            return (OverviewCalendar.dayKey(for: date), date)
        }
    }

    /// Consecutive completed days ending today, or yesterday if today isn't done yet.
    private func habitStreak(_ completed: Set<String>) -> Int {
        let calendar = OverviewCalendar.calendar()
        var day = todayStart
        if !completed.contains(OverviewCalendar.dayKey(for: day)) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = yesterday
        }
        var streak = 0
        while completed.contains(OverviewCalendar.dayKey(for: day)) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return streak
    }

    private func addHabit() {
        let name = newHabitName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard !taskStore.settings.habits.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            showError("A habit named '\(name)' already exists.")
            return
        }
        updateSettings { $0.habits.append(Habit(name: name)) }
        newHabitName = ""
    }

    private func deleteHabit(_ habit: Habit) {
        updateSettings { $0.habits.removeAll { $0.id == habit.id } }
    }

    private func addQuickReminder() {
        let title = quickReminderTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let dateKey = quickReminderHasDate ? OverviewCalendar.dayKey(for: quickReminderDate) : nil
        let reminder = OverviewReminder(title: title, date: dateKey)
        saveReminder(reminder)
        quickReminderTitle = ""
        quickReminderHasDate = false
    }

    private func saveReminder(_ reminder: OverviewReminder) {
        updateSettings { settings in
            if let index = settings.overviewReminders.firstIndex(where: { $0.id == reminder.id }) {
                settings.overviewReminders[index] = reminder
            } else {
                settings.overviewReminders.append(reminder)
            }
        }
    }

    private func deleteReminder(_ reminder: OverviewReminder) {
        updateSettings { settings in
            settings.overviewReminders.removeAll { $0.id == reminder.id }
        }
    }

    private func toggleHabit(_ habit: Habit, dayKey: String) {
        updateSettings { settings in
            guard let index = settings.habits.firstIndex(where: { $0.id == habit.id }) else { return }
            if let dateIndex = settings.habits[index].completedDates.firstIndex(of: dayKey) {
                settings.habits[index].completedDates.remove(at: dateIndex)
            } else {
                settings.habits[index].completedDates.append(dayKey)
                settings.habits[index].completedDates.sort()
            }
        }
    }

    private func updateSettings(_ update: (inout Settings) -> Void) {
        let previousSettings = taskStore.settings
        var updatedSettings = previousSettings
        update(&updatedSettings)
        taskStore.settings = updatedSettings
        do {
            try taskStore.saveSettings()
        } catch {
            taskStore.settings = previousSettings
            showError("Couldn't save Overview settings: \(error.localizedDescription)")
        }
    }

    private func updateStatus(_ task: Task, to status: String) {
        var updatedTask = task
        updatedTask.status = status
        do {
            try taskStore.updateTask(updatedTask)
        } catch {
            showError("Couldn't update '\(task.title)': \(error.localizedDescription)")
        }
    }

    private func showError(_ message: String) {
        errorMessage = message
        showingError = true
    }
}

private struct OverviewDueDateSheet: View {
    let task: Task
    @EnvironmentObject private var taskStore: TaskStore
    @Environment(\.dismiss) private var dismiss
    @State private var hasDueDate: Bool
    @State private var dueDate: Date
    @State private var showingError = false
    @State private var errorMessage = ""

    init(task: Task) {
        self.task = task
        _hasDueDate = State(initialValue: task.dueDate != nil)
        _dueDate = State(initialValue: task.dueDate ?? Date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Due date")
                .font(.title2.bold())

            Toggle("Set a due date", isOn: $hasDueDate)
            if hasDueDate {
                DatePicker("Date", selection: $dueDate, displayedComponents: .date)
            }

            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 360)
        .alert("Couldn't update due date", isPresented: $showingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func save() {
        guard let liveTask = taskStore.tasks.first(where: { $0.id == task.id }) else {
            errorMessage = "This task is no longer available in an active plan."
            showingError = true
            return
        }
        var updatedTask = liveTask
        updatedTask.dueDate = hasDueDate ? dueDate : nil
        do {
            try taskStore.updateTask(updatedTask)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }
}

private struct OverviewReminderSheet: View {
    let existing: OverviewReminder?
    let onSave: (OverviewReminder) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var hasDate: Bool
    @State private var targetDate: Date
    @State private var notes: String

    init(existing: OverviewReminder?, onSave: @escaping (OverviewReminder) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _title = State(initialValue: existing?.title ?? "")
        let parsedDate = existing?.date.flatMap { OverviewCalendar.date(fromDayKey: $0) }
        _hasDate = State(initialValue: parsedDate != nil)
        _targetDate = State(initialValue: parsedDate ?? Date())
        _notes = State(initialValue: existing?.notes ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing == nil ? "New Note / Reminder" : "Edit Note / Reminder")
                .font(.title2.bold())

            VStack(alignment: .leading, spacing: 6) {
                Text("Title")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("e.g. Q3 launch freeze, Design sign-off…", text: $title)
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                Toggle("Target date", isOn: $hasDate)
                Spacer()
                if hasDate {
                    DatePicker("", selection: $targetDate, displayedComponents: .date)
                        .labelsHidden()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Notes")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextEditor(text: $notes)
                    .font(.body)
                    .frame(minHeight: 100)
                    .padding(4)
                    .background(Color(nsColor: .textBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                    )
            }

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedTitle.isEmpty else { return }
                    let reminder = OverviewReminder(
                        id: existing?.id ?? UUID().uuidString,
                        title: trimmedTitle,
                        date: hasDate ? OverviewCalendar.dayKey(for: targetDate) : nil,
                        notes: notes.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                    onSave(reminder)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

