import CoreGraphics
import Foundation

/// macOS tells an app only once, when it starts, whether Screen Recording is on. A new process
/// of the same app gets the current answer, and this never asks the user for anything.
enum ScreenAccess {
    static let flag = "--has-screen-access"

    static func newProcessHasIt() async -> Bool {
        if Permissions.pretended != nil { return false }
        return await within(3) {
            let p = Process()
            p.executableURL = Bundle.main.executableURL
            p.arguments = [flag]
            guard (try? p.run()) != nil else { return false }
            p.waitUntilExit()
            return p.terminationReason == .exit && p.terminationStatus == 42
        } ?? false
    }

    static func answer() -> Never { exit(CGPreflightScreenCaptureAccess() ? 42 : 0) }

    /// What this process and a new one say.
    static func check(writingTo url: URL) async throws {
        let new = await newProcessHasIt()
        try "this one: \(CGPreflightScreenCaptureAccess()), a new one: \(new)\n".write(to: url, atomically: true, encoding: .utf8)
    }
}
