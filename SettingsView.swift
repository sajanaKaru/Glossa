import SwiftUI
import AppKit

public enum KeyConnectionStatus: Equatable {
    case notConfigured
    case unverified
    case testing
    case connected
    case invalid(String)
}

public struct SettingsView: View {
    private static let validationSession = URLSession(
        configuration: ProviderNetworking.makeConfiguration(timeout: 15.0),
        delegate: SameOriginRedirectDelegate(),
        delegateQueue: nil
    )

    @Binding public var isPresented: Bool
    public var onKeySaved: (() -> Void)?

    @State private var selectedProvider: AIProvider = AIProvider.current
    @State private var selectedModel: String = AIProvider.current.selectedModel
    @State private var enteredKey: String = ""
    @State private var showKey: Bool = false
    @State private var keyStatus: KeyConnectionStatus = .notConfigured
    @State private var isTesting: Bool = false
    @State private var initialKey: String = ""
    @State private var errorMessage: String = ""
    // Separate from errorMessage, which field and model changes erase
    @State private var removalNotice: KeyRemovalNotice?
    @State private var currentTestTask: URLSessionDataTask?
    @State private var currentTestRequestId: UUID?
    @State private var currentTestTimeoutWorkItem: DispatchWorkItem?
    @State private var lastTestedKey: String = ""
    @State private var pendingConflictCandidates: [ConflictCandidate] = []
    @State private var selectedConflictCandidate: ConflictCandidate? = nil
    @State private var isPerformingProgrammaticClear: Bool = false
    @ObservedObject private var launchHelper = LaunchAtLoginHelper.shared
    @AppStorage("autoReplaceOnPolish") private var autoReplaceOnPolish: Bool = false
    @State private var isAccessibilityTrusted: Bool = AXIsProcessTrusted()

