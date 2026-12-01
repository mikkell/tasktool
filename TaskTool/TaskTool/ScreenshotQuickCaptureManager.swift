//
//  ScreenshotQuickCaptureManager.swift
//  TaskTool
//

import Foundation
import Combine
import SwiftUI
import AppKit
import Vision
import Carbon.HIToolbox

/// Manages global hotkey registration (⌃⌥S), interactive macOS screenshot capture,
/// Vision OCR title extraction, and the floating Quick Capture HUD panel.
@MainActor
final class ScreenshotQuickCaptureManager: ObservableObject {
    @Published var isCapturing = false

    private weak var taskStore: TaskStore?
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var panel: NSPanel?
    private var toastPanel: NSPanel?
    private var toastDismissWorkItem: DispatchWorkItem?

    static let autoCreateDefaultsKey = "quickCaptureAutoCreate"

    private var shouldAutoCreateImmediately: Bool {
        UserDefaults.standard.object(forKey: Self.autoCreateDefaultsKey) as? Bool ?? true
    }

    // Four-char signature 'TTQC' for Carbon RegisterEventHotKey
    private static let hotKeySignature: OSType = 0x54545143
    private static let hotKeyID: UInt32 = 1

    func configure(taskStore: TaskStore, hotkeyEnabled: Bool) {
        self.taskStore = taskStore
        if hotkeyEnabled {
            registerGlobalHotKey()
        } else {
            unregisterGlobalHotKey()
        }
    }

    func setHotkeyEnabled(_ enabled: Bool) {
        if enabled {
            registerGlobalHotKey()
        } else {
            unregisterGlobalHotKey()
        }
    }

