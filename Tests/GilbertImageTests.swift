import XCTest
@testable import PhotoToFolder

final class GilbertImageTests: XCTestCase {
    func testBrowserPixelOrderInBothDirections() throws {
        // Independent outputs from the original page's curve() and process().
        let cases: [(Int, Int, [UInt32])] = [
            (1, 7, [3,4,5,6,0,1,2]),
            (7, 5, [31,24,23,21,28,29,30,18,17,16,22,15,14,7,25,32,11,10,3,9,8,34,33,12,13,4,2,1,27,26,19,20,5,6,0]),
            (5, 8, [17,10,15,26,21,16,11,20,25,22,33,38,29,24,27,32,39,34,23,28,37,30,35,6,1,36,31,0,5,2,13,18,9,4,7,12,19,14,3,8]),
            (6, 6, [31,32,33,13,12,30,25,26,27,19,18,24,23,29,28,20,2,1,17,35,34,14,8,7,16,15,9,10,11,6,22,21,3,4,5,0]),
            (11, 13, [53,64,63,120,131,130,129,106,105,138,137,54,65,62,119,142,141,140,117,116,127,126,61,50,51,118,97,108,139,128,113,124,125,72,39,40,107,96,109,70,71,102,135,136,83,84,73,86,75,98,69,82,103,114,115,94,95,74,85,76,87,68,81,92,93,104,18,29,4,3,14,25,79,78,67,88,99,7,28,15,16,37,36,80,89,66,77,110,8,17,6,5,26,27,91,90,123,112,111,19,10,21,48,59,38,23,34,134,101,100,20,9,32,47,60,49,22,35,133,122,121,41,30,43,58,45,56,33,24,1,12,132,52,31,42,57,46,55,44,13,2,11,0])
        ]
        for (width, height, expected) in cases {
            let values = (0..<(width * height)).map { UInt32($0) }
            XCTAssertEqual(try GilbertPixels.apply(values, width: width, height: height, direction: .scramble), expected)
            XCTAssertEqual(try GilbertPixels.apply(expected, width: width, height: height, direction: .unscramble), values)
        }
    }

    func testBrowserPNGToOriginalPixels() throws {
        // A landscape PNG containing RGB(i * 7, 230 - i * 5, i * 3) in browser-scrambled order.
        let input = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAcAAAAFCAYAAACJmvbYAAAAnElEQVR4nAGRAG7/ANlLXf+obkj/oXNF/5N9P//EWlT/y1VX/9JQWv8Afow2/3eRM/9wljD/mnhC/2mbLf9ioCr/McMV/wCvaUv/4EZg/02vIf9GtB7/FdcJ/z+5G/84vhj/AO48Zv/nQWP/VKok/1ulJ/8c0gz/DtwG/wfhA/8AvV9R/7ZkTv+Fhzn/jII8/yPND/8qyBL/AOYA/4QfTe8ysvrSAAAAAElFTkSuQmCC"))
        let image = try GilbertImage.read(data: input).applying(.unscramble)
        XCTAssertEqual(image.width, 7)
        XCTAssertEqual(image.height, 5)
        let channels = image.pixels.withUnsafeBytes { Array($0) }
        for i in 0..<35 {
            let pixel: [UInt8] = [UInt8(i * 7), UInt8(230 - i * 5), UInt8(i * 3), 255]
            XCTAssertEqual(Array(channels[(4 * i)..<(4 * i + 4)]), pixel)
        }
    }

    func testEveryPixelIncludingAlphaSurvivesRepeatedTransforms() throws {
        for w in 1...20 {
            for h in 1...20 {
                let pixels = (0..<(w * h)).map { UInt32($0) &* 2_654_435_761 }
                let input = GilbertImage(width: w, height: h, pixels: pixels, resized: false, firstFrameOnly: false)
                let encoded = try input.applying(.scramble).applying(.scramble)
                let decoded = try encoded.applying(.unscramble).applying(.unscramble)
                XCTAssertEqual(input.pixels, decoded.pixels, "\(w)×\(h)")
            }
        }
    }

    func testPNGExportAndReimport() throws {
        let w = 257, h = 161
        var pixels = [UInt32]()
        for y in 0..<h {
            for x in 0..<w {
                let r = UInt32(x % 256)
                let g = UInt32(y) << 8
                let b = UInt32((x + y) % 256) << 16
                pixels.append(r | g | b | 0xff000000)
            }
        }
        let image = GilbertImage(width: w, height: h, pixels: pixels, resized: false, firstFrameOnly: false)
        let png = try image.applying(.scramble).png()
        let output = try GilbertImage.read(data: png).applying(.unscramble)
        XCTAssertEqual(output.pixels, pixels)
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "GilbertRoundTrip"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testLimitsAndInvalidInput() throws {
        let wide = try GilbertImage.dimensions(9100, 910)
        XCTAssertEqual(wide.width, 4000)
        XCTAssertEqual(wide.height, 400)
        let square = try GilbertImage.dimensions(5000, 5000)
        XCTAssertEqual(square.width, 2828)
        XCTAssertEqual(square.height, 2828)
        let edge = try GilbertImage.dimensions(4032, 3024)
        XCTAssertLessThanOrEqual(edge.width * edge.height, 8_000_000)
        XCTAssertThrowsError(try GilbertPixels.order(width: 4001, height: 1))
        XCTAssertThrowsError(try GilbertPixels.order(width: 4000, height: 2001))
        XCTAssertThrowsError(try GilbertImage.dimensions(0, 4))
        XCTAssertThrowsError(try GilbertImage.read(data: Data([0, 1, 2])))
    }
}
