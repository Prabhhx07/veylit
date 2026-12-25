// The small moving pictures in the welcome tour: a Mac screen in miniature whose
// notch opens and does the thing the card is talking about. All drawn here.

import AppKit
import SwiftUI

enum TourScene: String, CaseIterable, Identifiable {
    case music, copies, note, undo, send, shelf, focus, meeting, desktops, devices, privacy, light, login
    var id: String { rawValue }

    /// The features on the last card, in the order they play.
    static let everything: [TourScene] = [.music, .send, .copies, .note, .undo, .shelf, .focus, .meeting, .devices, .privacy, .light, .desktops]

    var name: String {
        switch self {
        case .music: "Music"
        case .copies: "Copies"
        case .note: "Notes"
        case .undo: "Undo"
        case .send: "Send"
        case .shelf: "Shelf"
        case .focus: "Timer"
        case .meeting: "Meetings"
        case .desktops: "Desktops"
        case .devices: "Batteries"
        case .privacy: "Privacy"
        case .light: "Light"
        case .login: "Ready"
        }
    }
    var symbol: String {
        switch self {
        case .music: "play.fill"
        case .copies: "doc.on.clipboard"
        case .note: "square.and.pencil"
        case .undo: "arrow.uturn.backward"
        case .send: "paperplane.fill"
        case .shelf: "tray.and.arrow.down.fill"
        case .focus: "timer"
        case .meeting: "calendar"
        case .desktops: "square.grid.2x2.fill"
        case .devices: "battery.75percent"
        case .privacy: "eye.slash.fill"
        case .light: "sparkles"
        case .login: "power"
        }
    }
    var detail: String {
        switch self {
        case .music: "Play, skip and scrub, whatever is playing"
        case .copies: "⌃⌥V for the last 24 hours of copies"
        case .note: "⌃⌥N for a note over anything"
        case .undo: "⌃⌥Z brings back a closed app or moved file"
        case .send: "Files to Windows and Android, no app there"
        case .shelf: "Park files in the notch while you work"
        case .focus: "A focus timer that stays in sight"
        case .meeting: "Your next meeting, one click to join"
        case .desktops: "Every desktop, and windows between them"
        case .devices: "Headphones, mouse and Mac at a glance"
        case .privacy: "⌃⌥P hides it all before you share a screen"
        case .light: "The screen answers when you plug in"
        case .login: "Ready when your Mac is"
        }
    }

    /// How far the notch opens for this one.
    var size: CGSize {
        switch self {
        case .music: CGSize(width: 230, height: 92)
        case .copies: CGSize(width: 250, height: 92)
        case .note: CGSize(width: 116, height: 24)
        case .undo: CGSize(width: 214, height: 62)
        case .send: CGSize(width: 200, height: 72)
        case .shelf: CGSize(width: 210, height: 86)
        case .focus: CGSize(width: 206, height: 30)
        case .meeting: CGSize(width: 246, height: 66)
        case .desktops: CGSize(width: 214, height: 106)
        case .devices: CGSize(width: 214, height: 86)
        case .privacy: CGSize(width: 206, height: 30)
        case .light: CGSize(width: 200, height: 30)
        case .login: CGSize(width: 236, height: 62)
        }
    }
}

