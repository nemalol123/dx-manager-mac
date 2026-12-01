import AVFoundation
import DXCore
import CoreImage

/// Records the received stream without re-encoding it.
public final class Recorder {
    private let writer: AVAssetWriter
    private var input: AVAssetWriterInput?
    private let queue = DispatchQueue(label: "recorder")
    private var started = false
    private var start = CMTime.zero
    private var last = CMTime.zero
    public let url: URL
    public init(url: URL) throws { self.url = url; writer = try AVAssetWriter(outputURL: url, fileType: .mp4) }

    public func append(_ s: CMSampleBuffer) {
        queue.async { [self] in
            if !started {
                let a = CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: false) as? [[CFString: Any]]
                guard a?.first?[kCMSampleAttachmentKey_NotSync] == nil, let f = CMSampleBufferGetFormatDescription(s) else { return } // wait for a key frame
                let i = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: f)
                i.expectsMediaDataInRealTime = true
                guard writer.canAdd(i) else { return }
                writer.add(i); input = i
                guard writer.startWriting() else { return }
                start = s.presentationTimeStamp
                writer.startSession(atSourceTime: start); started = true
            }
            guard s.presentationTimeStamp > last || last == .zero, let input, input.isReadyForMoreMediaData else { return }
            last = s.presentationTimeStamp
            input.append(s)
        }
    }
    public func finish(_ done: @escaping (URL?) -> Void) {
        queue.async { [self] in
            guard started else { writer.cancelWriting(); done(nil); return }
            input?.markAsFinished()
            writer.finishWriting { done(self.writer.status == .completed ? self.url : nil) }
        }
    }
}

public enum Screenshot {
    public static func save(_ b: CVPixelBuffer, to url: URL) throws {
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        // The phone composes in sRGB and the encoder only tags the stream as BT.709: letting CoreImage convert between the two curves
        // (gamma 1.96 → sRGB) would lift dark greys. The YCbCr matrix of the buffer is still applied.
        let image = CIImage(cvPixelBuffer: b, options: [.colorSpace: cs])
        try CIContext().writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: cs)
    }
}
