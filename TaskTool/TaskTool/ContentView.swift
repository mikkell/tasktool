//
//  ContentView.swift
//  TaskTool
//
//  Created by Mikkel Lund Lindemark on 22/01/2026.
//

import SwiftUI
import UniformTypeIdentifiers

extension Color {
    static func from(string colorName: String) -> Color {
        switch colorName.lowercased() {
        case "blue": return .blue
        case "green": return .green
        case "red": return .red
        case "orange": return .orange
        case "purple": return .purple
        case "yellow": return .yellow
        case "gray": return .gray
        default: return .blue
        }
    }

    /// Adaptive neutral backdrop behind the Kanban board and Overview dashboard.
    static let taskToolBoardBackground = Color(nsColor: .underPageBackgroundColor)
}

extension Animation {
    /// Lightweight, snappy feedback for momentary interactive states — drag-target
    /// highlights (sidebar rows, Kanban columns) and card hover. Kept short and firmly
    /// damped so it reads as instant response rather than a bouncy flourish.
    static let taskToolQuickFeedback = Animation.spring(response: 0.22, dampingFraction: 0.82)

    /// Layout reflow for task lists — insertion, removal, and reordering when a task
    /// moves between statuses or plans. A longer, more heavily damped spring keeps cards
    /// gliding into place without the noticeable bounce of quick-feedback animations.
    static let taskToolReflow = Animation.spring(response: 0.4, dampingFraction: 0.88, blendDuration: 0.1)
}

/// Markdown text-formatting helpers shared by every plain-text `TextEditor` (task
/// description fields) so Bold/Italic/Strikethrough keyboard shortcuts behave
/// consistently everywhere.
enum MarkdownFormatting {
    /// Wraps the current selection with `prefix`/`suffix` (e.g. `**` for bold), or — if
    /// nothing is selected — inserts the markers at the cursor so the user can type straight
    /// into them. Handles macOS's multi-range (discontiguous) text selection by wrapping each
    /// selected range independently, then leaves the wrapped (inner) text selected so the same
    /// shortcut can be pressed again right away.
    ///
    /// If the selection is already formatted — either because the markers sit immediately
    /// outside it (e.g. cursor inside `**bold**`) or because the selection itself includes
    /// them (e.g. `**bold**` fully selected) — pressing the same shortcut again removes the
    /// markers instead of adding another layer, so the shortcut acts as a toggle.
    static func wrapSelection(
        in text: inout String,
        selection: inout TextSelection?,
        prefix: String,
        suffix: String
    ) {
        let ranges: [Range<String.Index>]
        if let indices = selection?.indices {
            switch indices {
            case .selection(let range):
                ranges = [range]
            case .multiSelection(let rangeSet):
                ranges = Array(rangeSet.ranges)
            @unknown default:
                ranges = [text.endIndex..<text.endIndex]
            }
        } else {
            ranges = [text.endIndex..<text.endIndex]
        }
        guard !ranges.isEmpty else { return }

        enum Action { case add, remove }

        // Precompute the exact span each edit will replace (which, when unwrapping markers
        // that sit just outside the selection, extends beyond the original selected range)
        // along with the replacement text and whether it's adding or removing formatting.
        var edits: [(editRange: Range<String.Index>, replacement: String, action: Action)] = []

        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let selectedText = String(text[range])

            let outerStart = text.index(range.lowerBound, offsetBy: -prefix.count, limitedBy: text.startIndex)
            let outerEnd = text.index(range.upperBound, offsetBy: suffix.count, limitedBy: text.endIndex)
            let hasOuterMarkers = !prefix.isEmpty && !suffix.isEmpty
                && outerStart != nil && outerEnd != nil
                && text[outerStart!..<range.lowerBound] == prefix
                && text[range.upperBound..<outerEnd!] == suffix

            let hasInnerMarkers = !selectedText.isEmpty
                && selectedText.count >= prefix.count + suffix.count
                && selectedText.hasPrefix(prefix)
                && selectedText.hasSuffix(suffix)

            if hasOuterMarkers, let outerStart, let outerEnd {
                edits.append((outerStart..<outerEnd, selectedText, .remove))
            } else if hasInnerMarkers {
                let innerText = String(selectedText.dropFirst(prefix.count).dropLast(suffix.count))
                edits.append((range, innerText, .remove))
            } else {
                edits.append((range, prefix + selectedText + suffix, .add))
            }
        }

        // Build the new string in one left-to-right pass instead of mutating `text` in place —
        // this avoids invalidating the `String.Index` values of ranges we haven't processed yet.
        var result = ""
        var lastEnd = text.startIndex
        var wrappedRanges: [Range<String.Index>] = []

        for edit in edits {
            result += text[lastEnd..<edit.editRange.lowerBound]
            let insertStart = result.endIndex
            result += edit.replacement
            let insertEnd = result.endIndex

            switch edit.action {
            case .add:
                // Keep only the wrapped (inner) text selected, not the markers, so the same
                // shortcut can be pressed again right away to toggle formatting off.
                let contentStart = result.index(insertStart, offsetBy: prefix.count)
                let contentEnd = result.index(insertEnd, offsetBy: -suffix.count)
                wrappedRanges.append(contentStart..<contentEnd)
            case .remove:
                wrappedRanges.append(insertStart..<insertEnd)
            }

            lastEnd = edit.editRange.upperBound
        }
        result += text[lastEnd...]

        text = result

        if wrappedRanges.count == 1, let only = wrappedRanges.first {
            selection = TextSelection(range: only)
        } else {
            selection = TextSelection(ranges: RangeSet(wrappedRanges))
        }
    }
}

/// Hidden buttons wiring ⌘B / ⌘I / ⌘⇧X to Bold/Italic/Strikethrough Markdown formatting for a
/// given `TextEditor`. Gated on `isActive` (typically that editor's own `@FocusState`) so the
/// shortcuts don't hijack other fields — e.g. a Title `TextField` in the same sheet.
private struct MarkdownFormattingShortcuts: View {
    @Binding var text: String
    @Binding var selection: TextSelection?
    let isActive: Bool

    var body: some View {
        Group {
            Button("") {
                MarkdownFormatting.wrapSelection(in: &text, selection: &selection, prefix: "**", suffix: "**")
            }
            .keyboardShortcut("b", modifiers: .command)

            Button("") {
                MarkdownFormatting.wrapSelection(in: &text, selection: &selection, prefix: "*", suffix: "*")
            }
            .keyboardShortcut("i", modifiers: .command)

            Button("") {
                MarkdownFormatting.wrapSelection(in: &text, selection: &selection, prefix: "~~", suffix: "~~")
            }
            .keyboardShortcut("x", modifiers: [.command, .shift])
        }
        .disabled(!isActive)
        .hidden()
    }
}

/// Standardized Cancel / primary-action button pair used at the bottom of every
/// creation and edit sheet in the app. Always trailing-aligned (macOS HIG convention),
/// with the primary action styled as a prominent blue button so the confirming action
/// is unambiguous at a glance. Callers that need a leading element (e.g. a destructive
/// "Delete" button) should place this inside their own `HStack` after a `Spacer()`.
private struct DialogFooterButtons: View {
    let confirmTitle: String
    var confirmDisabled: Bool = false
    var confirmShortcut: KeyboardShortcut = .defaultAction
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        HStack {
            Spacer()

            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)

            Button(confirmTitle, action: onConfirm)
                .keyboardShortcut(confirmShortcut)
                .buttonStyle(.borderedProminent)
                .tint(.blue)
                .disabled(confirmDisabled)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A transient "Undo" toast shown after deleting a plan or task, anchored to a corner of
/// the window (see `ContentView`'s `.overlay`). Auto-dismisses after a few seconds via
/// `TaskStore.pendingUndo`'s own timer; this view just renders whatever is currently pending.
private struct UndoToastView: View {
    let message: String
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message)
                .lineLimit(1)

            Button("Undo", action: onUndo)
                .buttonStyle(.borderedProminent)
                .tint(.blue)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.08)))
        .shadow(radius: 8, y: 2)
    }
}

struct DeferAutomaticSync: ViewModifier {
    @EnvironmentObject private var taskStore: TaskStore
    @State private var editorID = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { taskStore.setAutoSyncEditor(editorID, isOpen: true) }
            .onDisappear { taskStore.setAutoSyncEditor(editorID, isOpen: false) }
    }
}

struct ContentView: View {
    @EnvironmentObject var taskStore: TaskStore
    @State private var showingFolderPicker = false
    @State private var selectedPlan: Plan?
    @State private var showingOverview = true
    @State private var showingNewPlan = false
    @State private var showingNewTask = false
    @State private var showingCommandPalette = false
    @State private var paletteTaskToOpen: Task?
    @State private var paletteNewTaskPlan: Plan?
    @State private var editingPlan: Plan?
    @State private var duplicatingPlan: Plan?
    @State private var planToDelete: Plan?
    @State private var draggingPlanID: UUID?
    @State private var deleteErrorMessage = ""
    @State private var showingDeleteError = false

