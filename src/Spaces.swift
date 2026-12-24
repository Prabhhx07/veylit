// The Spaces tab: your desktops as a grid, with the apps on each. Click one to go there.
//
// macOS has no public way to list or change desktops. Veylit reads them from SkyLight, looked up
// by name so a macOS that drops the calls only loses this tab, and changes them by pressing
// macOS's own "Switch to Desktop N" shortcut, which needs Accessibility.
// Window titles are never read. That's why this needs no Screen Recording permission.

import AppKit
import Observation
import SwiftUI

extension P { static var spaces: Bool { bool("spacesTab", true) } }

// MARK: - Reading desktops

private struct SkyLight: @unchecked Sendable {
    typealias Connection = @convention(c) () -> Int32
    typealias Displays = @convention(c) (Int32) -> Unmanaged<CFArray>?
    typealias Where = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    typealias DisplayUUID = @convention(c) (UInt32) -> Unmanaged<CFUUID>?

    static let shared = SkyLight()
    private let connection: Int32
    private let displays: Displays
    private let spacesOf: Where

    private init?() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW | RTLD_LOCAL),
              let c = dlsym(h, "SLSMainConnectionID"), let d = dlsym(h, "SLSCopyManagedDisplaySpaces"),
              let w = dlsym(h, "SLSCopySpacesForWindows") else { return nil }
        connection = unsafeBitCast(c, to: Connection.self)()
        displays = unsafeBitCast(d, to: Displays.self)
        spacesOf = unsafeBitCast(w, to: Where.self)
    }

    func desktops(on display: String?) -> [Desktop] {
        guard let raw = displays(connection)?.takeRetainedValue(), let all = (raw as NSArray) as? [[String: Any]] else { return [] }
        return SpaceMap.desktops(all, display: display)
    }

    /// Which apps have a window on each desktop, front-most first.
    func apps(on ids: Set<Int>) -> [Int: [pid_t]] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [:] }
        let me = getpid()
        var found: [Int: [pid_t]] = [:]
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let window = w[kCGWindowNumber as String] as? Int,
                  let box = w[kCGWindowBounds as String] as? [String: Any],
                  // Apps keep tiny helper windows around that nobody sees.
                  (box["Width"] as? Double ?? 0) > 80, (box["Height"] as? Double ?? 0) > 60,
                  let raw = spacesOf(connection, 7, [window] as CFArray)?.takeRetainedValue(),
                  let spaces = (raw as NSArray) as? [Int] else { continue }
            for s in spaces where ids.contains(s) && found[s]?.contains(pid) != true { found[s, default: []].append(pid) }
        }
        return found
    }

    static func uuid(of display: UInt32) -> String? {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGDisplayCreateUUIDFromDisplayID"),   // -2 is RTLD_DEFAULT
              let id = unsafeBitCast(sym, to: DisplayUUID.self)(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, id) as String?
    }
}

// MARK: - Model

@MainActor @Observable
final class SpacesModel {
    static let shared = SpacesModel()

    struct App: Identifiable { let id: pid_t, name: String, icon: NSImage? }
    /// Something the person has to do before a click can change desktop.
    enum Notice { case shortcuts, access, stuck, carrying }

    private(set) var desktops: [Desktop] = []
    private(set) var apps: [Int: [App]] = [:]
    private(set) var notice: Notice?
    /// The desktop a dragged window is being held over.
    var target: Int?
    @ObservationIgnored private var pids: [Int: [pid_t]] = [:]
    @ObservationIgnored private var scanning = false

    static let tile: CGFloat = 60
    static let noticeHeight: CGFloat = 36
    var cardHeight: CGFloat {
        guard !desktops.isEmpty else { return 88 }
        return Self.tile * 2 + Space.s + (notice == nil ? 0 : Self.noticeHeight)
    }

    func refresh() {
        guard let sky = SkyLight.shared else { return }
        let screen = IslandController.shared?.panel.screen ?? NSScreen.main
        let now = sky.desktops(on: screen.flatMap { SkyLight.uuid(of: IslandController.displayID($0)) })
        if now != desktops { withAnimation(Motion.pick(Motion.morph)) { desktops = now } }
        // Once the person has done what was asked, the line goes away by itself.
        if notice == .access, AXIsProcessTrusted() { show(nil) }
        if notice == .shortcuts {
            let table = Self.shortcuts()
            if now.allSatisfy({ SpaceMap.chord($0.number, in: table) != nil }) { show(nil) }
        }

        guard !scanning, !now.isEmpty else { return }
        scanning = true
        let ids = Set(now.map(\.id))
        Task {
            let found = await Task.detached(priority: .userInitiated) { sky.apps(on: ids) }.value
            scanning = false
            guard found != pids else { return }
            pids = found
            apps = found.mapValues { list in
                list.compactMap { pid in
                    guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { return nil }
                    return App(id: pid, name: app.localizedName ?? "App", icon: app.icon)
                }
            }
        }
    }

