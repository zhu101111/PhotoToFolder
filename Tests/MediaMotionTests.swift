import SwiftUI
import UIKit
import XCTest
@testable import PhotoToFolder

final class MediaMotionTests: XCTestCase {
    func testMotionRestAndReducedMotion() {
        XCTAssertEqual(MediaMotion.phase(elapsed: -1, repeating: false, reduced: false), 0)
        XCTAssertEqual(MediaMotion.phase(elapsed: 1.8, repeating: false, reduced: false), 1)
        XCTAssertEqual(MediaMotion.phase(elapsed: 2, repeating: true, reduced: false), 0.25, accuracy: 0.001)
        XCTAssertEqual(MediaMotion.phase(elapsed: 0.4, repeating: true, reduced: true), 1)
        XCTAssertEqual(Set(ToolboxItem.allCases.map(\.motion)).count, ToolboxItem.allCases.count)
    }

    func testToolboxKeepsEveryDestinationWhenPinnedOrReflowed() {
        for item in ToolboxItem.allCases {
            let items = ToolboxItem.ordered(item.pinned(in: ToolboxItem.allCases))
            for columns in 1...3 {
                let rows = ToolboxItem.rows(afterFirst: items, columns: columns)
                XCTAssertEqual([item] + rows.flatMap { $0 }, items)
                XCTAssertTrue(rows.allSatisfy { (1...columns).contains($0.count) })
                XCTAssertTrue(rows.dropLast().allSatisfy { $0.count == columns })
            }
        }
        XCTAssertTrue(ToolboxItem.rows(afterFirst: [], columns: 2).isEmpty)
        XCTAssertTrue(ToolboxItem.rows(afterFirst: [.player], columns: 2).isEmpty)
    }

    @MainActor
    func testTransferMeterBoundsAndInvalidSamples() {
        XCTAssertEqual(TransferMeter.progress(-1), 0)
        XCTAssertEqual(TransferMeter.progress(.nan), 0)
        XCTAssertEqual(TransferMeter.progress(.infinity), 0)
        XCTAssertEqual(TransferMeter.progress(0.37), 0.37)
        XCTAssertEqual(TransferMeter.progress(1.01), 1)
    }