    var body: some View {
        VStack(spacing: 0) {
        Group {
            if taskStore.storageURL == nil {
                FirstLaunchStorageView(
                    onChooseWithGTDTemplate: {
                        showFolderPicker(applyGTDTemplate: true)
                    },
                    onChooseExistingOrEmpty: {
                        showFolderPicker(applyGTDTemplate: false)
                    }
                )
            } else {
                NavigationSplitView {
                List(selection: Binding(
                    get: { selectedPlan },
                    set: { plan in
                        selectedPlan = plan
                        if plan != nil {
                            showingOverview = false
                        }
                    }
                )) {
                    Section {
                        Button {
                            selectedPlan = nil
                            showingOverview = true
                        } label: {
                            Label("Overview", systemImage: "square.grid.2x2")
                                .foregroundStyle(showingOverview ? Color.accentColor : Color.primary)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(showingOverview ? Color.accentColor.opacity(0.12) : nil)
                    }

                    Section("Plans") {
                        let sortedPlans = taskStore.plans.sorted(by: { $0.order < $1.order })
                        ForEach(Array(sortedPlans.enumerated()), id: \.element.id) { index, plan in
                            PlanSidebarRow(
                                plan: plan,
                                shortcutNumber: index < 9 ? index + 1 : nil,
                                isSelected: selectedPlan?.id == plan.id && !showingOverview,
                                isDraggingPlan: draggingPlanID != nil,
                                isBeingDragged: draggingPlanID == plan.id,
                                canReorder: taskStore.canEditStorage,
                                onSelect: {
                                    selectedPlan = plan
                                    showingOverview = false
                                },
                                onStartPlanDrag: {
                                    draggingPlanID = plan.id
                                },
                                onDrop: { providers in
                                    handleSidebarPlanDrop(providers: providers, targetPlan: plan)
                                }
                            )
                            .contextMenu {
                                Button("Move Up") {
                                    try? taskStore.movePlan(id: plan.id, offset: -1)
                                }
                                .disabled(!taskStore.canEditStorage || index == 0)

                                Button("Move Down") {
                                    try? taskStore.movePlan(id: plan.id, offset: 1)
                                }
                                .disabled(!taskStore.canEditStorage || index == sortedPlans.count - 1)

                                Divider()

                                Button("Edit...") {
                                    editingPlan = plan
                                }
                                .disabled(!taskStore.canEditStorage)

                                Button("Duplicate...") {
                                    duplicatingPlan = plan
                                }
                                .disabled(!taskStore.canEditStorage)
                                
                                Divider()
                                
                                Button("Delete", role: .destructive) {
                                    planToDelete = plan
                                }
                                .disabled(!taskStore.canEditStorage)
                            }
                        }
                        .onMove { from, to in
                            try? taskStore.movePlans(fromOffsets: from, toOffset: to)
                        }
                    }
                    
                    Section {
                        Button(action: { showingNewPlan = true }) {
                            Label("Create Plan", systemImage: "plus.circle.fill")
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)
                        .disabled(!taskStore.canEditStorage)
                    }
                }
                .navigationSplitViewColumnWidth(min: 180, ideal: 200)
                .background(
                    // Hidden buttons wire up ⌘1-⌘9 to jump directly to the plan at that
                    // sidebar position (by current sort order) and ⌘K for the global command palette.
                    Group {
                        ForEach(1...9, id: \.self) { number in
                            Button("") { selectPlan(atShortcutNumber: number) }
                                .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
                                .hidden()
                        }
                        Button("") {
                            withAnimation(.taskToolQuickFeedback) {
                                showingCommandPalette.toggle()
                            }
                        }
                        .keyboardShortcut("k", modifiers: .command)
                        .hidden()
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .automatic) {
                        Button(action: {
                            withAnimation(.taskToolQuickFeedback) {
                                showingCommandPalette = true
                            }
                        }) {
                            Label("Command Palette", systemImage: "command")
                        }
                        .help("Open Command Palette (⌘K)")
                    }
                    ToolbarItem(placement: .automatic) {
                        Menu {
                            Button("Change Storage Location...") {
                                showFolderPicker()
                            }
                            
                            if let url = taskStore.storageURL {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
                                }
                            }
                        } label: {
                            Label("Options", systemImage: "ellipsis.circle")
                        }
                    }
                }
            } detail: {
                if showingOverview {
                    OverviewView()
                } else if let plan = selectedPlan {
                    PlanDetailView(planId: plan.id)
                } else {
                    Text("Select a plan")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.taskToolBoardBackground)
                }
            }
            .sheet(isPresented: $showingNewPlan) {
                NewPlanView()
                    .modifier(DeferAutomaticSync())
            }
            .sheet(item: $paletteNewTaskPlan) { plan in
                NewTaskView(plan: plan)
                    .modifier(DeferAutomaticSync())
            }
            .sheet(item: $paletteTaskToOpen) { task in
                TaskDetailView(task: task)
                    .modifier(DeferAutomaticSync())
            }
            .sheet(item: $editingPlan) { plan in
                EditPlanView(plan: plan)
                    .modifier(DeferAutomaticSync())
            }
            .sheet(item: $duplicatingPlan) { plan in
                DuplicatePlanView(sourcePlan: plan) { createdPlan in
                    selectedPlan = createdPlan
                    showingOverview = false
                }
                .modifier(DeferAutomaticSync())
            }
            .alert("Delete Plan", isPresented: Binding(
                get: { planToDelete != nil },
                set: { if !$0 { planToDelete = nil } }
            )) {
                Button("Cancel", role: .cancel) {
                    planToDelete = nil
                }
                Button("Delete", role: .destructive) {
                    if let plan = planToDelete {
                        do {
                            try taskStore.deletePlanWithUndo(plan)
                            if selectedPlan?.id == plan.id {
                                selectedPlan = nil
                                showingOverview = true
                            }
                        } catch {
                            deleteErrorMessage = "Failed to delete '\(plan.name)': \(error.localizedDescription)"
                            showingDeleteError = true
                        }
                        planToDelete = nil
                    }
                }
            } message: {
                if let plan = planToDelete {
                    Text("Are you sure you want to delete '\(plan.name)'? This will delete all tasks in this plan.")
                }
            }
            .alert("Error", isPresented: $showingDeleteError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(deleteErrorMessage)
            }
            }
        }
        .overlay {
            if showingCommandPalette && taskStore.storageURL != nil {
                CommandPaletteView(
                    activePlan: showingOverview ? nil : selectedPlan,
                    onDismiss: { showingCommandPalette = false },
                    onSelectOverview: {
                        selectedPlan = nil
                        showingOverview = true
                    },
                    onSelectPlan: { plan in
                        selectedPlan = plan
                        showingOverview = false
                    },
                    onOpenTask: { task in
                        if let taskPlan = taskStore.plans.first(where: { $0.name == task.plan }) {
                            selectedPlan = taskPlan
                            showingOverview = false
                        }
                        paletteTaskToOpen = task
                    },
                    onCreatePlan: {
                        showingNewPlan = true
                    },
                    onCreateTask: { plan in
                        selectedPlan = plan
                        showingOverview = false
                        paletteNewTaskPlan = plan
                    }
                )
                .transition(.opacity)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            VStack(alignment: .trailing, spacing: 10) {
                if let notice = taskStore.outlookCaptureNotice {
                    OutlookCaptureNoticeView(notice: notice) {
                        taskStore.dismissOutlookCaptureNotice()
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let pendingUndo = taskStore.pendingUndo {
                    UndoToastView(
                        message: pendingUndo.message,
                        onUndo: {
                            pendingUndo.undo()
                            taskStore.dismissPendingUndo()
                        }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding()
            .animation(.easeInOut(duration: 0.2), value: taskStore.pendingUndo?.id)
            .animation(.easeInOut(duration: 0.2), value: taskStore.outlookCaptureNotice?.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        if taskStore.gitRemoteURL != nil || taskStore.isSyncing {
            GitSyncStatusBar()
        }
        }
    }
    
    private func showFolderPicker(applyGTDTemplate: Bool = false) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = applyGTDTemplate
            ? "Choose a folder where TaskTool will create the Getting Things Done structure"
            : "Choose where to store your tasks and plans"
        panel.prompt = applyGTDTemplate ? "Create Here" : "Choose"
        
        if panel.runModal() == .OK, let url = panel.url {
            taskStore.setStorageLocation(url)
            if applyGTDTemplate {
                do {
                    try taskStore.applyGettingThingsDoneTemplate()
                } catch {
                    deleteErrorMessage = "Failed to create GTD template: \(error.localizedDescription)"
                    showingDeleteError = true
                }
            }
        }
    }
    
    /// Selects the plan at sidebar position `number` (1-based, matching the visible ⌘1-⌘9
    /// badges). No-ops if there aren't that many plans.
    private func selectPlan(atShortcutNumber number: Int) {
        let sortedPlans = taskStore.plans.sorted(by: { $0.order < $1.order })
        guard number >= 1, number <= sortedPlans.count else { return }
        selectedPlan = sortedPlans[number - 1]
        showingOverview = false
    }
    
    private func handleSidebarPlanDrop(providers: [NSItemProvider], targetPlan: Plan) -> Bool {
        guard taskStore.canEditStorage, let provider = providers.first else {
            draggingPlanID = nil
            return false
        }

        provider.loadItem(forTypeIdentifier: "public.text", options: nil) { item, _ in
            let payload: String?
            if let data = item as? Data {
                payload = String(data: data, encoding: .utf8)
            } else if let text = item as? String {
                payload = text
            } else {
                payload = nil
            }
            guard let payload else {
                DispatchQueue.main.async { draggingPlanID = nil }
                return
            }

            if payload.hasPrefix("plan:"),
               let sourcePlanID = UUID(uuidString: String(payload.dropFirst("plan:".count))) {
                DispatchQueue.main.async {
                    draggingPlanID = nil
                    withAnimation(.taskToolQuickFeedback) {
                        try? taskStore.movePlan(fromID: sourcePlanID, toID: targetPlan.id)
                    }
                }
                return
            }

            guard let taskId = UUID(uuidString: payload) else {
                DispatchQueue.main.async { draggingPlanID = nil }
                return
            }

            DispatchQueue.main.async {
                draggingPlanID = nil
                if let taskIndex = taskStore.tasks.firstIndex(where: { $0.id == taskId }) {
                    var task = taskStore.tasks[taskIndex]
                    let originalTask = task
                    
                    // Only update if plan changed
                    if task.plan != targetPlan.name {
                        task.plan = targetPlan.name
                        
                        // Check if the new plan has the task's current status
                        let hasMatchingStatus = targetPlan.statuses.contains { $0.name == task.status }
                        
                        if !hasMatchingStatus {
                            // Map to the first status in the new plan if no match
                            if let firstStatus = targetPlan.statuses.sorted(by: { $0.order < $1.order }).first {
                                task.status = firstStatus.name
                                debugLog("🔄 Task status changed from '\(originalTask.status)' to '\(firstStatus.name)'")
                            }
                        }
                        
                        withAnimation(.taskToolReflow) {
                            do {
                                try taskStore.updateTask(task)
                                debugLog("📦 Task '\(task.title)' moved to plan '\(targetPlan.name)'")
                            } catch {
                                // Revert in-memory state so the UI stays consistent with disk
                                taskStore.tasks[taskIndex] = originalTask
                                debugLog("❌ Failed to move task '\(task.title)': \(error.localizedDescription)")
                            }
                        }
                    }
                }
            }
        }
        
        return true
    }
}

/// Sidebar row for a plan. Supports drag-to-reorder among plans as well as dropping
/// tasks onto it for cross-plan moves.
private struct PlanSidebarRow: View {
    let plan: Plan
    /// 1-9 shortcut number for this plan's position, or nil if beyond the first 9 plans.
    let shortcutNumber: Int?
    let isSelected: Bool
    let isDraggingPlan: Bool
    let isBeingDragged: Bool
    let canReorder: Bool
    let onSelect: () -> Void
    let onStartPlanDrag: () -> Void
    let onDrop: ([NSItemProvider]) -> Bool
    @State private var isTargeted = false

    var body: some View {
        HStack {
            ZStack {
                Circle()
                    .fill(Color.fillForWhiteText(planColor: plan.color))
                    .frame(width: 18, height: 18)
                if let shortcutNumber {
                    Text("\(shortcutNumber)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white)
                }
            }
            Text(plan.name)
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .lineLimit(1)
            Spacer()
            if isTargeted && !isDraggingPlan {
                Image(systemName: "arrow.right.circle.fill")
                    .foregroundColor(Color.from(string: plan.color))
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isTargeted ? Color.from(string: plan.color).opacity(0.14) : Color.clear)
        )
        .overlay(alignment: .top) {
            if isTargeted && isDraggingPlan && !isBeingDragged {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 2)
                    .padding(.horizontal, 4)
            }
        }
        .opacity(isBeingDragged ? 0.5 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .animation(.taskToolQuickFeedback, value: isTargeted)
        .onTapGesture {
            onSelect()
        }
        .onDrag {
            guard canReorder else { return NSItemProvider() }
            onStartPlanDrag()
            return NSItemProvider(object: "plan:\(plan.id.uuidString)" as NSString)
        }
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.12) : nil)
        .onDrop(of: [.text], isTargeted: $isTargeted) { providers in
            onDrop(providers)
        }
    }
}


struct PlanDetailView: View {
    let planId: UUID
    @EnvironmentObject var taskStore: TaskStore
    @State private var showingNewTask = false
    @State private var showingEditStatuses = false
    @State private var showingArchiveConfirmation = false
    @State private var searchText = ""
    @State private var filter = TaskBoardFilter()
    @State private var showingFilterBar = false
    @FocusState private var isSearchFieldFocused: Bool
    @State private var selectedTaskIDs: Set<UUID> = []
    @State private var showingBulkDeleteConfirm = false
    
    var plan: Plan? {
        taskStore.plans.first(where: { $0.id == planId })
    }
    
    var planTasks: [Task] {
        guard let plan = plan else { return [] }
        // Tasks bundled inside another task are hidden here — only the bundle container
        // card is shown on the board; children remain accessible via BundleDetailView.
        return taskStore.tasks.filter { $0.plan == plan.name && $0.parentBundleID == nil }
    }

    /// Tags currently used by tasks in this plan, sorted alphabetically for filter chips.
    private var availablePlanTags: [String] {
        var seen: [String: String] = [:]
        for task in planTasks {
            for tag in task.tags {
                let key = tag.lowercased()
                if seen[key] == nil { seen[key] = tag }
            }
        }
        return seen.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
    
    var filteredPlanTasks: [Task] {
        guard !searchText.isEmpty || filter.isActive else { return planTasks }
        let doneName = doneStatusName
        return planTasks.filter { task in
            filter.matches(
                task,
                searchText: searchText,
                effectiveDueDate: effectiveDueDate(for: task),
                isDone: doneName != nil && task.status == doneName
            )
        }
    }
    
    /// Tasks grouped by status name, computed once per render instead of re-filtering
    /// `filteredPlanTasks` from scratch for every Kanban column. Each group is sorted by the
    /// task's due date (soonest first, bundles use their earliest child's due date), followed by
    /// tasks without a due date in their manual `order`. Ties on due date use manual `order` too.
    var tasksGroupedByStatus: [String: [Task]] {
        Dictionary(grouping: filteredPlanTasks, by: { $0.status })
            .mapValues { group in
                let withDates = group.map { (task: $0, due: effectiveDueDate(for: $0)) }
                return withDates.sorted { lhs, rhs in
                    switch (lhs.due, rhs.due) {
                    case let (left?, right?) where left != right:
                        return left < right
                    case (_?, nil):
                        return true
                    case (nil, _?):
                        return false
                    default:
                        return lhs.task.order < rhs.task.order
                    }
                }.map(\.task)
            }
    }

    private func effectiveDueDate(for task: Task) -> Date? {
        if let dueDate = task.dueDate { return dueDate }
        guard task.isBundle else { return nil }
        return taskStore.childTasks(of: task).compactMap(\.dueDate).min()
    }

    func tasks(for status: Plan.TaskStatus) -> [Task] {
        tasksGroupedByStatus[status.name] ?? []
    }
    
    var doneStatusName: String? {
        plan?.statuses.first(where: { $0.isDoneStatus })?.name
    }
    
    var doneTasks: [Task] {
        guard let doneStatus = doneStatusName else { return [] }
        return planTasks.filter { $0.status == doneStatus }
    }
    
    var selectedTasksList: [Task] {
        planTasks.filter { selectedTaskIDs.contains($0.id) }
    }
    
    var otherPlansForSelection: [Plan] {
        guard let plan = plan else { return [] }
        return taskStore.plans.filter { $0.id != plan.id }
    }
    
    var availablePlanStakeholders: [String] {
        var seen: [String: String] = [:]
        for person in taskStore.settings.availableStakeholders {
            seen[person.lowercased()] = person
        }
        for task in planTasks {
            if let waitingOn = task.waitingOn, !waitingOn.isEmpty {
                seen[waitingOn.lowercased()] = seen[waitingOn.lowercased()] ?? waitingOn
            }
            for person in task.stakeholders where !person.isEmpty {
                seen[person.lowercased()] = seen[person.lowercased()] ?? person
            }
        }
        return seen.values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var body: some View {
        if let plan = plan {
            // `.searchable`/`.searchFocused`/`.toolbar`/`.sheet` are attached to this stable
            // VStack wrapper rather than directly to the GeometryReader below. Chaining them
            // onto a GeometryReader-rooted view is fragile: GeometryReader recomputes its
            // content (and thus re-evaluates those modifiers) on every geometry pass, which is
            // exactly what happens while the search field animates in/out or its text changes
            // — this could intermittently crash or drop the search UI when the field is
            // dismissed or cleared.
            VStack(spacing: 0) {
                if showingFilterBar || filter.isActive {
                    BoardFilterBar(
                        filter: $filter,
                        availableTags: availablePlanTags,
                        availableStakeholders: availablePlanStakeholders,
                        totalCount: planTasks.count,
                        filteredCount: filteredPlanTasks.count
                    )
                    Divider()
                }
                GeometryReader { geo in
                    let columnCount = plan.statuses.count
                    let spacing: CGFloat = 20
                    let paddingTotal: CGFloat = 40  // .padding() = 20pt per side
                    let minColWidth: CGFloat = 280
                    let evenWidth = (geo.size.width - paddingTotal - spacing * CGFloat(max(columnCount - 1, 0))) / CGFloat(max(columnCount, 1))
                    let colWidth = max(minColWidth, evenWidth)

                    // Group once per render instead of re-filtering the full task list for every column.
                    let groupedTasks = tasksGroupedByStatus

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: spacing) {
                            ForEach(plan.statuses.sorted(by: { $0.order < $1.order })) { status in
                                KanbanColumn(
                                    title: status.name,
                                    tasks: groupedTasks[status.name] ?? [],
                                    color: Color.from(string: status.color),
                                    statusName: status.name,
                                    isDoneColumn: status.isDoneStatus,
                                    plan: plan,
                                    selectedTaskIDs: $selectedTaskIDs
                                )
                                .frame(width: colWidth)
                            }
                        }
                        // Note: no `.animation(value:)` here — each KanbanColumn already
                        // animates its own `tasks` array. Adding a second implicit animation at
                        // this level for the same underlying (search-driven) change caused two
                        // overlapping animated insert/remove passes across every column at once,
                        // which combined with a GeometryReader recomputing layout mid-animation
                        // was the likely source of intermittent crashes when clearing search.
                        .padding()
                        .frame(minWidth: geo.size.width)
                    }
                }
            }
            // Adaptive backdrop separates the Kanban columns and task cards from the window.
            .background(Color.taskToolBoardBackground)
            // Forces SwiftUI to treat this as a fresh view instance whenever the selected plan
            // changes, resetting `@State` (search text, multi-select) instead of carrying stale
            // selection/search state over from a previously-viewed plan.
            .id(plan.id)
            .navigationTitle(plan.name)
            .searchable(text: $searchText, placement: .toolbar, prompt: "Search tasks…")
            .searchFocused($isSearchFieldFocused)
            .background(
                // SwiftUI's automatic Cmd-F for `.searchable` can silently fail to fire when the
                // modifier is nested this deep (GeometryReader → NavigationSplitView detail).
                // This hidden button guarantees the shortcut always focuses the search field.
                Button("") { isSearchFieldFocused = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .hidden()
            )
            .toolbar {
                // Bulk-selection actions replace nothing and add no extra row — they live in
                // the same fixed-height toolbar line as the other actions so selecting tasks
                // never pushes the Kanban columns down.
                if !selectedTaskIDs.isEmpty {
                    ToolbarItem(placement: .automatic) {
                        Text("\(selectedTaskIDs.count) selected")
                            .foregroundColor(.secondary)
                            .background(.clear)
                    }
                    ToolbarItem(placement: .automatic) {
                        Menu {
                            ForEach(plan.statuses.sorted(by: { $0.order < $1.order })) { status in
                                Button(status.name) { moveSelectedTasks(toStatus: status.name) }
                            }
                        } label: {
                            Label("Move to Status", systemImage: "arrow.right.square")
                        }
                    }
                    ToolbarItem(placement: .automatic) {
                        Menu {
                            ForEach(otherPlansForSelection) { targetPlan in
                                Button(targetPlan.name) { moveSelectedTasks(toPlan: targetPlan) }
                            }
                        } label: {
                            Label("Move to Plan", systemImage: "folder")
                        }
                        .disabled(otherPlansForSelection.isEmpty)
                    }
                    ToolbarItem(placement: .automatic) {
                        Button(role: .destructive, action: { showingBulkDeleteConfirm = true }) {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    ToolbarItem(placement: .automatic) {
                        Button(action: { selectedTaskIDs.removeAll() }) {
                            Label("Clear Selection", systemImage: "xmark.circle")
                        }
                    }
                }
                ToolbarItem(placement: .automatic) {
                    Button(action: {
                        withAnimation(.taskToolQuickFeedback) {
                            showingFilterBar.toggle()
                        }
                    }) {
                        Label(
                            filter.isActive ? "Filters (\(filter.activeFilterCount))" : "Filter",
                            systemImage: filter.isActive
                                ? "line.3.horizontal.decrease.circle.fill"
                                : "line.3.horizontal.decrease.circle"
                        )
                    }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .help("Toggle board filters (⌘⇧F)")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(action: { showingNewTask = true }) {
                        Label("New Task", systemImage: "plus")
                    }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(!taskStore.canEditStorage)
                }
                ToolbarItem(placement: .automatic) {
                    Button(action: { showingEditStatuses = true }) {
                        Label("Edit Statuses", systemImage: "square.grid.3x1.fill.below.line.grid.1x2")
                    }
                    .disabled(!taskStore.canEditStorage)
                }
                ToolbarItem(placement: .automatic) {
                    Button(action: { showingArchiveConfirmation = true }) {
                        Label("Archive Done", systemImage: "archivebox")
                    }
                    .disabled(doneTasks.isEmpty || !taskStore.canEditStorage)
                }
            }
            .sheet(isPresented: $showingNewTask) {
                NewTaskView(plan: plan)
                    .modifier(DeferAutomaticSync())
            }
            .sheet(isPresented: $showingEditStatuses) {
                EditStatusesView(plan: plan)
                    .modifier(DeferAutomaticSync())
            }
            .sheet(isPresented: $showingArchiveConfirmation) {
                ArchiveTasksSheet(
                    taskCount: doneTasks.count,
                    defaultName: defaultArchiveFolderName,
                    onArchive: { folderName in archiveDoneTasks(subfolder: folderName) }
                )
                .modifier(DeferAutomaticSync())
            }
            .alert("Delete \(selectedTaskIDs.count) Task\(selectedTaskIDs.count == 1 ? "" : "s")?", isPresented: $showingBulkDeleteConfirm) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    bulkDeleteSelectedTasks()
                }
            } message: {
                Text("You can undo this immediately after.")
            }
        } else {
            Text("Plan not found")
                .foregroundColor(.secondary)
        }
    }
    
    /// Today's date formatted for use as the default archive subfolder name, e.g. "2026-09-07".
    private var defaultArchiveFolderName: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
    
    private func archiveDoneTasks(subfolder: String) {
        guard let plan = plan else { return }
        
        do {
            try taskStore.archiveDoneTasks(for: plan, tasks: doneTasks, subfolder: subfolder)
        } catch {
            debugLog("❌ Failed to archive tasks: \(error.localizedDescription)")
        }
    }
    
    private func moveSelectedTasks(toPlan targetPlan: Plan) {
        let tasksToMove = selectedTasksList
        selectedTaskIDs.removeAll()
        withAnimation(.taskToolReflow) {
            do {
                try taskStore.moveTasks(tasksToMove, toPlan: targetPlan)
            } catch {
                debugLog("❌ Failed to move tasks to plan '\(targetPlan.name)': \(error.localizedDescription)")
            }
        }
    }
    
    private func moveSelectedTasks(toStatus statusName: String) {
        let tasksToMove = selectedTasksList
        selectedTaskIDs.removeAll()
        withAnimation(.taskToolReflow) {
            do {
                try taskStore.moveTasks(tasksToMove, toStatus: statusName)
            } catch {
                debugLog("❌ Failed to move tasks to status '\(statusName)': \(error.localizedDescription)")
            }
        }
    }
    
    private func bulkDeleteSelectedTasks() {
        let tasksToDelete = selectedTasksList
        selectedTaskIDs.removeAll()
        do {
            try taskStore.deleteTasksWithUndo(tasksToDelete)
        } catch {
            debugLog("❌ Failed to delete tasks: \(error.localizedDescription)")
        }
    }
}

struct KanbanColumn: View {
    let title: String
    let tasks: [Task]
    let color: Color
    let statusName: String
    let isDoneColumn: Bool
    let plan: Plan
    @Binding var selectedTaskIDs: Set<UUID>
    @State private var selectedTask: Task?
    @State private var selectedBundle: Task?
    @State private var isTargeted = false
    @State private var showingNewTask = false
    /// The task card a drag is currently hovering directly over. Set immediately when the drag
    /// enters the card, and cleared on exit/drop — used only to show the (lighter) "drop here to
    /// reorder" highlight. Bundling itself is a separate, delayed state; see `bundleDropTargetID`.
    @State private var hoveredCardID: UUID?
    /// The task card a drag has hovered continuously over for `bundleActivationDelay` — i.e.
    /// bundling is now "armed" and dropping here will bundle instead of reorder.
    @State private var bundleDropTargetID: UUID?
    /// Pending timers that arm bundling after a sustained hover, keyed by the card being
    /// hovered. Cancelled on hover-exit or drop so a quick pass-over never arms bundling.
    @State private var bundleArmWorkItems: [UUID: DispatchWorkItem] = [:]
    @EnvironmentObject var taskStore: TaskStore

    /// How long a drag must hover continuously over a card before dropping on it bundles the
    /// two tasks together, rather than just reordering the dragged task to that position.
    private static let bundleActivationDelay: TimeInterval = 3.0

    private var statusColorName: String? {
        plan.statuses.first(where: { $0.name == statusName })?.color
    }

    private var headerForegroundColor: Color { .white }

    private var headerBackgroundColor: Color {
        statusColorName.map { Color.fillForWhiteText(planColor: $0) } ?? color
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header with colored background
            HStack {
                Text(title)
                    .font(.headline)
                    .fontWeight(.semibold)
                    .foregroundColor(headerForegroundColor)
                
                Spacer()
                
                Button(action: { showingNewTask = true }) {
                    Image(systemName: "plus")
                        .font(.caption)
                        .foregroundColor(headerForegroundColor)
                        .padding(6)
                        .background(headerForegroundColor.opacity(0.14))
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)
                .help("Add task to \(title)")
                
                Text("\(tasks.count)")
                    .font(.caption)
                    .foregroundColor(headerForegroundColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(headerForegroundColor.opacity(0.14))
                    .cornerRadius(12)
                    .contentTransition(.numericText())
            }
            .padding()
            .background(headerBackgroundColor)
            
            Divider()
            
            // Task list
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(tasks) { task in
                        let bundleSize: Int = task.isBundle ? taskStore.childTasks(of: task).count : 0
                        let earliestChildDueDate: Date? = task.isBundle
                            ? taskStore.childTasks(of: task).compactMap(\.dueDate).min()
                            : nil
                        let isArmedForBundle = bundleDropTargetID == task.id
                        let isReorderTarget = hoveredCardID == task.id && !isArmedForBundle
                        TaskCard(
                            task: task,
                            isDone: isDoneColumn,
                            isSelected: selectedTaskIDs.contains(task.id),
                            hasActiveSelection: !selectedTaskIDs.isEmpty,
                            bundleSize: bundleSize,
                            isBundleDropTarget: isArmedForBundle,
                            isReorderDropTarget: isReorderTarget,
                            earliestChildDueDate: earliestChildDueDate,
                            onToggleSelect: {
                                if selectedTaskIDs.contains(task.id) {
                                    selectedTaskIDs.remove(task.id)
                                } else {
                                    selectedTaskIDs.insert(task.id)
                                }
                            }
                        )
                            .transition(.scale(scale: 0.97).combined(with: .opacity))
                            .onTapGesture {
                                if task.isBundle {
                                    selectedBundle = task
                                } else {
                                    selectedTask = task
                                }
                            }
                            .onDrag {
                                NSItemProvider(object: task.id.uuidString as NSString)
                            }
                            // Dropping one card directly onto another normally reorders the
                            // dragged task to sit right before the target; only a sustained
                            // (bundleActivationDelay-second) hover before dropping "arms"
                            // bundling instead. Dropping in the column's empty space (handled
                            // by the column-level `.onDrop` below) just moves the dragged task
                            // to the end of this status, unchanged.
                            .onDrop(of: [.text], isTargeted: cardHoverBinding(for: task.id)) { providers in
                                handleCardDrop(providers: providers, target: task)
                            }
                    }
                }
                // `tasks` is already Equatable ([Task]); no need to allocate a fresh [UUID] every render.
                .animation(.taskToolReflow, value: tasks)
                .padding()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity)
        .background(isTargeted ? color.opacity(0.15) : Color(nsColor: .controlBackgroundColor))
        .animation(.taskToolQuickFeedback, value: isTargeted)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isTargeted ? color : Color.primary.opacity(0.12), lineWidth: isTargeted ? 3 : 1)
        )
        .onDrop(of: [.text], isTargeted: $isTargeted) { providers in
            handleDrop(providers: providers)
        }
        .sheet(item: $selectedTask) { task in
            TaskDetailView(task: task)
                .modifier(DeferAutomaticSync())
        }
        .sheet(item: $selectedBundle) { bundle in
            BundleDetailView(bundle: bundle)
                .modifier(DeferAutomaticSync())
        }
        .sheet(isPresented: $showingNewTask) {
            NewTaskViewForStatus(plan: plan, statusName: statusName)
                .modifier(DeferAutomaticSync())
        }
    }
    
    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        
        provider.loadItem(forTypeIdentifier: "public.text", options: nil) { item, error in
            guard let data = item as? Data,
                  let taskIdString = String(data: data, encoding: .utf8),
                  let taskId = UUID(uuidString: taskIdString) else {
                return
            }
            
            DispatchQueue.main.async {
                guard let taskIndex = taskStore.tasks.firstIndex(where: { $0.id == taskId }) else { return }
                var task = taskStore.tasks[taskIndex]
                let originalTask = task

                // The `order` value that lands the task at the end of this column, ignoring
                // its own current entry (so a task already sitting last here computes back to
                // its own order and correctly counts as a no-op below).
                let endOrder = (taskStore.tasks
                    .filter { $0.plan == plan.name && $0.status == statusName && $0.parentBundleID == nil && $0.id != taskId }
                    .map(\.order)
                    .max() ?? -1) + 1

                // Dropping into the column's empty space always moves the task to the end of
                // this status — whether it's arriving from a different column/plan, or was
                // already here and is simply being dragged down to reorder it to the bottom
                // (previously a no-op, since only a status *change* triggered an update).
                guard task.status != statusName || task.order != endOrder else { return }

                task.status = statusName
                task.order = endOrder
                withAnimation(.taskToolReflow) {
                    do {
                        try taskStore.updateTask(task)
                    } catch {
                        // Revert in-memory state so the UI stays consistent with disk
                        taskStore.tasks[taskIndex] = originalTask
                        debugLog("❌ Failed to update status for '\(task.title)': \(error.localizedDescription)")
                    }
                }
            }
        }
        
        return true
    }
    
    /// Binding used by each card's `.onDrop(isTargeted:)` to track raw hover state. Setting it
    /// to `true` records the immediate hover (for the lighter "reorder here" highlight) and
    /// schedules a delayed timer that arms bundling after `bundleActivationDelay` seconds of
    /// continuous hover; setting it to `false` (hover exited) cancels that timer so a quick
    /// pass-over never arms bundling.
    private func cardHoverBinding(for taskID: UUID) -> Binding<Bool> {
        Binding(
            get: { hoveredCardID == taskID },
            set: { isTargeted in
                if isTargeted {
                    hoveredCardID = taskID
                    scheduleBundleArm(for: taskID)
                } else {
                    if hoveredCardID == taskID { hoveredCardID = nil }
                    cancelBundleArm(for: taskID)
                }
            }
        )
    }

    /// Schedules bundling to "arm" for `taskID` after `bundleActivationDelay` seconds of
    /// continuous hover. Replaces (cancels) any timer already pending for this card.
    private func scheduleBundleArm(for taskID: UUID) {
        bundleArmWorkItems[taskID]?.cancel()
        let workItem = DispatchWorkItem {
            bundleDropTargetID = taskID
        }
        bundleArmWorkItems[taskID] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.bundleActivationDelay, execute: workItem)
    }

    /// Cancels any pending bundle-arm timer for `taskID` and clears its armed state if set.
    private func cancelBundleArm(for taskID: UUID) {
        bundleArmWorkItems[taskID]?.cancel()
        bundleArmWorkItems[taskID] = nil
        if bundleDropTargetID == taskID {
            bundleDropTargetID = nil
        }
    }

    /// Handles a drop landing directly on `target`'s card. If bundling had already "armed" for
    /// this card (a sustained `bundleActivationDelay`-second hover elapsed before the drop),
    /// bundles the dragged task with `target` (see `TaskStore.bundleTask`). Otherwise — a quick
    /// drop before that timer fired — reorders the dragged task to sit right before `target`
    /// instead (see `TaskStore.reorderTask(_:before:)`).
    private func handleCardDrop(providers: [NSItemProvider], target: Task) -> Bool {
        let wasArmedForBundle = bundleDropTargetID == target.id
        hoveredCardID = nil
        cancelBundleArm(for: target.id)
        guard let provider = providers.first else { return false }

        provider.loadItem(forTypeIdentifier: "public.text", options: nil) { item, error in
            guard let data = item as? Data,
                  let taskIdString = String(data: data, encoding: .utf8),
                  let taskId = UUID(uuidString: taskIdString),
                  taskId != target.id else {
                return
            }

            DispatchQueue.main.async {
                guard let draggedTask = taskStore.tasks.first(where: { $0.id == taskId }) else { return }
                withAnimation(.taskToolReflow) {
                    do {
                        if wasArmedForBundle {
                            try taskStore.bundleTask(draggedTask, onto: target)
                        } else {
                            try taskStore.reorderTask(draggedTask, before: target)
                        }
                    } catch {
                        let action = wasArmedForBundle ? "bundle" : "reorder"
                        debugLog("❌ Failed to \(action) '\(draggedTask.title)' onto '\(target.title)': \(error.localizedDescription)")
                    }
                }
            }
        }

        return true
    }
}

struct TaskCard: View {
    let task: Task
    var isDone: Bool = false
    var isSelected: Bool = false
    var hasActiveSelection: Bool = false
    /// Number of tasks contained in this card, when it's a bundle container. 0 for ordinary tasks.
    var bundleSize: Int = 0
    /// True once another task has been dragged over this card continuously long enough for
    /// bundling to "arm" — dropping now bundles the two tasks together (shows a "+" badge).
    var isBundleDropTarget: Bool = false
    /// True while another task is hovering over this card but bundling hasn't armed yet —
    /// dropping now would reorder the dragged task to sit just before this one.
    var isReorderDropTarget: Bool = false
    /// Earliest due date among this card's bundled child tasks, when it's a bundle
    /// container. `nil` for ordinary tasks (which use `task.dueDate` directly).
    var earliestChildDueDate: Date? = nil
    var onToggleSelect: (() -> Void)? = nil
    @State private var isHovered = false