/// The screen. Plays its scene, rests, and plays it again.
struct TourStage: View {
    let scene: TourScene
    var loops = true
    @State private var open = false
    @State private var act = false      // the second beat: the file lands, the app returns
    private let still = Motion.reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            desktop
            behind
            notch
            ahead
        }
        .frame(height: 208)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(scene.detail)
        .task(id: scene) { await play() }
    }

    private func play() async {
        if still { open = true; act = true; return }
        open = false; act = false
        repeat {
            guard await pause(0.35) else { return }
            withAnimation(Motion.grow) { open = true }
            guard await pause(0.75) else { return }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.82)) { act = true }
            guard loops else { return }
            guard await pause(2.9) else { return }
            withAnimation(Motion.shrink) { open = false }
            withAnimation(.easeOut(duration: 0.25)) { act = false }
            guard await pause(0.6) else { return }
        } while !Task.isCancelled
    }
    private func pause(_ seconds: Double) async -> Bool {
        do { try await Task.sleep(for: .seconds(seconds)); return true } catch { return false }
    }

    // MARK: The Mac around the notch

    private var desktop: some View {
        Color.clear.overlay {
            LinearGradient(colors: [Color(red: 0.07, green: 0.16, blue: 0.27), Color(red: 0.13, green: 0.37, blue: 0.47), Color(red: 0.93, green: 0.62, blue: 0.42)], startPoint: .top, endPoint: .bottom)
        }
        .overlay(alignment: .top) {
            Ellipse().fill(Color(red: 0.05, green: 0.13, blue: 0.2).opacity(0.75)).frame(width: 520, height: 120).offset(x: -90, y: 158)
            Ellipse().fill(Color(red: 0.03, green: 0.09, blue: 0.15).opacity(0.85)).frame(width: 560, height: 110).offset(x: 130, y: 172)
        }
        .overlay(alignment: .top) {
            HStack(spacing: 8) {
                Image(systemName: "apple.logo")
                Text("Finder").fontWeight(.bold); Text("File"); Text("Edit")
                Spacer()
                Image(systemName: "wifi"); Text("9:41")
            }
            .font(.system(size: 9)).foregroundStyle(.white.opacity(0.85)).padding(.horizontal, 12).frame(height: 20)
        }
    }

    private var notch: some View {
        let size = open ? scene.size : CGSize(width: 104, height: 20)
        let radius: CGFloat = open && size.height > 40 ? 18 : 9
        return ZStack(alignment: .bottom) {
            UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous).fill(.black)
            if open {
                content.padding(.horizontal, 14).padding(.bottom, size.height > 40 ? 12 : 0)
                    .frame(width: size.width, height: size.height, alignment: size.height > 40 ? .bottom : .center)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)).animation(.easeOut(duration: 0.22).delay(0.1)),
                                            removal: .opacity.animation(.easeOut(duration: 0.08))))
            }
        }
        .frame(width: size.width, height: size.height)
        .shadow(color: .black.opacity(open ? 0.4 : 0), radius: 14, y: 6)
    }

    // MARK: Inside the notch

    @ViewBuilder private var content: some View {
        switch scene {
        case .music:
            VStack(spacing: 8) {
                HStack(spacing: 9) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 34, height: 34)
                    two("Golden Hour", "Now playing")
                    Spacer()
                    Waveform(playing: true, color: .orange).frame(width: 18, height: 13)
                }
                bar(act ? 0.62 : 0.3, .white).animation(.linear(duration: 2.8), value: act)
            }
        case .copies:
            HStack(spacing: 8) {
                tile { Text("See you at 6,\nsame place").font(.system(size: 9)).foregroundStyle(.white.opacity(0.85)) }
                tile { VStack(spacing: 4) { Image(systemName: "link").foregroundStyle(.cyan); Text("tryveylit.com") }.font(.system(size: 9)) }
                tile { LinearGradient(colors: [.teal, .indigo], startPoint: .top, endPoint: .bottom).overlay(Image(systemName: "photo").foregroundStyle(.white.opacity(0.8))) }
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(act ? 0.9 : 0), lineWidth: 1.5))
                    .scaleEffect(act ? 1.04 : 1)
            }
        case .note:
            HStack(spacing: 5) { Image(systemName: "square.and.pencil").foregroundStyle(.yellow); Text("New note") }.font(.system(size: 10, weight: .semibold))
        case .undo:
            HStack(spacing: 9) {
                icon("photo.stack.fill", .blue).opacity(act ? 1 : 0.35).scaleEffect(act ? 1 : 0.86)
                two(act ? "Photos is back" : "Photos closed", act ? "Right where it was" : "Press ⌃⌥Z")
                Spacer()
                Image(systemName: act ? "checkmark.circle.fill" : "arrow.uturn.backward.circle.fill").font(.system(size: 18)).foregroundStyle(act ? .green : .white.opacity(0.7)).contentTransition(.symbolEffect(.replace))
            }
        case .send:
            HStack(spacing: 9) {
                icon("photo.fill", .teal)
                VStack(alignment: .leading, spacing: 5) {
                    Text(act ? "Sent" : "Sending 24 photos").font(.system(size: 11, weight: .semibold)).contentTransition(.opacity)
                    bar(act ? 1 : 0.12, .green)
                }
            }
        case .shelf:
            HStack(spacing: 8) {
                file("doc.fill", .blue); file("photo.fill", .orange)
                file("film.fill", .pink).opacity(act ? 1 : 0).offset(y: act ? 0 : 34)
            }
        case .focus:
            HStack { ring(act ? 0.7 : 1); Text("Focus").font(.system(size: 10, weight: .semibold)); Spacer(); Text(act ? "17:32" : "25:00").font(.system(size: 11, weight: .bold)).monospacedDigit().foregroundStyle(.green).contentTransition(.numericText(countsDown: true)) }
        case .meeting:
            HStack(spacing: 9) {
                Capsule().fill(.purple).frame(width: 3, height: 28)
                two("Design review", "In 5 minutes")
                Spacer()
                Text("Join").font(.system(size: 10, weight: .bold)).foregroundStyle(.black).padding(.horizontal, 12).frame(height: 22).background(Capsule().fill(.green)).scaleEffect(act ? 1.08 : 1)
            }
        case .desktops:
            VStack(spacing: 6) {
                HStack(spacing: 6) { screen(windows: true, lit: !act); screen(windows: act, lit: act) }
                Text(act ? "Moved to Desktop 2" : "Drop a window on a desktop").font(.system(size: 9, weight: .medium)).foregroundStyle(.white.opacity(0.7)).contentTransition(.opacity)
            }
        case .devices:
            VStack(spacing: 9) { battery("airpods", "Headphones", act ? 0.86 : 0.1, .green); battery("magicmouse", "Mouse", act ? 0.18 : 0.1, .orange) }
        case .privacy:
            HStack(spacing: 7) { Image(systemName: act ? "eye.slash.fill" : "eye.fill").foregroundStyle(act ? .purple : .white).contentTransition(.symbolEffect(.replace)); Text(act ? "Hidden while you share" : "Message from Sam").font(.system(size: 10, weight: .semibold)).contentTransition(.opacity); Spacer() }
        case .light:
            HStack { Image(systemName: "bolt.fill").foregroundStyle(.green); Spacer(); Text("Charging, 64%").font(.system(size: 10, weight: .semibold)) }
        case .login:
            HStack(spacing: 9) { icon("sunrise.fill", .orange); two("Good morning", act ? "Next: Design review, 10:00" : "Starting up"); Spacer() }
        }
    }

    // MARK: Around the notch

    @ViewBuilder private var behind: some View {
        if scene == .light {
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.green, lineWidth: 6).blur(radius: 9).opacity(act ? 0.95 : 0)
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.mint, lineWidth: 1.5).blur(radius: 1).opacity(act ? 0.8 : 0)
        } else if scene == .login {
            Color.black.opacity(open ? 0 : 0.7)
        }
    }

    @ViewBuilder private var ahead: some View {
        switch scene {
        case .note:
            VStack(alignment: .leading, spacing: 5) {
                Text("Ideas for Sunday").font(.system(size: 11, weight: .bold))
                Text(act ? "Call the venue\nBook two taxis\nAsk Ada about the cake" : "Call").lineSpacing(3).font(.system(size: 10)).opacity(0.75)
            }
            .foregroundStyle(.black).padding(12).frame(width: 164, height: 104, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(red: 1, green: 0.93, blue: 0.68)))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 8)
            .offset(y: open ? 54 : 34).scaleEffect(open ? 1 : 0.94, anchor: .top).opacity(open ? 1 : 0)
        case .send:
            HStack {
                device("smartphone", "Android", 24)
                Spacer()
                device("pc", "Windows", 24)
            }
            .padding(.horizontal, 58).offset(y: 112)
            ForEach([-1.0, 1.0], id: \.self) { side in
                Image(systemName: "paperplane.fill").font(.system(size: 14)).foregroundStyle(.white)
                    .rotationEffect(.degrees(side < 0 ? 180 : 90))
                    .offset(x: act ? side * 148 : 0, y: act ? 104 : 62).opacity(open && !act ? 1 : 0)
                    .animation(.timingCurve(0.77, 0, 0.175, 1, duration: 0.7), value: act)
            }
        case .shelf:
            Image(systemName: "cursorarrow").font(.system(size: 16)).foregroundStyle(.white).shadow(radius: 2)
                .offset(x: 62, y: act ? 72 : 140).opacity(open ? 1 : 0)
        case .desktops:
            window.frame(width: 92, height: 58)
                .scaleEffect(act ? 0.34 : 1).offset(x: act ? 50 : 0, y: act ? 22 : 130).opacity(act ? 0 : 1)
        default: EmptyView()
        }
    }

    // MARK: Small parts

    private func two(_ a: String, _ b: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(a).font(.system(size: 11, weight: .semibold)); Text(b).font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.6))
        }
        .lineLimit(1).contentTransition(.opacity)
    }
    private func bar(_ value: CGFloat, _ tint: Color) -> some View {
        Capsule().fill(.white.opacity(0.18)).frame(height: 4)
            .overlay(GeometryReader { g in Capsule().fill(tint).frame(width: g.size.width * value) })
    }
    private func icon(_ symbol: String, _ tint: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(.white).frame(width: 32, height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.gradient))
    }
    private func tile<V: View>(@ViewBuilder _ inside: () -> V) -> some View {
        inside().frame(width: 68, height: 50).background(Color.white.opacity(0.1)).clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
    private func file(_ symbol: String, _ tint: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(tint).frame(width: 52, height: 46)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.1)))
    }
    private func ring(_ value: CGFloat) -> some View {
        Circle().stroke(.white.opacity(0.2), lineWidth: 2.5).overlay(Circle().trim(from: 0, to: value).stroke(.green, style: .init(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))).frame(width: 14, height: 14)
    }
    private func screen(windows: Bool, lit: Bool) -> some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(LinearGradient(colors: [.cyan.opacity(0.5), .indigo.opacity(0.6)], startPoint: .top, endPoint: .bottom))
            .overlay { if windows { RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.85)).frame(width: 34, height: 22).transition(.scale(scale: 0.9).combined(with: .opacity)) } }
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(lit ? 0.9 : 0.2), lineWidth: lit ? 1.5 : 1))
            .frame(width: 88, height: 50)
    }
    private func battery(_ symbol: String, _ name: String, _ level: CGFloat, _ tint: Color) -> some View {
        HStack(spacing: 8) { Image(systemName: symbol).font(.system(size: 12)).frame(width: 18); Text(name).font(.system(size: 10, weight: .semibold)); Spacer(); bar(level, tint).frame(width: 54) }
    }
    private func device(_ symbol: String, _ name: String, _ size: CGFloat) -> some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 54, height: 44)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(0.45)))
                .overlay(alignment: .topTrailing) { Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(.white, .green).offset(x: 5, y: -5).opacity(act ? 1 : 0).scaleEffect(act ? 1 : 0.9).animation(.spring(response: 0.3, dampingFraction: 0.8).delay(act ? 0.6 : 0), value: act) }
            Text(name).font(.system(size: 9, weight: .semibold))
        }
        .foregroundStyle(.white)
    }
    private var window: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white.opacity(0.92))
            .overlay(alignment: .topLeading) { HStack(spacing: 3) { Circle().fill(.red); Circle().fill(.yellow); Circle().fill(.green) }.frame(width: 21, height: 5).padding(6) }
            .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
    }
}
