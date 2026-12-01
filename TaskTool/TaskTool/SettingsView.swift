//
//  SettingsView.swift
//  TaskTool
//

import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

struct SettingsView: View {
    @EnvironmentObject var taskStore: TaskStore
    @EnvironmentObject var notificationManager: TaskNotificationManager
    var body: some View {
        TabView {
            GeneralSettingsTab()
                .disabled(taskStore.isSyncing)
                .tabItem { Label("General", systemImage: "gearshape") }

            NotificationsSettingsTab()
                .tabItem { Label("Notifications", systemImage: "bell.badge") }

            ShortcutsSettingsTab()
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }

            TagsSettingsTab()
                .disabled(!taskStore.canEditStorage)
                .tabItem { Label("Tags", systemImage: "tag") }

            CLISettingsTab()
                .tabItem { Label("CLI", systemImage: "terminal") }

            GitSyncSettingsTab()
                .tabItem { Label("Git Sync", systemImage: "arrow.triangle.2.circlepath") }
        }
        .frame(width: 520)
        .fixedSize()
    }
}

// MARK: - General

struct GeneralSettingsTab: View {
    @EnvironmentObject var taskStore: TaskStore
    @State private var showingFolderPicker = false
    @AppStorage("appAppearance") private var appearanceRawValue = AppAppearance.system.rawValue
    @AppStorage("globalScreenshotHotkeyEnabled") private var globalScreenshotHotkeyEnabled = true
    @AppStorage(ScreenshotQuickCaptureManager.autoCreateDefaultsKey) private var quickCaptureAutoCreate = true

    private var appearanceBinding: Binding<AppAppearance> {
        Binding(
            get: { AppAppearance(rawValue: appearanceRawValue) ?? .system },
            set: { newValue in
                appearanceRawValue = newValue.rawValue
                newValue.apply()
            }
        )
    }

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: appearanceBinding) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Quick Capture") {
                Toggle("Global screenshot shortcut (⌃⌥S)", isOn: $globalScreenshotHotkeyEnabled)
                Toggle("Auto-create task immediately (skip popup)", isOn: $quickCaptureAutoCreate)
                Text("Press Control+Option+S from any app to capture a screen region, auto-generate a title via OCR, and add it straight to Inbox without leaving your current app.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Storage") {
                LabeledContent("Storage Folder") {
                    HStack {
                        Text(taskStore.storageURL?.abbreviatingWithTildeInPath ?? "Not set")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Change…") { showFolderPicker() }
                            .disabled(taskStore.gitRemoteURL != nil)
                    }
                    if taskStore.gitRemoteURL != nil {
                        Text("To move the synced folder, use Relocate Checkout in Git Sync. Disconnect to return to a non-Git folder.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let url = taskStore.storageURL {
                    LabeledContent("") {
                        Button("Show in Finder") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(minHeight: 120)
        .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                taskStore.setStorageLocation(url)
            }
        }
    }

    private func showFolderPicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "Choose where to store your tasks and plans"
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            taskStore.setStorageLocation(url)
        }
    }
}

// MARK: - Shortcuts

private struct ShortcutRow: View {
    let keys: [String]
    let description: String