    private enum DueUrgency { case overdue, today, tomorrow, upcoming }

    /// The due date to display/evaluate for this card: the task's own due date, or —
    /// for bundle containers, which aren't directly assigned a due date — the earliest
    /// due date among its bundled children.
    private var effectiveDueDate: Date? {
        task.dueDate ?? (task.isBundle ? earliestChildDueDate : nil)
    }

    // Matches markdown image references, e.g. "![alt](attachments/photo.png)", so the
    // card can count them and show an icon/count instead of raw markdown.
    private static let imageMarkdownRegex = try? NSRegularExpression(
        pattern: #"!\[[^\]]*\]\([^\)]+\)"#
    )

    /// Number of images embedded in the task's body (markdown image references).
    private var imageCount: Int {
        guard let regex = Self.imageMarkdownRegex else { return 0 }
        let range = NSRange(task.body.startIndex..., in: task.body)
        return regex.numberOfMatches(in: task.body, range: range)
    }

    private struct CardSubtask {
        let title: String
        let isCompleted: Bool
    }

    /// Subtask checklist lines (`- [ ] ...` / `- [x] ...`) parsed out of the task body,
    /// so the card can render them as checkboxes instead of raw markdown.
    private var subtaskItems: [CardSubtask] {
        task.body
            .components(separatedBy: .newlines)
            .compactMap { line -> CardSubtask? in
                if line.hasPrefix("- [ ] ") {
                    return CardSubtask(title: String(line.dropFirst(6)), isCompleted: false)
                } else if line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") {
                    return CardSubtask(title: String(line.dropFirst(6)), isCompleted: true)
                }
                return nil
            }
    }

