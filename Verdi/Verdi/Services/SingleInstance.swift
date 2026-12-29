import AppKit
import os

/// One Verdi per login session. Every worktree's build registers the same bundle identifier, and
/// macOS may start another copy for a notification click or `open -b`. A second copy would run a
/// second watcher and write the same stores, so it hands over to the running one and quits.
enum SingleInstance {
    struct RunningCopy: Equatable {
        let processIdentifier: pid_t
        let isTerminated: Bool
    }

    /// How long the second copy waits for the running one to be brought forward
    static let handOverTimeout: TimeInterval = 2

    /// The copy to hand over to: any live one other than this process
    static func otherCopy(among copies: [RunningCopy], currentProcess: pid_t) -> RunningCopy? {
        copies.first { $0.processIdentifier != currentProcess && !$0.isTerminated }
    }

    /// Brings the running copy forward and ends this process before it starts any service.
    /// Call first in the app's initializer.
    @MainActor
    static func handOverIfAlreadyRunning() {
        guard let identifier = Bundle.main.bundleIdentifier else { return }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        let copies = running.map {
            RunningCopy(processIdentifier: $0.processIdentifier, isTerminated: $0.isTerminated)
        }
        guard let other = otherCopy(among: copies, currentProcess: getpid()),
              let application = running.first(where: { $0.processIdentifier == other.processIdentifier })
        else { return }
        bringForward(application)
        exit(0)
    }

    /// `activate()` from a process that is not active yet is refused, so the workspace opens the
    /// running copy instead: that brings it forward and reopens a window when it has none. The
    /// run loop is not running yet, so it is turned here until the request answers or times out.
    @MainActor
    private static func bringForward(_ application: NSRunningApplication) {
        guard let url = application.bundleURL, url != Bundle.main.bundleURL else {
            application.activate()
            return
        }
        let answered = OSAllocatedUnfairLock(initialState: false)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            answered.withLock { $0 = true }
        }
        let deadline = Date().addingTimeInterval(handOverTimeout)
        while !answered.withLock({ $0 }), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
    }
}