    func registerGlobalHotKey() {
        guard hotKeyRef == nil else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData else { return noErr }
                let manager = Unmanaged<ScreenshotQuickCaptureManager>.fromOpaque(userData).takeUnretainedValue()
                _Concurrency.Task { @MainActor in
                    manager.captureScreenshot()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )
        guard installStatus == noErr else { return }

        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: Self.hotKeyID)
        // Control + Option + S (⌃⌥S)
        let modifiers = UInt32(controlKey | optionKey)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_S),
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    func unregisterGlobalHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    /// Launches macOS interactive region screenshot (`screencapture -i -x`), runs Vision OCR
    /// on the captured image, and presents the floating Quick Capture HUD.
    func captureScreenshot() {
        guard !isCapturing else { return }
        isCapturing = true

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tasktool-capture-\(UUID().uuidString).png")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-i", "-x", "-t", "png", tempURL.path]

            let capturedData: Data?
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus == 0,
                   FileManager.default.fileExists(atPath: tempURL.path) {
                    capturedData = try? Data(contentsOf: tempURL)
                } else {
                    capturedData = nil
                }
            } catch {
                capturedData = nil
            }
            try? FileManager.default.removeItem(at: tempURL)

            guard let data = capturedData, !data.isEmpty else {
                DispatchQueue.main.async {
                    self?.isCapturing = false
                }
                return
            }

            let ocrBlocks = Self.recognizeText(in: data)
            let suggestedTitle = ScreenshotTitleExtractor.suggestTitle(from: ocrBlocks)
            let extractedNotes = ScreenshotTitleExtractor.formatExtractedNotes(from: ocrBlocks)

            DispatchQueue.main.async {
                guard let self else { return }
                self.isCapturing = false
                self.handleCapturedScreenshot(
                    imageData: data,
                    suggestedTitle: suggestedTitle,
                    extractedNotes: extractedNotes
                )
            }
        }
    }

    /// Creates a Quick Capture task from an image currently on the macOS clipboard (e.g. from ⌃⌘⇧4).
    func captureFromClipboard() {
        guard let data = Self.clipboardPNGData() else {
            presentQuickCapturePanel(imageData: nil, suggestedTitle: "", extractedNotes: "")
            return
        }

        isCapturing = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ocrBlocks = Self.recognizeText(in: data)
            let suggestedTitle = ScreenshotTitleExtractor.suggestTitle(from: ocrBlocks)
            let extractedNotes = ScreenshotTitleExtractor.formatExtractedNotes(from: ocrBlocks)

            DispatchQueue.main.async {
                guard let self else { return }
                self.isCapturing = false
                self.handleCapturedScreenshot(
                    imageData: data,
                    suggestedTitle: suggestedTitle,
                    extractedNotes: extractedNotes
                )
            }
        }
    }

    private func handleCapturedScreenshot(
        imageData: Data,
        suggestedTitle: String,
        extractedNotes: String
    ) {
        if shouldAutoCreateImmediately,
           let created = tryAutoCreateTask(
               imageData: imageData,
               title: suggestedTitle,
               extractedNotes: extractedNotes
           ) {
            showConfirmationToast(title: created.title, planName: created.plan)
            return
        }

        presentQuickCapturePanel(
            imageData: imageData,
            suggestedTitle: suggestedTitle,
            extractedNotes: extractedNotes
        )
    }

    private func tryAutoCreateTask(
        imageData: Data,
        title: String,
        extractedNotes: String
    ) -> Task? {
        guard let taskStore, taskStore.canEditStorage else { return nil }
        let sortedPlans = taskStore.plans.sorted { $0.order < $1.order }
        guard let targetPlan = sortedPlans.first(where: { $0.name.caseInsensitiveCompare("Inbox") == .orderedSame })
            ?? sortedPlans.first else {
            return nil
        }

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmedTitle.isEmpty ? ScreenshotTitleExtractor.fallbackTitle() : trimmedTitle
        let initialStatus = targetPlan.statuses.sorted(by: { $0.order < $1.order }).first?.name ?? "To Do"

        let fileName = "screenshot-\(UUID().uuidString.prefix(8)).png"
        guard let relativePath = try? taskStore.importAttachment(
            data: imageData,
            suggestedFileName: fileName,
            planName: targetPlan.name
        ) else {
            return nil
        }

        var bodyParts = ["![Screenshot](\(relativePath))"]
        if !extractedNotes.isEmpty {
            bodyParts.append(extractedNotes)
        }

        let task = Task(
            title: finalTitle,
            plan: targetPlan.name,
            status: initialStatus,
            body: bodyParts.joined(separator: "\n\n")
        )

        do {
            try taskStore.createTask(task)
            return task
        } catch {
            return nil
        }
    }

    /// Shows a brief non-activating floating toast so the user gets instant confirmation
    /// without stealing focus from their current app.
    private func showConfirmationToast(title: String, planName: String) {
        toastDismissWorkItem?.cancel()
        toastPanel?.orderOut(nil)
        toastPanel?.close()

        let toastView = HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("Added to \(planName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .padding(8)

        let hosting = NSHostingController(rootView: toastView)
        let size = hosting.view.fittingSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentViewController = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true

        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            let origin = NSPoint(
                x: visible.maxX - size.width - 16,
                y: visible.maxY - size.height - 16
            )
            panel.setFrameOrigin(origin)
        }

        self.toastPanel = panel
        panel.orderFrontRegardless()

        let workItem = DispatchWorkItem { [weak self] in
            self?.toastPanel?.orderOut(nil)
            self?.toastPanel?.close()
            self?.toastPanel = nil
        }
        toastDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: workItem)
    }

    /// Opens the floating Quick Capture HUD without a screenshot.
    func openTextQuickCapture() {
        presentQuickCapturePanel(imageData: nil, suggestedTitle: "", extractedNotes: "")
    }

    private func presentQuickCapturePanel(
        imageData: Data?,
        suggestedTitle: String,
        extractedNotes: String
    ) {
        guard let taskStore else { return }

        dismissPanel()

        let contentView = QuickCaptureHUDView(
            imageData: imageData,
            initialTitle: suggestedTitle,
            extractedNotes: extractedNotes,
            onDismiss: { [weak self] in
                self?.dismissPanel()
            }
        )
        .environmentObject(taskStore)

        let hostingController = NSHostingController(rootView: contentView)
        let newPanel = NSPanel(contentViewController: hostingController)
        newPanel.title = "Quick Capture"
        newPanel.styleMask = [.titled, .closable, .fullSizeContentView]
        newPanel.titleVisibility = .hidden
        newPanel.titlebarAppearsTransparent = true
        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newPanel.isReleasedWhenClosed = false
        newPanel.setContentSize(NSSize(width: 480, height: imageData != nil ? 440 : 280))
        newPanel.center()

        self.panel = newPanel
        NSApp.activate(ignoringOtherApps: true)
        newPanel.makeKeyAndOrderFront(nil)
    }

    private func dismissPanel() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    private static func clipboardPNGData() -> Data? {
        let pasteboard = NSPasteboard.general
        if let png = pasteboard.data(forType: .png) {
            return png
        }
        if let tiff = pasteboard.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return png
        }
        return nil
    }

    nonisolated private static func recognizeText(in imageData: Data) -> [OCRTextBlock] {
        guard let image = NSImage(data: imageData),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return []
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let observations = request.results else { return [] }
        return observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            // Vision boundingBox origin is bottom-left; convert to top-down topY (0 = top).
            let topY = max(0, min(1, 1.0 - (box.origin.y + box.size.height)))
            return OCRTextBlock(text: candidate.string, height: Double(box.size.height), topY: Double(topY))
        }
    }
}

