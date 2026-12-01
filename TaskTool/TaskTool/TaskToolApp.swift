//
//  TaskToolApp.swift
//  TaskTool
//
//  Created by Mikkel Lund Lindemark on 22/01/2026.
//

import SwiftUI
import AppKit

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    func apply() {
        NSApp?.appearance = nsAppearance
    }
}

@main
struct TaskToolApp: App {
    @StateObject private var taskStore = TaskStore()
    @StateObject private var notificationManager = TaskNotificationManager()
    @StateObject private var quickCaptureManager = ScreenshotQuickCaptureManager()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appAppearance") private var appearanceRawValue = AppAppearance.system.rawValue
    @AppStorage("globalScreenshotHotkeyEnabled") private var globalScreenshotHotkeyEnabled = true

    private var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRawValue) ?? .system
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(taskStore)
                .environmentObject(notificationManager)
                .environmentObject(quickCaptureManager)
                .font(.system(.body, design: .default))
                .preferredColorScheme(appearance.colorScheme)
                .onAppear {
                    appearance.apply()
                    taskStore.loadStoredLocation()
                    notificationManager.observe(taskStore)
                    quickCaptureManager.configure(
                        taskStore: taskStore,
                        hotkeyEnabled: globalScreenshotHotkeyEnabled
                    )
                    taskStore.setAutoSyncActive(scenePhase == .active)
                }
                .onChange(of: appearanceRawValue) { _, _ in
                    appearance.apply()
                }
                .onChange(of: globalScreenshotHotkeyEnabled) { _, enabled in
                    quickCaptureManager.setHotkeyEnabled(enabled)
                }
                .onChange(of: scenePhase) { _, phase in
                    taskStore.setAutoSyncActive(phase == .active)
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Capture Screenshot to Task…") {
                    quickCaptureManager.captureScreenshot()
                }
                .keyboardShortcut("s", modifiers: [.control, .option])

                Button("New Task from Clipboard Image…") {
                    quickCaptureManager.captureFromClipboard()
                }
            }
        }

        MenuBarExtra("TaskTool", systemImage: "checkmark.circle") {
            Button("Capture Screenshot to Task… (⌃⌥S)") {
                quickCaptureManager.captureScreenshot()
            }
            Button("New Task from Clipboard Image…") {
                quickCaptureManager.captureFromClipboard()
            }
            Button("Quick New Task…") {
                quickCaptureManager.openTextQuickCapture()
            }
            Divider()
            Button("Open TaskTool") {
                NSApp.activate(ignoringOtherApps: true)
            }
        }

        SwiftUI.Settings {
            SettingsView()
                .environmentObject(taskStore)
                .environmentObject(notificationManager)
                .environmentObject(quickCaptureManager)
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}
