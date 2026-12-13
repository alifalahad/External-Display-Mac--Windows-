// =============================================================================
// main.swift (packaging/icon) — the logo's files, rendered (make-icons.sh)
// =============================================================================
// From the one drawing in mac-sender/ExternalDisplay/App/AppIcon.swift:
//   <work>/AppIcon.iconset               every size macOS wants (iconutil makes the .icns)
//   windows-receiver/res/ExternalDisplay.ico   16–256 px: 32-bit bitmaps up to 48 px (any
//                                         Windows), PNG above; 20 and 40 px for 125 % scaling
//   docs/images/logo.png                 the logo for the documents (512 px)
// Usage: make-icons <work folder> <repository root>
// =============================================================================

import AppKit
import ImageIO
import UniformTypeIdentifiers

let work = CommandLine.arguments[1], root = CommandLine.arguments[2]

func png(_ image: CGImage) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// RGBA bytes, alpha not premultiplied (what an icon's bitmap holds)
func straightRGBA(_ image: CGImage) -> [UInt8] {
    let w = image.width, h = image.height
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    bytes.withUnsafeMutableBytes { raw in
        let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i + 3] > 0 && bytes[i + 3] < 255 {
        let a = Int(bytes[i + 3])
        for c in 0..<3 { bytes[i + c] = UInt8(min(255, (Int(bytes[i + c]) * 255 + a / 2) / a)) }
    }
    return bytes
}

/// An icon's bitmap as Windows has always read it: BITMAPINFOHEADER, BGRA rows bottom up, then the mask
func dib(_ image: CGImage) -> Data {
    let w = image.width, h = image.height
    let rgba = straightRGBA(image)
    let maskRow = ((w + 31) / 32) * 4
    var d = Data()
    func le32(_ v: Int) { var x = UInt32(truncatingIfNeeded: v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
    func le16(_ v: Int) { var x = UInt16(truncatingIfNeeded: v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
    le32(40); le32(w); le32(h * 2); le16(1); le16(32); le32(0)
    le32(w * h * 4 + maskRow * h); le32(0); le32(0); le32(0); le32(0)
    for y in (0..<h).reversed() {
        for x in 0..<w {
            let i = (y * w + x) * 4
            d.append(contentsOf: [rgba[i + 2], rgba[i + 1], rgba[i], rgba[i + 3]])
        }
    }
    for y in (0..<h).reversed() {   // AND mask: 1 where nothing is drawn
        var row = [UInt8](repeating: 0, count: maskRow)
        for x in 0..<w where rgba[(y * w + x) * 4 + 3] == 0 { row[x / 8] |= UInt8(0x80 >> (x % 8)) }
        d.append(contentsOf: row)
    }
    return d
}

func write(_ data: Data, _ path: String) {
    try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                             withIntermediateDirectories: true)
    try! data.write(to: URL(fileURLWithPath: path))
    print("  \(path.replacingOccurrences(of: root + "/", with: "")) (\(data.count / 1024) KB)")
}

// 1. macOS: every size of the iconset
let iconset = work + "/AppIcon.iconset"
try! FileManager.default.createDirectory(atPath: iconset, withIntermediateDirectories: true)
for (name, pixels) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                       ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512),
                       ("512x512@2x", 1024)] {
    try! png(AppIcon.image(pixels: pixels, style: .mac)!).write(to: URL(fileURLWithPath: "\(iconset)/icon_\(name).png"))
}

// 2. Windows: the .ico
let sizes = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]
let images = sizes.map { px -> Data in
    let image = AppIcon.image(pixels: px, style: .windows)!
    return px <= 48 ? dib(image) : png(image)
}
var ico = Data([0, 0, 1, 0, UInt8(sizes.count), 0])
var offset = 6 + 16 * sizes.count
for (px, data) in zip(sizes, images) {
    var entry = Data([UInt8(px >= 256 ? 0 : px), UInt8(px >= 256 ? 0 : px), 0, 0, 1, 0, 32, 0])
    var length = UInt32(data.count).littleEndian, start = UInt32(offset).littleEndian
    entry.append(Data(bytes: &length, count: 4))
    entry.append(Data(bytes: &start, count: 4))
    ico.append(entry)
    offset += data.count
}
for data in images { ico.append(data) }
write(ico, root + "/windows-receiver/res/ExternalDisplay.ico")

// 3. The documents' logo
write(png(AppIcon.image(pixels: 512, style: .mac)!), root + "/docs/images/logo.png")