private struct QuickCaptureHUDView: View {
    let imageData: Data?
    let extractedNotes: String
    let onDismiss: () -> Void

    @EnvironmentObject private var taskStore: TaskStore
    @State private var title: String
    @State private var selectedPlanName: String = ""
    @State private var priority: TaskPriority? = nil
    @State private var waitingOn: String = ""
    @State private var includeExtractedText: Bool
    @State private var errorMessage: String?
    @FocusState private var titleFocused: Bool

    init(
        imageData: Data?,
        initialTitle: String,
        extractedNotes: String,
        onDismiss: @escaping () -> Void
    ) {
        self.imageData = imageData
        self.extractedNotes = extractedNotes
        self.onDismiss = onDismiss
        _title = State(initialValue: initialTitle)
        _includeExtractedText = State(initialValue: !extractedNotes.isEmpty)
    }

    private var sortedPlans: [Plan] {
        taskStore.plans.sorted { $0.order < $1.order }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(
                    imageData != nil ? "Screenshot to Task" : "Quick Capture",
                    systemImage: imageData != nil ? "camera.viewfinder" : "bolt.circle.fill"
                )
                .font(.headline)

                Spacer()

                if imageData != nil && !extractedNotes.isEmpty {
                    Label("Auto-titled via OCR", systemImage: "text.viewfinder")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
            }

            if let imageData, let nsImage = NSImage(data: imageData) {
                HStack {
                    Spacer()
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 140)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                    Spacer()
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Title")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Task title…", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .focused($titleFocused)
                    .onSubmit(createTask)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Plan")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Picker("Plan", selection: $selectedPlanName) {
                        ForEach(sortedPlans) { plan in
                            Text(plan.name).tag(plan.name)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Priority")
                        .font(.caption.weight(.semibold))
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
            }

            HStack(spacing: 8) {
                Image(systemName: "hourglass")
                    .foregroundStyle(Color.indigo)
                    .font(.caption)
                TextField("Waiting on (optional)…", text: $waitingOn)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(createTask)
            }

            if !extractedNotes.isEmpty {
                Toggle("Include extracted text in task notes (searchable)", isOn: $includeExtractedText)
                    .font(.caption)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(Color.taskToolDanger)
            }

            Divider()

            HStack {
                Text("Press Return to save · Esc to cancel")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { onDismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create Task", action: createTask)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        !taskStore.canEditStorage
                            || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || selectedPlanName.isEmpty
                    )
            }
        }
        .padding(18)
        .onAppear {
            if selectedPlanName.isEmpty {
                selectedPlanName = defaultPlanName()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                titleFocused = true
            }
        }
    }

    private func defaultPlanName() -> String {
        if let inbox = sortedPlans.first(where: { $0.name.caseInsensitiveCompare("Inbox") == .orderedSame }) {
            return inbox.name
        }
        return sortedPlans.first?.name ?? ""
    }

    private func createTask() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !selectedPlanName.isEmpty else { return }
        guard taskStore.canEditStorage else {
            errorMessage = "Wait for Git sync to finish before creating a task."
            return
        }

        let plan = sortedPlans.first(where: { $0.name == selectedPlanName })
        let initialStatus = plan?.statuses.sorted(by: { $0.order < $1.order }).first?.name ?? "To Do"

        var bodyParts: [String] = []
        if let imageData {
            let fileName = "screenshot-\(UUID().uuidString.prefix(8)).png"
            do {
                let relativePath = try taskStore.importAttachment(
                    data: imageData,
                    suggestedFileName: fileName,
                    planName: selectedPlanName
                )
                bodyParts.append("![Screenshot](\(relativePath))")
            } catch {
                errorMessage = "Couldn't save screenshot: \(error.localizedDescription)"
                return
            }
        }
        if includeExtractedText && !extractedNotes.isEmpty {
            bodyParts.append(extractedNotes)
        }

        let trimmedWaiting = waitingOn.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = Task(
            title: trimmedTitle,
            plan: selectedPlanName,
            status: initialStatus,
            priority: priority,
            waitingOn: trimmedWaiting.isEmpty ? nil : trimmedWaiting,
            body: bodyParts.joined(separator: "\n\n")
        )

        do {
            try taskStore.createTask(task)
            onDismiss()
        } catch {
            errorMessage = "Couldn't create task: \(error.localizedDescription)"
        }
    }
}
