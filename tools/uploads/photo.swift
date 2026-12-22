// Makes a picture as large as a phone's: swift tools/uploads/photo.swift <file.jpg>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let file = URL(filePath: CommandLine.arguments[1])
let (width, height) = (4032, 3024)
var pixels = [UInt8](repeating: 255, count: width * height * 4)
for y in 0..<height {
    for x in 0..<width {
        // Smooth colors with a little grain, so that it is about as large as a photograph.
        let grain = Int.random(in: 0..<24)
        let at = (y * width + x) * 4
        pixels[at] = UInt8(x * 230 / width + grain)
        pixels[at + 1] = UInt8(y * 230 / height + grain)
        pixels[at + 2] = UInt8((x + y) * 230 / (width + height) + grain)
    }
}
let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let out = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(out, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
guard CGImageDestinationFinalize(out) else { fatalError("could not write \(file.path)") }
print("made \(file.lastPathComponent)")
