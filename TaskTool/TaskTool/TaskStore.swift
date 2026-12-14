//
//  TaskStore.swift
//  TaskTool
//
//  Created by Mikkel Lund Lindemark on 22/01/2026.
//

import Foundation
import Combine
import TaskToolCore

protocol TaskStoreGitService: Actor {
    func clone(remoteURL: String, to directory: URL, token: String) async throws
    func open(remoteURL: String, at directory: URL) async throws
    func sync() async throws
    func recover() async throws
    func updateToken(_ token: String) async throws
    func disconnect() async throws
    func relocate(from source: URL, to directory: URL, remoteURL: String) async throws
}

extension GitSyncClient: TaskStoreGitService {}

protocol GitCheckoutFolderAccess {
    func start(_ url: URL) -> Bool
    func stop(_ url: URL)
    func bookmark(_ url: URL) throws -> Data
    func resolve(_ data: Data) throws -> (url: URL, stale: Bool)
}

struct SecurityScopedGitCheckoutAccess: GitCheckoutFolderAccess {
    func start(_ url: URL) -> Bool { url.startAccessingSecurityScopedResource() }
    func stop(_ url: URL) { url.stopAccessingSecurityScopedResource() }
    func bookmark(_ url: URL) throws -> Data {
        try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
    }
    func resolve(_ data: Data) throws -> (url: URL, stale: Bool) {
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
        return (url, stale)
    }
}

/// Debug-only logging. The `@autoclosure` defers string interpolation so the
/// (sometimes expensive, e.g. array-mapping) message is never built in Release builds.
@inline(__always)
func debugLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    print(message())
    #endif
}

/// A transient, undoable delete action surfaced as a toast (see `TaskStore.pendingUndo`).
/// The toast auto-dismisses after a few seconds; tapping "Undo" before then runs `undo`.
struct PendingUndo: Identifiable {
    let id = UUID()
    let message: String
    let undo: () -> Void
}

enum TaskStoreError: LocalizedError {
    case storageUnavailable
    case taskNotFound(UUID)
    case gitOperationInProgress
    case gitRecoveryRequired
    case checkoutDestinationExists
    case checkoutAccessDenied

    var errorDescription: String? {
        switch self {
        case .storageUnavailable:
            return "Task storage is unavailable."
        case .taskNotFound(let id):
            return "Task \(id.uuidString) is no longer available."
        case .gitOperationInProgress:
            return "Wait for the Git operation to finish before editing tasks."
        case .gitRecoveryRequired:
            return "Recover the interrupted Git sync before editing tasks."
        case .checkoutDestinationExists:
            return "The checkout folder already exists. Choose another parent folder; existing folders are never overwritten."
        case .checkoutAccessDenied:
            return "Access to the checkout folder was denied. Choose the folder again to grant access."
        }
    }
}

enum GitSyncVisualState: Equatable {
    case syncing
    case attention
    case pendingChanges
    case synced
    case idle
}

@MainActor
class TaskStore: ObservableObject {
    @Published var plans: [Plan] = []
    @Published var tasks: [Task] = []
    @Published var archivedTasks: [Task] = []
    @Published var storageURL: URL?
    @Published var settings: Settings = Settings()
    @Published var pendingUndo: PendingUndo?
    @Published var outlookCaptureNotice: OutlookCaptureNotice?
    @Published private(set) var isSyncing = false
    @Published private(set) var gitRemoteURL: String?
    @Published private(set) var gitSyncMessage = "Git sync is not configured."
    @Published private(set) var gitSyncInvalidFilePath: String?
    @Published private(set) var gitSyncDiagnosticDetail: String?
    @Published private(set) var gitSyncConflicts: [String] = []
    @Published private(set) var needsGitRecovery = false
    @Published private(set) var gitStorageUnavailable = false
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var hasPendingLocalChanges = false
    @Published private(set) var lastGitSyncFailed = false

    var gitSyncVisualState: GitSyncVisualState {
        if isSyncing { return .syncing }
        if needsGitRecovery || gitStorageUnavailable || !gitSyncConflicts.isEmpty || lastGitSyncFailed {
            return .attention
        }
        if hasPendingLocalChanges { return .pendingChanges }
        if lastSyncedAt != nil { return .synced }
        return .idle
    }

    var canEditStorage: Bool { !isSyncing && !needsGitRecovery && !gitStorageUnavailable }
    var hasExternalGitCheckout: Bool { defaults.data(forKey: "gitSyncCheckoutBookmark") != nil }
    var canRelocateGitCheckout: Bool {
        gitRemoteURL != nil && storageURL != nil && !isSyncing && !needsGitRecovery && openEditors.isEmpty
    }
    
    private let fileManager = FileManager.default
    private let gitClient: any TaskStoreGitService
    private let defaults: UserDefaults
    private let gitRepositoriesURL: URL?
    private let checkoutAccess: any GitCheckoutFolderAccess
    private var checkoutScope: URL?
    private var didLoadStoredLocation = false
    private var isLoadingData = false
    private var openEditors: Set<UUID> = []
    private lazy var autoSync = AutoSyncScheduler(
        canSync: { [weak self] in
            guard let self else { return false }
            return self.gitRemoteURL != nil && self.canEditStorage && self.openEditors.isEmpty
        },
        sync: { [weak self] in await self?.syncGit() }
    )
    private var fileWatcher: DispatchSourceFileSystemObject?
    private var planWatchers: [String: DispatchSourceFileSystemObject] = [:]  // keyed by plan folder name
    private var isSaving = false  // Flag to prevent reload during save
    private var pendingUndoDismissWorkItem: DispatchWorkItem?
    private var reloadDebounceWork: DispatchWorkItem?  // Debounce rapid file system events
    private var savingWorkItem: DispatchWorkItem?  // Single cancellable timer for isSaving reset

    init(
        gitClient: any TaskStoreGitService = GitSyncClient(),
        defaults: UserDefaults = .standard,
        gitRepositoriesURL: URL? = nil,
        checkoutAccess: (any GitCheckoutFolderAccess)? = nil
    ) {
        self.gitClient = gitClient
        self.defaults = defaults
        self.checkoutAccess = checkoutAccess ?? SecurityScopedGitCheckoutAccess()
        self.gitRepositoriesURL = gitRepositoriesURL ?? FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first?.appendingPathComponent("TaskTool/GitRepositories", isDirectory: true)
    }

    func setStorageLocation(_ url: URL) {
        guard canEditStorage, gitRemoteURL == nil else { return }
        debugLog("📍 setStorageLocation called with: \(url.path)")
        
        // Start accessing security-scoped resource
        guard url.startAccessingSecurityScopedResource() else {
            debugLog("❌ Failed to access security-scoped resource")
            return
        }
        
        debugLog("✅ Successfully accessed security-scoped resource")
        
        self.storageURL = url
        
        // Save bookmark for future access
        do {
            let bookmarkData = try url.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            defaults.set(bookmarkData, forKey: "storageLocationBookmark")
            debugLog("✅ Saved security-scoped bookmark")
        } catch {
            debugLog("❌ Failed to create bookmark: \(error)")
        }
        
        loadAllData()
        startWatching()
    }
    
    func loadStoredLocation() {
        guard !didLoadStoredLocation else { return }
        didLoadStoredLocation = true
        if defaults.string(forKey: "gitSyncRepositoryID") != nil {
            _Concurrency.Task { await restoreGitSync() }
            return
        }
        loadBookmarkedLocation()
    }

    private func loadBookmarkedLocation() {
        guard let bookmarkData = defaults.data(forKey: "storageLocationBookmark") else {
            return
        }
        
        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            
            guard url.startAccessingSecurityScopedResource() else {
                debugLog("Failed to access stored location")
                return
            }
            
            if isStale {
                // Bookmark is stale (e.g. volume remounted, file moved). Refresh it.
                debugLog("⚠️ Bookmark is stale, refreshing...")
                if let freshData = try? url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                ) {
                    defaults.set(freshData, forKey: "storageLocationBookmark")
                    debugLog("✅ Refreshed security-scoped bookmark")
                }
            }

