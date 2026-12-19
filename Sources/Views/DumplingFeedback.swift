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

/// Motion is derived from elapsed time, independent of the display refresh rate.
struct DumplingPose {
    var reach: CGFloat = 0
    var lift: CGFloat = 0
    var stretch: CGFloat = 0
    var tilt: Double = 0
    var blink = false
    var phase: CGFloat = 0

    init(_ mood: DumplingMood, elapsed: Double, reduced: Bool = false) {
        guard !reduced else { return }
        let t = max(0, elapsed)
        let cycle = Double.pi * t
        phase = CGFloat(t.truncatingRemainder(dividingBy: 2) / 2)
        switch mood {
        case .working:
            let reachWave = sin(cycle)
            reach = CGFloat(reachWave)
            lift = CGFloat(3 * (1 - cos(cycle * 2)))
            tilt = reachWave * 0.075
            stretch = CGFloat(-0.045 * cos(cycle * 2))
            blink = phase > 0.93 && phase < 0.98
        case .success:
            guard t < 1 else { return }
            lift = CGFloat(abs(sin(cycle * 2)) * exp(-2.2 * t) * 23)
            stretch = CGFloat(-0.08 * cos(cycle * 4) * exp(-2.5 * t))
        case .failure:
            tilt = -0.08 + sin(t * 15) * exp(-3 * t) * 0.22
            stretch = -0.045
        case .partial:
            tilt = 0.09 * (1 - exp(-5 * t))
        case .paused:
            stretch = CGFloat(-0.09 + 0.035 * sin(cycle))
            tilt = -0.06
        }
    }
}

struct Dumpling: View {
    let mood: DumplingMood
    var size: CGFloat = 64
    var symbol = "photo.fill"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var start = Date()
    @State private var resting = false

    var body: some View {
        TimelineView(.animation(minimumInterval: mood == .paused ? 1.0 / 12 : 1.0 / 30,
                                 paused: resting || reduceMotion || scenePhase != .active)) { tick in
            DumplingFrame(mood: mood, size: size, symbol: symbol,
                          pose: DumplingPose(mood, elapsed: tick.date.timeIntervalSince(start), reduced: reduceMotion))
        }
        .task(id: mood) {
            start = Date()
            resting = false
            guard mood != .working else { return }
            let delay: UInt64 = mood == .paused ? 4_000_000_000 : 1_150_000_000
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            resting = true
        }
        .accessibilityHidden(true)
    }
}

struct DumplingFrame: View {
    let mood: DumplingMood
    let size: CGFloat
    let symbol: String
    let pose: DumplingPose

    var body: some View {
        Canvas { context, _ in
            context.scaleBy(x: size / 100, y: size / 100)
            draw(in: context)
        }
        .frame(width: size, height: size)
    }

