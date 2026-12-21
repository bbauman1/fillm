// Quits an app the way System Settings' "Quit & Reopen" does, with a quit event: quit-app.swift <bundle id>
import AppKit
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: CommandLine.arguments[1])
for a in apps { a.terminate() }
exit(apps.isEmpty ? 1 : 0)
