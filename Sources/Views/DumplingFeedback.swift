import SwiftUI

enum DumplingMood: Equatable {
    case working, success, failure, paused, partial

    static func outcome(succeeded: Int, failed: Int, paused: Bool = false) -> Self {
        if paused { return .paused }
        if failed > 0 { return succeeded > 0 ? .partial : .failure }
        return .success
    }

    var extractionLine: String {
        switch self {
        case .working: return "努力抓取"
        case .success: return "成功了"
        case .failure: return "提取失败了绝对不是我的错"
        case .paused: return "先歇一下"
        case .partial: return "有几条没抓到"
        }
    }
}

/// A tiny rice dumpling, drawn in a 100-point local coordinate system.
struct Dumpling: View {
    let mood: DumplingMood
    var size: CGFloat = 64
    var symbol = "photo.fill"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var start = Date()
    @State private var resting = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                 paused: resting || reduceMotion || scenePhase != .active || mood == .paused)) { tick in
            let time = reduceMotion ? 2.0 : max(0, tick.date.timeIntervalSince(start))
            Canvas { context, _ in
                context.scaleBy(x: size / 100, y: size / 100)
                draw(in: context, time: time)
            }
        }
        .frame(width: size, height: size)
        .task(id: mood) {
            start = Date()
            resting = false
            guard mood != .working && !reduceMotion else { return }
            do { try await Task.sleep(nanoseconds: 1_100_000_000) } catch { return }
            resting = true
        }
        .accessibilityHidden(true)
    }

    private func draw(in original: GraphicsContext, time: Double) {
        var ctx = original
        let ink = Color(red: 0.09, green: 0.14, blue: 0.22)
        let blue = Obsidian.ice
        let wave = reduceMotion ? 0 : CGFloat(sin(time * 5.6))
        let grab = mood == .working ? (1 + wave) / 2 : 0
        let bounce = mood == .success && time < 0.8
            ? CGFloat(abs(sin(time * 8)) * exp(-time * 3) * 25) : 0
        let shrug = mood == .failure || mood == .partial
        let tilt = shrug && time < 0.8 ? sin(time * 14) * 0.085 : 0
        ctx.fill(Path(ellipseIn: CGRect(x: 21, y: 84, width: 58, height: 7)), with: .color(.black.opacity(0.26)))
        ctx.translateBy(x: 50, y: 86 - bounce - grab * 4)
        ctx.rotate(by: .radians(tilt))
        ctx.scaleBy(x: 1 - 0.045 * grab, y: 1 + 0.06 * grab)
        ctx.translateBy(x: -50, y: -86)

        let body = Path { p in
            p.move(to: CGPoint(x: 50, y: 19))
            p.addCurve(to: CGPoint(x: 88, y: 63), control1: CGPoint(x: 77, y: 19), control2: CGPoint(x: 88, y: 44))
            p.addCurve(to: CGPoint(x: 50, y: 87), control1: CGPoint(x: 88, y: 82), control2: CGPoint(x: 72, y: 87))
            p.addCurve(to: CGPoint(x: 12, y: 63), control1: CGPoint(x: 28, y: 87), control2: CGPoint(x: 12, y: 82))
            p.addCurve(to: CGPoint(x: 50, y: 19), control1: CGPoint(x: 12, y: 44), control2: CGPoint(x: 23, y: 19))
        }
        ctx.fill(body, with: .linearGradient(Gradient(colors: [.white, Color(red: 0.91, green: 0.96, blue: 1), blue]),
                                            startPoint: CGPoint(x: 42, y: 25), endPoint: CGPoint(x: 60, y: 93)))
        let stroke = StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round)
        for sign: CGFloat in [-1, 1] {
            let x = 50 + sign * 14
            let eye = Path { p in
                p.move(to: CGPoint(x: x - 4, y: 48))
                p.addQuadCurve(to: CGPoint(x: x + 4, y: 48),
                               control: CGPoint(x: x, y: mood == .success ? 39 : 48))
            }
            if mood == .success || mood == .paused || (!reduceMotion && time.truncatingRemainder(dividingBy: 3.2) > 3.04) {
                ctx.stroke(eye, with: .color(ink), style: stroke)
            } else {
                ctx.fill(Path(ellipseIn: CGRect(x: x - 3, y: 42, width: 6, height: 9)), with: .color(ink))
            }
            if shrug {
                let brow = Path { p in
                    p.move(to: CGPoint(x: x - sign * 4, y: 35))
                    p.addLine(to: CGPoint(x: x + sign * 4, y: 38))
                }
                ctx.stroke(brow, with: .color(ink), style: stroke)
            }
            ctx.fill(Path(ellipseIn: CGRect(x: x + sign * 8 - 6, y: 53, width: 12, height: 6)),
                     with: .color(.pink.opacity(0.35)))
        }
        let mouth = Path { p in
            p.move(to: CGPoint(x: 46, y: 54))
            p.addQuadCurve(to: CGPoint(x: 54, y: 54), control: CGPoint(x: 50, y: shrug ? 49 : 61))
        }
        ctx.stroke(mouth, with: .color(ink), style: stroke)
        if mood == .working || mood == .success {
            let icon = Image(systemName: symbol).renderingMode(.template)
            var stamp = ctx.resolve(icon)
            stamp.shading = .color(ink)
            ctx.draw(stamp, in: CGRect(x: 37, y: 62 + grab * 5, width: 26, height: 20))
        }
        for sign: CGFloat in [-1, 1] {
            let distance: CGFloat = shrug ? 41 : 15 + grab * 14
            let y: CGFloat = shrug ? 50 - abs(wave) * 4 : 65 + grab * 5
            let hand = Path(ellipseIn: CGRect(x: 42 + sign * distance, y: y, width: 16, height: 13))
            ctx.fill(hand, with: .color(.white))
            ctx.stroke(hand, with: .color(blue), lineWidth: 1.5)
        }
        if mood == .success {
            ctx.draw(Text("✦").font(.system(size: 22)).foregroundColor(.yellow), at: CGPoint(x: 84, y: 22))
        } else if shrug {
            ctx.draw(Text("?").font(.system(size: 21, weight: .bold)).foregroundColor(blue), at: CGPoint(x: 86, y: 19))
        }
    }
}

