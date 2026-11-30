import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct FixtureError: Error, CustomStringConvertible {
    let description: String
}

/// A fresh, unique temporary directory for one test.
func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("pulldown-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Writes a small JPEG with EXIF DateTimeOriginal and TIFF Make/Model.
func makeJPEG(
    at url: URL,
    dateTimeOriginal: String = "2024:03:05 10:20:30",
    width: Int = 64,
    height: Int = 48,
    make: String = "Apple",
    model: String = "iPhone 15"
) throws {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { throw FixtureError(description: "CGContext creation failed") }
    ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = ctx.makeImage() else { throw FixtureError(description: "makeImage failed") }

    guard let dest = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
    ) else { throw FixtureError(description: "CGImageDestination creation failed") }

    let props: [CFString: Any] = [
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: dateTimeOriginal,
        ],
        kCGImagePropertyTIFFDictionary: [
            kCGImagePropertyTIFFMake: make,
            kCGImagePropertyTIFFModel: model,
        ],
    ]
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        throw FixtureError(description: "CGImageDestinationFinalize failed")
    }
}

/// Writes a short H.264 QuickTime movie of solid-colour 64x64 frames.
func makeMovie(at url: URL, seconds: Int = 1) async throws {
    let size = 64
    let fps: Int32 = 10
    try? FileManager.default.removeItem(at: url)

    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: size,
        AVVideoHeightKey: size,
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size,
            kCVPixelBufferHeightKey as String: size,
        ]
    )
    guard writer.canAdd(input) else { throw FixtureError(description: "cannot add video input") }
    writer.add(input)
    guard writer.startWriting() else {
        throw FixtureError(description: "startWriting failed: \(String(describing: writer.error))")
    }
    writer.startSession(atSourceTime: .zero)

    let frameCount = Int(fps) * seconds
    for i in 0..<frameCount {
        while !input.isReadyForMoreMediaData {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let buffer = try makeSolidPixelBuffer(size: size, shade: UInt8((i * 20) % 256))
        let time = CMTime(value: CMTimeValue(i), timescale: fps)
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw FixtureError(description: "append failed: \(String(describing: writer.error))")
        }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frameCount), timescale: fps))
    await writer.finishWriting()
    guard writer.status == .completed else {
        throw FixtureError(description: "finishWriting failed: \(String(describing: writer.error))")
    }
}

private func makeSolidPixelBuffer(size: Int, shade: UInt8) throws -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault, size, size, kCVPixelFormatType_32BGRA, nil, &pb
    )
    guard status == kCVReturnSuccess, let buffer = pb else {
        throw FixtureError(description: "CVPixelBufferCreate failed: \(status)")
    }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else {
        throw FixtureError(description: "no pixel buffer base address")
    }
    let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
    let ptr = base.assumingMemoryBound(to: UInt8.self)
    for y in 0..<size {
        for x in 0..<size {
            let o = y * bytesPerRow + x * 4
            ptr[o] = shade          // B
            ptr[o + 1] = 128        // G
            ptr[o + 2] = 255 - shade // R
            ptr[o + 3] = 255        // A
        }
    }
    return buffer
}