    private var dueUrgency: DueUrgency {
        guard let dueDate = effectiveDueDate else { return .upcoming }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let taskDay = calendar.startOfDay(for: dueDate)
        let days = calendar.dateComponents([.day], from: today, to: taskDay).day ?? 0
        if days < 0  { return .overdue }
        if days == 0 { return .today }
        if days == 1 { return .tomorrow }
        return .upcoming
    }

    private var cardBackground: Color {
        if isDone {
            return Color.green.opacity(isHovered ? 0.20 : 0.12)
        }
        switch dueUrgency {
        case .overdue:          return Color.red.opacity(isHovered ? 0.20 : 0.12)
        case .today, .tomorrow: return Color.yellow.opacity(isHovered ? 0.28 : 0.18)
        case .upcoming:         return isHovered
                                    ? Color.accentColor.opacity(0.08)
                                    : Color(nsColor: .textBackgroundColor)
        }
    }

    private var dueDateColor: Color {
        if isDone { return .taskToolSuccess }
        switch dueUrgency {
        case .overdue:          return .taskToolDanger
        case .today, .tomorrow: return .taskToolWarning
        case .upcoming:         return .taskToolSecondaryText
        }
    }

    private var dueDateIcon: String {
        switch dueUrgency {
        case .overdue:  return "calendar.badge.exclamationmark"
        case .today:    return "calendar.badge.clock"
        case .tomorrow: return "calendar"
        case .upcoming: return "calendar"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                Text("#\(task.id.uuidString.prefix(8))")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.taskToolSecondaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15))
                    .cornerRadius(4)

                if let priority = task.priority {
                    HStack(spacing: 3) {
                        Image(systemName: priority.symbolName)
                            .font(.system(size: 9, weight: .bold))
                        Text(priority.displayName)
                            .font(.caption2)
                            .fontWeight(.semibold)
                    }
                    .foregroundColor(Color.from(string: priority.colorName))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.from(string: priority.colorName).opacity(0.15))
                    .cornerRadius(4)
                }

                if let recurrence = task.recurrence {
                    HStack(spacing: 3) {
                        Image(systemName: "repeat")
                            .font(.system(size: 9, weight: .semibold))
                        Text(recurrence.displayName)
                            .font(.caption2)
                    }
                    .foregroundColor(.purple)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.purple.opacity(0.12))
                    .cornerRadius(4)
                }

                Spacer()

                if isSelected || hasActiveSelection || isHovered {
                    Button(action: { onToggleSelect?() }) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18))
                            .foregroundColor(isSelected ? Color.accentColor : Color.secondary.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                    .help(isSelected ? "Deselect task" : "Select task")
                }
            }

            Text(task.title)
                .font(.headline)

            if task.isBundle {
                HStack(spacing: 4) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.caption)
                    Text("\(bundleSize) task\(bundleSize == 1 ? "" : "s") bundled")
                        .font(.caption)
                        .fontWeight(.medium)
                }
                .foregroundColor(.accentColor)
            }

            if !subtaskItems.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(subtaskItems.prefix(3).enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .top, spacing: 4) {
                            Image(systemName: item.isCompleted ? "checkmark.square.fill" : "square")
                                .font(.caption)
                                .foregroundColor(item.isCompleted ? .accentColor : .taskToolSecondaryText)
                            Text(item.title)
                                .font(.caption)
                                .foregroundColor(item.isCompleted ? .taskToolSecondaryText : .primary)
                                .strikethrough(item.isCompleted, color: .taskToolSecondaryText)
                                .lineLimit(1)
                        }
                    }
                    if subtaskItems.count > 3 {
                        Text("+\(subtaskItems.count - 3) more")
                            .font(.caption2)
                            .foregroundColor(.taskToolSecondaryText)
                    }
                }
            }

            if imageCount > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "photo.fill")
                        .font(.caption)
                    if imageCount > 1 {
                        Text("\(imageCount)")
                            .font(.caption)
                    }
                }
                .foregroundColor(.taskToolSecondaryText)
            }

            if !task.tags.isEmpty {
                HStack {
                    ForEach(task.tags, id: \.self) { tag in
                        Text(tag)
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.2))
                            .cornerRadius(4)
                    }
                }
            }

            if let dueDate = effectiveDueDate {
                HStack {
                    Image(systemName: dueDateIcon)
                        .font(.caption)
                    Text(dueDate, style: .date)
                        .font(.caption)
                    // Clarify the badge isn't the bundle's own date when it's inherited
                    // from a child task's due date.
                    if task.isBundle && task.dueDate == nil {
                        Text("(earliest)")
                            .font(.caption2)
                            .foregroundColor(.taskToolSecondaryText)
                    }
                }
                .foregroundColor(dueDateColor)
            }

            if task.agentState != nil || (task.assignee != nil && !(task.assignee?.isEmpty ?? true)) {
                HStack(spacing: 4) {
                    if let state = task.agentState {
                        HStack(spacing: 3) {
                            Image(systemName: state.symbolName)
                                .font(.caption2)
                            Text(state.displayName)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Color.from(string: state.colorName))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.from(string: state.colorName).opacity(0.14), in: Capsule())
                    }
                    if let assignee = task.assignee, !assignee.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: "person.fill")
                                .font(.system(size: 9))
                            Text(assignee)
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                }
            }

            if let waitingOn = task.waitingOn, !waitingOn.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "hourglass")
                        .font(.caption2)
                    Text("Waiting on: \(waitingOn)")
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.indigo)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.indigo.opacity(0.12), in: Capsule())
            }

            if let latest = task.latestFollowUp {
                HStack(spacing: 4) {
                    Image(systemName: latest.channel?.symbolName ?? "bell.badge")
                        .font(.caption2)
                    if let person = latest.person, !person.isEmpty {
                        Text("\(person) · \(latest.date.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption2)
                            .lineLimit(1)
                    } else {
                        Text("Ping: \(latest.date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption2)
                    }
                }
                .foregroundColor(.taskToolSecondaryText)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isBundleDropTarget ? Color.accentColor.opacity(0.15) : (isReorderDropTarget ? Color.accentColor.opacity(0.06) : cardBackground))
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(
                    isBundleDropTarget ? Color.accentColor : (isReorderDropTarget ? Color.accentColor.opacity(0.5) : (isSelected ? Color.accentColor : Color.primary.opacity(0.12))),
                    lineWidth: isBundleDropTarget ? 3 : (isReorderDropTarget ? 2 : (isSelected ? 2 : 1))
                )
        )
        // Faint offset rectangles behind the card give a "stack of cards" look for bundles.
        .background(
            Group {
                if task.isBundle {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(cardBackground)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12), lineWidth: 1))
                        .offset(x: 6, y: 6)
                        .opacity(0.6)
                }
            }
        )
        // A dragged card hovering directly over this one is about to bundle with it — show a
        // "+" badge so the outcome of dropping is obvious.
        .overlay(alignment: .center) {
            if isBundleDropTarget {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(.white, Color.accentColor)
                    .shadow(color: .black.opacity(0.25), radius: 3)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        // Before bundling arms, a dragged card hovering here would just reorder to this spot —
        // a subtle top indicator line instead of the "+" badge makes that outcome clear too.
        .overlay(alignment: .top) {
            if isReorderDropTarget {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(height: 3)
                    .cornerRadius(1.5)
                    .padding(.horizontal, 6)
                    .transition(.opacity)
            }
        }
        // Growing real top padding (not just a cosmetic offset) actually pushes this card —
        // and everything below it in the column — down within the list, opening a visible gap
        // right above it so it's obvious that's where the dragged card will land if dropped now.
        .padding(.top, isReorderDropTarget ? 14 : 0)
        .contentShape(Rectangle())
        .shadow(color: Color.black.opacity(isHovered ? 0.12 : 0.04), radius: isHovered ? 6 : 2, y: isHovered ? 3 : 1)
        .animation(.taskToolQuickFeedback, value: isBundleDropTarget)
        .animation(.taskToolQuickFeedback, value: isReorderDropTarget)
        .onHover { hovering in
            withAnimation(.taskToolQuickFeedback) {
                isHovered = hovering
            }
        }
    }
}

/// Sheet shown when tapping a bundle container card. Lists the tasks bundled inside it, letting
/// the user rename the bundle, open a child task individually, or un-bundle a task (which
/// dissolves the whole bundle if only one task would remain — see `TaskStore.removeTaskFromBundle`).
struct BundleDetailView: View {
    let bundle: Task
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var taskStore: TaskStore
    @State private var title: String = ""
    @State private var selectedChildTask: Task?
    @FocusState private var isTitleFocused: Bool

    /// Re-resolve the bundle from the live store so removals/renames reflect immediately.
    private var liveBundle: Task {
        taskStore.tasks.first(where: { $0.id == bundle.id }) ?? bundle
    }

    private var children: [Task] {
        taskStore.childTasks(of: liveBundle)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                TextField("Bundle title", text: $title)
                    .font(.title2)
                    .fontWeight(.semibold)
                    .textFieldStyle(.plain)
                    .focused($isTitleFocused)
                    .onSubmit { saveTitle() }
                    .onChange(of: isTitleFocused) { _, focused in
                        if !focused { saveTitle() }
                    }

                Spacer()

                Button(action: { dismiss() }) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close")
            }

            Text("\(children.count) task\(children.count == 1 ? "" : "s") bundled together")
                .font(.caption)
                .foregroundColor(.taskToolSecondaryText)

            Divider()

            if children.isEmpty {
                Text("No tasks in this bundle.")
                    .foregroundColor(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(children) { child in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(child.title)
                                        .font(.body)
                                    if !child.tags.isEmpty {
                                        Text(child.tags.joined(separator: ", "))
                                            .font(.caption2)
                                            .foregroundColor(.taskToolSecondaryText)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { selectedChildTask = child }

                                Spacer()

                                BundleChildDueDateControl(child: child)

                                Button(action: { removeFromBundle(child) }) {
                                    Image(systemName: "minus.circle")
                                        .font(.caption)
                                }
                                .buttonStyle(.plain)
                                .foregroundColor(.red)
                                .help("Remove from Bundle")
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.05))
                            .cornerRadius(6)
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 420, height: 380)
        .onAppear { title = bundle.title }
        .sheet(item: $selectedChildTask) { child in
            TaskDetailView(task: child)
                .modifier(DeferAutomaticSync())
        }
    }

    private func saveTitle() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != liveBundle.title else { return }
        var updated = liveBundle
        updated.title = trimmed
        do {
            try taskStore.updateTask(updated)
        } catch {
            debugLog("❌ Failed to rename bundle: \(error.localizedDescription)")
        }
    }

    private func removeFromBundle(_ child: Task) {
        do {
            try taskStore.removeTaskFromBundle(child)
            // If the bundle dissolved (only 1 task remained), close the now-gone container sheet.
            if taskStore.tasks.first(where: { $0.id == bundle.id }) == nil {
                dismiss()
            }
        } catch {
            debugLog("❌ Failed to remove task from bundle: \(error.localizedDescription)")
        }
    }
}

/// Compact due-date badge/control shown on each bundled task's row in `BundleDetailView`,
/// letting the user set or clear that task's due date without opening its full details.
private struct BundleChildDueDateControl: View {
    let child: Task
    @EnvironmentObject var taskStore: TaskStore
    @State private var showingPicker = false
    @State private var pickerDate: Date = Date()

    /// Re-resolve the child from the live store so edits from elsewhere (e.g. its own
    /// detail sheet) are reflected immediately.
    private var liveChild: Task {
        taskStore.tasks.first(where: { $0.id == child.id }) ?? child
    }

    var body: some View {
        Button(action: {
            pickerDate = liveChild.dueDate ?? Date()
            showingPicker = true
        }) {
            HStack(spacing: 4) {
                Image(systemName: liveChild.dueDate == nil ? "calendar.badge.plus" : "calendar")
                    .font(.caption)
                if let dueDate = liveChild.dueDate {
                    Text(dueDate, style: .date)
                        .font(.caption2)
                }
            }
            .foregroundColor(liveChild.dueDate == nil ? .taskToolSecondaryText : .accentColor)
        }
        .buttonStyle(.plain)
        .help(liveChild.dueDate == nil ? "Set Due Date" : "Change Due Date")
        .popover(isPresented: $showingPicker) {
            VStack(alignment: .leading, spacing: 12) {
                DatePicker("Due Date", selection: $pickerDate, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .onChange(of: pickerDate) { _, newValue in
                        setDueDate(newValue)
                    }

                if liveChild.dueDate != nil {
                    Button("Clear Due Date", role: .destructive) {
                        setDueDate(nil)
                        showingPicker = false
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                }
            }
            .padding()
        }
    }

    private func setDueDate(_ date: Date?) {
        var updated = liveChild
        updated.dueDate = date
        do {
            try taskStore.updateTask(updated)
        } catch {
            debugLog("❌ Failed to update bundled task's due date: \(error.localizedDescription)")
        }
    }
}

/// Sheet shown when archiving completed tasks, prompting for a subfolder name (inside the
/// plan's `Archived/` folder) so a batch of tasks done together (e.g. in a given week) can be
/// reviewed as a group later. Defaults to the current date.
private struct ArchiveTasksSheet: View {
    let taskCount: Int
    let defaultName: String
    let onArchive: (String) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var folderName: String = ""
    @FocusState private var isFocused: Bool

    private var trimmedName: String {
        folderName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Archive \(taskCount) Completed Task\(taskCount == 1 ? "" : "s")")
                .font(.title2)
                .fontWeight(.semibold)

            Text("Tasks will be moved into a subfolder inside 'Archived', so you can find everything archived together later.")
                .font(.subheadline)
                .foregroundColor(.secondary)

            VStack(alignment: .leading, spacing: 4) {
                Text("Folder Name")
                    .font(.caption)
                    .foregroundColor(.taskToolSecondaryText)
                TextField("Folder name", text: $folderName)
                    .textFieldStyle(.roundedBorder)
                    .focused($isFocused)
                    .submitLabel(.done)
                    .onSubmit { archive() }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Archive") { archive() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 380)
        .onAppear {
            folderName = defaultName
            isFocused = true
        }
    }

    private func archive() {
        guard !trimmedName.isEmpty else { return }
        onArchive(trimmedName)
        dismiss()
    }
}

struct FirstLaunchStorageView: View {
    let onChooseWithGTDTemplate: () -> Void
    let onChooseExistingOrEmpty: () -> Void

    private let gtdPlans = TaskStore.gettingThingsDoneTemplatePlans()

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 10) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 54))
                    .foregroundStyle(Color.accentColor)

                Text("Welcome to TaskTool")
                    .font(.largeTitle.bold())

