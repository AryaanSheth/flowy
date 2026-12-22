import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let model = AppModel()
    private var statusItem: NSStatusItem?
    private var settingsController: SettingsWindowController?
    private lazy var localWorkspace = LocalWorkspaceWindow { [weak self] in self?.model.captureAvailable == true }
    private var overlayController: OverlayWindowController?
    private var hotkeyMonitor: HotkeyMonitor?
    private let registeredShortcut = RegisteredShortcutState()
    private var menuShortcutItem: NSMenuItem?
    private var hotkeyUpdatePending = false
    private var menuStatusItem: NSMenuItem?
    private var menuOutputItem: NSMenuItem?
    private var menuTotalWordsItem: NSMenuItem?
    private var menuLastWPMItem: NSMenuItem?
    private var menuErrorItem: NSMenuItem?
    private var startRecordingItem: NSMenuItem?
    private var reviewRecordingItem: NSMenuItem?
    private var reviewStopItem: NSMenuItem?
    private let recordingInbox = CLIRecordingRequest.Inbox()
    private let stopInbox = CLIRecordingRequest.Inbox(expectedName: CLIRecordingRequest.stopName)
    private weak var cliRecording: RecordingSession?
    private var stopRecordingItem: NSMenuItem?
    private var cancelRecordingItem: NSMenuItem?
    private var checkForUpdatesItem: NSMenuItem?
    private var allowQuit = false
    private var onboardingController: OnboardingWindowController?
    private var autoUpdater: AutoUpdater?
    // Held alive so the SwiftUI translation task stays active (macOS 14+)
    private var translationBridge: AnyObject?
    private var translationWindow: NSWindow?

    private static let setupCompletedKey = "hasCompletedSetup"
    private static let hotkeySeededKey   = "hasSeededHotkey"

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Bootstrap Swift concurrency runtime before any UI interaction.
        // On macOS 26 beta, MainActor.assumeIsolated (called by SwiftUI on every
        // button press) crashes with EXC_BAD_ACCESS if the runtime hasn't been
        // initialized — the executor ref reads as 0x1e instead of a valid pointer.
        Task { @MainActor in }

        FlowyLog.info("App launched bundle=\(Bundle.main.bundlePath) pid=\(ProcessInfo.processInfo.processIdentifier)")
        NSApp.setActivationPolicy(.accessory)

        autoUpdater = AutoUpdater()
        settingsController = SettingsWindowController(model: model, shortcut: registeredShortcut)
        overlayController = OverlayWindowController()
        buildStatusItem()

        model.onWillBeginCapture = { [weak self] in
            self?.recordingInbox.invalidate()
            self?.stopInbox.invalidate()
            self?.cliRecording = nil
            self?.localWorkspace.pauseMeeting()
        }
        model.onStatusChanged = { [weak self] status in
            guard let self else { return }
            if status != .recording {
                self.stopInbox.invalidate()
                self.cliRecording = nil
            }
            self.onboardingController?.setup.statusChanged(status)
            self.hotkeyMonitor?.statusChanged(status)
            if status == .idle && self.hotkeyUpdatePending { self.installHotkey() }
            self.applyStatus(status)
            self.playFeedbackSound(for: status)
        }
        model.onHotkeyChanged = { [weak self] _ in
            self?.installHotkey()
        }
        model.onRecordingHUD = { [weak self] state in
            self?.overlayController?.show(state)
        }
        model.onAudioLevelChanged = { [weak self] level in
            self?.overlayController?.update(level: level)
        }
        model.onLastErrorChanged = { [weak self] error in
            self?.updateMenuError(error)
        }
        model.onStatsChanged = { [weak self] stats in
            self?.updateMenuStats(stats)
        }
        model.onConfigChanged = { [weak self] _ in
            guard let self else { return }
            self.recordingInbox.invalidate()
            self.applyStatus(self.model.status)
        }

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(receiveRecordingRequest(_:)),
            name: CLIRecordingRequest.name, object: nil, suspensionBehavior: .drop
        )
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(receiveStopRequest(_:)),
            name: CLIRecordingRequest.stopName, object: nil, suspensionBehavior: .drop
        )
        setupTranslation()

        // Defer hotkey installation to the next run loop cycle.
        // RegisterEventHotKey called during applicationDidFinishLaunching (before
        // the run loop's first iteration) produces a silent no-op on macOS 26 —
        // the registration returns noErr but events are never delivered. Dispatching
        // async ensures Carbon's event infrastructure is live before we register.
        DispatchQueue.main.async { [weak self] in
            self?.installHotkey()
        }

        if UserDefaults.standard.bool(forKey: Self.setupCompletedKey) {
            DispatchQueue.main.async { [weak self] in
                self?.model.warmUpAuthorizedRecognition()
            }
            settingsController?.show()
        } else {
            showOnboarding(at: .welcome)
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.refreshPermissions()
        updateOutputItem()
    }

    func applicationWillTerminate(_ notification: Notification) {
        DistributedNotificationCenter.default().removeObserver(self, name: CLIRecordingRequest.name, object: nil)
        DistributedNotificationCenter.default().removeObserver(self, name: CLIRecordingRequest.stopName, object: nil)
        recordingInbox.invalidate()
        stopInbox.invalidate()
        localWorkspace.close()
        hotkeyMonitor?.stop()
    }

    func applicationDidResignActive(_ notification: Notification) {
        recordingInbox.invalidate()
        stopInbox.invalidate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        allowQuit ? .terminateNow : .terminateCancel
    }

    private func setupTranslation() {
        guard #available(macOS 15, *) else { return }
        let bridge = TranslationBridge()
        let hostView = NSHostingView(rootView: TranslationBackgroundView(bridge: bridge))
        hostView.frame = NSRect(x: 0, y: 0, width: 1, height: 1)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.contentView = hostView
        win.isOpaque = false
        win.backgroundColor = .clear
        win.ignoresMouseEvents = true
        win.collectionBehavior = [.canJoinAllSpaces, .transient]
        win.setFrameOrigin(NSPoint(x: -1000, y: -1000))
        win.orderFrontRegardless()

        translationBridge = bridge
        translationWindow = win

        model.translateText = { [weak bridge] text, targetBCP47 in
            guard let bridge else { return text }
            return try await bridge.translate(text, targetLanguageBCP47: targetBCP47)
        }
        FlowyLog.info("Translation bridge installed")
    }

    @objc func resumeSetup() {
        NotificationCenter.default.post(name: Self.flushSettings, object: model)
        showOnboarding(at: .access)
    }

    static let flushSettings = Notification.Name("FlowyFlushSettings")

    private func showOnboarding(at phase: SetupSession.Phase) {
        recordingInbox.invalidate()
        model.refreshPermissions()
        if let onboardingController {
            onboardingController.show()
            return
        }
        onboardingController = OnboardingWindowController(
            model: model, phase: phase, shortcut: registeredShortcut,
            onClose: { [weak self] in
                self?.onboardingController = nil
            }
        ) { [weak self] in
            UserDefaults.standard.set(true, forKey: Self.setupCompletedKey)
            self?.onboardingController?.close()
            self?.settingsController?.show()
            // Surface the menu bar item by name so first-time users can spot
            // where Flowy lives — the #1 onboarding confusion was "it vanished."
            self?.flashStatusItemLabel()
        }
        onboardingController?.show()
    }

    /// Temporarily show "Flowy" beside the menu bar icon, then collapse to the
    /// icon alone. Helps a new user locate the app in the top-right status area.
    private func flashStatusItemLabel() {
        guard let button = statusItem?.button else { return }
        button.imagePosition = .imageLeading
        button.title = " Flowy"
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak button] in
            button?.title = ""
            button?.imagePosition = .imageOnly
        }
    }

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item

        item.button?.target = self
        item.button?.action = #selector(openSettings)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        let menu = NSMenu()
        let statusRow = NSMenuItem(title: "Status: Ready", action: nil, keyEquivalent: "")
        statusRow.isEnabled = false
        menuStatusItem = statusRow
        menu.addItem(statusRow)

        let shortcutRow = NSMenuItem(title: "Shortcut: Starting…", action: nil, keyEquivalent: "")
        shortcutRow.isEnabled = false
        menuShortcutItem = shortcutRow
        menu.addItem(shortcutRow)

        let outputRow = NSMenuItem(title: "Output: \(model.config.outputMode.title)", action: nil, keyEquivalent: "")
        outputRow.isEnabled = false
        menuOutputItem = outputRow
        menu.addItem(outputRow)

        let totalWordsRow = NSMenuItem(title: "Words: \(formatCount(model.stats.totalWords))", action: nil, keyEquivalent: "")
        totalWordsRow.isEnabled = false
        menuTotalWordsItem = totalWordsRow
        menu.addItem(totalWordsRow)

        let lastWPMRow = NSMenuItem(title: wpmTitle(model.stats), action: nil, keyEquivalent: "")
        lastWPMRow.isEnabled = false
        menuLastWPMItem = lastWPMRow
        menu.addItem(lastWPMRow)

        let errorRow = NSMenuItem(title: "Last error: None", action: nil, keyEquivalent: "")
        errorRow.isEnabled = false
        errorRow.isHidden = true
        menuErrorItem = errorRow
        menu.addItem(errorRow)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Settings", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "History", action: #selector(openHistory), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Transcribe File or Meeting…", action: #selector(openLocalWorkspace), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Permissions & Setup…", action: #selector(resumeSetup), keyEquivalent: ""))
        let startItem = NSMenuItem(title: "Start Recording", action: #selector(startRecording), keyEquivalent: "")
        let stopItem = NSMenuItem(title: "Stop Recording", action: #selector(stopRecording), keyEquivalent: "")
        startRecordingItem = startItem
        stopRecordingItem = stopItem
        menu.addItem(startItem)
        menu.addItem(stopItem)
        let cancelItem = NSMenuItem(title: "Cancel Recording", action: #selector(cancelRecording), keyEquivalent: "")
        cancelRecordingItem = cancelItem
        menu.addItem(cancelItem)
        let review = NSMenuItem(title: "Review CLI Recording…", action: #selector(reviewRecording), keyEquivalent: "")
        reviewRecordingItem = review
        menu.addItem(review)
        let reviewStop = NSMenuItem(title: "Review CLI Stop…", action: #selector(reviewStopRecording), keyEquivalent: "")
        reviewStopItem = reviewStop
        menu.addItem(reviewStop)
        if let autoUpdater, autoUpdater.isAvailable {
            menu.addItem(.separator())
            let updateItem = NSMenuItem(title: "Check for Updates...", action: #selector(checkForUpdates), keyEquivalent: "")
            checkForUpdatesItem = updateItem
            menu.addItem(updateItem)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Flowy", action: #selector(quit), keyEquivalent: "q"))
        for item in menu.items {
            item.target = self
        }
        item.menu = menu

        applyStatus(model.status)
    }

    private func installHotkey() {
        guard model.status == .idle else {
            hotkeyUpdatePending = true
            return
        }
        hotkeyUpdatePending = false
        let hotkey = model.config.hotkey
        let mode = model.config.hotkeyMode
        do {
            if let hotkeyMonitor {
                try hotkeyMonitor.update(hotkey: hotkey, mode: mode)
            } else {
                let monitor = try HotkeyMonitor(hotkey: hotkey, mode: mode)
                if !UserDefaults.standard.bool(forKey: Self.hotkeySeededKey) {
                    try monitor.start()
                    monitor.stop()
                    UserDefaults.standard.set(true, forKey: Self.hotkeySeededKey)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        guard let self, self.hotkeyMonitor == nil else { return }
                        self.installHotkey()
                    }
                    return
                }
                monitor.keySetup = { [weak self] in self?.onboardingController.flatMap { $0.isKey ? $0.setup : nil } }
                monitor.onSetupStart = { [weak self] in self?.shortcutPressed(in: $0) }
                monitor.onStart = { [weak self] in self?.shortcutPressed() }
                monitor.onStop = { [weak self] in self?.stopRecording() }
                try monitor.start()
                hotkeyMonitor = monitor
            }
        } catch {
            let fallback = hotkeyMonitor?.effectiveHotkey.map { " Still using \($0)." } ?? ""
            model.lastError = error.localizedDescription + fallback
            FlowyLog.error("Hotkey setup failed: \(error.localizedDescription)")
        }
        if let monitor = hotkeyMonitor, let effective = monitor.effectiveHotkey {
            registeredShortcut.effective = RegisteredShortcut(keys: effective, mode: monitor.mode)
            menuShortcutItem?.title = "Shortcut: \(effective) (\(monitor.mode.title))"
        } else {
            registeredShortcut.effective = nil
            menuShortcutItem?.title = "Shortcut unavailable — use Start Recording"
        }
    }

    private func shortcutPressed(in setup: SetupSession? = nil) {
        if model.status == .idle {
            if let setup {
                setup.start()
            } else {
                model.startRecording()
            }
        } else if model.status == .recording {
            model.stopRecording()
        }
        if model.status != .recording { hotkeyMonitor?.resetRecordingGesture() }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem === reviewRecordingItem { return recordingInbox.available && canReviewRecording }
        if menuItem === reviewStopItem { return stopInbox.available && canReviewStop }
        if menuItem === startRecordingItem { return model.status == .idle && onboardingController?.isKey != true }
        if menuItem === stopRecordingItem { return model.status == .recording }
        if menuItem === cancelRecordingItem { return model.status != .idle }
        return true
    }

    private func applyStatus(_ status: AppStatus) {
        let image = NSImage(systemSymbolName: status.systemImageName, accessibilityDescription: status.label)
        image?.isTemplate = status != .recording
        statusItem?.button?.image = image
        let menuBarTitle = model.config.activeMenuBarLabelEnabled ? status.menuBarTitle : ""
        statusItem?.button?.imagePosition = menuBarTitle.isEmpty ? .imageOnly : .imageLeading
        statusItem?.button?.title = menuBarTitle
        if onboardingController?.setup.capturing == true {
            statusItem?.button?.toolTip = "Flowy practice: \(status.label)"
        } else {
            statusItem?.button?.toolTip = status.toolTip
        }
        menuStatusItem?.title = "Status: \(status.menuTitle)"
        updateOutputItem()
        startRecordingItem?.isEnabled = status == .idle
        stopRecordingItem?.isEnabled = status == .recording
        cancelRecordingItem?.isEnabled = status != .idle
        updateMenuError(model.lastError)
        updateMenuStats(model.stats)
    }

    private func updateOutputItem() {
        let mode = model.permissions.accessibilityTrusted ? model.config.outputMode : .clipboard
        menuOutputItem?.title = onboardingController?.setup.capturing == true ? "Output: Practice preview" : "Default output: \(mode.title)"
    }

    private func playFeedbackSound(for status: AppStatus) {
        guard model.config.feedbackSoundsEnabled else { return }

        let soundName: String
        switch status {
        case .recording:
            soundName = "Pop"
        case .transcribing:
            soundName = "Tink"
        case .idle:
            soundName = "Glass"
        }

        NSSound(named: NSSound.Name(soundName))?.play()
    }

    private func updateMenuError(_ error: String?) {
        if let error, !error.isEmpty {
            menuErrorItem?.title = "Last error: \(error)"
            menuErrorItem?.isHidden = false
        } else {
            menuErrorItem?.title = "Last error: None"
            menuErrorItem?.isHidden = true
        }
    }

    private func updateMenuStats(_ stats: DictationStats) {
        menuTotalWordsItem?.title = "Words: \(formatCount(stats.totalWords))"
        menuLastWPMItem?.title = wpmTitle(stats)
    }

    private func wpmTitle(_ stats: DictationStats) -> String {
        guard stats.overallWPM > 0 else { return "Avg: -- WPM" }
        return "Avg: \(stats.overallWPM) WPM"
    }

    private func formatCount(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    @objc private func openSettings() {
        onboardingController?.close()
        settingsController?.show()
    }

    @objc private func openHistory() {
        onboardingController?.close()
        settingsController?.show(page: .history)
    }

    @objc private func openLocalWorkspace() {
        recordingInbox.invalidate()
        localWorkspace.show()
    }

    private var canReviewRecording: Bool {
        !allowQuit && !NSApp.isActive && NSApp.modalWindow == nil && onboardingController == nil &&
        model.captureAvailable && UserDefaults.standard.bool(forKey: Self.setupCompletedKey)
    }

    @objc private func receiveRecordingRequest(_ note: Notification) {
        recordingInbox.receive(note, eligible: canReviewRecording)
    }

    @objc private func reviewRecording() {
        guard canReviewRecording,
              let source = NSWorkspace.shared.frontmostApplication,
              let bundleID = source.bundleIdentifier,
              !model.config.disabledAppBundleIDs.contains(bundleID) else {
            recordingInbox.invalidate()
            return
        }
        do {
            _ = try FocusedField.capture(app: source, avoidSecure: true, insert: false)
        } catch {
            recordingInbox.invalidate()
            return
        }
        recordingInbox.review(ready: {
            model.refreshPermissions()
            return !allowQuit && onboardingController == nil && model.captureAvailable &&
                CLIRecordingRequest.permits(model.config, permissions: model.permissions)
        }, confirm: {
            let alert = NSAlert()
            alert.messageText = "Start microphone recording?"
            let history = model.config.saveTranscriptHistory ? "History is on." : "History is off."
            alert.informativeText = """
            Any local app can request this. Only continue if you just ran Flowy --local record.
            Apple on-device dictation will try to copy the result to the clipboard without pasting. \(history)
            Use the Flowy menu to stop or cancel.
            """
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Start Recording")
            NSApp.activate(ignoringOtherApps: true)
            return alert.runModal() == .alertSecondButtonReturn
        }, start: {
            guard NSApp.isActive,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            else { return }
            cliRecording = model.startApprovedCLIRecording()
        })
    }

    private var canReviewStop: Bool {
        !allowQuit && NSApp.modalWindow == nil && onboardingController == nil &&
        CLIRecordingRequest.owns(cliRecording, recording: model.activeDictationRecording)
    }

    @objc private func receiveStopRequest(_ note: Notification) {
        stopInbox.receive(note, eligible: canReviewStop)
    }

    @objc private func reviewStopRecording() {
        guard canReviewStop, let session = cliRecording else { return }
        stopInbox.review(ready: {
            !allowQuit && onboardingController == nil && cliRecording === session &&
            CLIRecordingRequest.owns(session, recording: model.activeDictationRecording)
        }, confirm: {
            let alert = NSAlert()
            alert.messageText = "Stop the CLI-requested recording?"
            alert.informativeText = "Any local app can request this. Only continue if you just ran Flowy --local record stop."
            alert.addButton(withTitle: "Keep Recording")
            alert.addButton(withTitle: "Stop Recording")
            NSApp.activate(ignoringOtherApps: true)
            return alert.runModal() == .alertSecondButtonReturn
        }, start: {
            model.stopRecording()
        })
    }

    @objc private func startRecording() {
        guard onboardingController?.isKey != true else { return }
        model.startRecording()
    }

    @objc private func stopRecording() {
        model.stopRecording()
    }

    @objc private func cancelRecording() {
        model.cancelRecording()
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        autoUpdater?.checkForUpdates(sender)
    }

    @objc private func quit() {
        allowQuit = true
        NSApp.terminate(nil)
    }
}

private extension AppStatus {
    var menuBarTitle: String {
        switch self {
        case .idle: return ""
        case .recording: return " REC"
        case .transcribing: return " ..."
        }
    }

    var menuTitle: String {
        switch self {
        case .idle: return "Ready"
        case .recording: return "Listening"
        case .transcribing: return "Transcribing"
        }
    }

    var toolTip: String {
        switch self {
        case .idle: return "Flowy is ready"
        case .recording: return "Flowy is recording. Choose Stop Recording to stop."
        case .transcribing: return "Flowy is transcribing."
        }
    }
}
