import Foundation

/// Fillm was called Agent Recorder until 0.1.1, and had another ID for a moment after that.
/// This brings along the settings and recordings.
enum OldName {
    /// The latest first. Only the first one that has settings counts.
    private static let ids = ["app.fillm.Fillm", "dev.agentrecorder.AgentRecorder"]

    static func settings(in domain: (String) -> [String: Any]? = UserDefaults.standard.persistentDomain(forName:)) -> [String: Any]? {
        ids.lazy.compactMap(domain).first
    }

    static func migrate(from old: [String: Any]? = settings(), to defaults: UserDefaults = .standard,
                        caches: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]) {
        guard !defaults.bool(forKey: "migrated") else { return }
        defaults.set(true, forKey: "migrated")
        for (key, value) in old ?? [:] { defaults.set(value, forKey: key) }
        // To macOS it's a new app, so it has to ask for every permission again.
        if old?["setupDone"] as? Bool == true {
            defaults.set(false, forKey: "setupDone")
            defaults.set(SetupStep.permissions.rawValue, forKey: "setupStep")
        }
        defaults.removeObject(forKey: "askedForAccessibility")

        let from = caches.appendingPathComponent("AgentRecorder"), to = caches.appendingPathComponent("Fillm"), fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: from.path)) ?? [] {
            try? fm.createDirectory(at: to, withIntermediateDirectories: true)
            try? fm.moveItem(at: from.appendingPathComponent(name), to: to.appendingPathComponent(name))
        }
        // Only if it's empty now.
        rmdir(from.path)
    }
}
