// Carrying a window to another desktop: drag it up to the notch, hold it over a desktop, let go there.
//
// macOS won't let one app move another app's window between desktops, but it does take along
// a window that's being held when the desktop changes. So the person does the holding, and
// Veylit only changes the desktop. Nothing here moves the pointer or the window.

import AppKit

extension P { static var spacesDrag: Bool { spaces && bool("spacesDrag", true) } }

@MainActor
final class WindowDrag {
    static let shared = WindowDrag()
    /// How long to hold over a desktop. Long enough to cross one on the way to another.
    private static let hold = 0.5

    private struct Held { let window: CGWindowID, frame: CGRect, pointer: CGPoint }
    private enum Phase { case idle, pressed(CGPoint), watching(Held), ignored, carrying }

    private var monitors: [Any] = []
    private var phase = Phase.idle
    private var lastCheck = 0.0
    private var holdWork: DispatchWorkItem?

    /// Listens only while the Spaces tab and window dragging are both on.
    func sync() { P.spacesDrag ? start() : stop() }

    private func stop() {
        guard !monitors.isEmpty else { return }
        up()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func start() {
        guard monitors.isEmpty else { return }
        // These only hear about clicks in other apps, which is where the windows are.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { _ in MainActor.assumeIsolated { WindowDrag.shared.down() } }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: { _ in MainActor.assumeIsolated { WindowDrag.shared.moved() } }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { _ in MainActor.assumeIsolated { WindowDrag.shared.up() } }) { monitors.append(m) }
    }

    private func down() {
        up()
        if P.spacesDrag { phase = .pressed(NSEvent.mouseLocation) }
    }

    private func moved() {
        let p = NSEvent.mouseLocation
        switch phase {
        case .idle, .ignored: return
        case .pressed(let from):
            guard hypot(p.x - from.x, p.y - from.y) > 6 else { return }
            phase = Self.window(under: p, top: NSScreen.screens.first?.frame.maxY ?? 0).map { Phase.watching($0) } ?? Phase.ignored
        case .watching(let held):
            // Selecting text and dragging files get this far too, so nothing is read until the notch is reached.
            guard let island = IslandController.shared, island.overNotch(p), !Activities.shared.privacy else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastCheck > 0.05 else { return }
            lastCheck = now
            guard let frame = Self.frame(of: held.window) else { phase = .ignored; return }
            if abs(frame.width - held.frame.width) > 1 || abs(frame.height - held.frame.height) > 1 {
                // Being resized, or a tiled window getting its own size back. Look again from here.
                phase = .watching(Held(window: held.window, frame: frame, pointer: p))
                return
            }
            guard SpaceMap.follows(window: held.frame.origin, to: frame.origin, pointer: held.pointer, to: p) else { return }
            phase = .carrying
            SpacesModel.shared.dragging(true)
            island.open(.spaces, pinned: false)
            haptic(.levelChange)
        case .carrying:
            guard let island = IslandController.shared else { return }
            if IslandModel.shared.mode != .expanded {
                // The desktop changed, or the pointer went elsewhere. The notch opens the grid again.
                aim(at: nil)
                SpacesModel.shared.dragging(false)
                phase = Self.window(under: p, top: NSScreen.screens.first?.frame.maxY ?? 0).map { Phase.watching($0) } ?? Phase.ignored
                return
            }
            aim(at: island.desktopTile(at: p))
        }
    }

    private func up() {
        if case .carrying = phase {
            aim(at: nil)
            SpacesModel.shared.dragging(false)
            // If something needs setting up first, stay open so there's a button to press.
            if SpacesModel.shared.notice != nil { IslandModel.shared.pinned = true }
            else if !IslandModel.shared.pinned { IslandController.shared?.collapse() }
        }
        phase = .idle
    }

    private func aim(at desktop: Desktop?) {
        let model = SpacesModel.shared
        let target = desktop?.current == true ? nil : desktop
        guard target?.id != model.target else { return }
        holdWork?.cancel(); holdWork = nil
        model.target = target?.id
        guard let target else { return }
        haptic()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                guard SpacesModel.shared.target == target.id else { return }
                SpacesModel.shared.go(to: target)
            }
        }
        holdWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hold, execute: work)
    }

    // MARK: looking at windows

    /// The front-most app window under the pointer. Read once per drag, about a millisecond.
    nonisolated private static func window(under p: CGPoint, top: CGFloat) -> Held? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        // Window frames are measured down from the top of the first screen, the pointer up from its bottom.
        let at = CGPoint(x: p.x, y: top - p.y)
        let me = getpid()
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0, (w[kCGWindowOwnerPID as String] as? pid_t) != me,
                  let id = w[kCGWindowNumber as String] as? Int, let frame = rect(w), frame.insetBy(dx: -8, dy: -8).contains(at) else { continue }
            return Held(window: CGWindowID(id), frame: frame, pointer: p)
        }
        return nil
    }

    nonisolated private static func frame(of window: CGWindowID) -> CGRect? {
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], window) as? [[String: Any]]
        return list?.first.flatMap { rect($0) }
    }

    nonisolated private static func rect(_ w: [String: Any]) -> CGRect? {
        (w[kCGWindowBounds as String] as? [String: Any]).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
    }
}