    func go(to desktop: Desktop) {
        if desktop.current { IslandController.shared?.collapse(); return }
        guard let chord = SpaceMap.chord(desktop.number, in: Self.shortcuts()) else { show(.shortcuts); return }
        guard AXIsProcessTrusted() else { show(.access); return }
        haptic()
        let before = desktops.first { $0.current }?.id
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(chord.key), keyDown: down)
            e?.flags = CGEventFlags(rawValue: UInt64(chord.flags))
            e?.post(tap: .cghidEventTap)
        }
        // The island closes itself when the desktop changes. If it's the same a second later, say why.
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            refresh()
            let after = desktops.first { $0.current }?.id
            show(after == before ? .stuck : nil)
        }
    }

    /// Only ever from the button that says so: this changes System Settings › Keyboard › Shortcuts.
    func turnOnShortcuts() {
        let all = SpaceMap.enabling(desktops.map(\.number), in: Self.shortcuts())
        CFPreferencesSetAppValue(Self.key, all as CFDictionary, Self.domain)
        guard CFPreferencesAppSynchronize(Self.domain) else { return }
        // Makes the change count now rather than at the next login.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings")
        p.arguments = ["-u"]
        try? p.run()
        show(AXIsProcessTrusted() ? nil : .access)
    }

    func askForAccess() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    func openMissionControl() {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Mission Control.app"), configuration: NSWorkspace.OpenConfiguration())
    }

    /// Explains what to do while a window is being dragged over the grid.
    func dragging(_ on: Bool) {
        if on { refresh(); show(.carrying) } else if notice == .carrying { show(nil) }
    }

    func show(_ new: Notice?) {
        if notice != new { withAnimation(Motion.pick(Motion.morph)) { notice = new } }
    }

    private static let domain = "com.apple.symbolichotkeys" as CFString
    private static let key = "AppleSymbolicHotKeys" as CFString
    private static func shortcuts() -> [String: Any]? {
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue(key, domain) as? [String: Any]
    }
}

// MARK: - Card

struct SpacesCard: View {
    var body: some View {
        let m = SpacesModel.shared
        Group {
            if m.desktops.isEmpty {
                EmptyCard(symbol: "square.grid.2x2", title: "No desktops to show", detail: "This macOS version doesn't share them with Veylit.")
            } else {
                VStack(spacing: 0) {
                    grid(m.desktops)
                    if let notice = m.notice { NoticeLine(notice: notice).frame(height: SpacesModel.noticeHeight, alignment: .bottom).transition(.opacity) }
                }
            }
        }
        .task {
            // Only while the tab is open. Closed, it does no work at all.
            while !Task.isCancelled {
                m.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func grid(_ desktops: [Desktop]) -> some View {
        let columns = SpaceMap.columns(desktops.count)
        return VStack(spacing: Space.s) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: Space.s) {
                    ForEach(0..<columns, id: \.self) { column in
                        let i = row * columns + column
                        if desktops.indices.contains(i) {
                            DesktopTile(desktop: desktops[i], room: columns == 2 ? 7 : (columns == 3 ? 4 : 3))
                        } else {
                            AddTile()
                        }
                    }
                }
            }
        }
    }
}

private struct DesktopTile: View {
    let desktop: Desktop
    /// How many icons fit.
    let room: Int
    @State private var hover = false
    var body: some View {
        let apps = SpacesModel.shared.apps[desktop.id] ?? []
        let target = SpacesModel.shared.target == desktop.id
        let shown = apps.count > room ? room - 1 : apps.count
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button { SpacesModel.shared.go(to: desktop) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text("Desktop \(desktop.number)").font(.system(size: 11, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(desktop.current || hover || target ? Ink.primary : Ink.secondary)
                    Spacer(minLength: 0)
                    if desktop.current { Circle().fill(Ink.focus).frame(width: 6, height: 6) }
                }
                HStack(spacing: 4) {
                    ForEach(apps.prefix(shown)) { AppIconView(icon: $0.icon, size: 22).help($0.name) }
                    if apps.count > shown {
                        Text("+\(apps.count - shown)").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(Ink.secondary)
                    }
                    if apps.isEmpty { Text("Empty").font(.system(size: 11)).foregroundStyle(Ink.tertiary) }
                }
                .frame(height: 22)
            }
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: SpacesModel.tile)
            .background(shape.fill(desktop.current ? Ink.selected : (hover ? Ink.fillHover : Ink.fill)))
            .overlay {
                if target { shape.strokeBorder(Ink.focus, lineWidth: 2) }
                else if desktop.current { shape.strokeBorder(Ink.quaternary, lineWidth: 1) }
            }
            .scaleEffect(target ? 1.03 : 1)
            .contentShape(shape)
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.14), value: hover)
        .animation(Motion.snappy, value: target)
        .accessibilityLabel((["Desktop \(desktop.number)"] + apps.map(\.name)).joined(separator: ", "))
        .accessibilityAddTraits(desktop.current ? .isSelected : [])
    }
}

/// An unused place in the grid. macOS only lets a person add desktops, in Mission Control.
private struct AddTile: View {
    @State private var hover = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button { SpacesModel.shared.openMissionControl() } label: {
            Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).foregroundStyle(hover ? Ink.primary : Ink.tertiary)
                .frame(maxWidth: .infinity).frame(height: SpacesModel.tile)
                .background(shape.strokeBorder(hover ? Ink.tertiary : Ink.quaternary, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                .contentShape(shape)
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hover = $0 }
        .help("Add a desktop in Mission Control").accessibilityLabel("Add a desktop in Mission Control")
    }
}

private struct NoticeLine: View {
    let notice: SpacesModel.Notice
    var body: some View {
        let m = SpacesModel.shared
        HStack(spacing: 8) {
            switch notice {
            case .shortcuts:
                line("Needs macOS's ⌃1, ⌃2… desktop shortcuts")
                Button("Turn On") { m.turnOnShortcuts() }.buttonStyle(ChipButtonStyle())
            case .access:
                line("Needs Accessibility to change desktop")
                Button("Allow…") { m.askForAccess() }.buttonStyle(ChipButtonStyle())
            case .carrying:
                line("Hold over a desktop to take the window there, then let go")
            case .stuck:
                line("macOS didn't switch. Logging out and back in once usually fixes it.")
            }
        }
    }
    private func line(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Ink.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
    }
}