    var body: some View {
        LabeledContent(description) {
            HStack(spacing: 4) {
                ForEach(keys, id: \.self) { key in
                    Text(key)
                        .font(.system(.caption, design: .monospaced).weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                }
            }
        }
    }
}

struct ShortcutsSettingsTab: View {
    var body: some View {
        Form {
            Section("Plans & Tasks") {
                ShortcutRow(keys: ["⌃", "⌥", "S"], description: "Capture screenshot to task (Global)")
                ShortcutRow(keys: ["⌘", "K"], description: "Open Command Palette")
                ShortcutRow(keys: ["⌘", "N"], description: "New Task")
                ShortcutRow(keys: ["⌘", "F"], description: "Search tasks in plan")
                ShortcutRow(keys: ["⌘", "⇧", "F"], description: "Toggle board filters")
                ShortcutRow(keys: ["⌘", "1–9"], description: "Switch to plan by position")
            }

            Section("Editing") {
                ShortcutRow(keys: ["⌘", "S"], description: "Save changes")
                ShortcutRow(keys: ["↩"], description: "Confirm / Create")
                ShortcutRow(keys: ["⎋"], description: "Cancel / Dismiss")
            }

            Section("Navigation") {
                ShortcutRow(keys: ["⌘", ","], description: "Open Settings")
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(minHeight: 280)
    }
}

// MARK: - Notifications

struct NotificationsSettingsTab: View {
    @EnvironmentObject var notificationManager: TaskNotificationManager
    @State private var sentTest = false

    private var reminderTimeBinding: Binding<Date> {
        Binding(
            get: {
                var components = DateComponents()
                components.hour = notificationManager.preferences.reminderHour
                components.minute = notificationManager.preferences.reminderMinute
                return Calendar.current.date(from: components) ?? Date()
            },
            set: { newDate in
                let comps = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                notificationManager.preferences.reminderHour = comps.hour ?? 9
                notificationManager.preferences.reminderMinute = comps.minute ?? 0
            }
        )
    }

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Enable Local Reminders",
                    isOn: Binding(
                        get: { notificationManager.preferences.isEnabled },
                        set: { notificationManager.setEnabled($0) }
                    )
                )

                if notificationManager.authorizationStatus == .denied {
                    HStack {
                        Text("Notifications are disabled in macOS System Settings.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("Schedule") {
                DatePicker(
                    "Daily reminder time",
                    selection: reminderTimeBinding,
                    displayedComponents: .hourAndMinute
                )
                .disabled(!notificationManager.preferences.isEnabled)

                Toggle("Due date reminders", isOn: $notificationManager.preferences.notifyDueTasks)
                    .disabled(!notificationManager.preferences.isEnabled)

                Toggle("Follow-up ping reminders", isOn: $notificationManager.preferences.notifyStalePings)
                    .disabled(!notificationManager.preferences.isEnabled)

                if notificationManager.preferences.notifyStalePings {
                    Stepper(
                        value: $notificationManager.preferences.stalePingDays,
                        in: 1...14
                    ) {
                        let days = notificationManager.preferences.stalePingDays
                        Text("Remind \(days) day\(days == 1 ? "" : "s") after last ping")
                    }
                    .disabled(!notificationManager.preferences.isEnabled)
                }
            }

            Section {
                HStack {
                    Text("\(notificationManager.scheduledCount) reminder\(notificationManager.scheduledCount == 1 ? "" : "s") scheduled")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(sentTest ? "Sent!" : "Send Test Notification") {
                        notificationManager.sendTestNotification()
                        sentTest = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            sentTest = false
                        }
                    }
                    .disabled(!notificationManager.preferences.isEnabled)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        .frame(minHeight: 280)
        .onAppear {
            notificationManager.refreshAuthorizationStatus()
        }
    }
}

// MARK: - Tags

struct TagsSettingsTab: View {
    @EnvironmentObject var taskStore: TaskStore
    @State private var newTagName = ""
    @State private var renamingTag: String?
    @State private var renameText = ""
    @State private var tagPendingDeletion: String?
    @State private var errorMessage = ""
    @State private var showError = false

    private var sortedTags: [String] {
        taskStore.settings.availableTags.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tags added to tasks are saved here automatically so they can be reused. Rename or delete a tag to update it everywhere it's used.")
                .font(.caption)
                .foregroundStyle(Color.taskToolSecondaryText)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                TextField("New tag", text: $newTagName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addTag() }
                Button("Add", action: addTag)
                    .disabled(newTagName.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if sortedTags.isEmpty {
                Text("No tags yet.")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                    .padding(.top, 8)
            } else {
                List {
                    ForEach(sortedTags, id: \.self) { tag in
                        HStack {
                            if renamingTag == tag {
                                TextField("", text: $renameText)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit { commitRename(tag) }
                                Button("Save") { commitRename(tag) }
                                Button("Cancel") { renamingTag = nil }
                            } else {
                                Text(tag)
                                Spacer()
                                Button {
                                    renamingTag = tag
                                    renameText = tag
                                } label: {
                                    Image(systemName: "pencil")
                                }
                                .buttonStyle(.plain)
                                Button {
                                    tagPendingDeletion = tag
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(minHeight: 140)
            }

            if showError {
                Text(errorMessage)
                    .foregroundStyle(Color.taskToolDanger)
                    .font(.caption)
            }
        }
        .padding()
        .frame(minHeight: 260)
        .alert("Delete tag?", isPresented: Binding(
            get: { tagPendingDeletion != nil },
            set: { if !$0 { tagPendingDeletion = nil } }
        )) {
            Button("Cancel", role: .cancel) { tagPendingDeletion = nil }
            Button("Delete", role: .destructive) {
                if let tag = tagPendingDeletion {
                    deleteTag(tag)
                }
                tagPendingDeletion = nil
            }
        } message: {
            Text("This removes \"\(tagPendingDeletion ?? "")\" from the global list and from every task that uses it.")
        }
    }

    private func addTag() {
        let trimmed = newTagName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        do {
            try taskStore.registerTags([trimmed])
            newTagName = ""
        } catch {
            errorMessage = "Failed to add tag: \(error.localizedDescription)"
            showError = true
        }
    }

    private func commitRename(_ tag: String) {
        let trimmed = renameText.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        do {
            try taskStore.renameGlobalTag(from: tag, to: trimmed)
            renamingTag = nil
        } catch {
            errorMessage = "Failed to rename tag: \(error.localizedDescription)"
            showError = true
        }
    }

    private func deleteTag(_ tag: String) {
        do {
            try taskStore.deleteGlobalTag(tag)
        } catch {
            errorMessage = "Failed to delete tag: \(error.localizedDescription)"
            showError = true
        }
    }
}

// MARK: - CLI

struct CLISettingsTab: View {
    @EnvironmentObject var taskStore: TaskStore
    @State private var copied = false

    private var storageURL: URL? { taskStore.storageURL }

    /// Derives the bin/ path from the storage folder (../bin relative to storage root).
    private var binPath: String? {
        storageURL?
            .deletingLastPathComponent()
            .appendingPathComponent("bin")
            .path
    }

    private var shellSnippet: String {
        var lines: [String] = []
        if let bin = binPath {
            lines.append("export PATH=\"\(bin):$PATH\"")
        }
        if let storage = storageURL?.path {
            lines.append("export TASKTOOL_DIR=\"\(storage)\"")
        }
        return lines.isEmpty ? "# Set a storage folder in General first." : lines.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add the following to your **~/.zshrc** (or ~/.bashrc) to use the `tt` command from any terminal:")
                .fixedSize(horizontal: false, vertical: true)

            ZStack(alignment: .topTrailing) {
                ScrollView {
                    Text(shellSnippet)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .frame(height: 80)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(shellSnippet, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                } label: {
                    Label(copied ? "Copied!" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .padding(6)
            }

            Divider()

            Text("Example usage:")
                .font(.headline)

            Text("""
tt new "Fix login bug" --plan TaskTool --tags "bug,auth"
tt new "Write release notes" --due 2026-06-01
tt list
tt list --plan TaskTool --status "In Progress"
tt plans
""")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(Color.taskToolSecondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))

            if storageURL == nil {
                Label("Set a storage folder in General to generate your shell snippet.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Color.taskToolWarning)
                    .font(.caption)
            }
        }
        .padding()
        .frame(minHeight: 260)
    }
}

// MARK: - Helpers

private extension URL {
    var abbreviatingWithTildeInPath: String {
        (self.path as NSString).abbreviatingWithTildeInPath
    }
}
