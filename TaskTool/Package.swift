// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TaskToolCore",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "TaskToolCore", targets: ["TaskToolCore"]),
        .executable(name: "tasktool", targets: ["tasktool"])
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "5.4.0"),
        .package(url: "https://github.com/ibrahimcetin/libgit2.git", exact: "1.9.2")
    ],
    targets: [
        .target(
            name: "TaskToolCore",
            dependencies: [
                .product(name: "Yams", package: "Yams"),
                .product(name: "libgit2", package: "libgit2")
            ],
            path: "TaskTool",
            exclude: [
                "Assets.xcassets", "BoardFilterBar.swift", "CommandPaletteView.swift", "ContentView.swift", "Item.swift",
                "OutlookEmailDrop.swift", "OverviewView.swift",
                "Readability.swift", "ScreenshotQuickCaptureManager.swift",
                "SettingsView.swift", "GitSyncSettingsTab.swift", "GitSyncStatusBar.swift",
                "TaskNotificationManager.swift", "TaskStore.swift",
                "TaskTool.entitlements", "TaskToolApp.swift"
            ],
            sources: [
                "Task.swift", "Plan.swift", "Settings.swift", "TaskBoardFilter.swift", "NotificationPlanner.swift",
                "ScreenshotTitleExtractor.swift",
                "MarkdownParser.swift", "TaskSyncMerge.swift", "RepositorySyncMerge.swift",
                "GitHubCredentials.swift", "GitSyncFiles.swift", "EmbeddedGitRepository.swift", "GitSyncClient.swift",
                "MobileTaskStore.swift", "AutoSyncScheduler.swift", "MarkdownPreview.swift",
                "AgentsMarkdownGenerator.swift", "TaskWorkspace.swift", "TaskToolMCPServer.swift"
            ]
        ),
        .executableTarget(
            name: "tasktool",
            dependencies: ["TaskToolCore"],
            path: "Sources/tasktool"
        ),
        .testTarget(
            name: "TaskToolSyncTests",
            dependencies: ["TaskToolCore"],
            path: "TaskToolSyncTests"
        )
    ]
)