            self.storageURL = url
            loadAllData()
            if canEditStorage { startWatching() }
        } catch {
            debugLog("Failed to resolve bookmark: \(error)")
        }
    }

    func configureGitSync(remoteURL: String, token: String, checkoutParent: URL? = nil) async {
        guard canEditStorage, gitRemoteURL == nil else { return }
        var grantedParent: URL?
        defer { if let grantedParent { checkoutAccess.stop(grantedParent) } }
        do {
            let remote = try GitSyncClient.canonicalRemoteURL(remoteURL.trimmingCharacters(in: .whitespacesAndNewlines))
            let id = UUID().uuidString
            let directory: URL
            let bookmark: Data?
            if let parent = checkoutParent {
                guard checkoutAccess.start(parent) else { throw TaskStoreError.checkoutAccessDenied }
                grantedParent = parent
                directory = try externalCheckoutDirectory(parent: parent, remote: remote)
                bookmark = try checkoutAccess.bookmark(parent)
            } else {
                guard let root = gitRepositoriesURL else { throw TaskStoreError.storageUnavailable }
                try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
                directory = root.appendingPathComponent(id, isDirectory: true)
                bookmark = nil
            }
            beginGitOperation("Cloning repository...")
            defer { endGitOperation() }
            try await gitClient.clone(remoteURL: remote, to: directory, token: token)
            defaults.set(remote, forKey: "gitSyncRemoteURL")
            defaults.set(id, forKey: "gitSyncRepositoryID")
            saveCheckoutLocation(parent: grantedParent, bookmark: bookmark, name: directory.lastPathComponent)
            grantedParent = nil
            storageURL = directory
            gitRemoteURL = remote
            gitStorageUnavailable = false
            lastSyncedAt = Date()
            hasPendingLocalChanges = false
            lastGitSyncFailed = false
            autoSync.setPaused(false)
            autoSync.requestSync()
            gitSyncMessage = "Connected. Automatic sync is enabled while the app is active."
        } catch {
            showGitFailure(error)
        }
    }

    func restoreGitSync() async {
        guard !isSyncing else { return }
        guard let id = defaults.string(forKey: "gitSyncRepositoryID"),
              UUID(uuidString: id) != nil,
              let remote = defaults.string(forKey: "gitSyncRemoteURL"),
              let root = gitRepositoriesURL else {
            gitSyncMessage = "Git storage configuration is incomplete. Disconnect it to return to your previous folder."
            gitRemoteURL = defaults.string(forKey: "gitSyncRemoteURL") ?? "Unavailable"
            gitStorageUnavailable = true
            return
        }
        beginGitOperation("Opening repository...")
        defer { endGitOperation() }
        gitRemoteURL = remote
        gitStorageUnavailable = true
        var grantedParent: URL?
        defer { if let grantedParent { checkoutAccess.stop(grantedParent) } }
        do {
            let directory: URL
            var refreshedBookmark: Data?
            if let bookmark = defaults.data(forKey: "gitSyncCheckoutBookmark") {
                let resolved = try checkoutAccess.resolve(bookmark)
                guard checkoutAccess.start(resolved.url) else { throw TaskStoreError.checkoutAccessDenied }
                grantedParent = resolved.url
                guard let name = defaults.string(forKey: "gitSyncCheckoutName"),
                      !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\") else {
                    throw TaskStoreError.storageUnavailable
                }
                directory = resolved.url.appendingPathComponent(name, isDirectory: true)
                refreshedBookmark = resolved.stale ? try checkoutAccess.bookmark(resolved.url) : bookmark
            } else {
                directory = root.appendingPathComponent(id, isDirectory: true)
            }
            storageURL = directory
            // Retain folder access even if invalid task metadata prevents opening.
            saveCheckoutLocation(parent: grantedParent, bookmark: refreshedBookmark, name: directory.lastPathComponent)
            grantedParent = nil
            try await gitClient.open(remoteURL: remote, at: directory)
            gitStorageUnavailable = false
            autoSync.requestSync()
            gitSyncMessage = "Ready to sync."
        } catch {
            showGitFailure(error)
        }
    }

    func relocateGitCheckout(to parent: URL) async {
        guard canRelocateGitCheckout, let source = storageURL, let remote = gitRemoteURL else { return }
        var granted = false
        defer { if granted { checkoutAccess.stop(parent) } }
        do {
            guard checkoutAccess.start(parent) else { throw TaskStoreError.checkoutAccessDenied }
            granted = true
            let destination = try externalCheckoutDirectory(parent: parent, remote: remote)
            let bookmark = try checkoutAccess.bookmark(parent)
            let conflicts = gitSyncConflicts
            beginGitOperation("Copying checkout. Keep other editors and Git tools paused...")
            defer {
                gitSyncConflicts = conflicts
                endGitOperation()
            }
            try await gitClient.relocate(from: source, to: destination, remoteURL: remote)
            saveCheckoutLocation(parent: parent, bookmark: bookmark, name: destination.lastPathComponent)
            granted = false
            storageURL = destination
            gitStorageUnavailable = false
            gitSyncMessage = "Checkout relocated. The previous folder is retained as a backup; edit only the new checkout."
        } catch { showGitFailure(error) }
    }

    private func externalCheckoutDirectory(parent: URL, remote: String) throws -> URL {
        guard parent.isFileURL, let url = URL(string: remote) else { throw TaskStoreError.storageUnavailable }
        let name = url.deletingPathExtension().lastPathComponent
        let destination = parent.appendingPathComponent(name, isDirectory: true)
        guard !fileManager.fileExists(atPath: destination.path) else { throw TaskStoreError.checkoutDestinationExists }
        return destination
    }

    private func saveCheckoutLocation(parent: URL?, bookmark: Data?, name: String) {
        if let checkoutScope { checkoutAccess.stop(checkoutScope) }
        checkoutScope = parent
        defaults.set(bookmark, forKey: "gitSyncCheckoutBookmark")
        defaults.set(parent == nil ? nil : name, forKey: "gitSyncCheckoutName")
    }

    func syncGit() async {
        guard gitRemoteURL != nil, canEditStorage else { return }
        autoSync.recordSyncAttempt()
        beginGitOperation("Syncing...")
        defer { endGitOperation() }
        do {
            try await gitClient.sync()
            autoSync.setPaused(false)
            lastSyncedAt = Date()
            hasPendingLocalChanges = false
            lastGitSyncFailed = false
            gitSyncMessage = "Synced successfully."
            gitSyncInvalidFilePath = nil
            gitSyncDiagnosticDetail = nil
        } catch {
            showGitFailure(error)
        }
    }

    func recoverGitSync() async {
        guard gitRemoteURL != nil, needsGitRecovery, !isSyncing else { return }
        beginGitOperation("Recovering interrupted sync...")
        defer { endGitOperation() }
        do {
            try await gitClient.recover()
            needsGitRecovery = false
            gitStorageUnavailable = false
            autoSync.setPaused(false)
            autoSync.requestSync()
            gitSyncMessage = "Recovery completed. Sync again to publish local commits."
        } catch {
            showGitFailure(error)
        }
    }

    func updateGitToken(_ token: String) async {
        guard gitRemoteURL != nil, !isSyncing else { return }
        beginGitOperation("Updating token...")
        defer { endGitOperation() }
        do {
            try await gitClient.updateToken(token)
            autoSync.requestSync()
            gitSyncMessage = "Token updated."
        } catch {
            showGitFailure(error)
        }
    }

    func disconnectGitSync() async {
        guard gitRemoteURL != nil, !isSyncing else { return }
        beginGitOperation("Disconnecting...")
        defer { endGitOperation() }
        do {
            try await gitClient.disconnect()
            defaults.removeObject(forKey: "gitSyncRemoteURL")
            defaults.removeObject(forKey: "gitSyncRepositoryID")
            saveCheckoutLocation(parent: nil, bookmark: nil, name: "")
            gitRemoteURL = nil
            needsGitRecovery = false
            gitStorageUnavailable = false
            lastSyncedAt = nil
            hasPendingLocalChanges = false
            lastGitSyncFailed = false
            autoSync.setPaused(false)
            autoSync.recordSyncAttempt()
            storageURL = nil
            plans = []
            tasks = []
            archivedTasks = []
            settings = Settings()
            loadBookmarkedLocation()
            gitSyncMessage = "Disconnected. The Git checkout and its local commits are retained."
        } catch {
            showGitFailure(error)
        }
    }

    private func beginGitOperation(_ message: String) {
        isSyncing = true
        lastGitSyncFailed = false
        gitSyncMessage = message
        gitSyncConflicts = []
        dismissPendingUndo()
        stopWatching()
        savingWorkItem?.cancel()
        savingWorkItem = nil
        isSaving = true
    }

    private func endGitOperation() {
        isSyncing = false
        isSaving = false
        guard !needsGitRecovery && !gitStorageUnavailable else { return }
        loadAllData()
        if storageURL != nil { startWatching() }
    }

    private func showGitFailure(_ error: Error) {
        lastGitSyncFailed = true
        gitSyncInvalidFilePath = nil
        gitSyncDiagnosticDetail = nil
        if let error = error as? TaskStoreError {
            gitSyncMessage = error.localizedDescription
        } else if let failure = error as? GitSyncFailure {
            gitSyncConflicts = failure.conflicts
            needsGitRecovery = needsGitRecovery || failure.requiresRecovery
            if let invalidPath = failure.invalidFilePath {
                gitSyncInvalidFilePath = invalidPath
                if let storageURL,
                   let data = try? Data(contentsOf: storageURL.appendingPathComponent(invalidPath)),
                   let detail = GitSyncClient.diagnoseInvalidFile(path: invalidPath, data: data) {
                    gitSyncDiagnosticDetail = detail
                    gitSyncMessage = "\(invalidPath): \(detail)"
                } else {
                    gitSyncMessage = failure.message
                }
            } else {
                gitSyncMessage = failure.message
            }
            if !failure.conflicts.isEmpty || failure.requiresRecovery { autoSync.setPaused(true) }
        } else {
            gitSyncMessage = "Git setup or sync failed. Check storage access and repository configuration."
        }
    }

    /// URL of the file currently blocking Git sync validation, if any.
    var gitSyncInvalidFileURL: URL? {
        guard let storageURL, let path = gitSyncInvalidFilePath else { return nil }
        return storageURL.appendingPathComponent(path)
    }

    /// Attempts to auto-repair a quarantined file (e.g. mismatched `plan:` header) and re-sync.
    func repairInvalidSyncFileAndResync() async {
        guard let storageURL, let path = gitSyncInvalidFilePath else { return }
        markSaving()
        if GitSyncClient.repairPlanMismatchIfPossible(at: storageURL, relativePath: path) {
            gitSyncInvalidFilePath = nil
            gitSyncDiagnosticDetail = nil
            loadAllData()
            await syncGit()
        } else {
            gitSyncMessage = "Could not auto-repair \(path). Open the file to fix: \(gitSyncDiagnosticDetail ?? "check YAML frontmatter")."
        }
    }

    /// Writes/updates `AGENTS.md` in the workspace root so AI agents always see current plans, statuses, tags, and rules.
    func regenerateAgentsMarkdown() {
        guard let storageURL else { return }
        let content = AgentsMarkdownGenerator.generate(plans: plans, settings: settings)
        let url = storageURL.appendingPathComponent(AgentsMarkdownGenerator.fileName)
        if (try? String(contentsOf: url, encoding: .utf8)) == content { return }
        markSaving()
        try? content.write(to: url, atomically: false, encoding: .utf8)
    }

    /// Appends a structured worklog entry (and optional links / agentState transition) to a task.
    func appendWorklog(
        to task: Task,
        author: String,
        note: String,
        links: [String] = [],
        agentState: AgentState? = nil
    ) throws {
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedNote.isEmpty else { return }
        var updated = task
        updated.worklog.append(WorklogEntry(date: Date(), author: author, note: trimmedNote))
        for link in links {
            let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !updated.links.contains(trimmed) {
                updated.links.append(trimmed)
            }
        }
        if let agentState {
            updated.agentState = agentState
        }
        try updateTask(updated)
    }

    func setAutoSyncActive(_ active: Bool) {
        autoSync.setActive(active)
    }

    func setAutoSyncEditor(_ id: UUID, isOpen: Bool) {
        if isOpen { openEditors.insert(id) } else { openEditors.remove(id) }
    }

    private func requireWritableStorage() throws {
        if isSyncing { throw TaskStoreError.gitOperationInProgress }
        if needsGitRecovery { throw TaskStoreError.gitRecoveryRequired }
        if gitStorageUnavailable { throw TaskStoreError.storageUnavailable }
    }

    func dismissOutlookCaptureNotice() {
        outlookCaptureNotice = nil
    }

    func showOutlookEmailDropError(_ message: String) {
        showOutlookCaptureError(message)
    }

    func captureOutlookEmail(data: Data) {
        do {
            let message = try OutlookEmailMessage(data: data)
            let task = try createInboxTask(for: message)
            let notice = message.bodyDiagnostic.map { " Captured without body. \($0)" } ?? ""
            outlookCaptureNotice = OutlookCaptureNotice(
                title: message.bodyDiagnostic == nil ? "Task captured" : "Task captured without email body",
                message: "Created “\(task.title)” in \(task.plan)." + notice,
                isError: message.bodyDiagnostic != nil
            )
        } catch {
            showOutlookCaptureError(error.localizedDescription)
        }
    }

    func createInboxTask(for message: OutlookEmailMessage) throws -> Task {
        guard storageURL != nil else {
            throw OutlookEmailDropError.storageUnavailable
        }

        let inboxPlan: Plan
        if let existingInbox = plans.first(where: {
            $0.name.localizedCaseInsensitiveCompare("Inbox") == .orderedSame
        }) {
            inboxPlan = existingInbox
        } else {
            let newInbox = Plan(name: "Inbox", color: "gray")
            try createPlan(newInbox)
            guard let createdInbox = plans.first(where: { $0.name == newInbox.name }) else {
                throw OutlookEmailDropError.storageUnavailable
            }
            inboxPlan = createdInbox
        }

        guard let initialStatus = inboxPlan.statuses
            .sorted(by: { $0.order < $1.order })
            .first(where: { !$0.isDoneStatus }) else {
            throw OutlookEmailDropError.inboxHasNoStatuses
        }

        let task = Task(
            title: message.subject,
            plan: inboxPlan.name,
            status: initialStatus.name,
            tags: ["E-Mail"],
            body: message.taskBody
        )
        try createTask(task)
        return tasks.first(where: { $0.id == task.id }) ?? task
    }

    private func showOutlookCaptureError(_ message: String) {
        outlookCaptureNotice = OutlookCaptureNotice(
            title: "Couldn't capture Outlook message",
            message: message,
            isError: true
        )
    }
    
    func loadAllData() {
        guard canEditStorage else { return }
        guard let storageURL = storageURL else { return }
        isLoadingData = true
        defer { isLoadingData = false }
        
        plans = []
        tasks = []
        archivedTasks = []
        
        // Load settings first
        loadSettings()
        
        guard let planFolders = try? fileManager.contentsOfDirectory(
            at: storageURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        
        for planFolder in planFolders {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: planFolder.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            
            let planName = planFolder.lastPathComponent
            
            let planFile = planFolder.appendingPathComponent("plan.yaml")
            
            // Only treat directories that have a plan.yaml as plans.
            // Stray folders (.git, backups, etc.) are silently skipped.
            guard fileManager.fileExists(atPath: planFile.path) else { continue }
            
            if let plan = loadPlan(from: planFile, name: planName) {
                plans.append(plan)
            }
            
            loadTasks(from: planFolder, planName: planName)
            loadArchivedTasks(from: planFolder, planName: planName)
        }
        
        // Apply order from settings
        applyPlanOrder()

        // Deduplicate tasks that share a UUID.  When the same task appears in multiple plan
        // folders (e.g. a cloud-sync conflict after a rename), prefer the copy whose plan is
        // listed in settings.planOrder ("canonical"). Fall back to newest `updated` as a
        // tie-breaker when both (or neither) copies are canonical.
        let canonicalPlanNames = Set(settings.planOrder)
        var seen: [UUID: Task] = [:]
        var movedAwayFrom = Set<String>()   // plan names whose tasks were displaced by a canonical copy

        for task in tasks {
            if let existing = seen[task.id] {
                let taskCanonical     = canonicalPlanNames.contains(task.plan)
                let existingCanonical = canonicalPlanNames.contains(existing.plan)
                // Canonical always beats non-canonical; tie-break on newest `updated`.
                let preferNew = taskCanonical != existingCanonical
                    ? taskCanonical
                    : task.updated > existing.updated
                if preferNew {
                    movedAwayFrom.insert(existing.plan)
                    seen[task.id] = task
                } else {
                    movedAwayFrom.insert(task.plan)
                }
            } else {
                seen[task.id] = task
            }
        }
        if seen.count != tasks.count {
            debugLog("⚠️ Deduplicated \(tasks.count - seen.count) task(s) with duplicate UUIDs")
            tasks = Array(seen.values)
        }

        let activeTaskIDs = Set(tasks.map(\.id))
        var seenArchivedTaskIDs = activeTaskIDs
        archivedTasks = archivedTasks.filter { seenArchivedTaskIDs.insert($0.id).inserted }

        // Remove non-canonical plans whose tasks were entirely absorbed by canonical equivalents.
        // This collapses ghost folders left behind by cloud-sync conflicts after a rename or
        // delete, while keeping genuinely new external plans (empty or with unique tasks).
        if !canonicalPlanNames.isEmpty {
            plans = plans.filter { canonicalPlanNames.contains($0.name) || !movedAwayFrom.contains($0.name) }
        }

        // Keep plan-level directory watchers in sync with the current plan list.
        updatePlanWatchers()
    }
    
    private func loadSettings() {
        guard let storageURL = storageURL else { return }
        let settingsFile = storageURL.appendingPathComponent("settings.yaml")
        
        debugLog("📁 Loading settings from: \(settingsFile.path)")
        
        if fileManager.fileExists(atPath: settingsFile.path),
           let content = try? String(contentsOf: settingsFile, encoding: .utf8),
           let loadedSettings = try? MarkdownParser.parseSettings(from: content) {
            settings = loadedSettings
            debugLog("✅ Settings loaded: \(settings.planOrder)")
        } else {
            // Create default settings file if it doesn't exist
            settings = Settings()
            debugLog("📝 Creating default settings file")
            try? saveSettings()
        }
    }
    
    func saveSettings() throws {
        try requireWritableStorage()
        guard let storageURL = storageURL else { return }
        let settingsFile = storageURL.appendingPathComponent("settings.yaml")
        let content = MarkdownParser.serializeSettings(settings)
        debugLog("💾 Saving settings: \(settings.planOrder)")
        
        markSaving()
        try content.write(to: settingsFile, atomically: false, encoding: .utf8)
        regenerateAgentsMarkdown()
        
        debugLog("✅ Settings saved to: \(settingsFile.path)")
    }
    
    /// Suppresses file-watcher reloads for 2.5 s — long enough for OneDrive to finish syncing.
    /// Each call cancels the previous timer, so consecutive saves extend the window correctly.
    private func markSaving() {
        if !isLoadingData && gitRemoteURL != nil {
            hasPendingLocalChanges = true
            autoSync.recordEdit()
        }
        isSaving = true
        // Cancel any reload that was queued before this write started.
        reloadDebounceWork?.cancel()
        reloadDebounceWork = nil
        // Cancel the previous reset timer and start a fresh one from now.
        savingWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.isSaving = false
        }
        savingWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }
    
    private func applyPlanOrder() {
        debugLog("📊 applyPlanOrder called")
        debugLog("📊 Settings planOrder: \(settings.planOrder)")
        debugLog("📊 Current plans before ordering: \(plans.map { "\($0.name): \($0.order)" })")
        
        // Create a dictionary for quick lookup
        var planDict: [String: Plan] = [:]
        for plan in plans {
            planDict[plan.name] = plan
        }
        
        // Reorder based on settings
        var orderedPlans: [Plan] = []
        var assignedOrder = 0
        
        // First, add plans that are in the settings order
        for planName in settings.planOrder {
            if var plan = planDict[planName] {
                plan.order = assignedOrder
                orderedPlans.append(plan)
                planDict.removeValue(forKey: planName)
                assignedOrder += 1
            }
        }
        
        // Then, add any remaining plans (new ones not in settings yet)
        for (_, var plan) in planDict.sorted(by: { $0.value.created < $1.value.created }) {
            plan.order = assignedOrder
            orderedPlans.append(plan)
            assignedOrder += 1
        }
        
        plans = orderedPlans
        debugLog("📊 Plans after ordering: \(plans.map { "\($0.name): \($0.order)" })")
    }
    
    private func loadPlan(from url: URL, name: String) -> Plan? {
        guard let content = try? String(contentsOf: url, encoding: .utf8),
              let plan = try? MarkdownParser.parsePlan(from: content, name: name) else {
            return Plan(name: name)
        }
        return plan
    }
    
    private func loadTasks(from planFolder: URL, planName: String) {
        guard let taskFiles = try? fileManager.contentsOfDirectory(
            at: planFolder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        
        for taskFile in taskFiles where taskFile.pathExtension == "md" && taskFile.lastPathComponent != "plan.yaml" {
            if let task = loadTask(from: taskFile, planName: planName) {
                tasks.append(task)
            }
        }
    }

    private func loadArchivedTasks(from planFolder: URL, planName: String) {
        let archiveFolder = planFolder.appendingPathComponent("Archived")
        guard let enumerator = fileManager.enumerator(
            at: archiveFolder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }

        for case let taskFile as URL in enumerator where taskFile.pathExtension == "md" {
            if let task = loadTask(from: taskFile, planName: planName) {
                archivedTasks.append(task)
            }
        }
    }

    private func loadTask(from taskFile: URL, planName: String) -> Task? {
        guard let content = try? String(contentsOf: taskFile, encoding: .utf8),
              let task = try? MarkdownParser.parseTask(from: content, plan: planName) else {
            return nil
        }

        guard MarkdownParser.containsLegacyPingRecords(in: content) else { return task }
        markSaving()
        do {
            let migratedContent = MarkdownParser.serializeTask(task)
            try migratedContent.write(to: taskFile, atomically: false, encoding: .utf8)
        } catch {
            debugLog("⚠️ Failed to migrate ping history for '\(task.title)': \(error.localizedDescription)")
        }
        return task
    }
    
    func createPlan(_ plan: Plan) throws {
        try requireWritableStorage()
        debugLog("📝 createPlan called for: \(plan.name)")
        guard let storageURL = storageURL else {
            debugLog("❌ storageURL is nil")
            return
        }
        
        debugLog("📂 Storage URL: \(storageURL.path)")
        
        // Assign order based on current plan count
        var newPlan = plan
        newPlan.order = plans.count
        
        let planFolder = storageURL.appendingPathComponent(newPlan.folderName)
        debugLog("📁 Creating folder at: \(planFolder.path)")
        
        try fileManager.createDirectory(at: planFolder, withIntermediateDirectories: true)
        debugLog("✅ Folder created successfully")
        
        let planFile = planFolder.appendingPathComponent("plan.yaml")
        let content = MarkdownParser.serializePlan(newPlan)
        
        debugLog("📄 Writing plan.yaml to: \(planFile.path)")
        markSaving()
        try content.write(to: planFile, atomically: false, encoding: .utf8)
        debugLog("✅ Plan file written successfully")
        
        plans.append(newPlan)
        
        // Start watching the new plan directory right away so external task changes are detected.
        if fileWatcher != nil,
           let watcher = makeDirectoryWatcher(for: storageURL.appendingPathComponent(newPlan.folderName)) {
            planWatchers[newPlan.folderName] = watcher
        }
        
        // Update settings with new plan order
        settings.planOrder.append(newPlan.name)
        try saveSettings()
        
        debugLog("✅ Plan added to plans array. Total plans: \(plans.count)")
    }

    func suggestedDuplicatePlanName(for baseName: String) -> String {
        let existingNames = Set(plans.map { $0.name.lowercased() })
        let firstCandidate = "\(baseName) Copy"
        if !existingNames.contains(firstCandidate.lowercased()) {
            return firstCandidate
        }
        var suffix = 2
        while existingNames.contains("\(baseName) Copy \(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(baseName) Copy \(suffix)"
    }

    @discardableResult
    func duplicatePlan(
        _ source: Plan,
        newName: String,
        description: String? = nil,
        color: String? = nil
    ) throws -> Plan {
        let trimmedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw NSError(
                domain: "TaskStore",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Plan name cannot be empty"]
            )
        }
        if plans.contains(where: { $0.name.lowercased() == trimmedName.lowercased() }) {
            throw NSError(
                domain: "TaskStore",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "A plan named '\(trimmedName)' already exists"]
            )
        }

        let copiedStatuses = source.statuses
            .sorted(by: { $0.order < $1.order })
            .map { status in
                Plan.TaskStatus(
                    id: UUID(),
                    name: status.name,
                    color: status.color,
                    order: status.order
                )
            }

        let duplicatedPlan = Plan(
            id: UUID(),
            name: trimmedName,
            color: color ?? source.color,
            created: Date(),
            description: description ?? source.description,
            statuses: copiedStatuses.isEmpty ? Plan.defaultStatuses() : copiedStatuses,
            order: plans.count
        )

        try createPlan(duplicatedPlan)
        return plans.last ?? duplicatedPlan
    }

    // MARK: - Getting Things Done (GTD) Template

    static let gettingThingsDoneTemplateTags: [String] = [
        "@calls", "@computer", "@errands", "@agenda", "quick-win", "weekly-review"
    ]

    static func gettingThingsDoneTemplatePlans() -> [Plan] {
        [
            Plan(
                name: "Inbox",
                color: "blue",
                description: "Capture everything first; clarify and move to the right list",
                statuses: [
                    Plan.TaskStatus(name: "To Process", color: "gray", order: 0),
                    Plan.TaskStatus(name: "Clarified", color: "blue", order: 1),
                    Plan.TaskStatus(name: "Done", color: "green", order: 2)
                ]
            ),
            Plan(
                name: "Next Actions",
                color: "green",
                description: "Concrete, actionable next steps ready to work on",
                statuses: [
                    Plan.TaskStatus(name: "To Do", color: "gray", order: 0),
                    Plan.TaskStatus(name: "In Progress", color: "blue", order: 1),
                    Plan.TaskStatus(name: "Done", color: "green", order: 2)
                ]
            ),
            Plan(
                name: "Waiting For",
                color: "orange",
                description: "Delegated tasks and items blocked on others",
                statuses: [
                    Plan.TaskStatus(name: "Waiting", color: "orange", order: 0),
                    Plan.TaskStatus(name: "Follow Up", color: "red", order: 1),
                    Plan.TaskStatus(name: "Done", color: "green", order: 2)
                ]
            ),
            Plan(
                name: "Projects",
                color: "purple",
                description: "Multi-step outcomes requiring more than one action",
                statuses: [
                    Plan.TaskStatus(name: "Planning", color: "gray", order: 0),
                    Plan.TaskStatus(name: "Active", color: "purple", order: 1),
                    Plan.TaskStatus(name: "Review", color: "orange", order: 2),
                    Plan.TaskStatus(name: "Done", color: "green", order: 3)
                ]
            ),
            Plan(
                name: "Someday Maybe",
                color: "gray",
                description: "Ideas and future possibilities to revisit during weekly reviews",
                statuses: [
                    Plan.TaskStatus(name: "Ideas", color: "gray", order: 0),
                    Plan.TaskStatus(name: "Exploring", color: "blue", order: 1),
                    Plan.TaskStatus(name: "Done", color: "green", order: 2)
                ]
            )
        ]
    }

    /// Creates the Getting Things Done (GTD) folder structure (`plan.yaml` per GTD list
    /// plus starter context tags in `settings.yaml`), skipping any plan that already exists.
    func applyGettingThingsDoneTemplate() throws {
        try requireWritableStorage()
        guard storageURL != nil else { return }

        let existingNames = Set(plans.map { $0.name.lowercased() })
        for templatePlan in Self.gettingThingsDoneTemplatePlans() {
            if !existingNames.contains(templatePlan.name.lowercased()) {
                try createPlan(templatePlan)
            }
        }
        try registerTags(Self.gettingThingsDoneTemplateTags)
    }
    
    func movePlan(fromID sourceID: UUID, toID targetID: UUID) throws {
        guard sourceID != targetID else { return }
        try requireWritableStorage()
        var sortedPlans = plans.sorted(by: { $0.order < $1.order })
        guard let sourceIndex = sortedPlans.firstIndex(where: { $0.id == sourceID }),
              let targetIndex = sortedPlans.firstIndex(where: { $0.id == targetID }) else {
            return
        }
        let moved = sortedPlans.remove(at: sourceIndex)
        sortedPlans.insert(moved, at: targetIndex)
        try applyPlanOrder(sortedPlans)
    }

    func movePlan(id: UUID, offset: Int) throws {
        try requireWritableStorage()
        var sortedPlans = plans.sorted(by: { $0.order < $1.order })
        guard let currentIndex = sortedPlans.firstIndex(where: { $0.id == id }) else { return }
        let newIndex = max(0, min(sortedPlans.count - 1, currentIndex + offset))
        guard newIndex != currentIndex else { return }
        let moved = sortedPlans.remove(at: currentIndex)
        sortedPlans.insert(moved, at: newIndex)
        try applyPlanOrder(sortedPlans)
    }

    func movePlans(fromOffsets source: IndexSet, toOffset destination: Int) throws {
        try requireWritableStorage()
        var sortedPlans = plans.sorted(by: { $0.order < $1.order })
        let moving = source.sorted().compactMap { $0 < sortedPlans.count ? sortedPlans[$0] : nil }
        let removedBeforeDestination = source.filter { $0 < destination }.count
        for index in source.sorted(by: >) where index < sortedPlans.count {
            sortedPlans.remove(at: index)
        }
        let targetIndex = max(0, min(sortedPlans.count, destination - removedBeforeDestination))
        sortedPlans.insert(contentsOf: moving, at: targetIndex)
        try applyPlanOrder(sortedPlans)
    }

    private func applyPlanOrder(_ orderedPlans: [Plan]) throws {
        var updated = orderedPlans
        for index in updated.indices {
            updated[index].order = index
        }
        plans = updated
        settings.planOrder = updated.map(\.name)
        try saveSettings()
    }

    func updatePlan(_ plan: Plan) throws {
        try requireWritableStorage()
        guard let storageURL = storageURL else { return }

        // Build a rename map: oldStatusName → newStatusName for any status whose
        // name changed (matched by UUID so adds/deletes are not confused with renames).
        let oldPlan = plans.first(where: { $0.id == plan.id })
        let oldStatusNames: [UUID: String] = Dictionary(
            uniqueKeysWithValues: (oldPlan?.statuses ?? []).map { ($0.id, $0.name) }
        )
        let renames: [String: String] = plan.statuses.reduce(into: [:]) { result, status in
            if let oldName = oldStatusNames[status.id], oldName != status.name {
                result[oldName] = status.name
            }
        }

        let planFolder = storageURL.appendingPathComponent(plan.folderName)
        let planFile = planFolder.appendingPathComponent("plan.yaml")

        let content = MarkdownParser.serializePlan(plan)
        markSaving()
        try content.write(to: planFile, atomically: false, encoding: .utf8)

        if let index = plans.firstIndex(where: { $0.id == plan.id }) {
            plans[index] = plan
        }

        // Migrate renamed statuses and stamp tasks newly entering a Done status.
        for index in tasks.indices where tasks[index].plan == plan.name {
            let oldTask = tasks[index]
            var updated = oldTask
            updated.status = renames[oldTask.status] ?? oldTask.status

            let wasDone = Self.isDoneStatus(oldTask.status, in: oldPlan?.statuses ?? [])
            let isNowDone = Self.isDoneStatus(updated.status, in: plan.statuses)
            if !wasDone && isNowDone {
                updated.completedAt = Date()
            }

            guard updated.status != oldTask.status || updated.completedAt != oldTask.completedAt else {
                continue
            }

            updated.updated = Date()
            let taskFile = resolveTaskFile(for: oldTask, in: planFolder)
                ?? planFolder.appendingPathComponent(oldTask.fileName)
            let taskContent = MarkdownParser.serializeTask(updated)
            try? taskContent.write(to: taskFile, atomically: false, encoding: .utf8)
            tasks[index] = updated
        }
    }
    
    func deletePlan(_ plan: Plan) throws {
        try requireWritableStorage()
        guard let storageURL = storageURL else { return }
        
        // Cancel the plan directory watcher before removing the folder.
        planWatchers[plan.folderName]?.cancel()
        planWatchers.removeValue(forKey: plan.folderName)
        
        markSaving()
        let planFolder = storageURL.appendingPathComponent(plan.folderName)
        try fileManager.removeItem(at: planFolder)
        
        plans.removeAll { $0.id == plan.id }
        tasks.removeAll { $0.plan == plan.name }
        archivedTasks.removeAll { $0.plan == plan.name }
        
        // Update settings
        settings.planOrder.removeAll { $0 == plan.name }
        try saveSettings()
    }

    /// Deletes a plan (and all its tasks) and offers a temporary "Undo" toast (see
    /// `pendingUndo`) that restores the plan folder, its `plan.yaml`, and every task file
    /// exactly as they were.
    func deletePlanWithUndo(_ plan: Plan) throws {
        let planTasks = tasks.filter { $0.plan == plan.name }
        try deletePlan(plan)
        offerUndo(message: "Deleted plan \"\(plan.name)\"") { [weak self] in
            try? self?.restorePlan(plan, tasks: planTasks)
        }
    }
    
    /// Rename a plan's folder and write all updated properties in a single operation.
    /// `updatedPlan` must have the new `name` (and any other changed fields) already set.
    func renamePlan(_ plan: Plan, to updatedPlan: Plan) throws {
        try requireWritableStorage()
        guard let storageURL = storageURL else { return }

        let oldName = plan.name
        let newName = updatedPlan.name
        let oldPlanFolder = storageURL.appendingPathComponent(oldName)
        let newPlanFolder = storageURL.appendingPathComponent(newName)

        // Rename the folder on disk.
        markSaving()
        try fileManager.moveItem(at: oldPlanFolder, to: newPlanFolder)

        // Write plan.yaml with all updated fields in one shot.
        let planFile = newPlanFolder.appendingPathComponent("plan.yaml")
        let content = MarkdownParser.serializePlan(updatedPlan)
        try content.write(to: planFile, atomically: false, encoding: .utf8)

        // Update in-memory plans array.
        if let index = plans.firstIndex(where: { $0.id == plan.id }) {
            plans[index] = updatedPlan
        }

        // Migrate tasks: update their plan field and rewrite task files.
        for (index, task) in tasks.enumerated() where task.plan == oldName {
            var updatedTask = task
            updatedTask.plan = newName
            tasks[index] = updatedTask

            let taskFile = newPlanFolder.appendingPathComponent(task.fileName)
            let taskContent = MarkdownParser.serializeTask(updatedTask)
            try? taskContent.write(to: taskFile, atomically: false, encoding: .utf8)
        }
        for index in archivedTasks.indices where archivedTasks[index].plan == oldName {
            archivedTasks[index].plan = newName
        }

        // Also update archived task files on disk so their frontmatter `plan:` matches
        // the renamed folder (required by GitSyncFiles validation).
        let archiveFolder = newPlanFolder.appendingPathComponent("Archived")
        if let enumerator = fileManager.enumerator(
            at: archiveFolder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "md" {
                guard let raw = try? String(contentsOf: fileURL, encoding: .utf8),
                      var archivedTask = try? MarkdownParser.parseTask(from: raw, plan: newName) else {
                    continue
                }
                archivedTask.plan = newName
                let updatedContent = MarkdownParser.serializeTask(archivedTask)
                try? updatedContent.write(to: fileURL, atomically: false, encoding: .utf8)
            }
        }

        // Update settings.yaml plan order and any explicit Overview filter.
        var settingsChanged = false
        if let index = settings.planOrder.firstIndex(of: oldName) {
            settings.planOrder[index] = newName
            settingsChanged = true
        }
        if let selectedPlanNames = settings.overviewSelectedPlanNames {
            let renamedPlanNames = selectedPlanNames.map { $0 == oldName ? newName : $0 }
            if renamedPlanNames != selectedPlanNames {
                settings.overviewSelectedPlanNames = renamedPlanNames
                settingsChanged = true
            }
        }
        if settingsChanged {
            try saveSettings()
        }

        // Replace the plan folder watcher under the new name.
        // The old file descriptor may still follow the inode after the rename,
        // but re-opening the new path is cleaner and more reliable.
        planWatchers[oldName]?.cancel()
        planWatchers.removeValue(forKey: oldName)
        if fileWatcher != nil,
           let watcher = makeDirectoryWatcher(for: newPlanFolder) {
            planWatchers[newName] = watcher
        }
    }
    
    func createTask(_ task: Task) throws {
        try requireWritableStorage()
        debugLog("📝 createTask called for: \(task.title)")
        guard let storageURL = storageURL else {
            debugLog("❌ storageURL is nil")
            return
        }
        
        let planFolder = storageURL.appendingPathComponent(task.plan)
        debugLog("📂 Plan folder: \(planFolder.path)")
        
        // Check if plan folder exists
        guard fileManager.fileExists(atPath: planFolder.path) else {
            debugLog("❌ Plan folder doesn't exist: \(planFolder.path)")
            throw NSError(domain: "TaskStore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Plan folder '\(task.plan)' does not exist"])
        }

        var taskToCreate = task
        if isDoneTask(taskToCreate), taskToCreate.completedAt == nil {
            taskToCreate.completedAt = Date()
        }

        var taskFile = planFolder.appendingPathComponent(taskToCreate.fileName)
        
        // If a file with this name already exists (two tasks with identical titles),
        // append the first 8 chars of the UUID to keep both tasks on disk.
        if fileManager.fileExists(atPath: taskFile.path) {
            let base = (taskToCreate.fileName as NSString).deletingPathExtension
            let uniqueName = "\(base)-\(taskToCreate.id.uuidString.prefix(8)).md"
            taskFile = planFolder.appendingPathComponent(uniqueName)
            debugLog("⚠️ Filename collision detected, using: \(uniqueName)")
        }
        
        debugLog("📄 Creating task file: \(taskFile.path)")
        
        let content = MarkdownParser.serializeTask(taskToCreate)
        debugLog("📝 Task content length: \(content.count) characters")
        
        markSaving()
        try content.write(to: taskFile, atomically: false, encoding: .utf8)
        debugLog("✅ Task file written successfully")

        // Guard against duplicating a task that was already added to memory
        // (e.g. if the file-watcher fired and loadAllData ran while we were writing).
        if !tasks.contains(where: { $0.id == taskToCreate.id }) {
            tasks.append(taskToCreate)
        }
        debugLog("✅ Task added to tasks array. Total tasks: \(tasks.count)")

        try? registerTags(taskToCreate.tags)
        try? registerStakeholders(stakeholderNames(in: taskToCreate))
    }

    func updateTask(_ task: Task) throws {
        try requireWritableStorage()
        guard let storageURL = storageURL else { return }
        
        // Find the old task to check if filename or plan changed
        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else {
            debugLog("❌ Task not found in tasks array")
            return
        }
        
        let oldTask = tasks[index]
        let oldPlanFolder = storageURL.appendingPathComponent(oldTask.plan)
        let newPlanFolder = storageURL.appendingPathComponent(task.plan)
        let oldTaskFile = resolveTaskFile(for: oldTask, in: oldPlanFolder)
            ?? oldPlanFolder.appendingPathComponent(oldTask.fileName)
        let newTaskFile = newPlanFolder.appendingPathComponent(task.fileName)
        
        var updatedTask = task
        updatedTask.updated = Date()
        let transitionedToDone = !isDoneTask(oldTask) && isDoneTask(updatedTask)
        if transitionedToDone {
            updatedTask.completedAt = Date()
        }
        
        let content = MarkdownParser.serializeTask(updatedTask)
        
        markSaving()
        
        if oldTask.plan != task.plan {
            debugLog("📦 Moving task from '\(oldTask.plan)' to '\(task.plan)'")
            
            // Write to new location FIRST — if this fails, old file is preserved
            try content.write(to: newTaskFile, atomically: false, encoding: .utf8)
            debugLog("✅ Task written to new plan")
            
            // Only delete old file after new file is confirmed on disk
            if fileManager.fileExists(atPath: oldTaskFile.path) {
                try fileManager.removeItem(at: oldTaskFile)
                debugLog("🗑️ Deleted old task file")
            }
        } else {
            // Unchanged title: rewrite the task's own file (it may be a `slug-<uuid8>.md` variant).
            // Otherwise write to the new filename first.
            let filenameChanged = oldTask.fileName != task.fileName
            let targetFile = filenameChanged ? newTaskFile : oldTaskFile
            try content.write(to: targetFile, atomically: false, encoding: .utf8)
            
            // If filename changed (due to title change), delete old file only after new one is written
            if filenameChanged && fileManager.fileExists(atPath: oldTaskFile.path) {
                try fileManager.removeItem(at: oldTaskFile)
            }
        }
        
        // Update in-memory array
        tasks[index] = updatedTask

        try? registerTags(updatedTask.tags)
        try? registerStakeholders(stakeholderNames(in: updatedTask))

        if transitionedToDone, let recurrence = updatedTask.recurrence {
            spawnNextRecurringTaskIfNeeded(from: updatedTask, recurrence: recurrence)
        }
    }

    private func spawnNextRecurringTaskIfNeeded(from completedTask: Task, recurrence: TaskRecurrence) {
        // Avoid duplicating if an active occurrence with the same title, plan, and cadence already exists.
        let alreadyActive = tasks.contains { existing in
            existing.id != completedTask.id
                && existing.plan == completedTask.plan
                && existing.title == completedTask.title
                && existing.recurrence == recurrence
                && !isDoneTask(existing)
        }
        guard !alreadyActive else { return }

        let plan = plans.first(where: { $0.name == completedTask.plan })
        let sortedStatuses = plan?.statuses.sorted(by: { $0.order < $1.order }) ?? []
        let initialStatus = sortedStatuses.first(where: { !$0.isDoneStatus })?.name
            ?? sortedStatuses.first?.name
            ?? "To Do"

        let referenceDate = completedTask.dueDate ?? Date()
        let nextDue = recurrence.nextDueDate(from: referenceDate)
        let resetBody = Self.resetCheckboxes(in: completedTask.body)

        let nextTask = Task(
            title: completedTask.title,
            plan: completedTask.plan,
            status: initialStatus,
            priority: completedTask.priority,
            recurrence: recurrence,
            dueDate: nextDue,
            tags: completedTask.tags,
            stakeholders: completedTask.stakeholders,
            body: resetBody
        )
        try? createTask(nextTask)
    }

    /// Resets completed Markdown task checkboxes (`- [x]` / `- [X]`) to unchecked (`- [ ]`)
    /// so recurring checklists start fresh on the next occurrence.
    static func resetCheckboxes(in body: String) -> String {
        body
            .components(separatedBy: .newlines)
            .map { line in
                if let range = line.range(of: #"^(\s*[-*+]\s+)\[[xX]\]"#, options: .regularExpression) {
                    let prefix = line[range].dropLast(3)
                    return String(prefix) + "[ ]" + line[range.upperBound...]
                }
                return line
            }
            .joined(separator: "\n")
    }

    @discardableResult
    func recordPing(for task: Task, at date: Date = Date()) throws -> Task {
        guard storageURL != nil else { throw TaskStoreError.storageUnavailable }
        guard tasks.contains(where: { $0.id == task.id }) else {
            throw TaskStoreError.taskNotFound(task.id)
        }

        var updatedTask = task
        updatedTask.pingHistory = ((updatedTask.pingHistory ?? []) + [date]).sorted()
        try updateTask(updatedTask)

        guard let savedTask = tasks.first(where: { $0.id == task.id }) else {
            throw TaskStoreError.taskNotFound(task.id)
        }
        return savedTask
    }

    @discardableResult
    func recordFollowUp(
        for task: Task,
        person: String? = nil,
        channel: FollowUpChannel? = nil,
        note: String = "",
        at date: Date = Date()
    ) throws -> Task {
        guard storageURL != nil else { throw TaskStoreError.storageUnavailable }
        guard tasks.contains(where: { $0.id == task.id }) else {
            throw TaskStoreError.taskNotFound(task.id)
        }

        var updatedTask = task
        let entry = FollowUpEntry(date: date, person: person, channel: channel, note: note)
        updatedTask.followUps = (updatedTask.followUps + [entry]).sorted { $0.date < $1.date }
        try updateTask(updatedTask)

        guard let savedTask = tasks.first(where: { $0.id == task.id }) else {
            throw TaskStoreError.taskNotFound(task.id)
        }
        return savedTask
    }

    private func stakeholderNames(in task: Task) -> [String] {
        var names = task.stakeholders
        if let waitingOn = task.waitingOn, !waitingOn.isEmpty {
            names.append(waitingOn)
        }
        names.append(contentsOf: task.followUps.compactMap(\.person))
        return names
    }

    /// Adds any stakeholder names not already in `settings.availableStakeholders` (case-insensitive).
    func registerStakeholders(_ names: [String]) throws {
        try requireWritableStorage()
        let existingLowercased = Set(settings.availableStakeholders.map { $0.lowercased() })
        var seen = existingLowercased
        var newNames: [String] = []
        for raw in names {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if !seen.contains(key) {
                seen.insert(key)
                newNames.append(trimmed)
            }
        }
        guard !newNames.isEmpty else { return }

        settings.availableStakeholders.append(contentsOf: newNames)
        settings.availableStakeholders.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        try saveSettings()
    }

    func isDoneTask(_ task: Task) -> Bool {
        guard let plan = plans.first(where: { $0.name == task.plan }) else { return false }
        return Self.isDoneStatus(task.status, in: plan.statuses)
    }

    private static func isDoneStatus(_ statusName: String, in statuses: [Plan.TaskStatus]) -> Bool {
        statuses.first(where: { $0.name == statusName })?.isDoneStatus ?? false
    }

    /// Adds any tags not already present in the global tag registry (`settings.availableTags`),
    /// so they become available for reuse on other tasks. Comparison is case-insensitive to
    /// avoid near-duplicate entries like "Bug" and "bug"; the first-seen casing wins.
    func registerTags(_ tags: [String]) throws {
        try requireWritableStorage()
        let existingLowercased = Set(settings.availableTags.map { $0.lowercased() })
        let newTags = tags.filter { !$0.isEmpty && !existingLowercased.contains($0.lowercased()) }
        guard !newTags.isEmpty else { return }

        settings.availableTags.append(contentsOf: newTags)
        settings.availableTags.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        try saveSettings()
    }

    /// Renames a tag across the global registry and every task that currently uses it.
    func renameGlobalTag(from oldName: String, to newName: String) throws {
        try requireWritableStorage()
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != oldName else { return }

        if let index = settings.availableTags.firstIndex(of: oldName) {
            settings.availableTags.remove(at: index)
        }
        if !settings.availableTags.contains(where: { $0.lowercased() == trimmed.lowercased() }) {
            settings.availableTags.append(trimmed)
        }
        settings.availableTags.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        try applyToAllTasks(containingTag: oldName) { task in
            var updated = task
            updated.tags = updated.tags.map { $0 == oldName ? trimmed : $0 }
            // Collapse accidental duplicates (e.g. task already had both old and new name).
            var seen = Set<String>()
            updated.tags = updated.tags.filter { seen.insert($0.lowercased()).inserted }
            return updated
        }

        try saveSettings()
    }

    /// Removes a tag from the global registry and from every task that currently uses it.
    func deleteGlobalTag(_ name: String) throws {
        try requireWritableStorage()
        settings.availableTags.removeAll { $0 == name }

        try applyToAllTasks(containingTag: name) { task in
            var updated = task
            updated.tags.removeAll { $0 == name }
            return updated
        }

        try saveSettings()
    }

    /// Applies `transform` to every in-memory task that has `tag`, rewriting each task file
    /// in place (no plan/filename change is expected here) and updating the in-memory array.
    private func applyToAllTasks(containingTag tag: String, transform: (Task) -> Task) throws {
        guard let storageURL = storageURL else { return }

        for (index, task) in tasks.enumerated() where task.tags.contains(tag) {
            let updatedTask = transform(task)
            guard updatedTask.tags != task.tags else { continue }

            let planFolder = storageURL.appendingPathComponent(updatedTask.plan)
            let taskFile = resolveTaskFile(for: task, in: planFolder)
                ?? planFolder.appendingPathComponent(task.fileName)

            markSaving()
            let content = MarkdownParser.serializeTask(updatedTask)
            try content.write(to: taskFile, atomically: false, encoding: .utf8)

            tasks[index] = updatedTask
        }
    }

    /// Resolves the actual on-disk URL for a task file.
    /// First tries the computed `task.fileName`, but only if that file really belongs to the task
    /// (two tasks with the same title share a slug; the second one lives in `slug-<uuid8>.md`).
    /// Otherwise falls back to scanning the plan folder for a `.md` file that contains the task's
    /// UUID (also handles slug mismatches such as trailing-dash filenames).
    private func resolveTaskFile(for task: Task, in folder: URL) -> URL? {
        let uuidString = task.id.uuidString.uppercased()
        let computed = folder.appendingPathComponent(task.fileName)
        if fileManager.fileExists(atPath: computed.path),
           let content = try? String(contentsOf: computed, encoding: .utf8),
           content.uppercased().contains(uuidString) {
            return computed
        }

        guard let contents = try? fileManager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ) else { return nil }
        for url in contents where url.pathExtension == "md" {
            if let content = try? String(contentsOf: url, encoding: .utf8),
               content.contains(uuidString) {
                return url
            }
        }
        return nil
    }

    func deleteTask(_ task: Task) throws {
        try requireWritableStorage()
        guard let storageURL = storageURL else { return }

        let planFolder = storageURL.appendingPathComponent(task.plan)
        guard let taskFile = resolveTaskFile(for: task, in: planFolder) else {
            // File is already gone — still remove from memory
            tasks.removeAll { $0.id == task.id }
            return
        }

        markSaving()
        try fileManager.removeItem(at: taskFile)

        tasks.removeAll { $0.id == task.id }
    }

    /// Deletes a task and offers a temporary "Undo" toast (see `pendingUndo`) that
    /// re-creates the task file exactly as it was.
    func deleteTaskWithUndo(_ task: Task) throws {
        try deleteTask(task)
        offerUndo(message: "Deleted \"\(task.title)\"") { [weak self] in
            try? self?.restoreTask(task)
        }
    }

    /// Deletes multiple tasks (e.g. from a multi-select bulk action) and offers a single
    /// "Undo" toast that restores all of them. Continues past per-task failures so one bad
    /// file doesn't block deletion of the rest; the first error encountered (if any) is
    /// rethrown after every task has been attempted.
    func deleteTasksWithUndo(_ tasksToDelete: [Task]) throws {
        guard !tasksToDelete.isEmpty else { return }

        var firstError: Error?
        var deleted: [Task] = []
        for task in tasksToDelete {
            do {
                try deleteTask(task)
                deleted.append(task)
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        if !deleted.isEmpty {
            let message = deleted.count == 1
                ? "Deleted \"\(deleted[0].title)\""
                : "Deleted \(deleted.count) tasks"
            offerUndo(message: message) { [weak self] in
                for task in deleted {
                    try? self?.restoreTask(task)
                }
            }
        }

        if let firstError { throw firstError }
    }

    /// Moves multiple tasks to a different plan in one action (e.g. from a multi-select bulk
    /// action). Mirrors the single-task drag-to-plan behavior in `ContentView`: if the target
    /// plan doesn't have a status matching the task's current one, the task is mapped to the
    /// target plan's first status. Continues past per-task failures; the first error (if any)
    /// is rethrown after every task has been attempted.
    func moveTasks(_ tasksToMove: [Task], toPlan targetPlan: Plan) throws {
        try requireWritableStorage()
        var firstError: Error?
        let sortedTargetStatuses = targetPlan.statuses.sorted { $0.order < $1.order }

        for task in tasksToMove {
            guard task.plan != targetPlan.name else { continue }

            var updated = task
            updated.plan = targetPlan.name

            let hasMatchingStatus = targetPlan.statuses.contains { $0.name == task.status }
            if !hasMatchingStatus, let firstStatus = sortedTargetStatuses.first {
                updated.status = firstStatus.name
            }
            // Land at the end of the destination column rather than keeping whatever `order`
            // value it had in its previous column, which could otherwise place it at an
            // arbitrary position among the destination's tasks.
            updated.order = nextOrder(inPlan: updated.plan, status: updated.status)

            do {
                try updateTask(updated)
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        if let firstError { throw firstError }
    }

    /// Moves multiple tasks to a different status column within their current plan in one
    /// action (e.g. from a multi-select bulk action). Continues past per-task failures; the
    /// first error (if any) is rethrown after every task has been attempted.
    func moveTasks(_ tasksToMove: [Task], toStatus statusName: String) throws {
        try requireWritableStorage()
        var firstError: Error?

        for task in tasksToMove {
            guard task.status != statusName else { continue }

            var updated = task
            updated.status = statusName
            updated.order = nextOrder(inPlan: updated.plan, status: statusName)

            do {
                try updateTask(updated)
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        if let firstError { throw firstError }
    }

    /// Returns the `order` value one greater than the highest currently used among
    /// `planName`'s `statusName` column (bundled children are excluded — they aren't shown as
    /// independent cards there). Used so a task moved into a column lands at the end of the
    /// list instead of retaining an `order` value that made sense only in its previous column.
    func nextOrder(inPlan planName: String, status statusName: String) -> Int {
        let maxOrder = tasks
            .filter { $0.plan == planName && $0.status == statusName && $0.parentBundleID == nil }
            .map(\.order)
            .max() ?? -1
        return maxOrder + 1
    }

    /// Reorders `draggedTask` to sit immediately before `targetTask` within `targetTask`'s
    /// plan/status column (a card dropped on top of another card, before the 3-second
    /// bundle-activation hover has elapsed — see `ContentView.KanbanColumn`). If `draggedTask`
    /// is moving in from a different plan or status, it's moved into `targetTask`'s plan/status
    /// as part of the same operation, just landing at this specific position instead of being
    /// appended to the end (which is what dropping in the column's empty space does).
    ///
    /// Every task in the destination column is reassigned a fresh, sequential `order` (0, 1, 2,
    /// ...); only tasks whose `order` (or, for the dragged task, `plan`/`status`) actually
    /// changed are written to disk. No-ops when dropped onto itself, or when either task is
    /// currently hidden inside a bundle (bundled children aren't independently reorderable on
    /// the board; the bundle container card itself can be reordered like any other task).
    func reorderTask(_ draggedTask: Task, before targetTask: Task) throws {
        try requireWritableStorage()
        guard draggedTask.id != targetTask.id else { return }
        guard draggedTask.parentBundleID == nil, targetTask.parentBundleID == nil else { return }

        var destination = tasks
            .filter {
                $0.plan == targetTask.plan && $0.status == targetTask.status
                    && $0.parentBundleID == nil && $0.id != draggedTask.id
            }
            .sorted { $0.order < $1.order }

        guard let targetIndex = destination.firstIndex(where: { $0.id == targetTask.id }) else { return }

        let movedAcrossColumn = draggedTask.plan != targetTask.plan || draggedTask.status != targetTask.status
        var movedTask = draggedTask
        movedTask.plan = targetTask.plan
        movedTask.status = targetTask.status
        destination.insert(movedTask, at: targetIndex)

        var firstError: Error?
        for (index, item) in destination.enumerated() {
            let needsWrite = item.order != index || (item.id == movedTask.id && movedAcrossColumn)
            guard needsWrite else { continue }

            var updated = item
            updated.order = index
            do {
                try updateTask(updated)
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        if let firstError { throw firstError }
    }

    // MARK: - Bundling (drag one task onto another to group them)

    /// Bundles `draggedTask` onto `targetTask`, which was dropped onto (e.g. by dragging one
    /// Kanban card onto another). Behavior:
    /// - If neither task is already a bundle, creates a new bundle "container" task titled
    ///   "Bundle: <targetTask.title>" holding both tasks, in `targetTask`'s plan/status.
    /// - If `targetTask` is already a bundle container, `draggedTask` is simply added to it.
    /// - If `targetTask` is itself a bundled child (defensive case — shouldn't normally be
    ///   reachable from the board since bundled children are hidden), `draggedTask` is added to
    ///   that same container.
    /// Bundled tasks share their container's plan/status — moving the container moves every
    /// task inside it as a unit. No-ops if `draggedTask` is itself a bundle container (bundling
    /// bundles together isn't supported), or if dropped onto itself.
    func bundleTask(_ draggedTask: Task, onto targetTask: Task) throws {
        try requireWritableStorage()
        guard draggedTask.id != targetTask.id else { return }
        guard draggedTask.bundledTaskIDs.isEmpty else { return }

        if targetTask.isBundle {
            try addTaskToBundle(draggedTask, containerID: targetTask.id)
        } else if let existingContainerID = targetTask.parentBundleID {
            try addTaskToBundle(draggedTask, containerID: existingContainerID)
        } else {
            let container = Task(
                title: "Bundle: \(targetTask.title)",
                plan: targetTask.plan,
                status: targetTask.status,
                bundledTaskIDs: [targetTask.id, draggedTask.id]
            )
            try createTask(container)

            var updatedTarget = targetTask
            updatedTarget.parentBundleID = container.id
            try updateTask(updatedTarget)

            var updatedDragged = draggedTask
            updatedDragged.parentBundleID = container.id
            updatedDragged.plan = container.plan
            updatedDragged.status = container.status
            try updateTask(updatedDragged)
        }
    }

    /// Adds `task` to the bundle container identified by `containerID`, syncing its plan/status
    /// to match the container's.
    private func addTaskToBundle(_ task: Task, containerID: UUID) throws {
        guard var container = tasks.first(where: { $0.id == containerID }) else { return }

        if !container.bundledTaskIDs.contains(task.id) {
            container.bundledTaskIDs.append(task.id)
            try updateTask(container)
        }

        var updatedTask = task
        updatedTask.parentBundleID = containerID
        updatedTask.plan = container.plan
        updatedTask.status = container.status
        try updateTask(updatedTask)
    }

    /// All tasks currently bundled inside `container`, in the order they were added.
    func childTasks(of container: Task) -> [Task] {
        container.bundledTaskIDs.compactMap { childID in
            tasks.first(where: { $0.id == childID })
        }
    }

    /// Removes `task` from its containing bundle, restoring it as a normal standalone card.
    /// If the bundle would be left with only one task afterwards, the bundle automatically
    /// dissolves: the last remaining task is also freed and the now-empty container is deleted.
    /// No-ops if `task` isn't currently bundled.
    func removeTaskFromBundle(_ task: Task) throws {
        try requireWritableStorage()
        guard let containerID = task.parentBundleID,
              var container = tasks.first(where: { $0.id == containerID }) else { return }

        container.bundledTaskIDs.removeAll { $0 == task.id }

        var freedTask = task
        freedTask.parentBundleID = nil
        try updateTask(freedTask)

        if container.bundledTaskIDs.count <= 1 {
            // Dissolve the bundle: free the last remaining child (if any) and delete the container.
            if let lastChildID = container.bundledTaskIDs.first,
               let lastChildIndex = tasks.firstIndex(where: { $0.id == lastChildID }) {
                var lastChild = tasks[lastChildIndex]
                lastChild.parentBundleID = nil
                try updateTask(lastChild)
            }
            try deleteTask(container)
        } else {
            try updateTask(container)
        }
    }


    /// reverse a just-performed delete via `action`.
    private func offerUndo(message: String, action: @escaping () -> Void) {
        pendingUndoDismissWorkItem?.cancel()

        let toast = PendingUndo(message: message, undo: action)
        pendingUndo = toast

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.pendingUndo?.id == toast.id else { return }
            self.pendingUndo = nil
        }
        pendingUndoDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: workItem)
    }

    /// Dismisses the current undo toast immediately (e.g. after the user taps "Undo").
    func dismissPendingUndo() {
        pendingUndoDismissWorkItem?.cancel()
        pendingUndoDismissWorkItem = nil
        pendingUndo = nil
    }

    /// Re-creates a previously deleted task file exactly as it was. No-ops if the owning
    /// plan folder no longer exists (e.g. the plan itself was also deleted in the meantime).
    private func restoreTask(_ task: Task) throws {
        try requireWritableStorage()
        guard let storageURL = storageURL else { return }

        let planFolder = storageURL.appendingPathComponent(task.plan)
        guard fileManager.fileExists(atPath: planFolder.path) else { return }

        let taskFile = planFolder.appendingPathComponent(task.fileName)
        markSaving()
        let content = MarkdownParser.serializeTask(task)
        try content.write(to: taskFile, atomically: false, encoding: .utf8)

        if !tasks.contains(where: { $0.id == task.id }) {
            tasks.append(task)
        }
    }

    /// Re-creates a previously deleted plan folder (`plan.yaml` plus every task file) exactly
    /// as it was, restoring its original position in `settings.planOrder`. No-ops if a plan
    /// with the same folder name already exists (e.g. a new plan was created in its place).
    private func restorePlan(_ plan: Plan, tasks tasksToRestore: [Task]) throws {
        try requireWritableStorage()
        guard let storageURL = storageURL else { return }

        let planFolder = storageURL.appendingPathComponent(plan.folderName)
        guard !fileManager.fileExists(atPath: planFolder.path) else { return }

        markSaving()
        try fileManager.createDirectory(at: planFolder, withIntermediateDirectories: true)

        let planFile = planFolder.appendingPathComponent("plan.yaml")
        let content = MarkdownParser.serializePlan(plan)
        try content.write(to: planFile, atomically: false, encoding: .utf8)

        if !plans.contains(where: { $0.id == plan.id }) {
            plans.append(plan)
        }

        for task in tasksToRestore {
            let taskFile = planFolder.appendingPathComponent(task.fileName)
            let taskContent = MarkdownParser.serializeTask(task)
            try? taskContent.write(to: taskFile, atomically: false, encoding: .utf8)
            if !tasks.contains(where: { $0.id == task.id }) {
                tasks.append(task)
            }
        }

        if !settings.planOrder.contains(plan.name) {
            let insertIndex = min(plan.order, settings.planOrder.count)
            settings.planOrder.insert(plan.name, at: insertIndex)
            try saveSettings()
        }

        if fileWatcher != nil, let watcher = makeDirectoryWatcher(for: planFolder) {
            planWatchers[plan.folderName] = watcher
        }
    }
    
    /// Copies a dropped file (e.g. an image dragged onto an open task) into the plan's
    /// shared `attachments` folder, so it can be referenced from any task in that plan via
    /// a stable relative path. Returns the relative path (e.g. "attachments/photo.png") to
    /// embed as `![](relativePath)` in the task's markdown body.
    /// If a file with the same name already exists, the first 8 chars of a fresh UUID are
    /// appended so the new file never overwrites or collides with an unrelated one.
    func importAttachment(from sourceURL: URL, planName: String) throws -> String {
        let (_, destinationFile) = try attachmentDestination(forFileNamed: sourceURL.lastPathComponent, planName: planName)

        // Dropped file URLs from another process (e.g. Finder) may be security-scoped;
        // this is a no-op (returns false) for plain local URLs, so it's safe either way.
        let didAccess = sourceURL.startAccessingSecurityScopedResource()
        defer { if didAccess { sourceURL.stopAccessingSecurityScopedResource() } }

        markSaving()
        try fileManager.copyItem(at: sourceURL, to: destinationFile)

        return "attachments/\(destinationFile.lastPathComponent)"
    }

    /// Writes raw image data (e.g. pasted from the clipboard, which has no source file)
    /// into the plan's shared `attachments` folder under `suggestedFileName`. Returns the
    /// relative path to embed as `![](relativePath)` in the task's markdown body.
    func importAttachment(data: Data, suggestedFileName: String, planName: String) throws -> String {
        let (_, destinationFile) = try attachmentDestination(forFileNamed: suggestedFileName, planName: planName)

        markSaving()
        try data.write(to: destinationFile, options: .atomic)

        return "attachments/\(destinationFile.lastPathComponent)"
    }

    /// Resolves (and creates if needed) the plan's `attachments` folder, and computes a
    /// collision-free destination file URL for `fileName` within it.
    private func attachmentDestination(forFileNamed fileName: String, planName: String) throws -> (folder: URL, file: URL) {
        try requireWritableStorage()
        guard let storageURL = storageURL else {
            throw NSError(domain: "TaskStore", code: 2, userInfo: [NSLocalizedDescriptionKey: "No storage location set"])
        }
        let planFolder = storageURL.appendingPathComponent(planName)
        guard fileManager.fileExists(atPath: planFolder.path) else {
            throw NSError(domain: "TaskStore", code: 3, userInfo: [NSLocalizedDescriptionKey: "Plan folder '\(planName)' does not exist"])
        }

        let attachmentsFolder = planFolder.appendingPathComponent("attachments")
        if !fileManager.fileExists(atPath: attachmentsFolder.path) {
            try fileManager.createDirectory(at: attachmentsFolder, withIntermediateDirectories: true)
        }

        var destinationFile = attachmentsFolder.appendingPathComponent(fileName)
        if fileManager.fileExists(atPath: destinationFile.path) {
            let base = (fileName as NSString).deletingPathExtension
            let ext = (fileName as NSString).pathExtension
            let uniqueName = ext.isEmpty
                ? "\(base)-\(UUID().uuidString.prefix(8))"
                : "\(base)-\(UUID().uuidString.prefix(8)).\(ext)"
            destinationFile = attachmentsFolder.appendingPathComponent(uniqueName)
        }

        return (attachmentsFolder, destinationFile)
    }
    
    /// Archives the given tasks (typically ones in a "Done" status) by moving their files into
    /// `Archived/` inside the plan's folder. If `subfolder` is non-empty (e.g. a user-chosen
    /// name like "2026-09-07" for the current date), tasks are grouped into
    /// `Archived/<subfolder>/` instead, so an entire archiving batch (e.g. "all tasks done this
    /// week") can be reviewed together later. `subfolder` is sanitized to strip path separators
    /// and other characters that aren't safe as a single folder name.
    func archiveDoneTasks(for plan: Plan, tasks doneTasks: [Task], subfolder: String = "") throws {
        try requireWritableStorage()
        guard let storageURL = storageURL else { return }
        
        let planFolder = storageURL.appendingPathComponent(plan.folderName)
        var archiveFolder = planFolder.appendingPathComponent("Archived")

        let sanitizedSubfolder = Self.sanitizeFolderName(subfolder)
        if !sanitizedSubfolder.isEmpty {
            archiveFolder = archiveFolder.appendingPathComponent(sanitizedSubfolder)
        }
        
        // Create archive folder if it doesn't exist
        if !fileManager.fileExists(atPath: archiveFolder.path) {
            try fileManager.createDirectory(at: archiveFolder, withIntermediateDirectories: true)
            debugLog("📁 Created archive folder at: \(archiveFolder.path)")
        }
        
        // Move each done task to the archive folder
        markSaving()
        for task in doneTasks {
            let taskToArchive = tasks.first(where: { $0.id == task.id }) ?? task
            let currentFile = resolveTaskFile(for: task, in: planFolder)
                ?? planFolder.appendingPathComponent(task.fileName)
            var archivedFile = archiveFolder.appendingPathComponent(task.fileName)

            // Avoid clobbering a same-named file already archived in this subfolder.
            if fileManager.fileExists(atPath: archivedFile.path) {
                let base = (task.fileName as NSString).deletingPathExtension
                archivedFile = archiveFolder.appendingPathComponent("\(base)-\(task.id.uuidString.prefix(8)).md")
            }
            
            if fileManager.fileExists(atPath: currentFile.path) {
                try fileManager.moveItem(at: currentFile, to: archivedFile)
                debugLog("📦 Archived: \(task.title)")
                if !archivedTasks.contains(where: { $0.id == taskToArchive.id }) {
                    archivedTasks.append(taskToArchive)
                }
            }
            
            // Remove from in-memory array
            tasks.removeAll { $0.id == task.id }
        }
        
        debugLog("✅ Archived \(doneTasks.count) task(s)")
    }
    
    /// Strips path separators and other characters unsafe for a single filesystem folder name
    /// component (e.g. from user-provided archive subfolder names), trimming whitespace too.
    private static func sanitizeFolderName(_ name: String) -> String {
        let disallowed = CharacterSet(charactersIn: "/\\:")
        let cleaned = name.components(separatedBy: disallowed).joined(separator: "-")
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    private func startWatching() {
        guard let storageURL = storageURL else { return }
        
        stopWatching()
        
        fileWatcher = makeDirectoryWatcher(for: storageURL)
        updatePlanWatchers()
    }
    
    private func stopWatching() {
        reloadDebounceWork?.cancel()
        reloadDebounceWork = nil
        fileWatcher?.cancel()
        fileWatcher = nil
        for watcher in planWatchers.values { watcher.cancel() }
        planWatchers.removeAll()
    }

    /// Creates a `DispatchSourceFileSystemObject` that watches `url` for any write,
    /// delete, or extend event and debounces them into a single `loadAllData()` call.
    private func makeDirectoryWatcher(for url: URL) -> DispatchSourceFileSystemObject? {
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .extend],
            queue: DispatchQueue.main
        )

        source.setEventHandler { [weak self] in
            guard let self = self, !self.isSaving else { return }

            // Debounce: cancel any pending reload and schedule a new one after 1.5 s.
            // This prevents multiple rapid sync events from hammering loadAllData().
            self.reloadDebounceWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self, !self.isSaving else { return }
                debugLog("📂 File system change detected, reloading...")
                self.loadAllData()
            }
            self.reloadDebounceWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        }

        source.setCancelHandler {
            close(descriptor)
        }

        source.resume()
        return source
    }

    /// Adds watchers for plan folders that don't have one yet, and removes watchers
    /// for plan folders that no longer exist.  No-ops when the root watcher is inactive
    /// (e.g. in unit tests where startWatching() is never called).
    private func updatePlanWatchers() {
        guard fileWatcher != nil, let storageURL = storageURL else { return }

        let currentFolderNames = Set(plans.map { $0.folderName })

        // Remove watchers for plans that have been deleted or renamed.
        let staleNames = planWatchers.keys.filter { !currentFolderNames.contains($0) }
        for folderName in staleNames {
            planWatchers[folderName]?.cancel()
            planWatchers.removeValue(forKey: folderName)
        }

        // Add watchers for plans that don't have one yet.
        for plan in plans where planWatchers[plan.folderName] == nil {
            let planFolder = storageURL.appendingPathComponent(plan.folderName)
            if let watcher = makeDirectoryWatcher(for: planFolder) {
                planWatchers[plan.folderName] = watcher
            }
        }
    }
}