struct PetLine: View {
    let mood: DumplingMood
    let text: String
    var symbol = "photo.fill"

    var body: some View {
        HStack(spacing: 8) {
            Dumpling(mood: mood, size: 44, symbol: symbol)
            Text(text).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct PetCelebration: View {
    var mood: DumplingMood = .success
    var title = "成功了"
    @State private var visible = true

    var body: some View {
        Group {
            if visible {
                PetLine(mood: mood, text: title)
                    .padding(.horizontal, 16).padding(.vertical, 4)
                    .background(Obsidian.panel, in: Capsule())
                    .overlay(Capsule().strokeBorder(Obsidian.ice.opacity(0.3)))
                    .shadow(color: .black.opacity(0.3), radius: 8)
                    .padding(.top, 8)
                    .allowsHitTesting(false)
                    .task {
                        do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
                        withAnimation(.easeOut(duration: 0.18)) { visible = false }
                    }
            }
        }
    }
}

extension View {
    func petNotice(_ message: Binding<String?>, mood: DumplingMood = .failure, title: String = "提示") -> some View {
        self.modifier(PetNotice(message: message, mood: mood, title: title))
    }
}

private struct PetNotice: ViewModifier {
    @Binding var message: String?
    let mood: DumplingMood
    let title: String

    func body(content: Content) -> some View {
        content
            .disabled(message != nil)
            .accessibilityHidden(message != nil)
            .overlay {
                if let message {
                    ZStack {
                        Color.black.opacity(0.60).ignoresSafeArea()
                        VStack(spacing: 12) {
                            HStack(spacing: 12) {
                                Dumpling(mood: mood, size: 68)
                                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ViewThatFits(in: .vertical) {
                                Text(message).fixedSize(horizontal: false, vertical: true)
                                ScrollView { Text(message) }
                            }
                            .font(.subheadline).foregroundStyle(Obsidian.silver)
                            Button { self.message = nil } label: {
                                Text("确定").font(.headline).frame(minWidth: 100)
                            }
                            .buttonStyle(SubtleProminentCapsuleStyle())
                        }
                        .multilineTextAlignment(.center)
                        .padding(20)
                        .frame(maxWidth: 360)
                        .background(Obsidian.panel, in: RoundedRectangle(cornerRadius: 24))
                        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Obsidian.ice.opacity(0.22)))
                        .padding(16)
                    }
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { self.message = nil }
                    .onAppear {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
    }
}
