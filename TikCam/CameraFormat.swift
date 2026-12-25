import AVFoundation

struct VideoQuality: Equatable {
    enum Resolution: Int {
        case hd = 1080
        case uhd = 2160

        var shortSide: Int32 { Int32(rawValue) }
        var longSide: Int32 { shortSide * 16 / 9 }
    }

    var resolution: Resolution = .uhd
    var fps = 60
    var hdr = true
}

/// The device format that delivers a quality, or the nearest the camera has.
struct CameraFormat {
    let format: AVCaptureDevice.Format
    let quality: VideoQuality
    /// The iPhone 17 front camera has a square sensor mounted upright, so a portrait 9:16 crop has
    /// to be asked for. Nil for cameras whose format is already 16:9.
    let aspectRatio: AVCaptureDevice.AspectRatio?

    static func best(for wanted: VideoQuality, on device: AVCaptureDevice) -> CameraFormat? {
        for candidate in fallbacks(from: wanted) {
            if let match = find(candidate, on: device) { return match }
        }
        return nil
    }

    /// Gives up HDR first, then 4K, then 60 fps.
    static func fallbacks(from wanted: VideoQuality) -> [VideoQuality] {
        var result: [VideoQuality] = []
        for fps in wanted.fps > 30 ? [wanted.fps, 30] : [wanted.fps] {
            for resolution in wanted.resolution == .uhd ? [.uhd, .hd] : [VideoQuality.Resolution.hd] {
                for hdr in wanted.hdr ? [true, false] : [false] {
                    result.append(VideoQuality(resolution: resolution, fps: fps, hdr: hdr))
                }
            }
        }
        return result
    }

    private static func find(_ quality: VideoQuality, on device: AVCaptureDevice) -> CameraFormat? {
        let matches = device.formats.compactMap { format -> CameraFormat? in
            // Other pixel layouts, such as packed 10-bit, cannot be encoded directly.
            let type = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let types = quality.hdr
                ? [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange]
                : [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            guard types.contains(type),
                  format.supportedColorSpaces.contains(quality.hdr ? .HLG_BT2020 : .sRGB),
                  maxFrameRate(format) >= Double(quality.fps) else { return nil }

            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard max(size.width, size.height) == quality.resolution.longSide else { return nil }
            if device.position == .front, format.supportedDynamicAspectRatios.contains(.ratio9x16) {
                return CameraFormat(format: format, quality: quality, aspectRatio: .ratio9x16)
            }
            guard min(size.width, size.height) == quality.resolution.shortSide else { return nil }
            return CameraFormat(format: format, quality: quality, aspectRatio: nil)
        }
        return matches.max { score($0) < score($1) }
    }

    /// Prefers the full sensor readout, then stabilization, then the slowest format that is fast
    /// enough, because high speed formats trade image quality for frame rate.
    private static func score(_ match: CameraFormat) -> Double {
        let format = match.format
        var score = -maxFrameRate(format) / 1000
        if match.aspectRatio != nil { score += 4 }
        if !format.isVideoBinned { score += 2 }
        if format.isVideoStabilizationModeSupported(.cinematic) { score += 1 }
        return score
    }

    private static func maxFrameRate(_ format: AVCaptureDevice.Format) -> Double {
        format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
    }
}