    private func draw(in original: GraphicsContext) {
        var ctx = original
        let ink = Color(red: 0.09, green: 0.14, blue: 0.22)
        let blue = MediaTheme.mint
        let shrug = mood == .failure
        let worried = shrug || mood == .partial
        let reach = pose.reach
        let shadowInset = pose.lift * 0.5
        ctx.fill(Path(ellipseIn: CGRect(x: 21 + shadowInset, y: 84, width: 58 - 2 * shadowInset, height: 7)),
                 with: .color(.black.opacity(0.26)))
        ctx.translateBy(x: 50 + reach * 3, y: 86 - pose.lift)
        ctx.rotate(by: .radians(pose.tilt))
        ctx.scaleBy(x: 1 - pose.stretch * 0.6, y: 1 + pose.stretch)
        ctx.translateBy(x: -50, y: -86)

        let body = Path { p in
            p.move(to: CGPoint(x: 50, y: 19))
            p.addCurve(to: CGPoint(x: 88, y: 63), control1: CGPoint(x: 77, y: 19), control2: CGPoint(x: 88, y: 44))
            p.addCurve(to: CGPoint(x: 50, y: 87), control1: CGPoint(x: 88, y: 82), control2: CGPoint(x: 72, y: 87))
            p.addCurve(to: CGPoint(x: 12, y: 63), control1: CGPoint(x: 28, y: 87), control2: CGPoint(x: 12, y: 82))
            p.addCurve(to: CGPoint(x: 50, y: 19), control1: CGPoint(x: 12, y: 44), control2: CGPoint(x: 23, y: 19))
        }
        ctx.fill(body, with: .linearGradient(Gradient(colors: [.white, Color(rgb: 0xE6FAF7), blue]),
                                            startPoint: CGPoint(x: 42, y: 25), endPoint: CGPoint(x: 60, y: 93)))
        let stroke = StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round)
        for sign: CGFloat in [-1, 1] {
            let x = 50 + sign * 14 + reach * 4
            let eye = Path { p in
                p.move(to: CGPoint(x: x - 4, y: 48))
                p.addQuadCurve(to: CGPoint(x: x + 4, y: 48),
                               control: CGPoint(x: x, y: mood == .success ? 39 : 48))
            }
            if mood == .success || mood == .paused || pose.blink {
                ctx.stroke(eye, with: .color(ink), style: stroke)
            } else {
                ctx.fill(Path(ellipseIn: CGRect(x: x - 3, y: 42, width: 6, height: 9)), with: .color(ink))
            }
            if worried {
                let brow = Path { p in
                    p.move(to: CGPoint(x: x - sign * 4, y: 35))
                    p.addLine(to: CGPoint(x: x + sign * 4, y: 38))
                }
                ctx.stroke(brow, with: .color(ink), style: stroke)
            }
            if mood == .working || worried {
                if !pose.blink {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 1.8, y: 43, width: 2.4, height: 2.4)), with: .color(.white))
                }
            }
            ctx.fill(Path(ellipseIn: CGRect(x: x + sign * 8 - 6, y: 53, width: 12, height: 6)),
                     with: .color(.pink.opacity(mood == .success ? 0.58 : 0.34)))
        }
        let mouth = Path { p in
            p.move(to: CGPoint(x: 46, y: 54))
            p.addQuadCurve(to: CGPoint(x: 54, y: 54), control: CGPoint(x: 50, y: shrug ? 49 : 61))
        }
        ctx.stroke(mouth, with: .color(ink), style: stroke)
        let cardX = 50 + reach * 19
        let cardY = 72 - abs(reach) * 5
        if mood == .working || mood == .success || mood == .partial {
            var card = ctx
            card.translateBy(x: cardX, y: cardY)
            card.rotate(by: .radians(Double(reach) * 0.18))
            let shape = Path(roundedRect: CGRect(x: -14, y: -10, width: 28, height: 21), cornerRadius: 4)
            card.fill(shape, with: .color(ink))
            var stamp = card.resolve(Image(systemName: symbol).renderingMode(.template))
            stamp.shading = .color(blue)
            card.draw(stamp, in: CGRect(x: -10, y: -7, width: 20, height: 15))
        }
        for sign: CGFloat in [-1, 1] {
            let raised = shrug || (mood == .partial && sign > 0)
            let x = raised ? 50 + sign * 39 : 50 + sign * 15 + reach * 14
            let y: CGFloat = raised ? 54 : 74 - abs(reach) * 5
            let hand = Path(ellipseIn: CGRect(x: x - 7, y: y - 6, width: 14, height: 12))
            ctx.fill(hand, with: .color(.white))
            ctx.stroke(hand, with: .color(blue), lineWidth: 1.5)
        }
        if mood == .success {
            for sign: CGFloat in [-1, 1] {
                let point = CGPoint(x: 50 + sign * 35, y: sign > 0 ? 26 : 36)
                ctx.draw(Text("✦").font(.system(size: sign > 0 ? 21 : 14)).foregroundColor(.yellow), at: point)
            }
        } else if shrug {
            ctx.fill(Path(ellipseIn: CGRect(x: 66, y: 50 + min(7, pose.phase * 14), width: 4, height: 7)),
                     with: .color(.blue.opacity(0.66)))
        } else if mood == .partial {
            ctx.draw(Text("?").font(.system(size: 21, weight: .bold)).foregroundColor(blue), at: CGPoint(x: 82, y: 20))
        } else if mood == .paused {
            ctx.draw(Text("z").font(.system(size: 13, weight: .bold)).foregroundColor(blue), at: CGPoint(x: 74, y: 23))
            ctx.draw(Text("Z").font(.system(size: 17, weight: .bold)).foregroundColor(blue),
                     at: CGPoint(x: 87, y: 17 - pose.phase * 5))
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var visible = false

    var body: some View {
        Group {
            if visible {
                PetLine(mood: mood, text: title)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(.ultraThinMaterial)
                            .overlay(Capsule().fill(MediaTheme.surfaceElevated.opacity(0.84)))
                    )
                    .overlay(Capsule().strokeBorder(MediaTheme.border, lineWidth: 0.85))
                    .shadow(
                        color: .black.opacity(scheme == .dark ? 0.36 : 0.12),
                        radius: 12,
                        y: 4
                    )
                    .padding(.top, 8)
                    .allowsHitTesting(false)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.95)).combined(with: .move(edge: .top))
                    )
            }
        }
        .task {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                visible = true
            }
            do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                visible = false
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .disabled(message != nil)
            .accessibilityHidden(message != nil)
            .overlay {
                if let message {
                    ZStack {
                        Color.black.opacity(scheme == .dark ? 0.56 : 0.42).ignoresSafeArea()
                        VStack(spacing: 14) {
                            HStack(spacing: 12) {
                                Dumpling(mood: mood, size: 64)
                                Text(title)
                                    .font(.headline)
                                    .foregroundStyle(MediaTheme.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ViewThatFits(in: .vertical) {
                                Text(message).fixedSize(horizontal: false, vertical: true)
                                ScrollView { Text(message) }
                            }
                            .font(.subheadline)
                            .foregroundStyle(MediaTheme.muted)
                            Button { self.message = nil } label: {
                                Text("确定")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(MediaActionStyle())
                        }
                        .multilineTextAlignment(.center)
                        .padding(20)
                        .frame(maxWidth: 344)
                        .mediaSurface(cornerRadius: MediaRadius.xl, elevated: true)
                        .padding(16)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.95)))
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: message)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { self.message = nil }
                    .onAppear {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
    }
}
