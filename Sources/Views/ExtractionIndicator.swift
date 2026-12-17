import SwiftUI

struct ExtractionProgress: Identifiable, Equatable {
    let id = UUID()
    let started = Date()
    let total: Int
    var current = 1

    var title: String {
        total > 1 ? "正在提取第 \(current) / \(total) 条" : "正在提取图片和视频"
    }

    mutating func advance(to index: Int) {
        current = min(total, max(current, index))
    }

    func detail(at date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(started)))
        if seconds < 3 { return "提取完成后将自动打开预览" }
        if seconds < 10 { return "已等待 \(seconds) 秒 · 正在读取作品内容" }
        return "已等待 \(seconds) 秒 · 多图作品可能需要更长时间"
    }
}

struct ExtractionIndicator: View {
    let title: String
    let detail: String
    var cancel: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = size.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            if reduceMotion {
                ProgressView().tint(Obsidian.ice).frame(width: 46, height: 46)
            } else {
                ScanGlyph().accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(Obsidian.silver)
                Text(detail).font(.footnote).foregroundStyle(Obsidian.muted)
            }
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            if let cancel {
                Button("取消", action: cancel)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Obsidian.ice)
                    .frame(minWidth: 44, minHeight: 44)
                    .buttonStyle(SubtlePressButtonStyle())
                    .accessibilityLabel("取消提取")
            }
        }
        .padding(14)
        .background(LinearGradient(colors: [Color(red: 0.09, green: 0.19, blue: 0.30), Obsidian.panel],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .strokeBorder(Obsidian.ice.opacity(0.32), lineWidth: 0.8))
        .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
        .frame(maxWidth: 480)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

private struct ScanGlyph: View {
    @State private var scanning = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(Obsidian.ice.opacity(0.21))
                .frame(width: 34, height: 29)
                .rotationEffect(.degrees(-12)).offset(x: -4, y: -4)
            Image(systemName: "photo")
                .font(.system(size: 31, weight: .medium))
                .foregroundStyle(Obsidian.ice)
                .background(Obsidian.panel, in: RoundedRectangle(cornerRadius: 6))
            Capsule()
                .fill(LinearGradient(colors: [.clear, Obsidian.ice, .white, Obsidian.ice, .clear],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(width: 46, height: 2)
                .shadow(color: Obsidian.ice, radius: 4)
                .offset(y: scanning ? 15 : -15)
                .animation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true), value: scanning)
        }
        .frame(width: 46, height: 46)
        .onAppear { scanning = true }
    }
}

struct ExtractionOverlay: View {
    let progress: ExtractionProgress
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false

    var body: some View {
        ZStack {
            Color.black.opacity(revealed ? 0.48 : 0.001).ignoresSafeArea()
            if revealed {
                TimelineView(.periodic(from: progress.started, by: 1)) { context in
                    ExtractionIndicator(title: progress.title, detail: progress.detail(at: context.date), cancel: cancel)
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.95)))
            }
        }
        .accessibilityAddTraits(.isModal)
        .task {
            do { try await Task.sleep(nanoseconds: 220_000_000) } catch { return }
            withAnimation(.easeOut(duration: 0.16)) { revealed = true }
        }
    }
}
