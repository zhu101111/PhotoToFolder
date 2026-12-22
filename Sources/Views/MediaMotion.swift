import SwiftUI

/// A short reaction on entry. Only active jobs repeat, and only in the foreground.
enum MediaMotion: CaseIterable {
    case export, library, copy, download, browser, recent, photos
    case player, duplicates, dates, converter, live, split, gif, history, diagnostics, scramble

    var color: Color {
        switch self {
        case .export, .copy, .browser, .history: return MediaTheme.teal
        case .library, .photos, .player, .split: return MediaTheme.blue
        case .duplicates, .download, .converter, .diagnostics, .scramble: return MediaTheme.violet
        case .recent, .dates, .live, .gif: return MediaTheme.orange
        }
    }

    static func phase(elapsed: Double, repeating: Bool, reduced: Bool) -> Double {
        if reduced { return 1 }
        let turns = max(0, elapsed) / 1.6
        return repeating ? turns.truncatingRemainder(dividingBy: 1) : min(turns, 1)
    }
}

struct MotionIcon: View {
    let kind: MediaMotion
    var size: CGFloat = 56
    var running = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene
    @State private var start = Date()
    @State private var resting = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: resting || reduced || scene != .active)) { tick in
            let phase = MediaMotion.phase(elapsed: tick.date.timeIntervalSince(start),
                                          repeating: running, reduced: reduced || resting)
            MotionFrame(kind: kind, phase: phase, size: size)
        }
        .task(id: running) {
            start = Date()
            resting = false
            guard !running else { return }
            do { try await Task.sleep(nanoseconds: 1_650_000_000) } catch { return }
            resting = true
        }
        .id(kind)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// All artwork uses a 120-point canvas, including the simulator contact sheet.
struct MotionFrame: View {
    let kind: MediaMotion
    let phase: Double
    let size: CGFloat
    private var angularWave: Double { sin(phase * .pi) }
    private var wave: CGFloat { CGFloat(angularWave) }
    private var turn: Double { phase * phase * (3 - 2 * phase) }

    var body: some View {
        ZStack {
            switch kind {
            case .export, .library, .copy: folder
            case .download: plane
            case .photos: photos
            case .player: player
            case .duplicates: duplicates
            case .dates, .recent, .history: clock
            case .converter, .split, .gif: film
            case .live: live
            case .browser, .diagnostics: instrument
            case .scramble: mosaic
            }
        }
        .frame(width: 120, height: 120)
        .scaleEffect(size / 120)
        .frame(width: size, height: size)
    }

