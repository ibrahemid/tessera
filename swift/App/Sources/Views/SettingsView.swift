import SwiftUI
import AppKit
import TesseraCore

// MARK: Settings

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, security, vault, backup
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "General"
        case .security: return "Security"
        case .vault: return "Vault"
        case .backup: return "Backup"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .security: return "lock"
        case .vault: return "externaldrive"
        case .backup: return "arrow.up.doc"
        }
    }
}

/// The control whose result a feedback line belongs to; each line shows under
/// its own control.
enum SettingsFeedbackSlot: Hashable {
    case touchID, passphrase, vaultFile, duplicates, export, restore, links
}

/// A tab grows by the result lines it shows, so each line stays in view next to
/// its control instead of scrolling below the window.
enum SettingsTabHeight {
    static let infoLine: CGFloat = 40
    static let failureLine: CGFloat = 72
    static let pendingRow: CGFloat = 56
    static let skipList: CGFloat = 150

    static func height(base: CGFloat, showing notices: [AppModel.Notice]) -> CGFloat {
        notices.reduce(base) { total, notice in
            switch notice {
            case .info, .undoable: return total + infoLine
            case .failure, .failureDetail: return total + failureLine
            }
        }
    }
}

/// Sizes a settings tab to its form's content, so the tab never scrolls. `estimate` holds until the
/// form is first laid out, and on macOS 14.
struct SettingsTabFit: ViewModifier {
    let estimate: CGFloat
    @State private var measured: CGFloat?

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    (geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom).rounded(.up)
                } action: { _, height in
                    measured = height
                }
                .frame(height: measured ?? estimate)
        } else {
            content.frame(height: estimate)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.undoManager) private var undoManager
    @AppStorage("tessera.theme") private var theme: AppTheme = .system
    @StateObject private var launchAtLogin: LaunchAtLogin
    @State private var tab: SettingsTab
    @State private var feedback: [SettingsFeedbackSlot: AppModel.Notice]
    @State private var linksLeftOut: [ExportSkip]
    @State private var exporting = false
    @State private var restoring = false
    @State private var exportingAccounts = false
    @State private var passphraseSheet: RecoveryPassphraseView.Purpose?
    @State private var finishingKeyChange = false
    @State private var confirmReset = false
    @State private var pendingDuplicates: [Account] = []
    @State private var confirmDuplicates = false
    /// Renders one tab without the tab bar, for screenshots of each tab.
    private let singleTab: SettingsTab?
    private let appStore = AppStoreOpener()

    init() {
        _launchAtLogin = StateObject(wrappedValue: LaunchAtLogin())
        _tab = State(initialValue: .general)
        _feedback = State(initialValue: [:])
        _linksLeftOut = State(initialValue: [])
        singleTab = nil
    }

    #if DEBUG
    init(tab: SettingsTab, feedback: [SettingsFeedbackSlot: AppModel.Notice] = [:], linksLeftOut: [ExportSkip] = [],
         launchAtLogin: LaunchAtLogin = .forRenders()) {
        _launchAtLogin = StateObject(wrappedValue: launchAtLogin)
        _tab = State(initialValue: tab)
        _feedback = State(initialValue: feedback)
        _linksLeftOut = State(initialValue: linksLeftOut)
        singleTab = tab
    }
    #endif

    /// Real version from the bundle, so it never drifts from the build.
    static var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String, build != short {
            return "\(short) (\(build))"
        }
        return short
    }

    var body: some View {
        tabs
        .frame(width: 460)
        .tint(Palette.accentFill)
        .sheet(isPresented: $exporting) {
            ExportBackupView { url in feedback[.export] = .info("Backup saved as \(url.lastPathComponent).") }
        }
        .sheet(isPresented: $restoring) {
            RestoreBackupView { line in feedback[.restore] = .info(line) }
        }
        .sheet(isPresented: $exportingAccounts) {
            ExportAccountsView().environmentObject(model)
        }
        .sheet(item: $passphraseSheet) { purpose in
            RecoveryPassphraseView(purpose: purpose, onSaved: { report in
                feedback[.passphrase] = .info(UserMessage.keyChangeLine(UserMessage.recoveryPassphraseSaved,
                                                                        report: report))
            }, onTouchID: showTouchIDChange)
        }
        .sheet(isPresented: $finishingKeyChange) {
            FinishKeyChangeView { report in
                feedback[.passphrase] = .info(UserMessage.keyChangeLine(UserMessage.keyChangeFinished, report: report))
            }
        }
        .resetTesseraDialog(isPresented: $confirmReset, model: model)
        .confirmationDialog(duplicatesDialog.title, isPresented: $confirmDuplicates, titleVisibility: .visible) {
            Button(duplicatesDialog.action, role: .destructive) { removeDuplicates() }
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: {
            Text(duplicatesDialog.message)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
    }

    // MARK: Tabs

    @ViewBuilder
    private var tabs: some View {
        if let singleTab {
            content(for: singleTab)
        } else {
            TabView(selection: $tab) {
                ForEach(SettingsTab.allCases) { t in
                    content(for: t)
                        .tabItem { Label(t.title, systemImage: t.symbol) }
                        .tag(t)
                }
            }
        }
    }

    @ViewBuilder
    private func content(for tab: SettingsTab) -> some View {
        switch tab {
        case .general: generalTab
        case .security: securityTab
        case .vault: vaultTab
        case .backup: backupTab
        }
    }

    private var generalTab: some View {
        Form {
            Section {
                Picker("Theme", selection: $theme) {
                    ForEach(AppTheme.allCases) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented)
            }
            Section {
                Toggle("Launch at login", isOn: Binding(
                    get: { launchAtLogin.isEnabled },
                    set: { launchAtLogin.setEnabled($0) }
                ))
                if launchAtLogin.offersLoginItemsSettings {
                    VStack(alignment: .leading, spacing: 8) {
                        if launchAtLogin.needsApproval {
                            hint("Waiting for your approval in System Settings > General > Login Items.")
                        }
                        if let e = launchAtLogin.errorText { ErrorLine(e) }
                        Button("Open Login Items Settings") { launchAtLogin.openLoginItemsSettings() }
                    }
                }
            }
            QuickAccessSettingsSection(settings: model.quickAccess)
            CodeDisplaySettingsSection()
            Section {
                LabeledContent("Version", value: Self.appVersion)
            }
        }
        .formStyle(.grouped)
        .modifier(GeneralTabHeight(settings: model.quickAccess, base: 370 + launchAtLoginLines))
    }

    private var launchAtLoginLines: CGFloat {
        (launchAtLogin.needsApproval ? SettingsTabHeight.infoLine : 0)
            + (launchAtLogin.errorText == nil ? 0 : SettingsTabHeight.failureLine)
            + (launchAtLogin.offersLoginItemsSettings ? SettingsTabHeight.infoLine : 0)
    }

    private var securityTab: some View {
        Form {
            if model.biometricsAvailable {
                Section("Touch ID") {
                    Toggle("Require Touch ID to open", isOn: Binding(
                        get: { model.requireBiometrics },
                        set: { on in
                            feedback[.touchID] = nil
                            Task { showTouchIDResponse(await model.toggleTouchID(on)) }
                        }
                    )).disabled(model.isLocked)
                    thisMacOnlyNote
                    feedbackLine(.touchID)
                }
            }
            Section("Recovery passphrase") {
                // The wrap list is only known while unlocked, so don't claim a
                // state we can't read.
                if model.isLocked {
                    hint("Unlock the vault to manage its recovery passphrase.")
                } else {
                    if !model.biometricsAvailable { thisMacOnlyNote }
                    LabeledContent("Status", value: model.hasRecoveryPassphrase ? "Set" : "Not set")
                    if let pending = pendingKeyChange {
                        actionRow(pending.title, hint: pending.subtitle) {
                            switch pending.action {
                            case .finish: finishingKeyChange = true
                            case .setRecoveryPassphrase: passphraseSheet = .recovery
                            }
                        }
                    }
                    if pendingKeyChange?.action != .setRecoveryPassphrase {
                        actionRow(model.hasRecoveryPassphrase ? "Change Recovery Passphrase…" : "Set Recovery Passphrase…",
                                  hint: "Opens this vault when Touch ID can’t, and on another Mac with the tess CLI.") {
                            passphraseSheet = .recovery
                        }
                    }
                    feedbackLine(.passphrase)
                }
            }
        }
        .formStyle(.grouped)
        .modifier(SettingsTabFit(estimate: tabHeight(360 + (pendingKeyChange == nil ? 0 : SettingsTabHeight.pendingRow),
                                                     [.touchID, .passphrase])))
    }

    private var pendingKeyChange: PendingKeyChangeRow? {
        guard !model.isLocked else { return nil }
        return PendingKeyChangeRow.make(isRotationPending: model.isRotationPending,
                                        hasRecoveryPassphrase: model.hasRecoveryPassphrase)
    }

    private func showTouchIDChange(_ result: TouchIDChangeResult) {
        showTouchIDResponse(TouchIDChangeResponse(result))
    }

    private func showTouchIDResponse(_ response: TouchIDChangeResponse) {
        switch response {
        case .nothing: feedback[.touchID] = nil
        case .recoverySheet: passphraseSheet = .touchID
        case .failure(let text): feedback[.touchID] = .failure(text)
        }
    }

    private var vaultTab: some View {
        Form {
            Section {
                vaultLocation
                actionRow("Use Another Vault File…",
                          hint: "Switches the app to that file in place. Use this to share one vault with the tess CLI.") {
                    feedback[.vaultFile] = model.openExistingVault(guardSwitch: true).map { .failure($0) }
                }
                if model.isExternalVault {
                    actionRow("Use Built-in Vault", hint: "Switches back to Tessera’s vault. This file stays where it is.") {
                        model.useBuiltInVault()
                    }
                }
                feedbackLine(.vaultFile)
            }
            Section {
                Button("Remove Duplicates…") { reviewDuplicates() }
                    .disabled(model.isLocked || model.accounts.isEmpty)
                feedbackLine(.duplicates)
            }
            Section {
                Button("Reset Tessera…", role: .destructive) { confirmReset = true }
                    .foregroundStyle(model.canReset ? Palette.warning : Palette.textSecondary)
                    .disabled(!model.canReset)
                if !model.canReset {
                    VStack(alignment: .leading, spacing: 8) {
                        hint(UserMessage.resetNeedsUpdate)
                        Button(UserMessage.openAppStore) { appStore.openTesseraPage() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .modifier(SettingsTabFit(estimate: tabHeight(380 + (model.canReset ? 0 : 2 * SettingsTabHeight.infoLine),
                                                     [.vaultFile, .duplicates])))
    }

    @ViewBuilder
    private var vaultLocation: some View {
        switch VaultLocationLabel.make(for: model) {
        case .builtIn(let url):
            LabeledContent("Location") {
                HStack(spacing: 8) {
                    Text(VaultLocationLabel.builtInTitle)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
            .help(model.homeRelative(url))
        case .path(let path):
            LabeledContent("Location") {
                Text(path)
                    .font(Typo.code(11))
                    .textSelection(.enabled)
                    .lineLimit(1).truncationMode(.middle)
            }
            hint(model.vaultStateLine)
        }
    }

    private var backupTab: some View {
        Form {
            AutomaticBackupSection(settings: model.backupSettings)
            Section("Encrypted backup") {
                LabeledContent("Last export", value: lastBackupText)
                Button("Export…") { exporting = true }
                    .disabled(model.isLocked || model.accounts.isEmpty)
                feedbackLine(.export)
                VStack(alignment: .leading, spacing: 6) {
                    Button("Restore…") { restoring = true }
                        .disabled(model.isLocked)
                    hint("Adds the accounts from a backup to this vault. The backup file isn’t changed.")
                }
                feedbackLine(.restore)
            }
            Section("Plain text") {
                VStack(alignment: .leading, spacing: 6) {
                    Button("Export as Setup Links…") {
                        Task {
                            let report = await model.exportPlaintextLinks()
                            feedback[.links] = report?.notice
                            linksLeftOut = report?.skipped ?? []
                        }
                    }
                    .disabled(model.isLocked || model.accounts.isEmpty)
                    hint("Any authenticator app can import these links. The setup keys in the file are readable.")
                }
                feedbackLine(.links)
                if !linksLeftOut.isEmpty { ExportSkipList(skipped: linksLeftOut) }
                Button("Export for Another App…") { exportingAccounts = true }
                    .disabled(model.isLocked || model.accounts.isEmpty)
            }
        }
        .formStyle(.grouped)
        .modifier(SettingsTabFit(estimate: tabHeight(550 + (linksLeftOut.isEmpty ? 0 : SettingsTabHeight.skipList),
                                                     [.export, .restore, .links])))
    }

    // MARK: Pieces

    private var lastBackupText: String {
        guard let d = model.lastBackupExport else { return "None" }
        return d.formatted(date: .abbreviated, time: .shortened)
    }

    @ViewBuilder
    private var thisMacOnlyNote: some View {
        if model.opensOnThisMacOnly {
            hint(model.requireBiometrics
                 ? "Without a recovery passphrase, this vault opens only on this Mac, and changing your enrolled fingerprints locks it for good. Set a recovery passphrase below or export a backup."
                 : "Without a recovery passphrase, this vault opens only on this Mac. Set a recovery passphrase below or export a backup.")
        }
    }

    private var duplicatesDialog: (title: String, message: String, action: String) {
        DuplicateScan.confirmation(for: pendingDuplicates)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(Typo.label(11)).foregroundStyle(Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func actionRow(_ title: String, hint text: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(title, action: action)
            hint(text)
        }
    }

    private func tabHeight(_ base: CGFloat, _ slots: [SettingsFeedbackSlot]) -> CGFloat {
        SettingsTabHeight.height(base: base, showing: slots.compactMap { feedback[$0] })
    }

    @ViewBuilder
    private func feedbackLine(_ slot: SettingsFeedbackSlot) -> some View {
        if let f = feedback[slot] { NoticeLine(f) }
    }

    private func reviewDuplicates() {
        let found = model.duplicatesToRemove
        if found.isEmpty {
            feedback[.duplicates] = .info("No duplicates found.")
        } else {
            feedback[.duplicates] = nil
            pendingDuplicates = found
            confirmDuplicates = true
        }
    }

    private func removeDuplicates() {
        do {
            _ = try model.removeDuplicates(undoManager: undoManager)
            feedback[.duplicates] = nil
        } catch {
            feedback[.duplicates] = UserMessage.textUnlessCancelled(for: error, context: .save).map { .failure($0) }
        }
        pendingDuplicates = []
    }
}

enum VaultLocationLabel: Equatable {
    case builtIn(URL)
    case path(String)

    static let builtInTitle = "Built-in vault"

    @MainActor
    static func make(for model: AppModel) -> VaultLocationLabel {
        model.isExternalVault ? .path(model.vaultPathDisplay) : .builtIn(model.store.vaultURL)
    }
}

// MARK: Sheets

/// The busy line a password sheet shows left of its buttons.
struct SheetBusyLine: View {
    let text: String?

    var body: some View {
        if let text {
            ProgressView().controlSize(.small)
            Text(text).font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
        }
    }
}

/// Cancel beside the sheet's default action.
extension SheetButtons {
    static func confirm(_ title: String, enabled: Bool, cancel: @escaping () -> Void,
                        perform: @escaping () -> Void) -> SheetButtons {
        SheetButtons(cancel: SheetAction(title: "Cancel", perform: cancel),
                     primary: SheetAction(title: title, enabled: enabled, perform: perform))
    }
}

/// Add or replace the vault's recovery passphrase. Requires an unlocked vault:
/// the DEK is already in hand, so this only adds a wrap; the payload and the
/// Touch ID wrap are untouched.
struct RecoveryPassphraseView: View {
    /// Why the sheet is open: to set or change the passphrase, or to turn
    /// Touch ID on, where saving also turns it on.
    enum Purpose: String, Identifiable {
        case recovery, touchID
        var id: String { rawValue }
    }

    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    private let purpose: Purpose
    private var onSaved: (_ report: String?) -> Void = { _ in }
    private var onTouchID: (TouchIDChangeResult) -> Void = { _ in }
    @State private var passphrase = ""
    @State private var confirm = ""
    @State private var saving = false
    @State private var confirmingWithout = false
    @State private var error: String?
    @FocusState private var firstFocused: Bool
    #if DEBUG
    private var showsPassphrase = false
    #endif

    init(purpose: Purpose = .recovery, onSaved: @escaping (_ report: String?) -> Void = { _ in },
         onTouchID: @escaping (TouchIDChangeResult) -> Void = { _ in }) {
        self.purpose = purpose
        self.onSaved = onSaved
        self.onTouchID = onTouchID
    }

    #if DEBUG
    init(purpose: Purpose = .recovery, passphrase: String, confirm: String, saving: Bool = false,
         error: String? = nil, confirmingWithout: Bool = false, showsPassphrase: Bool = false) {
        self.purpose = purpose
        _passphrase = State(initialValue: passphrase)
        _confirm = State(initialValue: confirm)
        _saving = State(initialValue: saving)
        _error = State(initialValue: error)
        _confirmingWithout = State(initialValue: confirmingWithout)
        self.showsPassphrase = showsPassphrase
    }
    #endif

    private var issue: PasswordRule.Issue? { PasswordRule.issue(password: passphrase, confirm: confirm) }

    private var title: String {
        if purpose == .touchID { return UserMessage.touchIDRecoveryTitle }
        return model.hasRecoveryPassphrase ? "Change Recovery Passphrase" : "Set Recovery Passphrase"
    }

    private var explanation: String {
        purpose == .touchID
            ? UserMessage.touchIDRecoveryExplanation
            : "Opens this vault when Touch ID can’t: after you change your enrolled fingerprints, or from the tess CLI. At least \(PasswordRule.minLength) characters."
    }

    var body: some View {
        Group {
            if confirmingWithout { withoutPassphrase } else { form }
        }
        .disabled(saving)
        .background(CaptureShield())
    }

    private var form: some View {
        SheetScaffold(title, footer: .confirm(purpose == .touchID ? "Save and Turn On" : "Save",
                                              enabled: issue == nil && !saving, cancel: { dismiss() }, perform: save)) {
            Text(explanation)
                .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if purpose == .recovery, let line = model.oldBackupsDeletionLine(isKeyChange: false) {
                Text(line)
                    .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            passphraseField
            PassphraseField("Confirm passphrase", text: $confirm, onSubmit: save)
            if let i = PasswordRule.visibleIssue(password: passphrase, confirm: confirm) {
                ErrorLine(PasswordRule.text(for: i, noun: "passphrase"))
            }
            if let e = error { ErrorLine(e) }
            if purpose == .touchID {
                Button(UserMessage.touchIDWithoutRecoveryAction) {
                    error = nil
                    confirmingWithout = true
                }
                .buttonStyle(.plain).font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
            }
        } leading: {
            SheetBusyLine(text: saving ? "Saving…" : nil)
        }
        .onAppear { firstFocused = true }
    }

    private var passphraseField: PassphraseField {
        let field = PassphraseField("Recovery passphrase", text: $passphrase, focus: $firstFocused)
        #if DEBUG
        if showsPassphrase { return field.showingText() }
        #endif
        return field
    }

    /// Turning Touch ID on without a passphrase names what a fingerprint
    /// change would cost before it goes ahead. Back is the default button.
    private var withoutPassphrase: some View {
        SheetScaffold(UserMessage.touchIDWithoutRecoveryTitle,
                      footer: SheetButtons(primary: SheetAction(title: "Back", enabled: !saving) {
                          error = nil
                          confirmingWithout = false
                      })) {
            Text(UserMessage.touchIDWithoutRecoveryMessage)
                .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let e = error { ErrorLine(e) }
        } leading: {
            if saving {
                SheetBusyLine(text: "Turning on Touch ID…")
            } else {
                Button("Turn On Touch ID", role: .destructive, action: turnOnWithout)
                    .buttonStyle(.bordered)
            }
        }
    }

    private func save() {
        guard issue == nil, !saving else { return }
        saving = true
        error = nil
        Task {
            let token = model.noticeToken
            if let reason = await model.setRecoveryPassphrase(passphrase) {
                saving = false
                error = reason
                return
            }
            onSaved(model.takeKeyChangeReport(since: token))
            if purpose == .touchID { onTouchID(await model.setRequireBiometrics(true)) }
            saving = false
            dismiss()
        }
    }

    private func turnOnWithout() {
        guard !saving else { return }
        saving = true
        error = nil
        Task {
            let result = await model.setRequireBiometrics(true, withoutRecovery: true)
            saving = false
            switch result {
            case .done:
                onTouchID(result)
                dismiss()
            case .cancelled: break
            case .needsRecoveryPassphrase: confirmingWithout = false
            case .failed(let text): error = text
            }
        }
    }
}

struct ExportBackupView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    var onSaved: (URL) -> Void = { _ in }
    @State private var password = ""
    @State private var confirm = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var firstFocused: Bool
    #if DEBUG
    private var showsPassword = false
    #endif

    #if DEBUG
    init(password: String = "", confirm: String = "", busy: Bool = false, error: String? = nil,
         showsPassword: Bool = false) {
        _password = State(initialValue: password)
        _confirm = State(initialValue: confirm)
        _busy = State(initialValue: busy)
        _error = State(initialValue: error)
        self.showsPassword = showsPassword
    }
    #endif

    init(onSaved: @escaping (URL) -> Void) {
        self.onSaved = onSaved
    }

    private var issue: PasswordRule.Issue? { PasswordRule.issue(password: password, confirm: confirm) }
    private var blocked: String? { model.backupExportProblem }

    var body: some View {
        SheetScaffold("Export Encrypted Backup",
                      footer: .confirm("Export…", enabled: issue == nil && !busy && blocked == nil,
                                       cancel: { dismiss() }, perform: submit)) {
            if let blocked {
                ErrorLine(blocked)
            } else {
                Text("Encrypts every account in this vault with a password of at least \(PasswordRule.minLength) characters. You’ll need it to restore.")
                    .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                passwordField
                PassphraseField("Confirm password", text: $confirm, onSubmit: submit)
                if let i = PasswordRule.visibleIssue(password: password, confirm: confirm) {
                    ErrorLine(PasswordRule.text(for: i, noun: "password"))
                }
                if let e = error { ErrorLine(e) }
            }
        } leading: {
            SheetBusyLine(text: busy ? "Encrypting…" : nil)
        }
        .disabled(busy)
        .background(CaptureShield())
        .onAppear { firstFocused = true }
    }

    private var passwordField: PassphraseField {
        let field = PassphraseField("Backup password", text: $password, focus: $firstFocused)
        #if DEBUG
        if showsPassword { return field.showingText() }
        #endif
        return field
    }

    private func submit() {
        guard issue == nil, !busy, blocked == nil, let url = model.chooseBackupDestination() else { return }
        busy = true
        error = nil
        Task {
            let outcome = await model.exportBackup(to: url, password: password)
            busy = false
            switch outcome {
            case .saved(let saved): onSaved(saved); dismiss()
            case .cancelled: break
            case .failed(let message): error = message
            }
        }
    }
}

/// Restore a Tessera encrypted backup: the file first, then its password.
struct RestoreBackupView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    var onRestored: (String) -> Void = { _ in }
    @State private var file: URL?
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?
    @FocusState private var passwordFocused: Bool
    private let checksFileOnAppear: Bool

    init(file: URL? = nil, onRestored: @escaping (String) -> Void = { _ in }) {
        _file = State(initialValue: file)
        self.onRestored = onRestored
        checksFileOnAppear = true
    }

    #if DEBUG
    init(file: URL?, password: String, busy: Bool = false, error: String? = nil) {
        _file = State(initialValue: file)
        _password = State(initialValue: password)
        _busy = State(initialValue: busy)
        _error = State(initialValue: error)
        checksFileOnAppear = false
    }
    #endif

    static func primaryTitle(hasFile: Bool) -> String {
        hasFile ? "Restore" : "Choose File…"
    }

    var body: some View {
        SheetScaffold("Restore from Backup",
                      footer: .confirm(Self.primaryTitle(hasFile: file != nil),
                                       enabled: !busy && (file == nil || !password.isEmpty),
                                       cancel: { dismiss() }, perform: primary)) {
            Text("Adds the accounts from a Tessera backup to this vault. Accounts already here are skipped, and the backup file isn’t changed.")
                .font(Typo.label(12)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if let file {
                HStack(spacing: 8) {
                    Image(systemName: "doc").foregroundStyle(Palette.textSecondary)
                        .accessibilityHidden(true)
                    Text(file.lastPathComponent).font(Typo.code(12)).foregroundStyle(Palette.textPrimary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose Another File…") { choose() }
                        .buttonStyle(.plain).font(Typo.label(12)).foregroundStyle(Palette.accentInk)
                }
                PassphraseField("Backup password", text: $password, focus: $passwordFocused, onSubmit: primary)
            }
            if let e = error { ErrorLine(e) }
        } leading: {
            SheetBusyLine(text: busy ? "Decrypting…" : nil)
        }
        .disabled(busy)
        .background(CaptureShield())
        .onAppear {
            if checksFileOnAppear, let file, let problem = BackupFile.problem(at: file) { error = problem; self.file = nil }
            passwordFocused = file != nil
        }
    }

    private func primary() {
        if file == nil { choose() } else { restore() }
    }

    private func choose() {
        guard let url = model.chooseBackupFile() else { return }
        if let problem = BackupFile.problem(at: url) {
            error = problem
            file = nil
            return
        }
        error = nil
        file = url
        passwordFocused = true
    }

    private func restore() {
        guard let file, !password.isEmpty, !busy else { return }
        busy = true
        error = nil
        Task {
            let outcome = await model.restoreBackup(from: file, password: password)
            busy = false
            if let line = outcome.line {
                onRestored(line)
                dismiss()
            } else if case .failed(let message) = outcome {
                error = message
            }
        }
    }
}