    public init(isPresented: Binding<Bool>, onKeySaved: (() -> Void)? = nil) {
        self._isPresented = isPresented
        self.onKeySaved = onKeySaved
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 18))
                    .foregroundColor(.accentColor)
                Text("Settings")
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                Button(action: {
                    cancelInFlightTest()
                    isPresented = false
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close Settings")
            }
            .padding(.bottom, 2)

            Divider()

            // Conflict banner if conflicting keys exist in fallback storage (Groq only)
            if selectedProvider == .groq && !pendingConflictCandidates.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(pendingConflictCandidates.count > 1 ? "Multiple conflicting keys found in storage (\(pendingConflictCandidates.count)):" : "Conflicting key found in storage:")
                            .font(.caption)
                            .fontWeight(.medium)
                    }

                    ForEach(pendingConflictCandidates) { candidate in
                        HStack(spacing: 8) {
                            Text(candidate.maskedKey)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("Use This Key") {
                                applyConflictCandidate(candidate)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            Button("Discard") {
                                discardConflictCandidate(candidate)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12))
                .cornerRadius(8)
            }

            // AI Provider Picker
            VStack(alignment: .leading, spacing: 6) {
                Text("AI Provider:")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(.secondary)

                Picker("", selection: $selectedProvider) {
                    ForEach(AIProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            // Model Selection Picker
            VStack(alignment: .leading, spacing: 6) {
                Text("Model:")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(.secondary)

                Picker("", selection: $selectedModel) {
                    ForEach(selectedProvider.models, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }

            // API Key Input Section
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(selectedProvider.keyPromptTitle)
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(action: {
                        NSWorkspace.shared.open(selectedProvider.consoleUrl)
                    }) {
                        HStack(spacing: 3) {
                            Text((selectedProvider == .groq || selectedProvider == .gemini) ? "Get Free Key" : "Get API Key")
                            Image(systemName: "arrow.up.right.square")
                        }
                        .font(.caption)
                        .foregroundColor(.accentColor)
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 6) {
                    if showKey {
                        TextField(selectedProvider.keyPlaceholder, text: $enteredKey)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    } else {
                        SecureField(selectedProvider.keyPlaceholder, text: $enteredKey)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }

                    // Show / Hide Key Toggle
                    Button(action: { showKey.toggle() }) {
                        Image(systemName: showKey ? "eye.slash.fill" : "eye.fill")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(showKey ? "Hide API Key" : "Show API Key")

                    // Paste Button
                    Button(action: pasteFromClipboard) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("Paste from Clipboard")
                }
            }

            // Status Badge and Test Connection
            HStack(spacing: 12) {
                // Status Badge
                HStack(spacing: 5) {
                    switch keyStatus {
                    case .notConfigured:
                        Image(systemName: "questionmark.circle.fill")
                            .foregroundColor(.orange)
                        Text("Not Configured")
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.orange)
                    case .unverified:
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundColor(.yellow)
                        Text("Saved (Unverified)")
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.yellow)
                    case .testing:
                        ProgressView()
                            .controlSize(.small)
                        Text("Verifying...")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    case .connected:
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text("Connected")
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.green)
                    case .invalid(let reason):
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                        Text(reason)
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.red)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.1))
                .cornerRadius(6)

                Spacer()

                // Test Connection Button
                Button(action: testConnection) {
                    if isTesting {
                        ProgressView().controlSize(.small)
                            .frame(width: 80)
                    } else {
                        Text("Test Connection")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isTesting || enteredKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            // Error display if Keychain operation failed
            if !errorMessage.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "xmark.octagon.fill")
                        .foregroundColor(.red)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundColor(.red)
                        .lineLimit(2)
                }
            }

            // Outcome of Clear Key when something was left in the Keychain
            if let notice = removalNotice {
                HStack(alignment: .top, spacing: 4) {
                    Image(systemName: notice.isFailure ? "xmark.octagon.fill" : "info.circle.fill")
                    Text(notice.message)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .foregroundColor(notice.isFailure ? .red : .orange)
            }

            Divider()

            // English Polish Behavior Section
            VStack(alignment: .leading, spacing: 10) {
                Text("English Polish Behavior")
                    .font(.system(size: 13, weight: .semibold))

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-replace selected text on Polish")
                            .font(.system(size: 12, weight: .medium))
                        Text("Directly replaces selection in target app without popover")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    Toggle("", isOn: $autoReplaceOnPolish)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .onChange(of: autoReplaceOnPolish) { _, enabled in
                            refreshAccessibilityStatus()
                            if enabled && !isAccessibilityTrusted {
                                promptForAccessibilityPermission()
                            }
                        }
                }

                HStack(spacing: 6) {
                    Circle()
                        .fill(isAccessibilityTrusted ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(isAccessibilityTrusted ? "Accessibility Permission Active" : "Accessibility Permission Required")
                        .font(.system(size: 10.5))
                        .foregroundColor(isAccessibilityTrusted ? .secondary : .orange)

                    if !isAccessibilityTrusted {
                        Spacer()
                        Button("Open Privacy Settings...") {
                            openAccessibilityPreferences()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(.accentColor)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(Color.secondary.opacity(0.08))
                .cornerRadius(4)
            }

            Divider()

            // Startup & Behavior Section
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Startup & Behavior")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button(action: {
                        NotificationCenter.default.post(name: NSNotification.Name("OpenAbout"), object: nil)
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "info.circle")
                            Text("About Glossa...")
                        }
                        .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.accentColor)
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Launch at Login")
                            .font(.system(size: 12, weight: .medium))
                        Text("Start Glossa automatically when Mac boots")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    // Status Pill
                    HStack(spacing: 4) {
                        Circle()
                            .fill(launchHelper.isEnabled ? Color.green : (launchHelper.status == .requiresApproval ? Color.orange : Color.secondary.opacity(0.4)))
                            .frame(width: 7, height: 7)
                        Text(launchHelper.isEnabled ? "Enabled" : (launchHelper.status == .requiresApproval ? "Approval Needed" : "Disabled"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(launchHelper.isEnabled ? .green : (launchHelper.status == .requiresApproval ? .orange : .secondary))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.1))
                    .cornerRadius(4)

                    Toggle("", isOn: Binding(
                        get: { launchHelper.isEnabled },
                        set: { newVal in launchHelper.setLaunchAtLogin(newVal) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }

                HStack {
                    Button(action: {
                        launchHelper.openSystemLoginItemsSettings()
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape")
                                .font(.system(size: 10))
                            Text("Open Login Items Settings...")
                                .font(.system(size: 10.5))
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)

                    Spacer()

                    if !launchHelper.errorMessage.isEmpty {
                        Text(launchHelper.errorMessage)
                            .font(.system(size: 10))
                            .foregroundColor(.orange)
                            .lineLimit(1)
                    }
                }
            }

            Divider()

            // Footer Actions
            HStack {
                if !enteredKey.isEmpty {
                    Button(action: { _ = deleteStoredKey() }) {
                        Text("Clear Key")
                            .foregroundColor(.red)
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                }

                Spacer()

                Button("Cancel") {
                    cancelInFlightTest()
                    isPresented = false
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                // Save button requires validation before saving unless clearing key
                Button("Save") {
                    saveKey()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(isTesting || isSaveDisabled)
            }
        }
        .padding(18)
        .frame(width: 420)
        .onAppear {
            loadCurrentKey()
            refreshAccessibilityStatus()
        }
        .onChange(of: enteredKey) { _, newKey in
            handleInputChanged(newKey: newKey)
        }
        .onChange(of: selectedProvider) { _, newProvider in
            handleProviderChanged(to: newProvider)
        }
        .onChange(of: selectedModel) { _, newModel in
            selectedProvider.selectedModel = newModel
            handleModelChanged()
            onKeySaved?()
        }
    }

    private var isSaveDisabled: Bool {
        let trimmed = enteredKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return false // Allow saving empty to delete/clear
        }
        // Scope requirement: must be verified (.connected) before saving
        return keyStatus != .connected
    }

    private func cancelInFlightTest() {
        currentTestRequestId = nil
        currentTestTimeoutWorkItem?.cancel()
        currentTestTimeoutWorkItem = nil
        currentTestTask?.cancel()
        currentTestTask = nil
        isTesting = false
    }

    private func handleInputChanged(newKey: String) {
        cancelInFlightTest()

        let trimmed = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            keyStatus = .notConfigured
        } else if trimmed == lastTestedKey && keyStatus == .connected {
            // Key matches the one currently tested and verified
        } else if trimmed == initialKey {
            keyStatus = .unverified
        } else {
            keyStatus = .notConfigured
        }
        if !isPerformingProgrammaticClear {
            errorMessage = ""
        }
        // Only a newly entered key retires the notice. This runs after programmatic changes
        // too, so it must not depend on isPerformingProgrammaticClear.
        if !trimmed.isEmpty && trimmed != initialKey {
            removalNotice = nil
        }
    }

    /// A "Connected" result belongs to the model it was tested with.
    private func handleModelChanged() {
        cancelInFlightTest()
        lastTestedKey = ""
        errorMessage = ""
        keyStatus = enteredKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .notConfigured : .unverified
    }

    private func loadCurrentKey() {
        isPerformingProgrammaticClear = true
        defer {
            isPerformingProgrammaticClear = false
        }
        cancelInFlightTest()
        errorMessage = ""
        enteredKey = ""
        initialKey = ""
        lastTestedKey = ""
        keyStatus = .notConfigured
        pendingConflictCandidates = []
        selectedConflictCandidate = nil

        do {
            if let key = try KeychainHelper.shared.getKey(account: selectedProvider.keychainAccount), !key.isEmpty {
                enteredKey = key
                initialKey = key
                keyStatus = .unverified
            } else {
                enteredKey = ""
                initialKey = ""
                keyStatus = .notConfigured
            }
            lastTestedKey = ""

            if selectedProvider == .groq {
                pendingConflictCandidates = try KeychainHelper.shared.getPendingConflictCandidates()
                if let warning = KeychainHelper.shared.fallbackRecoveryWarning, errorMessage.isEmpty {
                    errorMessage = warning
                }
            } else {
                pendingConflictCandidates = []
            }
        } catch {
            enteredKey = ""
            initialKey = ""
            lastTestedKey = ""
            keyStatus = .notConfigured
            pendingConflictCandidates = []
            selectedConflictCandidate = nil
            errorMessage = "Keychain error: \(error.localizedDescription)"
        }
    }

    private func handleProviderChanged(to newProvider: AIProvider) {
        cancelInFlightTest()
        isPerformingProgrammaticClear = true
        enteredKey = ""
        initialKey = ""
        lastTestedKey = ""
        keyStatus = .notConfigured
        pendingConflictCandidates = []
        selectedConflictCandidate = nil
        errorMessage = ""
        removalNotice = nil
        isPerformingProgrammaticClear = false

        selectedProvider = newProvider
        selectedModel = newProvider.selectedModel
        AIProvider.current = newProvider
        loadCurrentKey()
        onKeySaved?()
    }

    private func applyConflictCandidate(_ candidate: ConflictCandidate) {
        cancelInFlightTest()
        errorMessage = ""
        enteredKey = candidate.key
        lastTestedKey = ""
        keyStatus = .unverified
        selectedConflictCandidate = candidate
        pendingConflictCandidates.removeAll(where: { $0.id == candidate.id })
    }

    private func discardConflictCandidate(_ candidate: ConflictCandidate) {
        cancelInFlightTest()
        errorMessage = ""
        do {
            try KeychainHelper.shared.discardConflictCandidate(id: candidate.id)
            pendingConflictCandidates.removeAll(where: { $0.id == candidate.id })
            onKeySaved?()
        } catch {
            errorMessage = "Failed to discard fallback key: \(error.localizedDescription)"
        }
    }

    private func pasteFromClipboard() {
        if let clip = NSPasteboard.general.string(forType: .string) {
            let trimmed = clip.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                enteredKey = trimmed
            }
        }
    }

    /// Returns true when the key is gone and there is nothing the user needs to read.
    @discardableResult
    private func deleteStoredKey() -> Bool {
        cancelInFlightTest()
        errorMessage = ""
        removalNotice = nil
        let account = selectedProvider.keychainAccount
        let hadKey = !initialKey.isEmpty
        defer { onKeySaved?() }

        do {
            let emptied = try KeychainHelper.shared.deleteKey(account: account)
            enteredKey = ""
            initialKey = ""
            lastTestedKey = ""
            keyStatus = .notConfigured
            pendingConflictCandidates = []
            selectedConflictCandidate = nil
            if hadKey {
                removalNotice = KeyRemovalNotice.cleared(emptied: emptied)
            }
            return removalNotice == nil
        } catch {
            // Show what is really stored instead of an empty field
            loadCurrentKey()
            let stillUsed: Bool?
            do {
                stillUsed = try KeychainHelper.shared.getKey(account: account) != nil
            } catch {
                stillUsed = nil
            }
            errorMessage = ""
            removalNotice = KeyRemovalNotice.failed(
                providerName: selectedProvider.displayName,
                account: account,
                stillUsed: stillUsed,
                reason: error.localizedDescription
            )
            return false
        }
    }

    private func testConnection() {
        let trimmed = enteredKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            keyStatus = .notConfigured
            return
        }

        cancelInFlightTest()

        // Reject a malformed or wrong-provider key before it leaves the Mac
        if let reason = APIKeyValidator.validationError(for: trimmed, provider: selectedProvider) {
            keyStatus = .invalid(reason)
            return
        }

        let requestId = UUID()
        currentTestRequestId = requestId
        isTesting = true
        keyStatus = .testing
        errorMessage = ""
        let targetKey = trimmed
        let targetProvider = selectedProvider

        let targetModel = selectedModel

        var request = ConnectionCheck.request(provider: targetProvider, model: targetModel, key: targetKey)
        let timeout = targetProvider.requestTimeout(model: targetModel, standard: 15.0)
        request.timeoutInterval = timeout
        let timeoutBadge = "Connection timed out (\(Int(timeout))s)"

        let timeoutWorkItem = DispatchWorkItem { [targetKey, targetProvider, timeoutBadge] in
            guard self.currentTestRequestId == requestId else {
                return
            }
            self.currentTestRequestId = nil
            self.currentTestTimeoutWorkItem = nil
            self.currentTestTask?.cancel()
            self.currentTestTask = nil
            self.isTesting = false

            guard self.selectedProvider == targetProvider else {
                return
            }
            let currentTrimmed = self.enteredKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard currentTrimmed == targetKey else {
                return
            }

            self.keyStatus = .invalid(timeoutBadge)
        }
        self.currentTestTimeoutWorkItem = timeoutWorkItem
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: timeoutWorkItem)

        let task = Self.validationSession.dataTask(with: request) { data, response, error in
            DispatchQueue.main.async {
                // Generation ID validation to prevent stale callbacks and race conditions
                guard self.currentTestRequestId == requestId else {
                    return
                }

                self.currentTestTimeoutWorkItem?.cancel()
                self.currentTestTimeoutWorkItem = nil
                self.isTesting = false
                self.currentTestTask = nil

                // Race condition check: Ensure provider and input text have not mutated
                guard self.selectedProvider == targetProvider else {
                    return
                }
                let currentTrimmed = self.enteredKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard currentTrimmed == targetKey else {
                    return
                }

                if let error = error {
                    let nsErr = error as NSError
                    if nsErr.code == NSURLErrorCancelled {
                        return
                    } else if nsErr.code == NSURLErrorTimedOut {
                        self.keyStatus = .invalid(timeoutBadge)
                    } else {
                        self.keyStatus = .invalid("Network error")
                    }
                    return
                }

                guard let httpResponse = response as? HTTPURLResponse else {
                    self.keyStatus = .invalid("No response")
                    return
                }

                switch ConnectionCheck.evaluate(model: targetModel, statusCode: httpResponse.statusCode, body: data ?? Data()) {
                case .ok:
                    self.keyStatus = .connected
                    self.lastTestedKey = targetKey
                case .failed(let badge, let detail):
                    self.keyStatus = .invalid(badge)
                    self.errorMessage = detail ?? ""
                }
            }
        }
        currentTestTask = task
        task.resume()
    }

    private func refreshAccessibilityStatus() {
        isAccessibilityTrusted = AXIsProcessTrusted()
    }

    private func promptForAccessibilityPermission() {
        let promptOpts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(promptOpts)
        refreshAccessibilityStatus()
    }

    private func openAccessibilityPreferences() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func saveKey() {
        cancelInFlightTest()
        let trimmed = enteredKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !errorMessage.isEmpty && trimmed.isEmpty {
            return
        }
        errorMessage = ""

        if trimmed.isEmpty {
            // The user has already seen what was left behind: Save just closes
            if let notice = removalNotice, !notice.isFailure {
                removalNotice = nil
                isPresented = false
                return
            }
            if deleteStoredKey() {
                isPresented = false
            }
            return
        }

        removalNotice = nil
        do {
            try KeychainHelper.shared.saveKey(trimmed, account: selectedProvider.keychainAccount)
            initialKey = trimmed
            selectedProvider.selectedModel = selectedModel
            AIProvider.current = selectedProvider
            onKeySaved?()
        } catch {
            errorMessage = "Failed to save key: \(error.localizedDescription)"
            return
        }

        if selectedProvider == .groq, let selected = selectedConflictCandidate, trimmed == selected.key {
            do {
                try KeychainHelper.shared.discardConflictCandidate(id: selected.id)
                selectedConflictCandidate = nil
                UserDefaults.standard.removeObject(forKey: KeychainHelper.pendingRedundantCleanupKey)
            } catch {
                UserDefaults.standard.set(true, forKey: KeychainHelper.pendingRedundantCleanupKey)
                if !pendingConflictCandidates.contains(where: { $0.id == selected.id }) {
                    pendingConflictCandidates.insert(selected, at: 0)
                }
                errorMessage = "Key saved, but failed to clean up secondary storage: \(error.localizedDescription)"
                return
            }
        }

        isPresented = false
    }
}

// MARK: - Settings window

/// Owns the Settings window. A reopened window gets a fresh view, so notices, errors and unsaved
/// input from last time are gone; a window that is already open is only brought forward.
final class SettingsWindowController {
    private(set) var window: NSWindow?
    private let onKeySaved: () -> Void

    init(onKeySaved: @escaping () -> Void) {
        self.onKeySaved = onKeySaved
    }

    func show() {
        let window = self.window ?? makeWindow()
        if !window.isVisible {
            let isPresented = Binding<Bool>(
                get: { [weak window] in window?.isVisible ?? false },
                set: { [weak window] presented in
                    if !presented {
                        window?.orderOut(nil)
                    }
                }
            )
            window.contentView = NSHostingView(rootView: SettingsView(isPresented: isPresented, onKeySaved: onKeySaved))
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 630),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Glossa Settings"
        window.center()
        window.isReleasedWhenClosed = false
        self.window = window
        return window
    }
}
