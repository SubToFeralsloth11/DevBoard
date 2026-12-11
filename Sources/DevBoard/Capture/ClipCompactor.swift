import AVFoundation
import CoreMedia
import VideoToolbox

/// Shrinks saved clips in place: H.264 video is re-encoded as HEVC at a bitrate suited to screen
/// content, audio is copied untouched. Clips stay playable in DevBoard; Download makes a full-size
/// H.264 copy when one is needed elsewhere.
enum ClipCompactor {
    static let tempPrefix = ".compacting-"

    /// Returns true when the file was replaced by a smaller one.
    static func compact(_ url: URL) async -> Bool {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(tempPrefix + url.lastPathComponent)
        do {
            return try await run(url, tmp: tmp)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    private static func run(_ url: URL, tmp: URL) async throws -> Bool {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.load(.tracks)
        guard let video = tracks.first(where: { $0.mediaType == .video }),
              let format = try await video.load(.formatDescriptions).first,
              CMFormatDescriptionGetMediaSubType(format) != kCMVideoCodecType_HEVC else { return false }
        let audio = tracks.filter { $0.mediaType == .audio }

        let size = try await video.load(.naturalSize)
        let fps = Double(try await video.load(.nominalFrameRate))
        let sourceRate = Double(try await video.load(.estimatedDataRate))
        // ~3.5 Mbit/s for 1080p60 screen footage, scaled by pixels and frame rate; never above 60% of the source.
        let pixels = Double(size.width * size.height) / (1920 * 1080)
        let target = 3_500_000 * pixels * (fps > 40 ? 1 : 0.7)
        let bitrate = Int(min(target, sourceRate > 0 ? sourceRate * 0.6 : target))
        guard bitrate > 100_000 else { return false }

        let reader = try AVAssetReader(asset: asset)
        let vOut = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        vOut.alwaysCopiesSampleData = false
        guard reader.canAdd(vOut) else { return false }
        reader.add(vOut)

        try? FileManager.default.removeItem(at: tmp)
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: max(1, Int(fps.rounded())),
                AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main_AutoLevel as String,
            ],
        ])
        vIn.transform = try await video.load(.preferredTransform)
        guard writer.canAdd(vIn) else { return false }
        writer.add(vIn)

        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(vOut, vIn)]
        var start = try await video.load(.timeRange).start
        for track in audio {
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)   // passthrough
            let hint = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            guard reader.canAdd(out), writer.canAdd(input) else { continue }
            reader.add(out)
            writer.add(input)
            pairs.append((out, input))
            start = min(start, try await track.load(.timeRange).start)
        }

        guard reader.startReading(), writer.startWriting() else {
            writer.cancelWriting()
            throw reader.error ?? writer.error ?? CocoaError(.fileWriteUnknown)
        }
        writer.startSession(atSourceTime: start)

        let queue = DispatchQueue(label: "devboard.compact", qos: .utility)
        await withTaskGroup(of: Void.self) { group in
            for (out, input) in pairs {
                group.addTask { await pump(out, into: input, on: queue) }
            }
        }

        guard reader.status == .completed else {
            writer.cancelWriting()
            throw reader.error ?? CocoaError(.fileReadUnknown)
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }

        let oldSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let newSize = (try? tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard newSize > 0, Double(newSize) < Double(oldSize) * 0.9 else {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
        // Keeps the original's creation date, so the clip stays in its place in the gallery.
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        return true
    }

    private static func pump(_ out: AVAssetReaderOutput, into input: AVAssetWriterInput, on queue: DispatchQueue) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData {
                    guard let sb = out.copyNextSampleBuffer(), input.append(sb) else {
                        input.markAsFinished()
                        c.resume()
                        return
                    }
                }
            }
        }
    }
}
