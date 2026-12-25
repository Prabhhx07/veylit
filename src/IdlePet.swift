import SwiftUI

/// A small pet for an island with nothing to show. It sits beside the notch, now and then
/// walks behind it to the other side, and naps. It only redraws often while walking.
struct IdlePet: View {
    @State private var pose = Pose.sit
    @State private var right = false       // which side of the notch it's on
    @State private var x: CGFloat?         // set only while walking
    @State private var flipped = false
    @State private var lift: CGFloat = 0       // height off the ground while jumping
    @State private var squash: CGFloat = 1     // below 1 when crouching or landing
    @State private var cheer = 0               // bumped to interrupt and jump
    @State private var hops = 0
    @State private var message: String?        // a greeting, or thanks for a treat
    @AppStorage("petName") private var name = ""

    private static let size = CGSize(width: 32, height: 20)

    var body: some View {
        GeometryReader { geo in
            let inset = IslandModel.shared.flare + 6
            let left = inset, end = geo.size.width - inset - Self.size.width
            sprite
                .frame(width: Self.size.width, height: Self.size.height)
                .scaleEffect(x: (flipped ? -1 : 1) * (2 - squash), y: squash, anchor: .bottom)
                .offset(y: -lift)
                .offset(x: x ?? (right ? end : left),
                        y: ground)
                .task(id: "\(geo.size.width)/\(cheer)") { await live(left: left, end: end) }
        }
        // On the whole island, under the notch: the sprite's own frame never moves from the corner.
        .overlay(alignment: .bottom) {
            if let message {
                Text(message).font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Ink.primary).lineLimit(1)
                    .padding(.horizontal, 48).padding(.bottom, 7)
            }
        }
        .onDisappear { IslandModel.shared.petWalking = false }
        .onChange(of: SystemModel.shared.plugged) { _, plugged in if plugged { hops = 2; cheer += 1 } }
        .onChange(of: IslandModel.shared.hovering) { _, over in if over { hops = 1; message = name.isEmpty ? nil : "\(name) says hi"; cheer += 1 } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Measured from the notch's own height, not the island's: that one is still shrinking
    /// (or stale) when a trick ends, which left the pet half off the bottom.
    private var ground: CGFloat {
        let model = IslandModel.shared, bar = model.geometry.barHeight
        let below = x != nil && model.petWalking && model.geometry.hasNotch
        return below ? bar + 30 - Self.size.height - 2 : (bar - Self.size.height) / 2
    }

    private var sprite: some View { PetSprite(pose: pose) }

    private func live(left: CGFloat, end: CGFloat) async {
        x = nil; pose = .sit; flipped = right; lift = 0; squash = 1
        walking(false)
        if IslandModel.shared.petTreat {
            IslandModel.shared.petTreat = false
            walking(true)
            x = right ? end : left
            message = "Yum!"
            for _ in 0..<5 {
                withAnimation(.easeInOut(duration: 0.12)) { squash = 0.82 }
                if await rest(0.14) == false { return }
                withAnimation(.easeInOut(duration: 0.12)) { squash = 1 }
                if await rest(0.14) == false { return }
            }
            x = nil; message = nil
            walking(false)
        }
        guard !Motion.reduceMotion else { return }
        if hops > 0 {
            walking(true)
            x = right ? end : left
            if await rest(0.1) == false { return }
            while hops > 0 {
                hops -= 1
                if await jump() == false { return }
            }
            x = nil; message = nil
            walking(false)
        }
        while !Task.isCancelled {
            for _ in 0..<Int.random(in: 2...4) {
                if await rest(.random(in: 2...4)) == false { return }
                pose = .blink
                if await rest(0.15) == false { return }
                pose = .sit
            }
            // Late at night or on a low battery it mostly sleeps.
            switch drowsy && Int.random(in: 0..<3) > 0 ? 0 : Int.random(in: 0..<7) {
            case 0:
                pose = .nap
                if await rest(.random(in: 10...20)) == false { return }
                pose = .sit
            case 1, 2:                                      // two happy jumps on the spot
                walking(true)
                x = right ? end : left
                if await rest(0.35) == false { return }
                for _ in 0..<2 { if await jump() == false { return } }
                x = nil
                walking(false)
            case let trick:                                 // cross over, sometimes in leaps
                let from = right ? end : left, to = right ? left : end
                let leaping = trick > 4
                flipped = to < from
                walking(true)
                x = from          // hop down, then set off
                if await rest(0.35) == false { return }
                let steps = max(1, Int(abs(to - from) / (leaping ? 5 : 3)))
                for i in 0...steps {
                    let hop = leaping ? abs(sin(Double(i) * .pi / 8)) : 0
                    withAnimation(.linear(duration: 0.08)) {
                        x = from + (to - from) * CGFloat(i) / CGFloat(steps)
                        lift = CGFloat(hop) * 10
                    }
                    // Bunnies hop rather than trot, so they change pose less often.
                    pose = (i / (IslandModel.shared.petKind == "bunny" ? 4 : 2)) % 2 == 0 ? .stepA : .stepB
                    if await rest(0.08) == false { return }
                }
                right.toggle(); x = nil; lift = 0; pose = .sit
                flipped = right            // turn to face the notch
                walking(false)
            }
        }
    }

    private var drowsy: Bool {
        let power = SystemModel.shared, hour = Calendar.current.component(.hour, from: Date())
        return hour >= 23 || hour < 7 || (power.hasBattery && !power.plugged && power.batteryLevel <= 20)
    }

    /// Crouch, spring up, land with a little squash.
    private func jump() async -> Bool {
        withAnimation(.easeOut(duration: 0.14)) { squash = 0.72 }
        if await rest(0.16) == false { return false }
        pose = .stepA
        withAnimation(.easeOut(duration: 0.24)) { squash = 1.14; lift = 11 }
        if await rest(0.24) == false { return false }
        withAnimation(.easeIn(duration: 0.2)) { squash = 1; lift = 0 }
        if await rest(0.2) == false { return false }
        pose = .sit
        withAnimation(.easeOut(duration: 0.08)) { squash = 0.8 }
        if await rest(0.09) == false { return false }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.45)) { squash = 1 }
        return await rest(0.45)
    }

    private func walking(_ on: Bool) {
        withAnimation(Motion.pick(Motion.morph)) { IslandModel.shared.petWalking = on }
    }

    private func rest(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds))
        return !Task.isCancelled
    }
}