                Text("Choose a folder for your tasks and plans. Would you like to start with a Getting Things Done (GTD) folder structure?")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 480)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color.accentColor)
                    Text("Getting Things Done (GTD) Template")
                        .font(.headline)
                    Spacer()
                    Text("\(gtdPlans.count) plans")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("Creates a ready-to-use GTD folder hierarchy with tailored columns and context tags:")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(gtdPlans) { plan in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Color.from(string: plan.color))
                                .frame(width: 8, height: 8)
                            Text(plan.name)
                                .font(.subheadline.weight(.medium))
                                .frame(width: 118, alignment: .leading)
                            Text(plan.statuses.sorted(by: { $0.order < $1.order }).map(\.name).joined(separator: " → "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.top, 2)

                HStack(spacing: 6) {
                    Text("Tags:")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(TaskStore.gettingThingsDoneTemplateTags.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.top, 2)
            }
            .padding(16)
            .frame(maxWidth: 500, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.2), lineWidth: 1)
            )

            HStack(spacing: 12) {
                Button("Choose Empty or Existing Folder") {
                    onChooseExistingOrEmpty()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Button("Create with GTD Template") {
                    onChooseWithGTDTemplate()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct NewPlanView: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var taskStore: TaskStore
    @State private var name = ""
    @State private var description = ""
    @State private var color = "blue"
    @State private var templatePlanID: UUID? = nil
    @State private var showError = false
    @State private var errorMessage = ""

    private var sortedPlans: [Plan] {
        taskStore.plans.sorted(by: { $0.order < $1.order })
    }

    private var templatePlan: Plan? {
        guard let templatePlanID else { return nil }
        return taskStore.plans.first(where: { $0.id == templatePlanID })
    }
    
    var body: some View {
        VStack(spacing: 20) {
            Text("New Plan")
                .font(.title)
            
            Form {
                TextField("Plan Name", text: $name)
                TextField("Description", text: $description)
                Picker("Color", selection: $color) {
                    Text("Blue").tag("blue")
                    Text("Green").tag("green")
                    Text("Red").tag("red")
                    Text("Orange").tag("orange")
                    Text("Purple").tag("purple")
                }
                if !sortedPlans.isEmpty {
                    Picker("Copy settings from", selection: $templatePlanID) {
                        Text("None (Default Columns)").tag(UUID?.none)
                        ForEach(sortedPlans) { plan in
                            Text(plan.name).tag(UUID?.some(plan.id))
                        }
                    }
                    .onChange(of: templatePlanID) { _, newID in
                        guard let newID,
                              let source = taskStore.plans.first(where: { $0.id == newID }) else { return }
                        color = source.color
                        if description.isEmpty {
                            description = source.description
                        }
                    }
                }
            }
            .padding()

            if let source = templatePlan {
                PlanStatusPreviewStrip(statuses: source.statuses)
            }
            
            if showError {
                Text(errorMessage)
                    .foregroundColor(.taskToolDanger)
                    .font(.caption)
            }
            
            DialogFooterButtons(
                confirmTitle: "Create",
                confirmDisabled: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                onCancel: { dismiss() },
                onConfirm: {
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if taskStore.plans.contains(where: { $0.name.lowercased() == trimmedName.lowercased() }) {
                        errorMessage = "A plan named '\(trimmedName)' already exists"
                        showError = true
                        return
                    }
                    do {
                        if let source = templatePlan {
                            try taskStore.duplicatePlan(
                                source,
                                newName: trimmedName,
                                description: description,
                                color: color
                            )
                        } else {
                            let plan = Plan(name: trimmedName, color: color, description: description)
                            try taskStore.createPlan(plan)
                        }
                        dismiss()
                    } catch {
                        errorMessage = "Failed to create plan: \(error.localizedDescription)"
                        showError = true
                    }
                }
            )
        }
        .padding()
        .frame(width: 440)
    }
}

struct DuplicatePlanView: View {
    let sourcePlan: Plan
    var onCreated: ((Plan) -> Void)? = nil
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var taskStore: TaskStore
    @State private var name = ""
    @State private var description: String
    @State private var color: String
    @State private var showError = false
    @State private var errorMessage = ""

    init(sourcePlan: Plan, onCreated: ((Plan) -> Void)? = nil) {
        self.sourcePlan = sourcePlan
        self.onCreated = onCreated
        _description = State(initialValue: sourcePlan.description)
        _color = State(initialValue: sourcePlan.color)
    }

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 4) {
                Text("Duplicate Plan")
                    .font(.title)
                Text("Copies settings and columns from '\(sourcePlan.name)' without tasks.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Form {
                TextField("Plan Name", text: $name)
                TextField("Description", text: $description)
                Picker("Color", selection: $color) {
                    Text("Blue").tag("blue")
                    Text("Green").tag("green")
                    Text("Red").tag("red")
                    Text("Orange").tag("orange")
                    Text("Purple").tag("purple")
                }
            }
            .padding(.horizontal)

            PlanStatusPreviewStrip(statuses: sourcePlan.statuses)

            if showError {
                Text(errorMessage)
                    .foregroundColor(.taskToolDanger)
                    .font(.caption)
            }

            DialogFooterButtons(
                confirmTitle: "Duplicate",
                confirmDisabled: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                onCancel: { dismiss() },
                onConfirm: {
                    do {
                        let created = try taskStore.duplicatePlan(
                            sourcePlan,
                            newName: name,
                            description: description,
                            color: color
                        )
                        onCreated?(created)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                        showError = true
                    }
                }
            )
        }
        .padding()
        .frame(width: 440)
        .onAppear {
            if name.isEmpty {
                name = taskStore.suggestedDuplicatePlanName(for: sourcePlan.name)
            }
        }
    }
}

private struct PlanStatusPreviewStrip: View {
    let statuses: [Plan.TaskStatus]

    private var sortedStatuses: [Plan.TaskStatus] {
        statuses.sorted(by: { $0.order < $1.order })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Columns to copy (\(sortedStatuses.count))")
                .font(.caption)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(sortedStatuses) { status in
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.from(string: status.color))
                                .frame(width: 7, height: 7)
                            Text(status.name)
                                .font(.caption)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.12))
                        .cornerRadius(6)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
    }
}

struct NewTaskView: View {
    let plan: Plan
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var taskStore: TaskStore
    @State private var title = ""
    @State private var taskBody = ""
    @State private var taskBodySelection: TextSelection?
    @State private var selectedStatus: String
    @State private var tags: [String] = []
    @State private var priority: TaskPriority? = nil
    @State private var recurrence: TaskRecurrence? = nil
    @State private var dueDate: Date?
    @State private var hasDueDate = false
    @State private var showError = false
    @State private var errorMessage = ""
    @FocusState private var descriptionFocused: Bool

    private var sortedStatuses: [Plan.TaskStatus] {
        plan.statuses.sorted(by: { $0.order < $1.order })
    }

    init(plan: Plan, initialStatus: String? = nil) {
        self.plan = plan
        let defaultStatus = plan.statuses.sorted(by: { $0.order < $1.order }).first?.name ?? "To Do"
        _selectedStatus = State(initialValue: initialStatus ?? defaultStatus)
    }
    
