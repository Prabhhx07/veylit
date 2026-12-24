// Small pictures of your desktops for the Spaces tab. Off until someone turns them on, since macOS
// asks for Screen Recording.
//
// macOS only lets an app see the desktop that's showing, so each picture is how a desktop looked
// when you last opened the tab there or arrived. They're thumbnails, kept in memory only,
// and none is taken while Privacy is on.

import AppKit
import ScreenCaptureKit

extension P { static var spacesPictures: Bool { spaces && bool("spacesPictures", false) } }

@MainActor
enum SpacePictures {
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }
    /// macOS shows its own explanation and offers to reopen Veylit once it's allowed.
    static func ask() { _ = CGRequestScreenCaptureAccess() }

    private static var busy = false
    private static var last = Date.distantPast
    /// While Veylit takes its own picture macOS reports a screen watcher. That isn't someone sharing the screen.
    static var justLooked: Bool { busy || Date().timeIntervalSince(last) < 0.6 }

    /// A thumbnail of what's on a display now, without the island.
    static func take(of display: CGDirectDisplayID) async -> NSImage? {
        guard P.spacesPictures, allowed, !busy, !Activities.shared.privacy, !LockCards.isLocked else { return nil }
        busy = true
        defer { busy = false; last = Date() }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let screen = content.displays.first(where: { $0.displayID == display }) else { return nil }
        let me = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: screen, excludingApplications: me, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = 320
        config.height = max(1, 320 * screen.height / max(1, screen.width))
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}