    @MainActor
    func testNavigationAndActionContrastInBothAppearances() {
        func luminance(_ color: Color, _ traits: UITraitCollection) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            let resolved = UIColor(color).resolvedColor(with: traits)
            XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: nil))
            func linear(_ component: CGFloat) -> Double {
                let x = Double(component)
                return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        let pairs: [(Color, Color)] = [
            (MediaTheme.night, MediaTheme.highlight), (.white, MediaTheme.action),
            (.white, MediaTheme.destructiveFill), (MediaTheme.muted, MediaTheme.canvas),
            (MediaTheme.teal, MediaTheme.surfaceElevated), (MediaTheme.destructive, MediaTheme.surface)
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            for (foreground, background) in pairs {
                let a = luminance(foreground, traits), b = luminance(background, traits)
                XCTAssertGreaterThanOrEqual((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5)
            }
        }
    }

    /// Capture real SwiftUI controls even on runners without standalone UI launch support.
    @MainActor
    func testAdaptiveControlsRender() throws {
        for (name, width, scheme, size) in [
            ("compact", CGFloat(320), ColorScheme.light, DynamicTypeSize.large),
            ("dark", 393, .dark, .large),
            ("largeText", 375, .light, .accessibility1),
            ("wide", 640, .light, .large)
        ] {
            let panel = VStack(spacing: 14) {
                MediaBanner(kind: .export, title: "导出到文件夹", detail: "本机、iCloud 云盘或 U 盘", action: "选择保存位置")
                MediaModePicker(title: "导入目标", options: ImportDestinationMode.allCases,
                                selection: .constant(.photoLibrary), name: \.displayName,
                                symbol: { $0 == .photoLibrary ? "photo.on.rectangle" : "folder" })
                TransferMeter(kind: .library, fraction: 0.65, completed: 65, total: 100)
                if !size.isAccessibilitySize { MediaTabStrip(selection: .constant(0)) }
            }
            .padding(16)
            .frame(width: width)
            .background(MediaTheme.canvas)
            .environment(\.colorScheme, scheme)
            .environment(\.dynamicTypeSize, size)
            .transaction { $0.disablesAnimations = true }
            let renderer = ImageRenderer(content: panel)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size.width, width, accuracy: 1)
            XCTAssertGreaterThan(image.size.height, 200)
            let shot = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
            shot.name = "Controls-\(name)"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    func testThemeSurfaceLayeringAndRadiusScale() {
        let lightTraits = UITraitCollection(userInterfaceStyle: .light)
        let darkTraits = UITraitCollection(userInterfaceStyle: .dark)

        let lightCanvas = UIColor(MediaTheme.canvas).resolvedColor(with: lightTraits)
        let lightSurface = UIColor(MediaTheme.surface).resolvedColor(with: lightTraits)
        let darkCanvas = UIColor(MediaTheme.canvas).resolvedColor(with: darkTraits)
        let darkSurface = UIColor(MediaTheme.surface).resolvedColor(with: darkTraits)
        let darkElevated = UIColor(MediaTheme.surfaceElevated).resolvedColor(with: darkTraits)

        XCTAssertNotEqual(lightCanvas, lightSurface)
        XCTAssertNotEqual(darkCanvas, darkSurface)
        XCTAssertNotEqual(darkSurface, darkElevated)
        XCTAssertNotEqual(lightCanvas, darkCanvas)

        var darkBorderAlpha: CGFloat = 0
        UIColor(MediaTheme.border).resolvedColor(with: darkTraits)
            .getRed(nil, green: nil, blue: nil, alpha: &darkBorderAlpha)
        XCTAssertGreaterThan(darkBorderAlpha, 0.05)
        XCTAssertLessThan(darkBorderAlpha, 0.25)

        XCTAssertLessThan(MediaRadius.sm, MediaRadius.md)
        XCTAssertLessThan(MediaRadius.md, MediaRadius.lg)
        XCTAssertLessThan(MediaRadius.lg, MediaRadius.xl)
    }

    @MainActor
    func testEveryIconMoves() throws {
        for kind in MediaMotion.allCases {
            let initial = ImageRenderer(content: MotionFrame(kind: kind, phase: 0, size: 88))
            let middle = ImageRenderer(content: MotionFrame(kind: kind, phase: 0.36, size: 88))
            let a = try XCTUnwrap(initial.uiImage?.pngData())
            let b = try XCTUnwrap(middle.uiImage?.pngData())
            XCTAssertTrue(a != b, "\(kind) has identical frames")
        }
    }

    @MainActor
    func testFeaturePreview() throws {
        let names = ["相册导出", "文件夹导入", "文件夹复制", "链接下载",
                     "网页提取", "最近保存", "图库挑选", "本地播放器",
                     "重复清理", "修正时间", "视频转格式", "制作实况",
                     "实况拆分", "制作 GIF", "导入记录", "运行诊断", "图片混淆"]
        let kinds = MediaMotion.allCases
        XCTAssertEqual(names.count, kinds.count)
        for frame in 0..<32 {
            let page = VStack(spacing: 10) {
                ForEach(0..<((kinds.count + 3) / 4), id: \.self) { row in
                    HStack(spacing: 10) {
                        ForEach(0..<4) { column in
                            let index = row * 4 + column
                            if index < kinds.count {
                                VStack(spacing: 6) {
                                    MotionFrame(kind: kinds[index], phase: Double(frame) / 32, size: 86)
                                    Text(names[index]).font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(MediaTheme.ink)
                                }
                                .frame(width: 138, height: 138)
                                .background(.white, in: RoundedRectangle(cornerRadius: 18))
                            }
                        }
                    }
                }
            }.padding(14).background(MediaTheme.canvas).environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: page)
            renderer.scale = 1
            let png = try XCTUnwrap(renderer.uiImage?.pngData())
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = String(format: "MediaFrame%02d", frame)
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
