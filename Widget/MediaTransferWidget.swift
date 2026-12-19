import ActivityKit
import SwiftUI
import WidgetKit

private let mintInk = Color(red: 0.37, green: 0.96, blue: 0.79)

private struct TransferRing: View {
    let percent: Int
    var body: some View {
        ZStack {
            Circle().stroke(mintInk.opacity(0.24), lineWidth: 2.5)
            Circle().trim(from: 0, to: CGFloat(percent) / 100)
                .stroke(mintInk, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }.padding(2).accessibilityLabel("进度 \(percent)%")
    }
}

private struct ProgressTrack: View {
    let value: TransferSnapshot
    var body: some View {
        VStack(spacing: 9) {
            GeometryReader { proxy in
                Capsule().fill(Color.white.opacity(0.14))
                    .overlay(alignment: .leading) {
                        Capsule().fill(LinearGradient(colors: [.teal, mintInk], startPoint: .leading, endPoint: .trailing))
                            .frame(width: proxy.size.width * CGFloat(value.percent) / 100)
                    }
            }.frame(height: 6)
            HStack {
                Text(value.count)
                Spacer()
                Text(value.detail)
            }.font(.caption.weight(.medium).monospacedDigit()).foregroundStyle(.white.opacity(0.84))
        }
    }
}

@main
struct MediaTransferWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TransferActivity.self) { context in
            VStack(spacing: 14) {
                HStack(spacing: 11) {
                    Image(systemName: context.attributes.kind.symbol)
                        .font(.title3).foregroundStyle(mintInk)
                        .frame(width: 42, height: 42)
                        .background(mintInk.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(mintInk.opacity(0.24), lineWidth: 0.75))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("媒体魔盒").font(.caption).foregroundStyle(mintInk)
                        Text(context.attributes.kind.title).font(.headline)
                    }
                    Spacer()
                    Text("\(context.state.percent)%").font(.title.bold().monospacedDigit())
                }
                ProgressTrack(value: context.state)
            }
            .padding(18)
            .foregroundStyle(.white)
            .activityBackgroundTint(Color(red: 0.055, green: 0.075, blue: 0.09))
            .activitySystemActionForegroundColor(.white)
            .widgetURL(URL(string: "phototofolder://transfer/\(context.attributes.kind.tab)"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.kind.title, systemImage: context.attributes.kind.symbol)
                        .font(.headline).foregroundStyle(mintInk).padding(.leading, 5)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.percent)%").font(.title3.bold().monospacedDigit()).padding(.trailing, 5)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ProgressTrack(value: context.state).padding(.horizontal, 9).padding(.top, 6)
                }
            } compactLeading: {
                Image(systemName: context.attributes.kind.symbol).foregroundStyle(mintInk)
            } compactTrailing: {
                Text("\(context.state.percent)%").font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(mintInk).minimumScaleFactor(0.75)
            } minimal: {
                TransferRing(percent: context.state.percent)
            }
            .keylineTint(mintInk)
            .widgetURL(URL(string: "phototofolder://transfer/\(context.attributes.kind.tab)"))
        }
    }
}
