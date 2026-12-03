// Adapted from Pocket Nomad's DriveLog (Mesh/DriveLog.swift).
// Pocket Nomad: SPDX-License-Identifier: Apache-2.0.

import Foundation
import UIKit

/// A plain-text diary of each run: start and stop, the app going to the
/// background or being relaunched by iOS, the phone locking, the scanner link
/// and GPS coming and going, a heartbeat each minute, and the WiGLE upload. It
/// never leaves the phone unless you share it from History; it is there so a
/// run that logged nothing can be explained afterwards. Locations are never
/// written to it.
@MainActor
enum RunLog {
    static let maxLines = 4000

    private static var session: String?
    private static var lines: [String] = []
    private static var observers: [NSObjectProtocol] = []
    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f
    }()

    static func fileName(session: String) -> String { "WarWalker_\(session).log.txt" }
    static func url(session: String) -> URL { RunFiles.url(for: fileName(session: session)) }

    /// Opens (or reopens, after a relaunch) the log for a run.
    static func begin(session name: String) {
        session = name
        lines = (try? String(contentsOf: url(session: name), encoding: .utf8))?
            .split(separator: "\n").map(String.init) ?? []
        watchApp()
    }

    static func end() {
        session = nil
        lines = []
    }

    /// Adds a line to the current run's log, or to `session`'s file when given.
    static func note(_ event: String, session target: String? = nil) {
        let line = "\(stamp.string(from: Date())) \(event)"
        if let target, target != session {
            // A finished run (e.g. its upload result): append to its file.
            let u = url(session: target)
            var existing = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
            if !existing.isEmpty && !existing.hasSuffix("\n") { existing += "\n" }
            write(existing + line, to: u)
            return
        }
        guard let s = session else { return }
        lines.append(line)
        if lines.count > maxLines { lines.removeFirst(lines.count - maxLines) }
        write(lines.joined(separator: "\n"), to: url(session: s))
    }

    static func text(session: String) -> String? {
        try? String(contentsOf: url(session: session), encoding: .utf8)
    }

    private static func write(_ text: String, to u: URL) {
        // Readable while the phone is locked, so a locked-phone run still logs.
        try? Data(text.utf8).write(to: u, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// App lifecycle while a run is going.
    private static func watchApp() {
        guard observers.isEmpty else { return }
        let events: [(Notification.Name, String)] = [
            (UIApplication.didEnterBackgroundNotification, "app went to the background"),
            (UIApplication.willEnterForegroundNotification, "app came back to the front"),
            (UIApplication.didReceiveMemoryWarningNotification, "iOS warned the app about low memory"),
            (UIApplication.willTerminateNotification, "app is being closed"),
            (UIApplication.protectedDataWillBecomeUnavailableNotification, "phone locked"),
            (UIApplication.protectedDataDidBecomeAvailableNotification, "phone unlocked"),
        ]
        for (name, text) in events {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { if session != nil { note(text) } }
            })
        }
    }
}