    private var mosaic: some View {
        let order = [5, 0, 7, 8, 3, 1, 4, 2, 6]
        let colors: [UInt32] = [0x443DAB, 0x7562E2, 0xAC97FF, 0x2060AB, 0x18B9BC,
                                0x77E6DA, 0x0B7772, 0x2BBD99, 0xFFAA56]
        return ZStack {
            ForEach(0..<9, id: \.self) { index in
                let target = order[index]
                let x = CGFloat(index % 3 - 1) + CGFloat(target % 3 - index % 3) * wave
                let y = CGFloat(index / 3 - 1) + CGFloat(target / 3 - index / 3) * wave
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color(rgb: colors[index]).gradient)
                    .frame(width: 29, height: 29)
                    .rotationEffect(.degrees(90 * angularWave))
                    .offset(x: x * 33, y: y * 33)
            }
        }
        .rotationEffect(.degrees(-6 + 6 * angularWave))
    }

    private var folder: some View {
        let opening = kind == .library
        let lift = wave * (opening ? -23 : 24)
        let back = opening ? Color(rgb: 0x3570D2) : Color(rgb: 0x007D74)
        let front = opening ? Color(rgb: 0x79D8FF) : Color(rgb: 0x58E7C4)
        return ZStack {
            RoundedRectangle(cornerRadius: 10).fill(back).frame(width: 46, height: 27).offset(x: -23, y: -18)
            RoundedRectangle(cornerRadius: 12).fill(back).frame(width: 100, height: 67).offset(y: 13)
            if kind == .copy {
                Image(systemName: "doc.fill").font(.system(size: 60)).foregroundStyle(.white)
                    .rotationEffect(.degrees(-14)).offset(x: -15, y: -13)
                Image(systemName: "doc.text.fill").font(.system(size: 60)).foregroundStyle(front)
                    .rotationEffect(.degrees(12)).offset(x: 13 + 12 * wave, y: -15 - 12 * wave)
            } else {
                Postcard(warm: true).rotationEffect(.degrees(-13 + 7 * angularWave))
                    .offset(x: -11, y: (opening ? -1 : -20) + lift * 0.65)
                Postcard().rotationEffect(.degrees(10 - 8 * angularWave))
                    .offset(x: 11, y: (opening ? -8 : -24) + lift)
            }
            RoundedRectangle(cornerRadius: 12)
                .fill(LinearGradient(colors: [front, back], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.38), lineWidth: 1.4))
                .overlay(Image(systemName: opening ? "arrow.up" : kind == .copy ? "doc.on.doc.fill" : "arrow.down")
                    .font(.system(size: 19, weight: .heavy)).foregroundStyle(.white))
                .frame(width: 105, height: 48)
                .rotation3DEffect(.degrees(-18 - 24 * angularWave), axis: (x: 1, y: 0, z: 0), anchor: .bottom)
                .offset(y: 24)
        }
        .shadow(color: back.opacity(0.17), radius: 4, y: 5)
    }

    private var photos: some View {
        ZStack {
            Postcard(warm: true).rotationEffect(.degrees(-13 - 12 * angularWave))
                .offset(x: -11 - 6 * wave, y: -9)
            Postcard().rotationEffect(.degrees(9 + 8 * angularWave))
                .offset(x: 10 + 6 * wave, y: 9 - 8 * wave)
        }
    }

    private var plane: some View {
        ZStack {
            Image(systemName: "tray.fill").font(.system(size: 63, weight: .medium))
                .foregroundStyle(Color(rgb: 0x7862D9).gradient)
                .offset(y: 24 + 5 * wave)
            Image(systemName: "paperplane.fill").font(.system(size: 56))
                .foregroundStyle(LinearGradient(colors: [Color(rgb: 0x73CFFF), Color(rgb: 0x6550DC)],
                                                 startPoint: .top, endPoint: .bottom))
                .rotationEffect(.degrees(160 * angularWave))
                .scaleEffect(1 - 0.42 * wave)
                .offset(x: 7 - 10 * wave, y: -24 + 42 * wave)
        }
    }

    private var player: some View {
        ZStack {
            Postcard().scaleEffect(1.24).rotationEffect(.degrees(-8 + 6 * angularWave)).offset(y: -5)
            Image(systemName: "play.fill").font(.system(size: 22)).foregroundStyle(.white)
                .frame(width: 52, height: 52).background(Color(rgb: 0x1669CA).gradient, in: Circle())
                .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                .scaleEffect(1 + 0.15 * wave).offset(x: 25, y: 18)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(0..<5) { i in
                    let pulse = CGFloat(abs(sin(phase * 11 + Double(i))))
                    Capsule().fill(.white).frame(width: 4, height: 7 + wave * pulse * 18)
                }
            }.frame(height: 28, alignment: .bottom).offset(x: -20, y: 1)
        }
    }

    private var duplicates: some View {
        ZStack {
            Postcard().rotationEffect(.degrees(-9 + angularWave * 9)).offset(x: -13 + 12 * wave, y: -12 + 12 * wave)
            Postcard().rotationEffect(.degrees(6 - angularWave * 6)).offset(x: 12 - 12 * wave, y: 10 - 10 * wave)
            Image(systemName: "magnifyingglass").font(.system(size: 49, weight: .bold))
                .foregroundStyle(kind.color).shadow(color: .white, radius: 1)
                .offset(x: 27 - 48 * wave, y: 22 - 26 * wave)
        }
    }

    private var clock: some View {
        ZStack {
            if kind == .dates {
                RoundedRectangle(cornerRadius: 15).fill(.white).frame(width: 86, height: 79)
                    .shadow(color: .black.opacity(0.13), radius: 5, y: 4)
                    .overlay(alignment: .top) {
                        CalendarBinding()
                    }
                Text("12").font(.system(size: 36, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color(rgb: 0x193943)).offset(y: 9)
            }
            ZStack {
                Circle().fill(.white)
                Circle().strokeBorder(kind.color, lineWidth: 8)
                Capsule().fill(Color(rgb: 0x1B3943)).frame(width: 7, height: 30)
                    .offset(y: -13).rotationEffect(.degrees((kind == .recent ? 360 : -360) * turn))
                Capsule().fill(Color(rgb: 0x1B3943)).frame(width: 7, height: 23)
                    .offset(y: -9).rotationEffect(.degrees(120 - 60 * angularWave))
            }.frame(width: 84, height: 84)
                .scaleEffect(kind == .dates ? 0.62 : 1).offset(x: kind == .dates ? 25 : 0, y: kind == .dates ? 24 : 0)
            if kind == .history {
                Image(systemName: "arrow.uturn.backward.circle.fill").font(.system(size: 46))
                    .symbolRenderingMode(.palette).foregroundStyle(.white, kind.color).offset(x: -26 - 6 * wave, y: 24)
            }
        }
    }

    private var film: some View {
        ZStack {
            if kind == .split {
                Postcard().rotationEffect(.degrees(-12)).offset(x: -12 - 4 * wave, y: -14 - 8 * wave)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(kind.color.gradient)
                VStack(spacing: 36) {
                    ForEach(0..<2) { _ in
                        HStack(spacing: 7) {
                            ForEach(0..<6) { _ in
                                RoundedRectangle(cornerRadius: 2).fill(.white.opacity(0.85)).frame(width: 9, height: 8)
                            }
                        }.offset(x: CGFloat(5 * sin(phase * .pi * 4)))
                    }
                }
                if kind == .gif {
                    Text("GIF").font(.system(size: 24, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white).scaleEffect(1 + 0.2 * wave)
                } else {
                    Image(systemName: kind == .split ? "play.fill" : "arrow.triangle.2.circlepath")
                        .font(.system(size: 28, weight: .bold)).foregroundStyle(.white)
                        .rotationEffect(.degrees(kind == .split ? 0 : 360 * turn))
                }
            }
            .frame(width: 100, height: 72)
            .scaleEffect(kind == .split ? 0.78 : 1)
            .offset(x: kind == .split ? 14 : 0, y: kind == .split ? 16 + wave * 8 : 0)
        }
    }

    private var live: some View {
        ZStack {
            ForEach(0..<3) { i in
                Circle().stroke(kind.color.opacity(1 - Double(i) * 0.21), lineWidth: 5)
                    .frame(width: 41 + CGFloat(i) * 21, height: 41 + CGFloat(i) * 21)
                    .scaleEffect(1 + 0.12 * CGFloat(sin(phase * .pi * 4 - Double(i))) * wave)
            }
            Circle().fill(kind.color.gradient).frame(width: 24, height: 24)
            Circle().stroke(kind.color, style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [1, 10]))
                .frame(width: 100, height: 100).rotationEffect(.degrees(90 * turn))
        }
    }

    private var instrument: some View {
        Image(systemName: kind == .browser ? "safari.fill" : "waveform.path.ecg.rectangle.fill")
            .resizable().scaledToFit().frame(width: 94, height: 94)
            .foregroundStyle(kind.color.gradient)
            .rotationEffect(.degrees(kind == .browser ? -50 * angularWave : 0))
            .scaleEffect(x: 1, y: kind == .browser ? 1 : 1 + wave * 0.13 * CGFloat(sin(phase * .pi * 8)))
    }
}

