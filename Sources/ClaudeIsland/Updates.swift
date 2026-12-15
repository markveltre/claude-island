import AppKit
import Sparkle
import IslandCore

/// Sparkle 2 auto-updates, on only in public release builds (see UpdatePolicy). Local builds are
/// signed with the owner's development identity; letting them update would swap that build for an
/// ad-hoc signed public one and macOS would forget its permissions, so they never start the updater.
///
/// "Install Updates Automatically" (default on): Sparkle downloads new versions in the background
/// with no prompt, and this class installs + relaunches only when nobody would notice
/// (UpdateInstallGate), retrying every minute; Sparkle also installs on quit. No Sparkle window
/// appears for these updates (IslandUserDriver); errors are only logged. Off: Sparkle's usual prompt.
/// A check started from the menu always uses Sparkle's normal windows.
@MainActor
final class Updates: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = Updates()
    let decision = UpdatePolicy.decide(info: Bundle.main.infoDictionary ?? [:])
    private var updater: SPUUpdater?
    private var driver: IslandUserDriver?
    /// The moment to install, asked of the app each time (nil until the app sets it).
    var gate: (() -> UpdateInstallGate)?
    private var installNow: (() -> Void)?
    private var retry: Timer?

    var enabled: Bool { updater != nil }
    var menuTitle: String { "Check for Updates\u{2026}" }
    var disabledHelp: String { "Updates are off in this local build. Public releases update themselves." }

    static let automaticKey = "installUpdatesAutomatically"
    /// Our own setting, applied to Sparkle at every launch. Set once from UpdatePrefs.initialAutomatic
    /// (on, unless the user had turned Sparkle's automatic checks off), then only by the menu toggle.
    var automatic: Bool {
        get { UserDefaults.standard.object(forKey: Self.automaticKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.automaticKey)
            if newValue { updater?.automaticallyChecksForUpdates = true }   // the user chose updates
            apply()
            IslandLog.write("updates: install automatically \(newValue ? "on" : "off")")
        }
    }

    /// Call once at launch.
    func start() {
        switch decision {
        case .enabled:
            seedAutomatic()
            let standard = SPUStandardUserDriver(hostBundle: .main, delegate: self)
            let d = IslandUserDriver(standard: standard)
            let u = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: d, delegate: self)
            driver = d
            updater = u
            apply()
            do {
                try u.start()
                IslandLog.write("updates: on (Sparkle, daily check, automatic=\(automatic), feed \(Bundle.main.infoDictionary?["SUFeedURL"] ?? "?"))")
            } catch {
                IslandLog.write("updates: Sparkle did not start: \(error.localizedDescription)")
                updater = nil
            }
        case .disabled(let why):
            IslandLog.write("updates: off - \(why)")
        }
    }

    /// First launch with this setting: take the user's earlier Sparkle choice into account. Only values
    /// stored by Sparkle count (the app's persistent domain), not Info.plist defaults.
    private func seedAutomatic() {
        let d = UserDefaults.standard
        guard d.object(forKey: Self.automaticKey) == nil else { return }
        let stored = Bundle.main.bundleIdentifier.flatMap { d.persistentDomain(forName: $0) } ?? [:]
        let checks = stored[UpdatePrefs.sparkleChecksKey] as? Bool
        let on = UpdatePrefs.initialAutomatic(sparkleChecks: checks)
        d.set(on, forKey: Self.automaticKey)
        IslandLog.write("updates: install automatically starts \(on ? "on" : "off") (Sparkle automatic checks stored: \(checks.map(String.init) ?? "never chosen"))")
    }

    /// Automatic checks are left to Sparkle (Info.plist default on; an earlier "off" stays off) unless
    /// the user turns this setting on.
    private func apply() {
        guard let updater else { return }
        updater.automaticallyDownloadsUpdates = automatic
        driver?.quiet = automatic
        if automatic { scheduleRetry(after: 1) } else { retry?.invalidate(); retry = nil }
    }

    func checkForUpdates() {
        guard let updater else { return }
        NSApp.activate(ignoringOtherApps: true)
        updater.checkForUpdates()
    }

    // MARK: SPUUpdaterDelegate

    /// A downloaded update is waiting. Automatic: we pick the moment (and Sparkle still installs on quit).
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void) -> Bool {
        guard automatic else { return false }   // Sparkle's own prompt / schedule
        installNow = immediateInstallationBlock
        IslandLog.write("updates: \(item.displayVersionString) downloaded; installing when idle (or on quit)")
        scheduleRetry(after: 5)
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        IslandLog.write("updates: aborted: \(error.localizedDescription)")
    }

    // MARK: the quiet moment

    private func scheduleRetry(after seconds: TimeInterval) {
        guard installNow != nil else { return }
        retry?.invalidate()
        let t = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tryInstall() }
        }
        t.tolerance = min(10, seconds / 4)
        RunLoop.main.add(t, forMode: .common)
        retry = t
    }

    private var lastWaitReason: String?
    private func tryInstall() {
        guard automatic, let install = installNow else { return }
        let g = gate?() ?? UpdateInstallGate(collapsed: false, windowOpen: false, celebrating: false, secondsSinceBusy: nil, userIdleSeconds: 0)
        if let why = g.waitReason {
            if why != lastWaitReason { IslandLog.write("updates: waiting to install (\(why))"); lastWaitReason = why }
            scheduleRetry(after: UpdateInstallGate.retryEvery)
            return
        }
        IslandLog.write("updates: installing now and relaunching (quiet moment)")
        installNow = nil
        install()
    }

    /// Seconds since the last keyboard or mouse input anywhere (no permission needed).
    static func userIdleSeconds() -> TimeInterval {
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }

    // A menu bar app with no Dock icon: Sparkle's own (prompting) reminders stay gentle.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }
}

