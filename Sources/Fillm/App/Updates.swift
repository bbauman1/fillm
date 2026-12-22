import Foundation
import Sparkle

/// Keeps Fillm up to date, with Sparkle. It looks for a new version once a day, downloads it in the background,
/// and puts it in place the next time Fillm quits, or right away from the menu. Nothing pops up by itself.
///
/// Only the builds that `scripts/release.sh` signs have a feed. For any other build this does nothing.
@MainActor
final class Updates: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    static let shared = Updates()

    /// True while you record, when Fillm mustn't quit.
    var isBusy: () -> Bool = { false }

    private var controller: SPUStandardUpdaterController?
    /// Downloaded, and waiting for Fillm to quit.
    private var ready: (version: String, install: () -> Void)?
    /// Found, but it can't be put in place without asking, for example because another account installed Fillm.
    private var found: String?

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    func start() {
        guard controller == nil, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
    }

    var isAvailable: Bool { controller != nil }

    /// Sparkle remembers this itself. If it's off, Fillm only looks when it's asked to.
    var isAutomatic: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            controller?.updater.automaticallyChecksForUpdates = newValue
            controller?.updater.automaticallyDownloadsUpdates = newValue
        }
    }

    /// For the menu, if there's a new version.
    var title: String? {
        if let ready { return "Restart to Update to \(ready.version)" }
        return found.map { "Update to \($0)…" }
    }

    /// Installs what's ready. Otherwise looks for a new version and shows what it finds.
    func update() {
        guard let ready else { controller?.checkForUpdates(nil); return }
        whenIdle(ready.install)
    }

    private func whenIdle(_ run: @escaping () -> Void) {
        guard isBusy() else { return run() }
        Task {
            while isBusy() { try? await Task.sleep(for: .seconds(1)) }
            run()
        }
    }

    // MARK: SPUUpdaterDelegate

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        ready = (item.displayVersionString, install)
        found = nil
        // For scripts/update-check.sh, which can't see the menu.
        if Settings.shared.isInvisible { UserDefaults.standard.set(title, forKey: "updateForCheck") }
        return true
    }

    /// "Install and Relaunch" in Sparkle's window, pressed while recording.
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem, untilInvokingBlock install: @escaping () -> Void) -> Bool {
        guard isBusy() else { return false }
        whenIdle(install)
        return true
    }

    // MARK: SPUStandardUserDriverDelegate

    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// A window could end up in a recording, so the menu shows it instead.
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { false }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !handleShowingUpdate { found = update.displayVersionString }
    }

    func standardUserDriverWillFinishUpdateSession() { found = nil }
}