    var body: some View {
        VStack(spacing: 20) {
            Text("New Task")
                .font(.title)

            Grid(horizontalSpacing: 16, verticalSpacing: 20) {
                GridRow(alignment: .firstTextBaseline) {
                    Text("Task Title")
                        .gridColumnAlignment(.trailing)
                        .foregroundStyle(.secondary)
                    TextField("", text: $title)
                        .autocorrectionDisabled(false)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow(alignment: .top) {
                    Text("Description")
                        .gridColumnAlignment(.trailing)
                        .foregroundStyle(.secondary)
                        .padding(.top, 3)
                    TextEditor(text: $taskBody, selection: $taskBodySelection)
                        .frame(height: 160)
                        .focused($descriptionFocused)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(descriptionFocused ? Color.accentColor : Color.primary.opacity(0.2),
                                        lineWidth: descriptionFocused ? 2 : 1)
                        )
                        .background(
                            MarkdownFormattingShortcuts(text: $taskBody, selection: $taskBodySelection, isActive: descriptionFocused)
                        )
                }

                if !sortedStatuses.isEmpty {
                    GridRow(alignment: .firstTextBaseline) {
                        Text("Status")
                            .gridColumnAlignment(.trailing)
                            .foregroundStyle(.secondary)
                        if sortedStatuses.count <= 4 {
                            Picker("Status", selection: $selectedStatus) {
                                ForEach(sortedStatuses) { status in
                                    Text(status.name).tag(status.name)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        } else {
                            Picker("Status", selection: $selectedStatus) {
                                ForEach(sortedStatuses) { status in
                                    Text(status.name).tag(status.name)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }

                GridRow(alignment: .firstTextBaseline) {
                    Text("").gridColumnAlignment(.trailing)
                    Toggle("Due Date", isOn: $hasDueDate)
                        .toggleStyle(.checkbox)
                        .onChange(of: hasDueDate) { _, newValue in
                            if newValue && dueDate == nil {
                                dueDate = Date()
                            } else if !newValue {
                                dueDate = nil
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if hasDueDate {
                    GridRow(alignment: .firstTextBaseline) {
                        Text("").gridColumnAlignment(.trailing)
                        DatePicker("", selection: Binding($dueDate, default: Date()), displayedComponents: .date)
                            .labelsHidden()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                GridRow(alignment: .firstTextBaseline) {
                    Text("Priority")
                        .gridColumnAlignment(.trailing)
                        .foregroundStyle(.secondary)
                    Picker("Priority", selection: $priority) {
                        Text("None").tag(TaskPriority?.none)
                        ForEach(TaskPriority.allCases, id: \.self) { level in
                            Text(level.displayName).tag(TaskPriority?.some(level))
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                GridRow(alignment: .firstTextBaseline) {
                    Text("Repeat")
                        .gridColumnAlignment(.trailing)
                        .foregroundStyle(.secondary)
                    Picker("Repeat", selection: $recurrence) {
                        Text("Never").tag(TaskRecurrence?.none)
                        ForEach(TaskRecurrence.allCases, id: \.self) { cadence in
                            Text(cadence.displayName).tag(TaskRecurrence?.some(cadence))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GridRow(alignment: .firstTextBaseline) {
                    Text("Tags")
                        .gridColumnAlignment(.trailing)
                        .foregroundStyle(.secondary)
                    TagInputView(tags: $tags)
                }
            }
            .padding(24)

            if showError {
                Text(errorMessage)
                    .foregroundColor(.taskToolDanger)
                    .font(.caption)
            }

            DialogFooterButtons(
                confirmTitle: "Create",
                confirmDisabled: title.isEmpty,
                confirmShortcut: KeyboardShortcut(.return, modifiers: .command),
                onCancel: { dismiss() },
                onConfirm: {
                    let task = Task(
                        title: title,
                        plan: plan.name,
                        status: selectedStatus,
                        priority: priority,
                        recurrence: recurrence,
                        dueDate: hasDueDate ? dueDate : nil,
                        tags: tags,
                        body: taskBody
                    )
                    do {
                        try taskStore.createTask(task)
                        dismiss()
                    } catch {
                        errorMessage = "Failed to create task: \(error.localizedDescription)"
                        showError = true
                    }
                }
            )
        }
        .padding()
        .frame(width: 640)
    }
}

struct NewTaskViewForStatus: View {
    let plan: Plan
    let statusName: String

    var body: some View {
        NewTaskView(plan: plan, initialStatus: statusName)
    }
}

extension Binding {
    init(_ source: Binding<Value?>, default defaultValue: Value) {
        self.init(
            get: { source.wrappedValue ?? defaultValue },
            set: { source.wrappedValue = $0 }
        )
    }
}

/// Extracts markdown image references from a body string and displays them
/// as async image previews. Also provides a field to paste new image URLs.
private struct TaskImagesSection: View {
    @Binding var bodyText: String
    /// The plan's on-disk folder, used to resolve relative attachment paths (e.g.
    /// "attachments/photo.png") produced by dropping/pasting a local image onto the task.
    let planFolder: URL?
    /// The plan name, used to import dropped/pasted/browsed images via `TaskStore`.
    let planName: String
    let onChanged: () -> Void
    let onError: (String) -> Void
    @EnvironmentObject var taskStore: TaskStore
    @State private var imageURL = ""
    @State private var isAddingImage = false
    @State private var isDropTargeted = false
    // Buttons don't automatically become (or stay) first responder on macOS the way text
    // fields do, so without an explicit focus grab here, ⌘V has no focused view to route
    // to and silently does nothing even though `onPasteCommand` is attached below.
    @FocusState private var isPasteBoxFocused: Bool

    // Captures the link target for any markdown image, whether it's a remote URL
    // (https://...) or a relative path to a locally-imported attachment.
    private static let imageRegex = try? NSRegularExpression(
        pattern: #"!\[([^\]]*)\]\(([^\)]+)\)"#
    )

    private static let imageFileExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "bmp", "tiff", "tif"
    ]

    // Preferred order to request pasted image data in: prefer compact formats over
    // raw TIFF (which is what NSPasteboard commonly offers first for clipboard images).
    private static let pasteImageTypes: [(type: UTType, ext: String)] = [
        (.png, "png"), (.jpeg, "jpg"), (.gif, "gif"), (.tiff, "tiff")
    ]

    private var imageURLs: [(alt: String, url: URL)] {
        guard let regex = Self.imageRegex else { return [] }
        let range = NSRange(bodyText.startIndex..., in: bodyText)
        return regex.matches(in: bodyText, range: range).compactMap { match in
            guard let altRange = Range(match.range(at: 1), in: bodyText),
                  let pathRange = Range(match.range(at: 2), in: bodyText) else { return nil }
            let rawPath = String(bodyText[pathRange])
            guard let url = Self.resolvedURL(for: rawPath, planFolder: planFolder) else { return nil }
            return (alt: String(bodyText[altRange]), url: url)
        }
    }

    /// Resolves a markdown image target to a loadable URL. Remote links (with a scheme,
    /// e.g. "https://...") are used as-is; anything else is treated as a path relative
    /// to the plan folder, matching how `importAttachment` stores dropped images.
    private static func resolvedURL(for rawPath: String, planFolder: URL?) -> URL? {
        if let url = URL(string: rawPath), url.scheme != nil {
            return url
        }
        return planFolder?.appendingPathComponent(rawPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Images")
                    .font(.headline)
                Spacer()
                Button(action: { isAddingImage.toggle() }) {
                    Label("Add Image", systemImage: "photo.badge.plus")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundColor(.accentColor)
            }

            if isAddingImage {
                // Drag-and-drop, paste (⌘V), and click-to-browse are all scoped to this
                // box — they only become active once the user explicitly opens it, so
                // the rest of the task window never intercepts drops or clipboard pastes.
                Button(action: browseForImage) {
                    VStack(spacing: 6) {
                        Image(systemName: "photo.badge.plus")
                            .font(.title2)
                        Text("Click to browse, drag & drop, or paste (⌘V) an image")
                            .font(.caption)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(isDropTargeted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.3),
                                style: StrokeStyle(lineWidth: 1.5, dash: [6])
                            )
                    )
                }
                .buttonStyle(.plain)
                .animation(.taskToolQuickFeedback, value: isDropTargeted)
                .focusable()
                .focused($isPasteBoxFocused)
                .dropDestination(for: URL.self) { urls, _ in
                    handleImageDrop(urls)
                } isTargeted: { targeted in
                    isDropTargeted = targeted
                }
                .onPasteCommand(of: [.fileURL, .png, .jpeg, .gif, .tiff, .image]) { providers in
                    handlePastedImages(providers)
                }
                // Buttons don't automatically pick up keyboard focus when they appear, so
                // ⌘V would otherwise have nothing focused to route to. Grabbing focus here
                // (once, right as the box opens) makes the box immediately paste-ready.
                .onAppear { isPasteBoxFocused = true }

                HStack {
                    TextField("or paste an image URL: https://example.com/image.png", text: $imageURL)
                        .textFieldStyle(.roundedBorder)
                    Button("Add") {
                        let trimmed = imageURL.trimmingCharacters(in: .whitespaces)
                        guard !trimmed.isEmpty, URL(string: trimmed) != nil else { return }
                        if bodyText.isEmpty {
                            bodyText = "![image](\(trimmed))"
                        } else {
                            bodyText += "\n![image](\(trimmed))"
                        }
                        onChanged()
                        imageURL = ""
                        isAddingImage = false
                    }
                    .disabled(imageURL.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            if !imageURLs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(imageURLs, id: \.url) { item in
                            ImageThumbnail(url: item.url, alt: item.alt)
                        }
                    }
                }
            } else if !isAddingImage {
                Text("No images — click \"Add Image\" to browse, drop, or paste one")
                    .font(.caption)
                    .foregroundColor(.taskToolSecondaryText)
            }
        }
    }

    /// Imports any dropped/pasted/browsed image files into the plan's `attachments`
    /// folder and appends a markdown image reference for each to the task description.
    /// Returns whether any image was accepted, for use as the drop-destination result.
    @discardableResult
    private func handleImageDrop(_ urls: [URL]) -> Bool {
        let imageURLs = urls.filter { Self.imageFileExtensions.contains($0.pathExtension.lowercased()) }
        guard !imageURLs.isEmpty else { return false }

        for url in imageURLs {
            do {
                let relativePath = try taskStore.importAttachment(from: url, planName: planName)
                let line = "![\(url.deletingPathExtension().lastPathComponent)](\(relativePath))"
                bodyText = bodyText.isEmpty ? line : bodyText + "\n" + line
            } catch {
                onError("Failed to attach image: \(error.localizedDescription)")
            }
        }
        onChanged()
        isAddingImage = false
        return true
    }

    /// Handles ⌘V while the drop-zone box is open: image files copied in Finder come
    /// through as a file URL (imported like a drop); images copied from a browser,
    /// Preview, or a screenshot come through as raw image data with no source file, so
    /// they're written directly into the plan's attachments folder under a generated name.
    private func handlePastedImages(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { handleImageDrop([url]) }
                }
                continue
            }

            guard let match = Self.pasteImageTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0.type.identifier) }) else {
                continue
            }
            provider.loadDataRepresentation(forTypeIdentifier: match.type.identifier) { data, _ in
                guard let data else { return }
                DispatchQueue.main.async { importPastedImageData(data, fileExtension: match.ext) }
            }
        }
    }

    private func importPastedImageData(_ data: Data, fileExtension: String) {
        let fileName = "pasted-image-\(UUID().uuidString.prefix(8)).\(fileExtension)"
        do {
            let relativePath = try taskStore.importAttachment(data: data, suggestedFileName: fileName, planName: planName)
            let line = "![Pasted image](\(relativePath))"
            bodyText = bodyText.isEmpty ? line : bodyText + "\n" + line
            onChanged()
            isAddingImage = false
        } catch {
            onError("Failed to attach image: \(error.localizedDescription)")
        }
    }

    /// Opens a standard file picker scoped to image files, for explicitly selecting an
    /// attachment from the filesystem instead of dragging or pasting one.
    private func browseForImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "Choose an image to attach to this task"
        panel.prompt = "Attach"

        if panel.runModal() == .OK {
            handleImageDrop(panel.urls)
        }
    }
}

/// Renders a single image thumbnail. Remote URLs load via `AsyncImage` (backed by
/// `URLSession`); local attachment files use `NSImage(contentsOf:)` directly, since
/// `URLSession` — and therefore `AsyncImage` — doesn't support the `file://` scheme.
/// Clicking the thumbnail opens the image at full size in its own standalone window
/// (not a `.sheet`) — a sheet presented from here would be nested inside the task
/// detail sheet that's already showing and get visually clamped to its bounds.
private struct ImageThumbnail: View {
    let url: URL
    let alt: String
    @State private var localImage: NSImage?
    @State private var localLoadFailed = false

    var body: some View {
        Group {
            if url.isFileURL {
                if let localImage {
                    Image(nsImage: localImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 120, height: 90)
                        .clipped()
                        .cornerRadius(6)
                        .contentShape(Rectangle())
                        .onTapGesture { ImagePreviewWindowController.show(nsImage: localImage, url: url, alt: alt) }
                        .help("Click to view full size")
                        .contextMenu {
                            Button("Copy Image") { copyImageToClipboard(localImage) }
                        }
                } else if localLoadFailed {
                    failurePlaceholder
                } else {
                    ProgressView()
                        .frame(width: 120, height: 90)
                        .background(Color.secondary.opacity(0.1))
                        .cornerRadius(6)
                        .task { loadLocalImage() }
                }
            } else {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let img):
                        img.resizable()
                            .scaledToFill()
                            .frame(width: 120, height: 90)
                            .clipped()
                            .cornerRadius(6)
                            .contentShape(Rectangle())
                            .onTapGesture { ImagePreviewWindowController.show(nsImage: nil, url: url, alt: alt) }
                            .help("Click to view full size")
                            .contextMenu {
                                Button("Copy Image") { fetchAndCopyRemoteImageToClipboard(url: url) }
                            }
                    case .failure:
                        failurePlaceholder
                    default:
                        ProgressView()
                            .frame(width: 120, height: 90)
                            .background(Color.secondary.opacity(0.1))
                            .cornerRadius(6)
                    }
                }
            }
        }
    }

    private var failurePlaceholder: some View {
        VStack(spacing: 4) {
            Image(systemName: "photo.badge.exclamationmark")
                .foregroundColor(.secondary)
            Text(alt.isEmpty ? "Image" : alt)
                .font(.caption2)
                .foregroundColor(.taskToolSecondaryText)
        }
        .frame(width: 120, height: 90)
        .background(Color.secondary.opacity(0.1))
        .cornerRadius(6)
    }

    private func loadLocalImage() {
        // Loading from disk is cheap enough for thumbnail-sized images that a background
        // hop isn't required, but dispatching keeps the main thread free during the read.
        DispatchQueue.global(qos: .userInitiated).async {
            let image = NSImage(contentsOf: url)
            DispatchQueue.main.async {
                if let image {
                    localImage = image
                } else {
                    localLoadFailed = true
                }
            }
        }
    }
}

/// Writes an image to the general pasteboard. Shared by `ImageThumbnail` and
/// `FullSizeImageContent` so "Copy Image" behaves the same from the thumbnail grid
/// and the full-size preview window.
private func copyImageToClipboard(_ image: NSImage) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.writeObjects([image])
}

/// Fetches a remote image's bytes and writes the result to the general pasteboard.
private func fetchAndCopyRemoteImageToClipboard(url: URL) {
    URLSession.shared.dataTask(with: url) { data, _, _ in
        guard let data, let image = NSImage(data: data) else { return }
        DispatchQueue.main.async {
            copyImageToClipboard(image)
        }
    }.resume()
}

/// Manages a standalone `NSWindow` that shows a single attached image at full size.
/// Deliberately a plain AppKit window rather than a SwiftUI `.sheet`: presenting a
/// sheet from `ImageThumbnail` would nest it inside the task detail sheet it's shown
/// from, visually clamping the image preview to that sheet's bounds instead of letting
/// it size itself to the image (or the screen, for very large images).
@MainActor
private final class ImagePreviewWindowController: NSObject, NSWindowDelegate {
    /// Keeps controllers (and thus their windows) alive while open; `NSWindow` itself
    /// doesn't retain its delegate, so without this the controller — and the window's
    /// close handling — would be deallocated immediately after `show` returns.
    private static var openControllers: [ImagePreviewWindowController] = []
    private var window: NSWindow?

    static func show(nsImage: NSImage?, url: URL, alt: String) {
        let controller = ImagePreviewWindowController()
        controller.open(nsImage: nsImage, url: url, alt: alt)
        openControllers.append(controller)
    }

    private func open(nsImage: NSImage?, url: URL, alt: String) {
        let content = FullSizeImageContent(url: url, alt: alt, localImage: nsImage)
        let hosting = NSHostingController(rootView: content)
        // By default, `NSHostingController` auto-resizes its window to fit the SwiftUI
        // view's ideal/intrinsic size as soon as it's assigned as `contentViewController`,
        // which overrides the explicit size computed below and is why the window always
        // snapped down to a small size regardless of the image's real dimensions.
        hosting.sizingOptions = []

        let screenSize = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
        let maxSize = CGSize(width: screenSize.width * 0.85, height: screenSize.height * 0.85)
        // Use the bitmap's actual pixel dimensions rather than `nsImage.size` (which is
        // a point size derived from any embedded DPI metadata). Pasted/screenshot images
        // are often tagged at a high DPI, making `.size` much smaller than their real
        // resolution and causing the window to open far tinier than the image's true
        // "original size". Sizing the window from pixel dimensions (1 point per pixel)
        // matches how apps like Preview open images by default.
        var size = Self.pixelSize(of: nsImage) ?? CGSize(width: 900, height: 650)
        if size.width > maxSize.width || size.height > maxSize.height {
            let scale = min(maxSize.width / size.width, maxSize.height / size.height)
            size = CGSize(width: size.width * scale, height: size.height * scale)
        }
        size.width = max(size.width, 320)
        size.height = max(size.height, 240)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = alt.isEmpty ? "Image" : alt
        window.contentViewController = hosting
        // Re-assert the computed size in case assigning the content view controller
        // nudged the frame; `setContentSize` resizes around the window's current
        // top-left, so re-center afterwards.
        window.setContentSize(size)
        window.center()
        // The window would otherwise be deallocated as soon as it closes, before this
        // controller's `windowWillClose` delegate callback has a chance to remove it
        // from `openControllers`.
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    func windowWillClose(_ notification: Notification) {
        Self.openControllers.removeAll { $0 === self }
    }

    /// Returns the image's true pixel dimensions (from its bitmap representation),
    /// as opposed to `NSImage.size`, which is a point size that can be skewed by
    /// embedded DPI metadata on screenshots/pasted images.
    private static func pixelSize(of image: NSImage?) -> CGSize? {
        guard let rep = image?.representations.first else { return nil }
        let width = rep.pixelsWide
        let height = rep.pixelsHigh
        guard width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }
}

/// Content shown inside the standalone image-preview window. Reuses the same
/// local-vs-remote loading logic as `ImageThumbnail`, just without the fixed
/// thumbnail-sized frame.
private struct FullSizeImageContent: View {
    let url: URL
    let alt: String
    /// Already-loaded local image, if any, to avoid a second disk read for file:// URLs.
    let localImage: NSImage?

    var body: some View {
        Group {
            if let localImage {
                Image(nsImage: localImage)
                    .resizable()
                    .scaledToFit()
                    .contextMenu {
                        Button("Copy Image") { copyImageToClipboard(localImage) }
                    }
            } else if url.isFileURL {
                // Shouldn't normally happen (the thumbnail already loaded it before this
                // window can open), but handle it defensively just in case.
                AsyncLocalImage(url: url)
            } else {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let img):
                        img.resizable().scaledToFit()
                            .contextMenu {
                                Button("Copy Image") { fetchAndCopyRemoteImageToClipboard(url: url) }
                            }
                    case .failure:
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.system(size: 48))
                            .foregroundColor(.secondary)
                    default:
                        ProgressView()
                    }
                }
            }
        }
        .frame(minWidth: 320, minHeight: 240)
    }
}

/// Fallback loader for local file:// images inside `FullSizeImageContent` when no
/// already-loaded `NSImage` was passed in.
private struct AsyncLocalImage: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .contextMenu {
                        Button("Copy Image") { copyImageToClipboard(image) }
                    }
            } else {
                ProgressView()
                    .task {
                        image = NSImage(contentsOf: url)
                    }
            }
        }
    }
}

struct TaskDetailView: View {
    let task: Task
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var taskStore: TaskStore
    @State private var editedTask: Task
    @State private var showError = false
    @State private var errorMessage = ""
    @State private var taskIDCopied = false
    @State private var pingRecorded = false
    @State private var showingFollowUpPopover = false
    @State private var waitingOnInput: String
    @State private var assigneeInput: String
    @State private var newLinkInput = ""
    @State private var newWorklogNote = ""
    @State private var hasDueDate: Bool
    @State private var subtasks: [SubTask]
    @State private var bodyNotes: String
    @State private var bodyNotesSelection: TextSelection?
    @State private var newSubtaskTitle = ""
    @FocusState private var subtaskFieldFocused: Bool
    @FocusState private var notesFocused: Bool
    @AppStorage("descriptionShowsPreview") private var descriptionShowsPreview = false

    private struct SubTask: Identifiable {
        var id = UUID()
        var title: String
        var isCompleted: Bool
    }

    var plan: Plan? {
        taskStore.plans.first(where: { $0.name == editedTask.plan })
    }

    /// The plan's on-disk folder, used to resolve/import image attachments.
    var planFolder: URL? {
        taskStore.storageURL?.appendingPathComponent(editedTask.plan)
    }

    init(task: Task) {
        self.task = task
        _editedTask = State(initialValue: task)
        _waitingOnInput = State(initialValue: task.waitingOn ?? "")
        _assigneeInput = State(initialValue: task.assignee ?? "")
        _hasDueDate = State(initialValue: task.dueDate != nil)
        let parsed = Self.parseBody(task.body)
        _subtasks = State(initialValue: parsed.subtasks)
        _bodyNotes = State(initialValue: parsed.notes)
    }

    // Split body into subtask lines and everything else.
    private static func parseBody(_ body: String) -> (subtasks: [SubTask], notes: String) {
        var result: [SubTask] = []
        var noteLines: [String] = []
        for line in body.components(separatedBy: .newlines) {
            if line.hasPrefix("- [ ] ") {
                result.append(SubTask(title: String(line.dropFirst(6)), isCompleted: false))
            } else if line.hasPrefix("- [x] ") {
                result.append(SubTask(title: String(line.dropFirst(6)), isCompleted: true))
            } else {
                noteLines.append(line)
            }
        }
        let notes = noteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (result, notes)
    }

    // Reconstruct body from subtasks + notes whenever either changes.
    private func rebuildBody() {
        let checkboxLines = subtasks.map { $0.isCompleted ? "- [x] \($0.title)" : "- [ ] \($0.title)" }
        var parts: [String] = []
        if !checkboxLines.isEmpty { parts.append(checkboxLines.joined(separator: "\n")) }
        if !bodyNotes.isEmpty    { parts.append(bodyNotes) }
        editedTask.body = parts.joined(separator: "\n\n")
    }
    
    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Task Details")
                    .font(.title2)
                    .fontWeight(.semibold)
                
                Spacer()