/// One piece of a pet, in points on a 32 by 20 canvas.
private enum CatShape {
    case oval(CGFloat, CGFloat, CGFloat, CGFloat, UInt)
    case triangle((CGFloat, CGFloat), (CGFloat, CGFloat), (CGFloat, CGFloat), UInt)
    case stroke((CGFloat, CGFloat), (CGFloat, CGFloat), (CGFloat, CGFloat), CGFloat, UInt)

    func draw(in g: GraphicsContext) {
        func point(_ p: (CGFloat, CGFloat)) -> CGPoint { CGPoint(x: p.0, y: p.1) }
        func color(_ hex: UInt) -> GraphicsContext.Shading {
            .color(Color(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
                         blue: Double(hex & 255) / 255))
        }
        switch self {
        case let .oval(x, y, w, h, c):
            g.fill(Path(ellipseIn: CGRect(x: x, y: y, width: w, height: h)), with: color(c))
        case let .triangle(a, b, c, fill):
            g.fill(Path { $0.addLines([point(a), point(b), point(c)]); $0.closeSubpath() }, with: color(fill))
        case let .stroke(a, control, b, width, c):
            g.stroke(Path { $0.move(to: point(a)); $0.addQuadCurve(to: point(b), control: point(control)) },
                     with: color(c), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
    }
}

private enum Pose { case sit, blink, stepA, stepB, nap }

private struct PetSprite: View {
    let pose: Pose
    var headphones = false

    /// Where the head's top left corner is in each pose.
    private func head(_ kind: String) -> (CGFloat, CGFloat) {
        let bunny = kind == "bunny"
        switch pose {
        case .sit, .blink: return (10, bunny ? 5 : 0)
        case .stepA: return bunny ? (17.5, 5) : (18.5, 1.5)
        case .stepB: return bunny ? (17.5, 6) : (18.5, 1.5)
        case .nap: return (18, bunny ? 9 : 8.4)
        }
    }

    private func accessory(_ kind: String) -> [CatShape] {
        let (x, y) = head(kind)
        if headphones {
            return [.stroke((x, y + 5), (x + 6, y - 4), (x + 12, y + 5), 1.4, 0x5AC8FA),
                    .oval(x - 1.5, y + 3.5, 3.4, 5, 0x0A84FF), .oval(x + 10.1, y + 3.5, 3.4, 5, 0x0A84FF)]
        }
        let now = Calendar.current.dateComponents([.month, .day, .hour], from: Date())
        let night = (now.hour ?? 12) >= 23 || (now.hour ?? 12) < 7
        guard night || (now.month == 12 && (now.day ?? 0) >= 15) else { return [] }
        let cloth: UInt = night ? 0x5E5CE6 : 0xE5342F
        return [.triangle((x + 2.5, y + 2), (x + 9.5, y + 2), (x + 10.5, y - 5), cloth),
                .stroke((x + 2.5, y + 2), (x + 6, y + 1), (x + 9.5, y + 2), 1.8, 0xFFFFFF),
                .oval(x + 9, y - 6.5, 3, 3, 0xFFFFFF)]
    }

    var body: some View {
        let kind = IslandModel.shared.petKind
        let art = kind == "dog" ? Self.dog : kind == "bunny" ? Self.bunny : Self.cat
        let shapes = art[pose] ?? []
        Canvas { g, _ in
            g.translateBy(x: 0, y: 7)
            if kind == "bunny" { g.translateBy(x: 3, y: 3); g.scaleBy(x: 0.82, y: 0.82) }
            for shape in shapes + accessory(kind) { shape.draw(in: g) }
        }
        .frame(width: 32, height: 27)     // the extra 7 points are headroom for hats
        .padding(.top, -7)
    }

    private static let cat: [Pose: [CatShape]] = [
        .sit: [
                .stroke((12, 17), (3, 20.5), (4, 12.5), 2.8, 0xF29A3F),
                .stroke((3.8, 14), (3.7, 13), (4, 12.5), 2.8, 0xFFF1DC),
                .oval(9, 8.5, 14, 10.8, 0xF29A3F),
                .stroke((9.6, 12), (11, 12.3), (12, 13.6), 1.2, 0xC4641C),
                .stroke((9.3, 15), (11, 15), (12.3, 16), 1.2, 0xC4641C),
                .stroke((22.4, 12), (21, 12.3), (20, 13.6), 1.2, 0xC4641C),
                .oval(12.8, 10, 6.4, 8, 0xFFF1DC),
                .stroke((14, 13), (14, 15.5), (14, 17.5), 2.4, 0xF29A3F),
                .stroke((18, 13), (18, 15.5), (18, 17.5), 2.4, 0xF29A3F),
                .oval(12.4, 17, 3.4, 2.3, 0xFFF1DC),
                .oval(16.2, 17, 3.4, 2.3, 0xFFF1DC),
                .triangle((10.6, 5), (11.2, -1), (15, 1.8), 0xF29A3F),
                .triangle((21.4, 5), (20.8, -1), (17, 1.8), 0xF29A3F),
                .triangle((11.8, 3.4), (12, 0.8), (13.8, 2.1), 0xF2879A),
                .triangle((20.2, 3.4), (20, 0.8), (18.2, 2.1), 0xF2879A),
                .oval(10, 1, 12, 9.6, 0xF29A3F),
                .stroke((16, 1.3), (16, 2.3), (16, 3.4), 0.9, 0xC4641C),
                .stroke((14.2, 1.6), (14.3, 2.3), (14.6, 2.9), 0.7, 0xC4641C),
                .stroke((17.8, 1.6), (17.7, 2.3), (17.4, 2.9), 0.7, 0xC4641C),
                .oval(13, 6.3, 6, 4, 0xFFF1DC),
                .oval(12.3, 4, 2.7, 2.9, 0x9BE15D),
                .oval(13.2, 4.1, 1, 2.7, 0x1A1208),
                .oval(12.8, 4.5, 0.8, 0.8, 0xFFFFFF),
                .oval(17, 4, 2.7, 2.9, 0x9BE15D),
                .oval(17.9, 4.1, 1, 2.7, 0x1A1208),
                .oval(17.5, 4.5, 0.8, 0.8, 0xFFFFFF),
                .triangle((15.2, 7), (16.8, 7), (16, 8), 0xF2879A),
                .stroke((14.8, 8.9), (15.6, 9.4), (16, 8), 0.45, 0xC4641C),
                .stroke((16, 8), (16.4, 9.4), (17.2, 8.9), 0.45, 0xC4641C),
                .stroke((13.2, 7.3), (11, 7.1), (9, 6.2), 0.3, 0xFFF1DC),
                .stroke((18.8, 7.3), (21, 7.1), (23, 6.2), 0.3, 0xFFF1DC),
                .stroke((13.2, 8.8), (11, 8.6), (9, 9.2), 0.3, 0xFFF1DC),
                .stroke((18.8, 8.8), (21, 8.6), (23, 9.2), 0.3, 0xFFF1DC),
            ],
        .blink: [
                .stroke((12, 17), (3, 20.5), (4, 12.5), 2.8, 0xF29A3F),
                .stroke((3.8, 14), (3.7, 13), (4, 12.5), 2.8, 0xFFF1DC),
                .oval(9, 8.5, 14, 10.8, 0xF29A3F),
                .stroke((9.6, 12), (11, 12.3), (12, 13.6), 1.2, 0xC4641C),
                .stroke((9.3, 15), (11, 15), (12.3, 16), 1.2, 0xC4641C),
                .stroke((22.4, 12), (21, 12.3), (20, 13.6), 1.2, 0xC4641C),
                .oval(12.8, 10, 6.4, 8, 0xFFF1DC),
                .stroke((14, 13), (14, 15.5), (14, 17.5), 2.4, 0xF29A3F),
                .stroke((18, 13), (18, 15.5), (18, 17.5), 2.4, 0xF29A3F),
                .oval(12.4, 17, 3.4, 2.3, 0xFFF1DC),
                .oval(16.2, 17, 3.4, 2.3, 0xFFF1DC),
                .triangle((10.6, 5), (11.2, -1), (15, 1.8), 0xF29A3F),
                .triangle((21.4, 5), (20.8, -1), (17, 1.8), 0xF29A3F),
                .triangle((11.8, 3.4), (12, 0.8), (13.8, 2.1), 0xF2879A),
                .triangle((20.2, 3.4), (20, 0.8), (18.2, 2.1), 0xF2879A),
                .oval(10, 1, 12, 9.6, 0xF29A3F),
                .stroke((16, 1.3), (16, 2.3), (16, 3.4), 0.9, 0xC4641C),
                .stroke((14.2, 1.6), (14.3, 2.3), (14.6, 2.9), 0.7, 0xC4641C),
                .stroke((17.8, 1.6), (17.7, 2.3), (17.4, 2.9), 0.7, 0xC4641C),
                .oval(13, 6.3, 6, 4, 0xFFF1DC),
                .stroke((12.3, 5.5), (13.6, 6.5), (14.9, 5.5), 0.7, 0x1A1208),
                .stroke((17.1, 5.5), (18.4, 6.5), (19.7, 5.5), 0.7, 0x1A1208),
                .triangle((15.2, 7), (16.8, 7), (16, 8), 0xF2879A),
                .stroke((14.8, 8.9), (15.6, 9.4), (16, 8), 0.45, 0xC4641C),
                .stroke((16, 8), (16.4, 9.4), (17.2, 8.9), 0.45, 0xC4641C),
                .stroke((13.2, 7.3), (11, 7.1), (9, 6.2), 0.3, 0xFFF1DC),
                .stroke((18.8, 7.3), (21, 7.1), (23, 6.2), 0.3, 0xFFF1DC),
                .stroke((13.2, 8.8), (11, 8.6), (9, 9.2), 0.3, 0xFFF1DC),
                .stroke((18.8, 8.8), (21, 8.6), (23, 9.2), 0.3, 0xFFF1DC),
            ],
        .stepA: [
                .stroke((7, 11), (0, 10), (3, 2.5), 2.8, 0xF29A3F),
                .stroke((2.6, 4.6), (2.4, 3.3), (3, 2.5), 2.8, 0xFFF1DC),
                .stroke((10, 13), (9.2, 15.5), (8, 18), 2.6, 0xC4641C),
                .oval(6.5, 17, 3.4, 2, 0xD9B98F),
                .stroke((20, 13), (20.8, 15.5), (22, 18), 2.6, 0xC4641C),
                .oval(20.5, 17, 3.4, 2, 0xD9B98F),
                .oval(5, 8, 19, 8.5, 0xF29A3F),
                .oval(10, 13, 12, 3.4, 0xFFF1DC),
                .stroke((9.5, 8.4), (10.7, 10), (10.1, 12), 1.3, 0xC4641C),
                .stroke((13, 8.4), (14.2, 10), (13.6, 12), 1.3, 0xC4641C),
                .stroke((16.5, 8.4), (17.7, 10), (17.1, 12), 1.3, 0xC4641C),
                .stroke((8, 13), (8.8, 15.5), (10, 18), 2.6, 0xF29A3F),
                .oval(8.5, 17, 3.4, 2, 0xFFF1DC),
                .stroke((18, 13), (17.2, 15.5), (16, 18), 2.6, 0xF29A3F),
                .oval(14.5, 17, 3.4, 2, 0xFFF1DC),
                .triangle((19.1, 6.5), (19.7, 0.5), (23.5, 3.3), 0xF29A3F),
                .triangle((29.9, 6.5), (29.3, 0.5), (25.5, 3.3), 0xF29A3F),
                .triangle((20.3, 4.9), (20.5, 2.3), (22.3, 3.6), 0xF2879A),
                .triangle((28.7, 4.9), (28.5, 2.3), (26.7, 3.6), 0xF2879A),
                .oval(18.5, 2.5, 12, 9.6, 0xF29A3F),
                .stroke((24.5, 2.8), (24.5, 3.8), (24.5, 4.9), 0.9, 0xC4641C),
                .stroke((22.7, 3.1), (22.8, 3.8), (23.1, 4.4), 0.7, 0xC4641C),
                .stroke((26.3, 3.1), (26.2, 3.8), (25.9, 4.4), 0.7, 0xC4641C),
                .oval(21.5, 7.8, 6, 4, 0xFFF1DC),
                .oval(20.8, 5.5, 2.7, 2.9, 0x9BE15D),
                .oval(21.7, 5.6, 1, 2.7, 0x1A1208),
                .oval(21.3, 6, 0.8, 0.8, 0xFFFFFF),
                .oval(25.5, 5.5, 2.7, 2.9, 0x9BE15D),
                .oval(26.4, 5.6, 1, 2.7, 0x1A1208),
                .oval(26, 6, 0.8, 0.8, 0xFFFFFF),
                .triangle((23.7, 8.5), (25.3, 8.5), (24.5, 9.5), 0xF2879A),
                .stroke((23.3, 10.4), (24.1, 10.9), (24.5, 9.5), 0.45, 0xC4641C),
                .stroke((24.5, 9.5), (24.9, 10.9), (25.7, 10.4), 0.45, 0xC4641C),
                .stroke((21.7, 8.8), (19.5, 8.6), (17.5, 7.7), 0.3, 0xFFF1DC),
                .stroke((27.3, 8.8), (29.5, 8.6), (31.5, 7.7), 0.3, 0xFFF1DC),
                .stroke((21.7, 10.3), (19.5, 10.1), (17.5, 10.7), 0.3, 0xFFF1DC),
                .stroke((27.3, 10.3), (29.5, 10.1), (31.5, 10.7), 0.3, 0xFFF1DC),
            ],
        .stepB: [
                .stroke((7, 11), (0, 10), (3, 2.5), 2.8, 0xF29A3F),
                .stroke((2.6, 4.6), (2.4, 3.3), (3, 2.5), 2.8, 0xFFF1DC),
                .stroke((10, 13), (10.4, 15.5), (11, 18), 2.6, 0xC4641C),
                .oval(9.5, 17, 3.4, 2, 0xD9B98F),
                .stroke((20, 13), (19.6, 15.5), (19, 18), 2.6, 0xC4641C),
                .oval(17.5, 17, 3.4, 2, 0xD9B98F),
                .oval(5, 8, 19, 8.5, 0xF29A3F),
                .oval(10, 13, 12, 3.4, 0xFFF1DC),
                .stroke((9.5, 8.4), (10.7, 10), (10.1, 12), 1.3, 0xC4641C),
                .stroke((13, 8.4), (14.2, 10), (13.6, 12), 1.3, 0xC4641C),
                .stroke((16.5, 8.4), (17.7, 10), (17.1, 12), 1.3, 0xC4641C),
                .stroke((8, 13), (7.6, 15.5), (7, 18), 2.6, 0xF29A3F),
                .oval(5.5, 17, 3.4, 2, 0xFFF1DC),
                .stroke((18, 13), (18.4, 15.5), (19, 18), 2.6, 0xF29A3F),
                .oval(17.5, 17, 3.4, 2, 0xFFF1DC),
                .triangle((19.1, 6.5), (19.7, 0.5), (23.5, 3.3), 0xF29A3F),
                .triangle((29.9, 6.5), (29.3, 0.5), (25.5, 3.3), 0xF29A3F),
                .triangle((20.3, 4.9), (20.5, 2.3), (22.3, 3.6), 0xF2879A),
                .triangle((28.7, 4.9), (28.5, 2.3), (26.7, 3.6), 0xF2879A),
                .oval(18.5, 2.5, 12, 9.6, 0xF29A3F),
                .stroke((24.5, 2.8), (24.5, 3.8), (24.5, 4.9), 0.9, 0xC4641C),
                .stroke((22.7, 3.1), (22.8, 3.8), (23.1, 4.4), 0.7, 0xC4641C),
                .stroke((26.3, 3.1), (26.2, 3.8), (25.9, 4.4), 0.7, 0xC4641C),
                .oval(21.5, 7.8, 6, 4, 0xFFF1DC),
                .oval(20.8, 5.5, 2.7, 2.9, 0x9BE15D),
                .oval(21.7, 5.6, 1, 2.7, 0x1A1208),
                .oval(21.3, 6, 0.8, 0.8, 0xFFFFFF),
                .oval(25.5, 5.5, 2.7, 2.9, 0x9BE15D),
                .oval(26.4, 5.6, 1, 2.7, 0x1A1208),
                .oval(26, 6, 0.8, 0.8, 0xFFFFFF),
                .triangle((23.7, 8.5), (25.3, 8.5), (24.5, 9.5), 0xF2879A),
                .stroke((23.3, 10.4), (24.1, 10.9), (24.5, 9.5), 0.45, 0xC4641C),
                .stroke((24.5, 9.5), (24.9, 10.9), (25.7, 10.4), 0.45, 0xC4641C),
                .stroke((21.7, 8.8), (19.5, 8.6), (17.5, 7.7), 0.3, 0xFFF1DC),
                .stroke((27.3, 8.8), (29.5, 8.6), (31.5, 7.7), 0.3, 0xFFF1DC),
                .stroke((21.7, 10.3), (19.5, 10.1), (17.5, 10.7), 0.3, 0xFFF1DC),
                .stroke((27.3, 10.3), (29.5, 10.1), (31.5, 10.7), 0.3, 0xFFF1DC),
            ],
        .nap: [
                .oval(4, 9, 23, 10, 0xF29A3F),
                .stroke((9, 9.6), (10.2, 11.5), (9.6, 13.8), 1.3, 0xC4641C),
                .stroke((12.8, 9.6), (14, 11.5), (13.4, 13.8), 1.3, 0xC4641C),
                .stroke((16.4, 9.6), (17.6, 11.5), (17, 13.8), 1.3, 0xC4641C),
                .triangle((18.6, 13.4), (19.2, 7.4), (23, 10.2), 0xF29A3F),
                .triangle((29.4, 13.4), (28.8, 7.4), (25, 10.2), 0xF29A3F),
                .triangle((19.8, 11.8), (20, 9.2), (21.8, 10.5), 0xF2879A),
                .triangle((28.2, 11.8), (28, 9.2), (26.2, 10.5), 0xF2879A),
                .oval(18, 9.4, 12, 9.6, 0xF29A3F),
                .stroke((24, 9.7), (24, 10.7), (24, 11.8), 0.9, 0xC4641C),
                .stroke((22.2, 10), (22.3, 10.7), (22.6, 11.3), 0.7, 0xC4641C),
                .stroke((25.8, 10), (25.7, 10.7), (25.4, 11.3), 0.7, 0xC4641C),
                .oval(21, 14.7, 6, 4, 0xFFF1DC),
                .stroke((20.3, 13.9), (21.6, 14.9), (22.9, 13.9), 0.7, 0x1A1208),
                .stroke((25.1, 13.9), (26.4, 14.9), (27.7, 13.9), 0.7, 0x1A1208),
                .triangle((23.2, 15.4), (24.8, 15.4), (24, 16.4), 0xF2879A),
                .stroke((22.8, 17.3), (23.6, 17.8), (24, 16.4), 0.45, 0xC4641C),
                .stroke((24, 16.4), (24.4, 17.8), (25.2, 17.3), 0.45, 0xC4641C),
                .stroke((21.2, 15.7), (19, 15.5), (17, 14.6), 0.3, 0xFFF1DC),
                .stroke((26.8, 15.7), (29, 15.5), (31, 14.6), 0.3, 0xFFF1DC),
                .stroke((21.2, 17.2), (19, 17), (17, 17.6), 0.3, 0xFFF1DC),
                .stroke((26.8, 17.2), (29, 17), (31, 17.6), 0.3, 0xFFF1DC),
                .stroke((6, 14), (5, 20), (19, 18), 2.8, 0xF29A3F),
                .stroke((16, 18.4), (18, 18.3), (19, 18), 2.8, 0xFFF1DC),
            ],
    ]

    private static let dog: [Pose: [CatShape]] = [
        .sit: [
                .stroke((11, 17), (5, 18), (4, 13), 2.6, 0xC98A52),
                .oval(9, 8.5, 14, 10.8, 0xC98A52),
                .oval(12.8, 10, 6.4, 8, 0xF6E2C4),
                .stroke((14, 13), (14, 15.5), (14, 17.5), 2.4, 0xC98A52),
                .stroke((18, 13), (18, 15.5), (18, 17.5), 2.4, 0xC98A52),
                .oval(12.4, 17, 3.4, 2.3, 0xF6E2C4),
                .oval(16.2, 17, 3.4, 2.3, 0xF6E2C4),
                .oval(10.5, 0.8, 11, 10, 0xC98A52),
                .oval(12.8, 5.8, 6.4, 4.8, 0xF6E2C4),
                .oval(9, 1.5, 3.8, 7.5, 0x7A4A28),
                .oval(19.2, 1.5, 3.8, 7.5, 0x7A4A28),
                .oval(12.6, 4.3, 2.1, 2.4, 0x1A1208),
                .oval(17.3, 4.3, 2.1, 2.4, 0x1A1208),
                .oval(12.9, 4.6, 0.8, 0.8, 0xFFFFFF),
                .oval(17.6, 4.6, 0.8, 0.8, 0xFFFFFF),
                .oval(14.8, 6.3, 2.4, 1.8, 0x1A1208),
                .stroke((16, 8), (16, 8.6), (16, 8.9), 0.45, 0x7A4A28),
                .oval(15.1, 8.8, 1.8, 2.2, 0xF2879A),
            ],
        .blink: [
                .stroke((11, 17), (5, 18), (4, 13), 2.6, 0xC98A52),
                .oval(9, 8.5, 14, 10.8, 0xC98A52),
                .oval(12.8, 10, 6.4, 8, 0xF6E2C4),
                .stroke((14, 13), (14, 15.5), (14, 17.5), 2.4, 0xC98A52),
                .stroke((18, 13), (18, 15.5), (18, 17.5), 2.4, 0xC98A52),
                .oval(12.4, 17, 3.4, 2.3, 0xF6E2C4),
                .oval(16.2, 17, 3.4, 2.3, 0xF6E2C4),
                .oval(10.5, 0.8, 11, 10, 0xC98A52),
                .oval(12.8, 5.8, 6.4, 4.8, 0xF6E2C4),
                .oval(9, 1.5, 3.8, 7.5, 0x7A4A28),
                .oval(19.2, 1.5, 3.8, 7.5, 0x7A4A28),
                .stroke((12.3, 5.5), (13.6, 6.5), (14.9, 5.5), 0.7, 0x1A1208),
                .stroke((17.1, 5.5), (18.4, 6.5), (19.7, 5.5), 0.7, 0x1A1208),
                .oval(14.8, 6.3, 2.4, 1.8, 0x1A1208),
                .stroke((16, 8), (16, 8.6), (16, 8.9), 0.45, 0x7A4A28),
            ],
        .stepA: [
                .stroke((7, 11), (3, 9), (4, 4.5), 2.6, 0xC98A52),
                .stroke((10, 13), (9.2, 15.5), (8, 18), 2.8, 0xC98A52),
                .oval(6.5, 17, 3.4, 2, 0xF6E2C4),
                .stroke((20, 13), (20.8, 15.5), (22, 18), 2.8, 0xC98A52),
                .oval(20.5, 17, 3.4, 2, 0xF6E2C4),
                .oval(5, 8, 19, 8.5, 0xC98A52),
                .oval(10, 13, 12, 3.4, 0xF6E2C4),
                .oval(8, 8.6, 6, 4, 0x7A4A28),
                .stroke((8, 13), (8.8, 15.5), (10, 18), 2.8, 0xC98A52),
                .oval(8.5, 17, 3.4, 2, 0xF6E2C4),
                .stroke((18, 13), (17.2, 15.5), (16, 18), 2.8, 0xC98A52),
                .oval(14.5, 17, 3.4, 2, 0xF6E2C4),
                .oval(19, 2.3, 11, 10, 0xC98A52),
                .oval(21.3, 7.3, 6.4, 4.8, 0xF6E2C4),
                .oval(17.5, 3, 3.8, 7.5, 0x7A4A28),
                .oval(27.7, 3, 3.8, 7.5, 0x7A4A28),
                .oval(21.1, 5.8, 2.1, 2.4, 0x1A1208),
                .oval(25.8, 5.8, 2.1, 2.4, 0x1A1208),
                .oval(21.4, 6.1, 0.8, 0.8, 0xFFFFFF),
                .oval(26.1, 6.1, 0.8, 0.8, 0xFFFFFF),
                .oval(23.3, 7.8, 2.4, 1.8, 0x1A1208),
                .stroke((24.5, 9.5), (24.5, 10.1), (24.5, 10.4), 0.45, 0x7A4A28),
                .oval(23.6, 10.3, 1.8, 2.2, 0xF2879A),
            ],
        .stepB: [
                .stroke((7, 11), (3, 9), (6, 4.5), 2.6, 0xC98A52),
                .stroke((10, 13), (10.4, 15.5), (11, 18), 2.8, 0xC98A52),
                .oval(9.5, 17, 3.4, 2, 0xF6E2C4),
                .stroke((20, 13), (19.6, 15.5), (19, 18), 2.8, 0xC98A52),
                .oval(17.5, 17, 3.4, 2, 0xF6E2C4),
                .oval(5, 8, 19, 8.5, 0xC98A52),
                .oval(10, 13, 12, 3.4, 0xF6E2C4),
                .oval(8, 8.6, 6, 4, 0x7A4A28),
                .stroke((8, 13), (7.6, 15.5), (7, 18), 2.8, 0xC98A52),
                .oval(5.5, 17, 3.4, 2, 0xF6E2C4),
                .stroke((18, 13), (18.4, 15.5), (19, 18), 2.8, 0xC98A52),
                .oval(17.5, 17, 3.4, 2, 0xF6E2C4),
                .oval(19, 2.3, 11, 10, 0xC98A52),
                .oval(21.3, 7.3, 6.4, 4.8, 0xF6E2C4),
                .oval(17.5, 3, 3.8, 7.5, 0x7A4A28),
                .oval(27.7, 3, 3.8, 7.5, 0x7A4A28),
                .oval(21.1, 5.8, 2.1, 2.4, 0x1A1208),
                .oval(25.8, 5.8, 2.1, 2.4, 0x1A1208),
                .oval(21.4, 6.1, 0.8, 0.8, 0xFFFFFF),
                .oval(26.1, 6.1, 0.8, 0.8, 0xFFFFFF),
                .oval(23.3, 7.8, 2.4, 1.8, 0x1A1208),
                .stroke((24.5, 9.5), (24.5, 10.1), (24.5, 10.4), 0.45, 0x7A4A28),
                .oval(23.6, 10.3, 1.8, 2.2, 0xF2879A),
            ],
        .nap: [
                .oval(4, 9, 23, 10, 0xC98A52),
                .oval(8, 9.6, 7, 5, 0x7A4A28),
                .oval(18.5, 9.2, 11, 10, 0xC98A52),
                .oval(20.8, 14.2, 6.4, 4.8, 0xF6E2C4),
                .oval(17, 9.9, 3.8, 7.5, 0x7A4A28),
                .oval(27.2, 9.9, 3.8, 7.5, 0x7A4A28),
                .stroke((20.3, 13.9), (21.6, 14.9), (22.9, 13.9), 0.7, 0x1A1208),
                .stroke((25.1, 13.9), (26.4, 14.9), (27.7, 13.9), 0.7, 0x1A1208),
                .oval(22.8, 14.7, 2.4, 1.8, 0x1A1208),
                .stroke((24, 16.4), (24, 17), (24, 17.3), 0.45, 0x7A4A28),
                .stroke((6, 14), (5, 20), (17, 18), 2.6, 0xC98A52),
            ],
    ]

    private static let bunny: [Pose: [CatShape]] = [
        .sit: [
                .oval(6.5, 13, 5, 5, 0xFFFFFF),
                .oval(9, 9, 14, 10.3, 0xEDEAF2),
                .oval(12, 17, 4, 2.3, 0xFFFFFF),
                .oval(16.5, 17, 4, 2.3, 0xFFFFFF),
                .stroke((13.5, 8), (12, 4), (12.5, 0), 3.2, 0xEDEAF2),
                .stroke((18.5, 8), (20, 4), (19.5, 0), 3.2, 0xEDEAF2),
                .stroke((13.3, 6.5), (12.4, 4), (12.6, 1), 1.2, 0xF59CB0),
                .stroke((18.7, 6.5), (19.6, 4), (19.4, 1), 1.2, 0xF59CB0),
                .oval(10.8, 6, 10.4, 9, 0xEDEAF2),
                .oval(12.6, 9.3, 2.1, 2.4, 0x1A1208),
                .oval(17.3, 9.3, 2.1, 2.4, 0x1A1208),
                .oval(12.9, 9.6, 0.8, 0.8, 0xFFFFFF),
                .oval(17.6, 9.6, 0.8, 0.8, 0xFFFFFF),
                .triangle((15.2, 11.8), (16.8, 11.8), (16, 12.8), 0xF59CB0),
                .stroke((15, 13.6), (15.7, 14), (16, 12.8), 0.4, 0xC9C3D6),
                .stroke((16, 12.8), (16.3, 14), (17, 13.6), 0.4, 0xC9C3D6),
                .oval(11.6, 11.8, 2, 1.3, 0xF59CB0),
                .oval(18.4, 11.8, 2, 1.3, 0xF59CB0),
            ],
        .blink: [
                .oval(6.5, 13, 5, 5, 0xFFFFFF),
                .oval(9, 9, 14, 10.3, 0xEDEAF2),
                .oval(12, 17, 4, 2.3, 0xFFFFFF),
                .oval(16.5, 17, 4, 2.3, 0xFFFFFF),
                .stroke((13.5, 8), (12, 4), (12.5, 0), 3.2, 0xEDEAF2),
                .stroke((18.5, 8), (20, 4), (19.5, 0), 3.2, 0xEDEAF2),
                .stroke((13.3, 6.5), (12.4, 4), (12.6, 1), 1.2, 0xF59CB0),
                .stroke((18.7, 6.5), (19.6, 4), (19.4, 1), 1.2, 0xF59CB0),
                .oval(10.8, 6, 10.4, 9, 0xEDEAF2),
                .stroke((12.3, 10.5), (13.6, 11.5), (14.9, 10.5), 0.7, 0x1A1208),
                .stroke((17.1, 10.5), (18.4, 11.5), (19.7, 10.5), 0.7, 0x1A1208),
                .triangle((15.2, 11.8), (16.8, 11.8), (16, 12.8), 0xF59CB0),
                .stroke((15, 13.6), (15.7, 14), (16, 12.8), 0.4, 0xC9C3D6),
                .stroke((16, 12.8), (16.3, 14), (17, 13.6), 0.4, 0xC9C3D6),
                .oval(11.6, 11.8, 2, 1.3, 0xF59CB0),
                .oval(18.4, 11.8, 2, 1.3, 0xF59CB0),
            ],
        .stepA: [
                .oval(3.5, 8.5, 5, 5, 0xFFFFFF),
                .stroke((10, 15), (7, 18), (4, 18), 2.8, 0xC9C3D6),
                .stroke((20, 14), (23, 16), (25, 18), 2.4, 0xC9C3D6),
                .oval(6, 8, 17, 10, 0xEDEAF2),
                .stroke((21, 8), (19.5, 4), (20, 0), 3.2, 0xEDEAF2),
                .stroke((26, 8), (27.5, 4), (27, 0), 3.2, 0xEDEAF2),
                .stroke((20.8, 6.5), (19.9, 4), (20.1, 1), 1.2, 0xF59CB0),
                .stroke((26.2, 6.5), (27.1, 4), (26.9, 1), 1.2, 0xF59CB0),
                .oval(18.3, 6, 10.4, 9, 0xEDEAF2),
                .oval(20.1, 9.3, 2.1, 2.4, 0x1A1208),
                .oval(24.8, 9.3, 2.1, 2.4, 0x1A1208),
                .oval(20.4, 9.6, 0.8, 0.8, 0xFFFFFF),
                .oval(25.1, 9.6, 0.8, 0.8, 0xFFFFFF),
                .triangle((22.7, 11.8), (24.3, 11.8), (23.5, 12.8), 0xF59CB0),
                .stroke((22.5, 13.6), (23.2, 14), (23.5, 12.8), 0.4, 0xC9C3D6),
                .stroke((23.5, 12.8), (23.8, 14), (24.5, 13.6), 0.4, 0xC9C3D6),
                .oval(19.1, 11.8, 2, 1.3, 0xF59CB0),
                .oval(25.9, 11.8, 2, 1.3, 0xF59CB0),
            ],
        .stepB: [
                .oval(3.5, 8.5, 5, 5, 0xFFFFFF),
                .oval(8, 15.5, 8, 3.6, 0xC9C3D6),
                .stroke((19, 14), (19, 16), (19, 18), 2.6, 0xC9C3D6),
                .oval(6, 8, 17, 10, 0xEDEAF2),
                .stroke((21, 9), (19.5, 5), (20, 1), 3.2, 0xEDEAF2),
                .stroke((26, 9), (27.5, 5), (27, 1), 3.2, 0xEDEAF2),
                .stroke((20.8, 7.5), (19.9, 5), (20.1, 2), 1.2, 0xF59CB0),
                .stroke((26.2, 7.5), (27.1, 5), (26.9, 2), 1.2, 0xF59CB0),
                .oval(18.3, 7, 10.4, 9, 0xEDEAF2),
                .oval(20.1, 10.3, 2.1, 2.4, 0x1A1208),
                .oval(24.8, 10.3, 2.1, 2.4, 0x1A1208),
                .oval(20.4, 10.6, 0.8, 0.8, 0xFFFFFF),
                .oval(25.1, 10.6, 0.8, 0.8, 0xFFFFFF),
                .triangle((22.7, 12.8), (24.3, 12.8), (23.5, 13.8), 0xF59CB0),
                .stroke((22.5, 14.6), (23.2, 15), (23.5, 13.8), 0.4, 0xC9C3D6),
                .stroke((23.5, 13.8), (23.8, 15), (24.5, 14.6), 0.4, 0xC9C3D6),
                .oval(19.1, 12.8, 2, 1.3, 0xF59CB0),
                .oval(25.9, 12.8, 2, 1.3, 0xF59CB0),
            ],
        .nap: [
                .oval(5, 13.5, 4.5, 4.5, 0xFFFFFF),
                .oval(6, 9.5, 21, 9.6, 0xEDEAF2),
                .stroke((22, 11), (17, 8.5), (13, 11), 3, 0xEDEAF2),
                .stroke((24, 11), (20, 7.5), (16, 8.5), 3, 0xEDEAF2),
                .oval(18.8, 10, 10.4, 9, 0xEDEAF2),
                .stroke((20.3, 14.5), (21.6, 15.5), (22.9, 14.5), 0.7, 0x1A1208),
                .stroke((25.1, 14.5), (26.4, 15.5), (27.7, 14.5), 0.7, 0x1A1208),
                .triangle((23.2, 15.8), (24.8, 15.8), (24, 16.8), 0xF59CB0),
                .stroke((23, 17.6), (23.7, 18), (24, 16.8), 0.4, 0xC9C3D6),
                .stroke((24, 16.8), (24.3, 18), (25, 17.6), 0.4, 0xC9C3D6),
                .oval(19.6, 15.8, 2, 1.3, 0xF59CB0),
                .oval(26.4, 15.8, 2, 1.3, 0xF59CB0),
            ],
    ]
}

/// A tiny pet that bobs beside the cover art while music plays.
struct PetDancer: View {
    @State private var beat = 0

    var body: some View {
        let playing = MediaModel.shared.playing
        PetSprite(pose: !playing ? .sit : beat % 2 == 0 ? .stepA : .stepB, headphones: true)
            .scaleEffect(x: beat / 4 % 2 == 0 ? 1 : -1)
            .offset(y: playing && beat % 2 == 1 ? -3 : 0)
            .scaleEffect(0.68)
            .frame(width: 22, height: 16)
            .accessibilityHidden(true)
            .task(id: playing) {
                guard playing, !Motion.reduceMotion else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(0.45))
                    withAnimation(.easeInOut(duration: 0.2)) { beat += 1 }
                }
            }
    }
}

/// Peeks out under the island and pounces while a file is being dragged onto it.
struct PetPounce: View {
    @State private var up = false

    var body: some View {
        PetSprite(pose: up ? .stepA : .sit)
            .offset(y: up ? -7 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task {
                guard !Motion.reduceMotion else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(up ? 0.22 : 0.5))
                    withAnimation(.easeOut(duration: 0.2)) { up.toggle() }
                }
            }
    }
}

/// Sits quietly beside a running timer, then bounces when it's done.
struct PetBuddy: View {
    @State private var up = false

    var body: some View {
        let done = Activities.shared.completed
        PetSprite(pose: .sit)
            .offset(y: up ? -5 : 0)
            .scaleEffect(0.68)
            .frame(width: 22, height: 16)
            .accessibilityHidden(true)
            .task(id: done) {
                up = false
                guard done, !Motion.reduceMotion else { return }
                for _ in 0..<8 {
                    withAnimation(.easeOut(duration: 0.18)) { up.toggle() }
                    try? await Task.sleep(for: .seconds(0.2))
                }
            }
    }
}
