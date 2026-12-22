// Makes the video of the checks: swift tools/packaged-web/video.swift <file.mp4>
import AVFoundation

let file = URL(filePath: CommandLine.arguments[1])
try? FileManager.default.removeItem(at: file)
let (width, height, seconds) = (640, 360, 60)
let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
writer.shouldOptimizeForNetworkUse = true
let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 3_000_000, AVVideoMaxKeyFrameIntervalKey: 15]])
let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
writer.add(input)
writer.startWriting()
writer.startSession(atSourceTime: .zero)
for frame in 0..<(seconds * 15) {
    while !input.isReadyForMoreMediaData { usleep(2000) }
    var made: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pixels.pixelBufferPool!, &made)
    let buffer = made!
    CVPixelBufferLockBaseAddress(buffer, [])
    // Noise, so that the file is large enough to be asked for in parts.
    arc4random_buf(CVPixelBufferGetBaseAddress(buffer)!, CVPixelBufferGetDataSize(buffer))
    CVPixelBufferUnlockBaseAddress(buffer, [])
    pixels.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 15))
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
done.wait()
print(writer.status == .completed ? "made \(file.lastPathComponent)" : "failed: \(String(describing: writer.error))")