                Button {
                    showingFollowUpPopover = true
                } label: {
                    Label(
                        pingRecorded ? "Logged" : "Log Follow-Up",
                        systemImage: pingRecorded ? "checkmark" : "bell.badge"
                    )
                }
                .buttonStyle(.bordered)
                .disabled(!taskStore.canEditStorage)
                .help("Log a stakeholder follow-up (person, channel, note) or quick ping.")
                .popover(isPresented: $showingFollowUpPopover, arrowEdge: .bottom) {
                    FollowUpLogPopover(
                        defaultPerson: editedTask.waitingOn ?? editedTask.stakeholders.first ?? "",
                        availableStakeholders: taskStore.settings.availableStakeholders
                    ) { person, channel, note in
                        logFollowUp(person: person, channel: channel, note: note)
                    }
                }
                
                // Explicit close button mirroring the "Save" footer button (same
                // `saveAndClose()` action, same Cmd+S shortcut) so users can quickly
                // close a task from the top-right without scrolling to the footer.
                // When storage is temporarily read-only (e.g. during sync), simply dismiss.
                Button(action: {
                    if taskStore.canEditStorage {
                        saveAndClose()
                    } else {
                        dismiss()
                    }
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .disabled(taskStore.canEditStorage && editedTask.title.isEmpty)
                .help(taskStore.canEditStorage ? "Save and close" : "Close")
            }
            .padding()
            .background(Color(nsColor: .controlBackgroundColor))

            if !taskStore.canEditStorage {
                HStack(spacing: 8) {
                    if taskStore.isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                    }
                    Text(taskStore.isSyncing
                         ? "Syncing in progress — viewing read-only until sync finishes."
                         : "Storage is currently read-only. You can read this task, but saving is disabled.")
                        .font(.caption)
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08))
            }
            
            Divider()
            
            // Content
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Plan
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Plan")
                            .font(.headline)
                        Picker("Plan", selection: $editedTask.plan) {
                            ForEach(taskStore.plans.sorted(by: { $0.order < $1.order })) { plan in
                                Text(plan.name).tag(plan.name)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .onChange(of: editedTask.plan) { oldValue, newValue in
                            // Check if the new plan has the task's current status
                            if let newPlan = taskStore.plans.first(where: { $0.name == newValue }) {
                                let hasMatchingStatus = newPlan.statuses.contains { $0.name == editedTask.status }
                                
                                if !hasMatchingStatus {
                                    // Map to the first status in the new plan if no match
                                    if let firstStatus = newPlan.statuses.sorted(by: { $0.order < $1.order }).first {
                                        editedTask.status = firstStatus.name
                                    }
                                }
                            }
                        }
                    }

                    // Keep the full stable identifier visible above the editable fields,
                    // with both text selection and a one-click clipboard action.
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Task ID")
                            .font(.headline)
                        HStack(spacing: 8) {
                            Text(task.id.uuidString)
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Button(action: copyTaskID) {
                                Label(
                                    taskIDCopied ? "Copied!" : "Copy",
                                    systemImage: taskIDCopied ? "checkmark" : "doc.on.doc"
                                )
                            }
                            .buttonStyle(.bordered)
                            .help("Copy full task ID")
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Follow-Up Log")
                                .font(.headline)
                            Spacer()
                            Button {
                                showingFollowUpPopover = true
                            } label: {
                                Label("Add", systemImage: "plus")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!taskStore.canEditStorage)
                        }

                        let structuredEntries = editedTask.followUps.sorted { $0.date > $1.date }
                        let legacyDates = (editedTask.pingHistory ?? []).sorted(by: >)
                        if structuredEntries.isEmpty && legacyDates.isEmpty {
                            Text("No follow-ups recorded yet.")
                                .font(.caption)
                                .foregroundStyle(Color.taskToolSecondaryText)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(structuredEntries) { entry in
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: entry.channel?.symbolName ?? "bell.badge")
                                            .font(.caption)
                                            .foregroundStyle(Color.accentColor)
                                            .frame(width: 14)
                                            .padding(.top, 2)

                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                                    .font(.system(.caption, design: .monospaced))
                                                    .foregroundStyle(Color.taskToolSecondaryText)
                                                if let person = entry.person, !person.isEmpty {
                                                    Text(person)
                                                        .font(.caption.weight(.semibold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 1)
                                                        .background(Color.indigo.opacity(0.14), in: Capsule())
                                                        .foregroundStyle(Color.indigo)
                                                }
                                                if let channel = entry.channel {
                                                    Text(channel.displayName)
                                                        .font(.caption2)
                                                        .foregroundStyle(Color.taskToolSecondaryText)
                                                }
                                            }
                                            if !entry.note.isEmpty {
                                                Text(entry.note)
                                                    .font(.callout)
                                                    .foregroundStyle(.primary)
                                            }
                                        }

                                        Spacer()

                                        if taskStore.canEditStorage {
                                            Button {
                                                editedTask.followUps.removeAll { $0.id == entry.id }
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            .buttonStyle(.plain)
                                            .help("Remove follow-up entry")
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }

                                ForEach(Array(legacyDates.enumerated()), id: \.offset) { _, pingDate in
                                    HStack(spacing: 6) {
                                        Image(systemName: "bell.badge")
                                            .font(.caption2)
                                            .frame(width: 14)
                                        Text(pingDate.formatted(date: .abbreviated, time: .shortened))
                                            .font(.system(.caption, design: .monospaced))
                                    }
                                    .foregroundStyle(Color.taskToolSecondaryText)
                                }
                            }
                        }
                    }

                    // Title
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Title")
                            .font(.headline)
                        TextField("Task title", text: $editedTask.title)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled(false)
                    }
                    
                    // Status
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Status")
                            .font(.headline)
                        if let plan = plan {
                            let sortedStatuses = plan.statuses.sorted(by: { $0.order < $1.order })
                            if sortedStatuses.count <= 4 {
                                Picker("Status", selection: $editedTask.status) {
                                    ForEach(sortedStatuses) { status in
                                        Text(status.name).tag(status.name)
                                    }
                                }
                                .pickerStyle(.segmented)
                            } else {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 6)], alignment: .leading, spacing: 6) {
                                    ForEach(sortedStatuses) { status in
                                        let isSelected = editedTask.status == status.name
                                        Button(action: { editedTask.status = status.name }) {
                                            Text(status.name)
                                                .font(.subheadline)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 5)
                                                .background(isSelected ? Color.accentColor : Color(nsColor: .controlColor))
                                                .foregroundColor(isSelected ? .white : .primary)
                                                .cornerRadius(6)
                                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3), lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    // Due Date
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Due Date", isOn: $hasDueDate)
                            .font(.headline)
                            .onChange(of: hasDueDate) { _, newValue in
                                if newValue && editedTask.dueDate == nil {
                                    editedTask.dueDate = Date()
                                } else if !newValue {
                                    editedTask.dueDate = nil
                                }
                            }
                        
                        if hasDueDate {
                            HStack {
                                DatePicker("Date", selection: Binding($editedTask.dueDate, default: Date()), displayedComponents: .date)
                                Spacer()
                            }
                        }
                    }
                    
                    // Description
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Description")
                                .font(.headline)
                            Spacer()
                            Picker("Description view", selection: $descriptionShowsPreview) {
                                Text("Markdown").tag(false)
                                Text("Preview").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                            .help("Switch between raw Markdown and a rendered preview")
                        }
                        if descriptionShowsPreview {
                            MarkdownPreview(text: bodyNotes)
                                .padding(8)
                                .frame(minHeight: 100, alignment: .topLeading)
                                .border(Color.secondary.opacity(0.2))
                        } else {
                            TextEditor(text: $bodyNotes, selection: $bodyNotesSelection)
                                .frame(minHeight: 100)
                                .border(Color.secondary.opacity(0.2))
                                .focused($notesFocused)
                                .onChange(of: bodyNotes) { _, _ in rebuildBody() }
                                .autocorrectionDisabled(false)
                                .background(
                                    MarkdownFormattingShortcuts(text: $bodyNotes, selection: $bodyNotesSelection, isActive: notesFocused)
                                )
                        }
                    }

                    // Images
                    TaskImagesSection(
                        bodyText: $bodyNotes,
                        planFolder: planFolder,
                        planName: editedTask.plan,
                        onChanged: rebuildBody,
                        onError: { message in
                            errorMessage = message
                            showError = true
                        }
                    )

                    // Tags
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Tags")
                            .font(.headline)

                        TagInputView(tags: $editedTask.tags)
                    }

                    // Stakeholders & Waiting On
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Stakeholders")
                            .font(.headline)

                        HStack(spacing: 8) {
                            Image(systemName: "hourglass")
                                .foregroundStyle(Color.indigo)
                            Text("Waiting on")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            TextField("Person or team…", text: $waitingOnInput)
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: waitingOnInput) { _, newValue in
                                    let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                    editedTask.waitingOn = trimmed.isEmpty ? nil : trimmed
                                }

                            if !taskStore.settings.availableStakeholders.isEmpty {
                                Menu {
                                    ForEach(taskStore.settings.availableStakeholders, id: \.self) { person in
                                        Button(person) {
                                            waitingOnInput = person
                                            editedTask.waitingOn = person
                                        }
                                    }
                                } label: {
                                    Image(systemName: "person.crop.circle")
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .help("Pick from known stakeholders")
                            }

                            if !waitingOnInput.isEmpty {
                                Button {
                                    waitingOnInput = ""
                                    editedTask.waitingOn = nil
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Clear waiting on")
                            }
                        }
                        .submitScope()

                        StakeholderInputView(stakeholders: $editedTask.stakeholders)

                        Divider().padding(.vertical, 4)

                        // Agent & Handoff
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Agent & Handoff")
                                .font(.headline)

                            HStack(spacing: 10) {
                                Text("Assignee")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                TextField("Human or agent (e.g. copilot)…", text: $assigneeInput)
                                    .textFieldStyle(.roundedBorder)
                                    .onChange(of: assigneeInput) { _, newValue in
                                        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                        editedTask.assignee = trimmed.isEmpty ? nil : trimmed
                                    }

                                Picker("Agent State", selection: $editedTask.agentState) {
                                    Text("None").tag(AgentState?.none)
                                    ForEach(AgentState.allCases, id: \.self) { state in
                                        Label(state.displayName, systemImage: state.symbolName)
                                            .tag(Optional(state))
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 150)
                            }
                            .submitScope()

                            // Links (PRs, commits, docs)
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(editedTask.links, id: \.self) { link in
                                    HStack(spacing: 6) {
                                        Image(systemName: "link")
                                            .font(.caption)
                                            .foregroundStyle(Color.accentColor)
                                        if let url = URL(string: link), url.scheme != nil {
                                            Link(link, destination: url)
                                                .font(.caption)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        } else {
                                            Text(link)
                                                .font(.caption)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Button {
                                            editedTask.links.removeAll { $0 == link }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }

                                HStack(spacing: 6) {
                                    TextField("Add PR, commit, or URL…", text: $newLinkInput)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.caption)
                                        .onSubmit {
                                            let trimmed = newLinkInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                            if !trimmed.isEmpty, !editedTask.links.contains(trimmed) {
                                                editedTask.links.append(trimmed)
                                            }
                                            newLinkInput = ""
                                        }
                                    Button("Add Link") {
                                        let trimmed = newLinkInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if !trimmed.isEmpty, !editedTask.links.contains(trimmed) {
                                            editedTask.links.append(trimmed)
                                        }
                                        newLinkInput = ""
                                    }
                                    .controlSize(.small)
                                    .disabled(newLinkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                                .submitScope()
                            }

                            // Worklog timeline
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Worklog")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)

                                let sortedWorklog = editedTask.worklog.sorted { $0.date > $1.date }
                                if sortedWorklog.isEmpty {
                                    Text("No agent or human worklog entries yet.")
                                        .font(.caption)
                                        .foregroundStyle(Color.taskToolSecondaryText)
                                } else {
                                    ForEach(sortedWorklog) { entry in
                                        HStack(alignment: .top, spacing: 8) {
                                            Image(systemName: "cpu")
                                                .font(.caption2)
                                                .foregroundStyle(Color.accentColor)
                                                .padding(.top, 2)
                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 6) {
                                                    Text(entry.author)
                                                        .font(.caption.weight(.semibold))
                                                    Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                                        .font(.system(.caption2, design: .monospaced))
                                                        .foregroundStyle(Color.taskToolSecondaryText)
                                                }
                                                Text(entry.note)
                                                    .font(.caption)
                                                    .foregroundStyle(.primary)
                                            }
                                        }
                                        .padding(6)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 6))
                                    }
                                }

                                HStack(spacing: 6) {
                                    TextField("Append worklog note…", text: $newWorklogNote)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.caption)
                                        .onSubmit {
                                            let trimmed = newWorklogNote.trimmingCharacters(in: .whitespacesAndNewlines)
                                            if !trimmed.isEmpty {
                                                editedTask.worklog.append(WorklogEntry(date: Date(), author: NSFullUserName().isEmpty ? "human" : NSFullUserName(), note: trimmed))
                                                newWorklogNote = ""
                                            }
                                        }
                                    Button("Log") {
                                        let trimmed = newWorklogNote.trimmingCharacters(in: .whitespacesAndNewlines)
                                        if !trimmed.isEmpty {
                                            editedTask.worklog.append(WorklogEntry(date: Date(), author: NSFullUserName().isEmpty ? "human" : NSFullUserName(), note: trimmed))
                                            newWorklogNote = ""
                                        }
                                    }
                                    .controlSize(.small)
                                    .disabled(newWorklogNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                                .submitScope()
                            }
                        }
                    }
                    
                    // Priority & Recurrence
                    HStack(alignment: .top, spacing: 20) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Priority")
                                .font(.headline)
                            Picker("Priority", selection: $editedTask.priority) {
                                Text("None").tag(TaskPriority?.none)
                                ForEach(TaskPriority.allCases, id: \.self) { level in
                                    Text(level.displayName).tag(TaskPriority?.some(level))
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Repeat")
                                .font(.headline)
                            Picker("Repeat", selection: $editedTask.recurrence) {
                                Text("Never").tag(TaskRecurrence?.none)
                                ForEach(TaskRecurrence.allCases, id: \.self) { cadence in
                                    Text(cadence.displayName).tag(TaskRecurrence?.some(cadence))
                                }
                            }
                            .labelsHidden()
                            .frame(width: 150)
                        }
                    }
                    
                    // Sub-tasks
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Sub-tasks")
                                .font(.headline)
                            Spacer()
                            if !subtasks.isEmpty {
                                let done = subtasks.filter(\.isCompleted).count
                                Text("\(done)/\(subtasks.count)")
                                    .font(.caption)
                                    .foregroundColor(.taskToolSecondaryText)
                            }
                        }

                        if !subtasks.isEmpty {
                            VStack(spacing: 4) {
                                ForEach(subtasks.indices, id: \.self) { i in
                                    HStack(spacing: 8) {
                                        Image(systemName: subtasks[i].isCompleted ? "checkmark.square.fill" : "square")
                                            .foregroundColor(subtasks[i].isCompleted ? .accentColor : .secondary)
                                            .font(.body)
                                            .onTapGesture {
                                                subtasks[i].isCompleted.toggle()
                                                rebuildBody()
                                            }

                                        TextField("Sub-task", text: $subtasks[i].title)
                                            .textFieldStyle(.plain)
                                            .strikethrough(subtasks[i].isCompleted, color: .secondary)
                                            .foregroundColor(subtasks[i].isCompleted ? .secondary : .primary)
                                            .onChange(of: subtasks[i].title) { _, _ in rebuildBody() }

                                        Button {
                                            subtasks.remove(at: i)
                                            rebuildBody()
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Color(nsColor: .controlBackgroundColor))
                                    .cornerRadius(6)
                                }
                            }
                        }

                        // Add sub-task row
                        HStack(spacing: 6) {
                            Image(systemName: "square")
                                .foregroundColor(.secondary)
                                .font(.body)
                            TextField("Add sub-task…", text: $newSubtaskTitle)
                                .textFieldStyle(.plain)
                                .focused($subtaskFieldFocused)
                                .onSubmit { commitNewSubtask() }
                            if !newSubtaskTitle.isEmpty {
                                Button("Add") { commitNewSubtask() }
                                    .buttonStyle(.plain)
                                    .foregroundColor(.accentColor)
                                    .font(.caption)
                            }
                        }
                        // Isolates this field's Return-key submission so it doesn't also
                        // trigger the task detail's save-and-close `.onSubmit`.
                        .submitScope()
                        .submitScope(true)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
                        .cornerRadius(6)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.15), lineWidth: 1))
                    }

                    // Metadata
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Created: \(task.created, style: .date) at \(task.created, style: .time)")
                            .font(.caption)
                            .foregroundColor(.taskToolSecondaryText)
                        Text("Updated: \(task.updated, style: .date) at \(task.updated, style: .time)")
                            .font(.caption)
                            .foregroundColor(.taskToolSecondaryText)
                    }
                }
                .padding()
            }
            
            Divider()
            
            // Footer
            HStack {
                Button("Delete Task", role: .destructive) {
                    do {
                        try taskStore.deleteTaskWithUndo(task)
                        dismiss()
                    } catch {
                        errorMessage = "Failed to delete: \(error.localizedDescription)"
                        showError = true
                    }
                }
                .foregroundStyle(.red)
                .disabled(!taskStore.canEditStorage)
                
                if showError {
                    Text(errorMessage)
                        .foregroundColor(.taskToolDanger)
                        .font(.caption)
                }
                
                DialogFooterButtons(
                    confirmTitle: "Save",
                    confirmDisabled: editedTask.title.isEmpty || !taskStore.canEditStorage,
                    confirmShortcut: KeyboardShortcut("s", modifiers: [.command]),
                    onCancel: { dismiss() },
                    onConfirm: { saveAndClose() }
                )
            }
            .padding()
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(width: 640, height: 700)
        .onSubmit {
            if taskStore.canEditStorage && !editedTask.title.isEmpty {
                saveAndClose()
            }
        }
    }

    private func copyTaskID() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(task.id.uuidString, forType: .string)
        taskIDCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            taskIDCopied = false
        }
    }

    private func logFollowUp(person: String?, channel: FollowUpChannel?, note: String) {
        rebuildBody()
        let trimmedWaiting = waitingOnInput.trimmingCharacters(in: .whitespacesAndNewlines)
        editedTask.waitingOn = trimmedWaiting.isEmpty ? nil : trimmedWaiting
        do {
            let updatedTask = try taskStore.recordFollowUp(
                for: editedTask,
                person: person,
                channel: channel,
                note: note
            )
            editedTask = updatedTask
            errorMessage = ""
            showError = false
            pingRecorded = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                pingRecorded = false
            }
        } catch {
            errorMessage = "Failed to log follow-up: \(error.localizedDescription)"
            showError = true
        }
    }
    
    private func commitNewSubtask() {
        let trimmed = newSubtaskTitle.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        subtasks.append(SubTask(title: trimmed, isCompleted: false))
        newSubtaskTitle = ""
        rebuildBody()
        subtaskFieldFocused = true
    }

    private func saveAndClose() {
        do {
            try taskStore.updateTask(editedTask)
            dismiss()
        } catch {
            errorMessage = "Failed to save: \(error.localizedDescription)"
            showError = true
        }
    }
}