/// Sparkle's user interface, silenced for background updates. A check the user started from the menu,
/// and everything while "Install Updates Automatically" is off, goes to Sparkle's standard windows.
/// Otherwise nothing is shown: updates download quietly (Updates installs them at a quiet moment or on
/// quit), and errors are only logged.
@MainActor
final class IslandUserDriver: NSObject, SPUUserDriver {
    let standard: SPUStandardUserDriver
    var quiet = true
    /// A check the user started: shown with Sparkle's windows until it is dismissed.
    private var userSession = false
    private var forward: Bool { !quiet || userSession }

    init(standard: SPUStandardUserDriver) { self.standard = standard }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        if forward { standard.show(request, reply: reply); return }
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, automaticUpdateDownloading: NSNumber(value: true), sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        userSession = true
        standard.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if forward || state.userInitiated { standard.showUpdateFound(with: appcastItem, state: state, reply: reply); return }
        // Background check that needs a decision (an update Sparkle will not take automatically):
        // leave it for later, quietly; it is offered again by the next check.
        IslandLog.write("updates: \(appcastItem.displayVersionString) found (stage \(state.stage.rawValue)); not prompting")
        reply(.dismiss)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        if forward { standard.showUpdateReleaseNotes(with: downloadData) }
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {
        if forward { standard.showUpdateReleaseNotesFailedToDownloadWithError(error) }
    }

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        if forward { standard.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement); return }
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        IslandLog.write("updates: error: \(error.localizedDescription)")
        if forward { standard.showUpdaterError(error, acknowledgement: acknowledgement); return }
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        if forward { standard.showDownloadInitiated(cancellation: cancellation) }
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        if forward { standard.showDownloadDidReceiveExpectedContentLength(expectedContentLength) }
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        if forward { standard.showDownloadDidReceiveData(ofLength: length) }
    }

    func showDownloadDidStartExtractingUpdate() {
        if forward { standard.showDownloadDidStartExtractingUpdate() }
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        if forward { standard.showExtractionReceivedProgress(progress) }
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if forward { standard.showReady(toInstallAndRelaunch: reply); return }
        reply(.dismiss)   // installs at a quiet moment (Updates) or on quit
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        if forward { standard.showInstallingUpdate(withApplicationTerminated: applicationTerminated, retryTerminatingApplication: retryTerminatingApplication) }
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        if forward { standard.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement); return }
        acknowledgement()
    }

    func showUpdateInFocus() {
        if forward { standard.showUpdateInFocus() }
    }

    func dismissUpdateInstallation() {
        if forward { standard.dismissUpdateInstallation() }
        userSession = false
    }
}
