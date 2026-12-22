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