struct EditStatusesView: View {
    let plan: Plan
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var taskStore: TaskStore
    @State private var editedStatuses: [Plan.TaskStatus]
    @State private var showError = false
    @State private var errorMessage = ""
    
    init(plan: Plan) {
        self.plan = plan
        _editedStatuses = State(initialValue: plan.statuses.sorted(by: { $0.order < $1.order }))
    }
    
    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Edit Statuses")
                    .font(.title2)
                    .fontWeight(.semibold)
                
                Spacer()
            }
            .padding()
            .background(Color(nsColor: .controlBackgroundColor))
            
            Divider()
            
            // Content
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(editedStatuses.indices, id: \.self) { index in
                        HStack(spacing: 8) {
                            // Move up / down
                            VStack(spacing: 2) {
                                Button {
                                    guard index > 0 else { return }
                                    editedStatuses.swapAt(index, index - 1)
                                    updateOrder()
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                                .disabled(index == 0)

                                Button {
                                    guard index < editedStatuses.count - 1 else { return }
                                    editedStatuses.swapAt(index, index + 1)
                                    updateOrder()
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                                .disabled(index == editedStatuses.count - 1)
                            }
                            .foregroundColor(.secondary)
                            .frame(width: 20)

                            TextField("Status name", text: $editedStatuses[index].name)
                                .textFieldStyle(.roundedBorder)

                            Picker("Color", selection: $editedStatuses[index].color) {
                                Text("Gray").tag("gray")
                                Text("Blue").tag("blue")
                                Text("Green").tag("green")
                                Text("Red").tag("red")
                                Text("Orange").tag("orange")
                                Text("Purple").tag("purple")
                                Text("Yellow").tag("yellow")
                            }
                            .frame(width: 120)

                            Button {
                                editedStatuses.remove(at: index)
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundColor(.red)
                            }
                            .buttonStyle(.plain)
                            .disabled(editedStatuses.count <= 1)
                        }
                        .padding(.horizontal)
                        .padding(.vertical, 6)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(index.isMultiple(of: 2) ? 0 : 0.5))
                        .cornerRadius(6)
                    }

                    Button(action: addStatus) {
                        Label("Add Status", systemImage: "plus.circle")
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 8)
            }
            
            Divider()
            
            // Footer
            HStack {
                if showError {
                    Text(errorMessage)
                        .foregroundColor(.taskToolDanger)
                        .font(.caption)
                }
                
                DialogFooterButtons(
                    confirmTitle: "Save",
                    confirmShortcut: KeyboardShortcut("s", modifiers: [.command]),
                    onCancel: { dismiss() },
                    onConfirm: { saveStatuses() }
                )
            }
            .padding()
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(width: 600, height: 500)
    }
    
    private func addStatus() {
        let newOrder = (editedStatuses.map { $0.order }.max() ?? -1) + 1
        let newStatus = Plan.TaskStatus(
            name: "New Status",
            color: "blue",
            order: newOrder
        )
        editedStatuses.append(newStatus)
    }
    
    private func updateOrder() {
        for (index, _) in editedStatuses.enumerated() {
            editedStatuses[index].order = index
        }
    }
    
    private func saveStatuses() {
        var updatedPlan = plan
        updatedPlan.statuses = editedStatuses
        
        do {
            try taskStore.updatePlan(updatedPlan)
            dismiss()
        } catch {
            errorMessage = "Failed to save: \(error.localizedDescription)"
            showError = true
        }
    }
}

struct EditPlanView: View {
    let plan: Plan
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var taskStore: TaskStore
    @State private var name: String
    @State private var description: String
    @State private var color: String
    @State private var showError = false
    @State private var errorMessage = ""
    
    init(plan: Plan) {
        self.plan = plan
        _name = State(initialValue: plan.name)
        _description = State(initialValue: plan.description)
        _color = State(initialValue: plan.color)
    }
    
    var body: some View {
        VStack(spacing: 20) {
            Text("Edit Plan")
                .font(.title)
            
            Form {
                TextField("Plan Name", text: $name)
                TextField("Description", text: $description)
                Picker("Color", selection: $color) {
                    Text("Blue").tag("blue")
                    Text("Green").tag("green")
                    Text("Red").tag("red")
                    Text("Orange").tag("orange")
                    Text("Purple").tag("purple")
                }
            }
            .padding()
            
            if showError {
                Text(errorMessage)
                    .foregroundColor(.taskToolDanger)
                    .font(.caption)
            }
            
            DialogFooterButtons(
                confirmTitle: "Save",
                confirmDisabled: name.isEmpty,
                onCancel: { dismiss() },
                onConfirm: { savePlan() }
            )
        }
        .padding()
        .frame(width: 400)
    }
    
    private func savePlan() {
        guard !name.isEmpty else { return }
        
        // Check if name already exists (and it's not the current plan)
        if name != plan.name && taskStore.plans.contains(where: { $0.name == name && $0.id != plan.id }) {
            errorMessage = "A plan with this name already exists"
            showError = true
            return
        }
        
        var updatedPlan = plan
        let nameChanged = updatedPlan.name != name
        updatedPlan.name = name
        updatedPlan.description = description
        updatedPlan.color = color
        
        do {
            if nameChanged {
                // Single operation: rename folder + write all updated fields at once.
                try taskStore.renamePlan(plan, to: updatedPlan)
            } else {
                try taskStore.updatePlan(updatedPlan)
            }
            dismiss()
        } catch {
            errorMessage = "Failed to save: \(error.localizedDescription)"
            showError = true
        }
    }
}

// MARK: - Tag Input with Autocomplete

/// A tag entry field that suggests existing tags from the global registry
/// (`TaskStore.settings.availableTags`) as the user types, while still allowing
/// free-form entry of brand-new tags. Newly typed tags are registered globally
/// once the owning task is saved (see `TaskStore.registerTags`).
struct TagInputView: View {
    @Binding var tags: [String]
    @EnvironmentObject var taskStore: TaskStore
    @State private var input = ""

    /// All globally known tags not yet applied to this task, sorted alphabetically. Shown as
    /// clickable chips so a tag can be added without typing it first.
    private var availableTagsNotOnTask: [String] {
        taskStore.settings.availableTags
            .filter { available in !tags.contains { $0.lowercased() == available.lowercased() } }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !tags.isEmpty {
                FlowLayoutHStack(spacing: 6) {
                    ForEach(tags, id: \.self) { tag in
                        HStack(spacing: 5) {
                            Image(systemName: "tag.fill")
                                .font(.caption2)
                                .foregroundStyle(Color.accentColor)
                            Text(tag)
                                .font(.callout)
                                .fontWeight(.medium)
                            Button(action: {
                                withAnimation(.taskToolQuickFeedback) {
                                    tags.removeAll { $0 == tag }
                                }
                            }) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Remove tag \"\(tag)\"")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(Color.accentColor.opacity(0.35), lineWidth: 1)
                        )
                    }
                }
            }

            HStack {
                TextField("Add tag", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addTag(input) }
                Button("Add") { addTag(input) }
                    .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            // Isolates this field's Return-key submission so it doesn't also
            // trigger an ancestor view's `.onSubmit` (e.g. the task detail's save-and-close).
            .submitScope()

            if !availableTagsNotOnTask.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Existing tags")
                        .font(.caption)
                        .foregroundStyle(Color.taskToolSecondaryText)
                    FlowLayoutHStack(spacing: 6) {
                        ForEach(availableTagsNotOnTask, id: \.self) { tag in
                            ExistingTagChip(tag: tag) {
                                withAnimation(.taskToolQuickFeedback) {
                                    addTag(tag)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func addTag(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !tags.contains(where: { $0.lowercased() == trimmed.lowercased() }) else {
            input = ""
            return
        }
        tags.append(trimmed)
        input = ""
    }
}

private struct ExistingTagChip: View {
    let tag: String
    let onAdd: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onAdd) {
            HStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isHovered ? Color.accentColor : .secondary)
                Text(tag)
                    .font(.callout)
                    .foregroundStyle(isHovered ? Color.accentColor : .primary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(isHovered ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
            )
            .overlay(
                Capsule()
                    .stroke(
                        isHovered ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.15),
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Add tag \"\(tag)\"")
    }
}

/// Minimal wrapping horizontal layout for tag chips.
struct FlowLayoutHStack: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var totalHeight: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth + size.width > maxWidth, rowWidth > 0 {
                totalHeight += rowHeight + spacing
                rowWidth = 0
                rowHeight = 0
            }
            rowWidth += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        totalHeight += rowHeight
        return CGSize(width: maxWidth.isFinite ? maxWidth : rowWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// A stakeholder chip picker mirroring `TagInputView`, backed by `TaskStore.settings.availableStakeholders`.
struct StakeholderInputView: View {
    @Binding var stakeholders: [String]
    @EnvironmentObject var taskStore: TaskStore
    @State private var input = ""

    private var availableStakeholdersNotOnTask: [String] {
        taskStore.settings.availableStakeholders
            .filter { available in !stakeholders.contains { $0.lowercased() == available.lowercased() } }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !stakeholders.isEmpty {
                FlowLayoutHStack(spacing: 6) {
                    ForEach(stakeholders, id: \.self) { person in
                        HStack(spacing: 5) {
                            Image(systemName: "person.fill")
                                .font(.caption2)
                                .foregroundStyle(Color.indigo)
                            Text(person)
                                .font(.callout)
                                .fontWeight(.medium)
                            Button(action: {
                                withAnimation(.taskToolQuickFeedback) {
                                    stakeholders.removeAll { $0 == person }
                                }
                            }) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Remove stakeholder \"\(person)\"")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.indigo.opacity(0.14), in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(Color.indigo.opacity(0.35), lineWidth: 1)
                        )
                    }
                }
            }

            HStack {
                TextField("Add stakeholder", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addStakeholder(input) }
                Button("Add") { addStakeholder(input) }
                    .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .submitScope()

            if !availableStakeholdersNotOnTask.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Known stakeholders")
                        .font(.caption)
                        .foregroundStyle(Color.taskToolSecondaryText)
                    FlowLayoutHStack(spacing: 6) {
                        ForEach(availableStakeholdersNotOnTask, id: \.self) { person in
                            ExistingTagChip(tag: person) {
                                withAnimation(.taskToolQuickFeedback) {
                                    addStakeholder(person)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func addStakeholder(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !stakeholders.contains(where: { $0.lowercased() == trimmed.lowercased() }) {
            stakeholders.append(trimmed)
        }
        input = ""
    }
}

/// Compact popover for logging a structured stakeholder follow-up (person, channel, note).
struct FollowUpLogPopover: View {
    let availableStakeholders: [String]
    let onLog: (String?, FollowUpChannel?, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var person: String
    @State private var channel: FollowUpChannel = .teams
    @State private var note: String = ""

    init(
        defaultPerson: String = "",
        availableStakeholders: [String],
        onLog: @escaping (String?, FollowUpChannel?, String) -> Void
    ) {
        self.availableStakeholders = availableStakeholders
        self.onLog = onLog
        _person = State(initialValue: defaultPerson)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Log Follow-Up")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Person")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField("Who did you follow up with?", text: $person)
                        .textFieldStyle(.roundedBorder)
                    if !availableStakeholders.isEmpty {
                        Menu {
                            ForEach(availableStakeholders, id: \.self) { name in
                                Button(name) { person = name }
                            }
                        } label: {
                            Image(systemName: "person.crop.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Channel")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Channel", selection: $channel) {
                    ForEach(FollowUpChannel.allCases, id: \.self) { ch in
                        Label(ch.displayName, systemImage: ch.symbolName).tag(ch)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Note (optional)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("e.g. Asked for sign-off before Friday", text: $note)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commit)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Log") { commit() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private func commit() {
        let trimmedPerson = person.trimmingCharacters(in: .whitespacesAndNewlines)
        onLog(trimmedPerson.isEmpty ? nil : trimmedPerson, channel, note)
        dismiss()
    }
}

#Preview {
    ContentView()
        .environmentObject(TaskStore())
}