private struct CalendarBinding: View {
    var body: some View {
        Capsule().fill(Color(rgb: 0xF47B4D)).frame(width: 86, height: 18)
            .overlay {
                HStack(spacing: 40) {
                    ForEach(0..<2) { _ in
                        Capsule().fill(Color(rgb: 0x23444B)).frame(width: 7, height: 20)
                    }
                }.offset(y: -8)
            }
    }
}

/// The mountain print echoes the photo on the app icon.
struct Postcard: View {
    var warm = false
    var body: some View {
        ZStack {
            LinearGradient(colors: warm ? [Color(rgb: 0xFFA176), Color(rgb: 0xFFE2AB)] :
                            [Color(rgb: 0x62DBEA), Color(rgb: 0xBEF5DA)], startPoint: .top, endPoint: .bottom)
            Circle().fill(Color(rgb: 0xFFF6D8)).frame(width: 15).offset(x: -17, y: -10)
            RoundedRectangle(cornerRadius: 7).fill(Color(rgb: warm ? 0xE57255 : 0x19B19E))
                .frame(width: 45, height: 45).rotationEffect(.degrees(45)).offset(x: -18, y: 30)
            RoundedRectangle(cornerRadius: 7).fill(Color(rgb: warm ? 0xA64A54 : 0x066D78))
                .frame(width: 54, height: 54).rotationEffect(.degrees(45)).offset(x: 19, y: 26)
        }
        .frame(width: 72, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .padding(5).padding(.bottom, 4)
        .background(.white, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: Color(rgb: 0x103943).opacity(0.18), radius: 4, y: 4)
    }
}
