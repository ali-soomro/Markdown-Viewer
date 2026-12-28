import ImageIO
import XCTest

final class AppIconTests: XCTestCase {
    /// iconutil silently leaves out images whose size does not match their name, so unpack the finished icon.
    func testAppIconHasEverySize() throws {
        let icon = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "AppIcon", withExtension: "icns"))
        let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).iconset")
        defer { try? FileManager.default.removeItem(at: iconset) }
        let iconutil = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"),
                                       arguments: ["-c", "iconset", icon.path, "-o", iconset.path])
        iconutil.waitUntilExit()
        XCTAssertEqual(iconutil.terminationStatus, 0)

        var sizes: [String: [Int]] = [:]
        for file in try FileManager.default.contentsOfDirectory(at: iconset, includingPropertiesForKeys: nil) {
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertNotNil(image.dataProvider?.data, "\(file.lastPathComponent) cannot be decoded")
            sizes[file.lastPathComponent] = [image.width, image.height]
        }
        XCTAssertEqual(sizes, [
            "icon_16x16.png": [16, 16], "icon_16x16@2x.png": [32, 32],
            "icon_32x32.png": [32, 32], "icon_32x32@2x.png": [64, 64],
            "icon_128x128.png": [128, 128], "icon_128x128@2x.png": [256, 256],
            "icon_256x256.png": [256, 256], "icon_256x256@2x.png": [512, 512],
            "icon_512x512.png": [512, 512], "icon_512x512@2x.png": [1024, 1024]
        ])
    }
}
