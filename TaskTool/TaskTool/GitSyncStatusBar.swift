//
//  GitSyncStatusBar.swift
//  TaskTool
//

import SwiftUI

struct GitSyncStatusBar: View {
    @EnvironmentObject var taskStore: TaskStore
    @State private var spinRotation: Double = 0

    private var visualState: GitSyncVisualState {
        taskStore.gitSyncVisualState
    }

    private var statusTitle: String {
        switch visualState {
        case .syncing:
            return "Syncing"
        case .attention:
            if taskStore.needsGitRecovery { return "Recovery Needed" }
            if !taskStore.gitSyncConflicts.isEmpty {
                let count = taskStore.gitSyncConflicts.count
                return "\(count) Conflict\(count == 1 ? "" : "s")"
            }
            if taskStore.gitStorageUnavailable { return "Storage Unavailable" }
            return "Sync Failed"
        case .pendingChanges:
            return "Unsynced Edits"
        case .synced:
            return "Synced"
        case .idle:
            return "Ready"
        }
    }

    private var statusColor: Color {
        switch visualState {
        case .syncing: return .accentColor
        case .attention: return .taskToolDanger
        case .pendingChanges: return .taskToolWarning
        case .synced: return .taskToolSuccess
        case .idle: return .secondary
        }
    }

    private var statusIcon: String {
        switch visualState {
        case .syncing: return "arrow.triangle.2.circlepath"
        case .attention: return "exclamationmark.triangle.fill"
        case .pendingChanges: return "arrow.up.circle.fill"
        case .synced: return "checkmark.circle.fill"
        case .idle: return "arrow.triangle.2.circlepath.circle"
        }
    }

    private var barTint: Color {
        switch visualState {
        case .syncing: return Color.accentColor.opacity(0.08)
        case .attention: return Color.red.opacity(0.10)
        case .pendingChanges: return Color.orange.opacity(0.07)
        case .synced, .idle: return .clear
        }
    }

    private var repositoryLabel: String? {
        guard let remote = taskStore.gitRemoteURL,
              let url = URL(string: remote) else { return nil }
        let path = url.path
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .replacingOccurrences(of: ".git", with: "")
        return path.isEmpty ? url.host : path
    }

    var body: some View {
        VStack(spacing: 0) {
            if visualState == .syncing {
                ProgressView()
                    .progressViewStyle(.linear)
                    .controlSize(.mini)
                    .tint(.accentColor)
            } else {
                Divider()
            }

            HStack(spacing: 10) {
                // Color-coded status pill
                HStack(spacing: 5) {
                    if visualState == .syncing {
                        Image(systemName: statusIcon)
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(spinRotation))
                            .onAppear {
                                withAnimation(.linear(duration: 1.0).repeatForever(autoreverses: false)) {
                                    spinRotation = 360
                                }
                            }
                            .onDisappear { spinRotation = 0 }
                    } else {
                        Image(systemName: statusIcon)
                            .font(.caption.weight(.semibold))
                    }

                    Text(statusTitle)
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(statusColor)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(statusColor.opacity(0.14), in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(statusColor.opacity(0.32), lineWidth: 1)
                )

                // Repo name + message / relative last-sync time
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        if let repo = repositoryLabel {
                            Text(repo)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        if visualState == .synced, let lastSyncedAt = taskStore.lastSyncedAt {
                            TimelineView(.periodic(from: .now, by: 30)) { context in
                                Text("· \(relativeSyncTime(from: lastSyncedAt, now: context.date))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else if visualState == .pendingChanges {
                            Text("· Auto-syncing soon")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if visualState == .attention || visualState == .syncing {
                        Text(taskStore.gitSyncMessage)
                            .font(.caption2)
                            .foregroundStyle(visualState == .attention ? Color.taskToolDanger : .secondary)
                            .lineLimit(2)
                    }
                }
                .help(taskStore.gitSyncMessage)

                Spacer()

                if let invalidURL = taskStore.gitSyncInvalidFileURL {
                    Button {
                        NSWorkspace.shared.open(invalidURL)
                    } label: {
                        Label("Open File", systemImage: "doc.text")
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .help("Open \(taskStore.gitSyncInvalidFilePath ?? "") in your default editor")

                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([invalidURL])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .help("Reveal in Finder")

                    Button {
                        _Concurrency.Task { await taskStore.repairInvalidSyncFileAndResync() }
                    } label: {
                        Label("Auto-Repair", systemImage: "wand.and.stars")
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(taskStore.isSyncing)
                    .help("Fix plan mismatch if possible and retry sync")
                }

                if taskStore.needsGitRecovery {
                    Button {
                        _Concurrency.Task { await taskStore.recoverGitSync() }
                    } label: {
                        Label("Recover", systemImage: "wrench.and.screwdriver")
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(taskStore.isSyncing)
                }

                Button {
                    _Concurrency.Task { await taskStore.syncGit() }
                } label: {
                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .disabled(taskStore.gitRemoteURL == nil || !taskStore.canEditStorage)

                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .controlSize(.small)
                .buttonStyle(.borderless)
                .help("Git Sync Settings")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(barTint)
            .background(.bar)
        }
        .animation(.taskToolQuickFeedback, value: visualState)
    }

    private func relativeSyncTime(from date: Date, now: Date) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed < 45 { return "Just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
