import AVFoundation
import CoreMedia
import Foundation

// The microphone's buffers as 16 kHz mono floats, for both ways the app records (the system default's AVAudioEngine tap and
// the chosen microphone's AVCaptureSession). The channels are mixed to mono here, by hand (the average of the channels), and
// AVAudioConverter only changes the sample rate, mono in and mono out.
//
// Why by hand: with made-up buffers (SampleSinkTests), AVAudioConverter from three channels with an unlabelled channel
// layout to mono is made, reports no error, and gives silence (its channel map is [-1]); and with no channel layout at all
// AVAudioFormat cannot be made for more than two channels, so such a buffer never reached the converter. A built-in
// microphone was seen delivering 48000 Hz, 3 ch while another app held it for a call.

/// What the microphone delivered, as the event log and the probe name it.
public struct DeliveredFormat: Equatable, Sendable {
    public enum Layout: Equatable, Sendable {
        /// No channel layout (one or two channels).
        case none
        /// More than two channels and no layout: an unlabelled one was added so a buffer could be made (`CaptureFormat`).
        case added
        /// A layout that names no channels (discrete or unknown).
        case unlabelled
        /// A layout with named channels, by its tag.
        case labelled(UInt32)
    }

    public var rate: Double
    public var channels: Int
    public var interleaved: Bool
    /// Float32, Int16, Int32, Float64 or other.
    public var sample: String
    public var layout: Layout

    public init(rate: Double, channels: Int, interleaved: Bool, sample: String, layout: Layout) {
        self.rate = rate; self.channels = channels; self.interleaved = interleaved; self.sample = sample; self.layout = layout
    }

    public init(_ format: AVAudioFormat, layoutAdded: Bool = false) {
        let sample: String
        switch format.commonFormat {
        case .pcmFormatFloat32: sample = "Float32"
        case .pcmFormatInt16: sample = "Int16"
        case .pcmFormatInt32: sample = "Int32"
        case .pcmFormatFloat64: sample = "Float64"
        default: sample = "other"
        }
        var layout = Layout.none
        if layoutAdded { layout = .added } else if let l = format.channelLayout {
            let family = l.layoutTag & 0xFFFF_0000
            layout = (family == kAudioChannelLayoutTag_DiscreteInOrder || family == kAudioChannelLayoutTag_Unknown)
                ? .unlabelled : .labelled(l.layoutTag)
        }
        self.init(rate: format.sampleRate, channels: Int(format.channelCount), interleaved: format.isInterleaved,
                  sample: sample, layout: layout)
    }

    public var words: String {
        let l: String
        switch layout {
        case .none: l = "no channel layout"
        case .added: l = "no channel layout (an unlabelled one was added)"
        case .unlabelled: l = "unlabelled channel layout"
        case .labelled(let tag): l = "channel layout tag \(tag)"
        }
        return "\(Int(rate)) Hz, \(channels) ch, \(interleaved ? "interleaved" : "non-interleaved"), \(sample), \(l)"
    }
}

/// How loud some samples are: the largest absolute value and the root mean square, as dBFS (0 dBFS is full scale).
public struct Loudness: Equatable, Sendable {
    public var peak: Float
    public var rms: Float

    public init(peak: Float, rms: Float) { self.peak = peak; self.rms = rms }

    public init(_ samples: [Float]) {
        var peak: Float = 0, sum = 0.0
        for s in samples { peak = max(peak, abs(s)); sum += Double(s) * Double(s) }
        self.init(peak: peak, rms: samples.isEmpty ? 0 : Float((sum / Double(samples.count)).squareRoot()))
    }

    /// One decimal; `-inf` for nothing at all.
    public static func dBFS(_ x: Float) -> String { x > 0 ? String(format: "%.1f", 20 * log10(Double(x))) : "-inf" }

    public var words: String { "peak \(Self.dBFS(peak)) dBFS, RMS \(Self.dBFS(rms)) dBFS" }
}

/// What a sink was given since its last reset, for the probe.
public struct SinkReport: Equatable, Sendable {
    /// Buffers given to the sink.
    public var buffers = 0
    /// Buffers that gave nothing: no converter could be made, or the conversion failed.
    public var gaveNothing = 0
    /// Each format the buffers came in, in the order first seen.
    public var formats: [DeliveredFormat] = []
    /// The largest absolute raw value of each input channel (1 is full scale); only for the sample formats mixed by hand.
    public var channelPeaks: [Float] = []

    public init() {}
}

/// The format of a capture buffer (`AVCaptureAudioDataOutput`). AVAudioFormat refuses more than two channels without a
/// channel layout, so such a format gets an unlabelled one (`kAudioChannelLayoutTag_DiscreteInOrder`) and `layoutAdded`
/// says so. One or two channels, or a layout of its own: `AVAudioFormat(cmAudioFormatDescription:)` as before.
public enum CaptureFormat {
    public static func make(_ description: CMAudioFormatDescription) -> (format: AVAudioFormat, layoutAdded: Bool)? {
        guard var asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { return nil }
        let n = asbd.mChannelsPerFrame
        if n <= 2 || CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: nil) != nil {
            // nil when AVFoundation refuses the format, although the Swift interface does not say so
            let f: AVAudioFormat? = AVAudioFormat(cmAudioFormatDescription: description)
            if let f { return (f, false) }
            if n <= 2 { return nil }
        }
        guard n > 0, let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | n),
              let f = AVAudioFormat(streamDescription: &asbd, channelLayout: layout) else { return nil }
        return (f, true)
    }
}

/// Any number of channels to one: the average of the channels, as Float32 at the buffer's own rate.
public enum MonoMix {
    /// The mono buffer and each channel's largest absolute value; nil for a sample format other than Float32, Int16 and
    /// Int32 (those go to AVAudioConverter as they are, as before).
    public static func mix(_ buffer: AVAudioPCMBuffer) -> (mono: AVAudioPCMBuffer, peaks: [Float])? {
        let format = buffer.format
        let channels = Int(format.channelCount), frames = Int(buffer.frameLength)
        guard channels > 0,
              let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1,
                                             interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(max(frames, 1))),
              let out = mono.floatChannelData?[0] else { return nil }
        mono.frameLength = AVAudioFrameCount(frames)
        out.update(repeating: 0, count: frames)
        var peaks = [Float](repeating: 0, count: channels)
        // non-interleaved: one pointer per channel, stride 1; interleaved: one pointer, stride = the channel count
        let step = buffer.stride, interleaved = format.isInterleaved
        func sum<T>(_ data: UnsafePointer<UnsafeMutablePointer<T>>, _ value: (T) -> Float) {
            for c in 0..<channels {
                let base = interleaved ? data[0] + c : data[c]
                var peak: Float = 0
                for f in 0..<frames {
                    let v = value(base[f * step])
                    out[f] += v
                    peak = max(peak, abs(v))
                }
                peaks[c] = peak
            }
        }
        switch format.commonFormat {
        case .pcmFormatFloat32:
            guard let d = buffer.floatChannelData else { return nil }
            sum(d) { $0 }
        case .pcmFormatInt16:
            guard let d = buffer.int16ChannelData else { return nil }
            sum(d) { Float($0) / 32768 }
        case .pcmFormatInt32:
            guard let d = buffer.int32ChannelData else { return nil }
            sum(d) { Float($0) / 2_147_483_648 }
        default:
            return nil
        }
        if channels > 1 {
            let k = 1 / Float(channels)
            for f in 0..<frames { out[f] *= k }
        }
        return (mono, peaks)
    }
}

/// Where the microphone's buffers go, kept as 16 kHz mono floats. `add` is called on the audio thread.
public final class SampleSink: @unchecked Sendable {
    public static let rate = 16000.0
    private let lock = NSLock()
    private var samples: [Float] = []
    private var converter: AVAudioConverter?
    private var from: AVAudioFormat?
    private var report = SinkReport()
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: SampleSink.rate, channels: 1, interleaved: false)!
    /// Five minutes at most.
    private let longest = Int(SampleSink.rate) * 300

    public init() {}

    public func reset() { lock.lock(); samples = []; converter = nil; from = nil; report = SinkReport(); lock.unlock() }

    public func take() -> [Float] { lock.lock(); defer { samples = []; lock.unlock() }; return samples }

    /// A copy of what is there, leaving it in place: the recording goes on.
    public func soFar() -> [Float] { lock.lock(); defer { lock.unlock() }; return samples }

    /// What it was given since the last reset (the samples themselves are not in it).
    public func given() -> SinkReport { lock.lock(); defer { lock.unlock() }; return report }

    /// `layoutAdded`: the buffer's channel layout was added by `CaptureFormat` (more than two channels came with none).
    public func add(_ buffer: AVAudioPCMBuffer, layoutAdded: Bool = false) {
        guard buffer.frameLength > 0 else { return }
        let mixed = MonoMix.mix(buffer)
        // a mono buffer at the input's rate when mixed; otherwise the buffer as it came, as before
        let input = mixed?.mono ?? buffer
        lock.lock()
        report.buffers += 1
        let delivered = DeliveredFormat(buffer.format, layoutAdded: layoutAdded)
        if !report.formats.contains(delivered) { report.formats.append(delivered) }
        if let peaks = mixed?.peaks {
            if report.channelPeaks.count < peaks.count {
                report.channelPeaks += [Float](repeating: 0, count: peaks.count - report.channelPeaks.count)
            }
            for (i, p) in peaks.enumerated() { report.channelPeaks[i] = max(report.channelPeaks[i], p) }
        }
        // the same mono format from one buffer to the next keeps the converter (and its state), whatever the channels were
        if converter == nil || from != input.format { from = input.format; converter = AVAudioConverter(from: input.format, to: target) }
        let converter = self.converter
        lock.unlock()
        guard let converter else { noted { $0.gaveNothing += 1 }; return }
        let room = AVAudioFrameCount(Double(input.frameLength) * SampleSink.rate / input.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: room) else { noted { $0.gaveNothing += 1 }; return }
        var given = false
        var problem: NSError?
        converter.convert(to: out, error: &problem) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true; status.pointee = .haveData; return input
        }
        guard problem == nil else { noted { $0.gaveNothing += 1 }; return }
        guard out.frameLength > 0, let ch = out.floatChannelData else { return }
        let chunk = UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength))
        lock.lock()
        if samples.count < longest { samples.append(contentsOf: chunk) }
        lock.unlock()
    }

    private func noted(_ change: (inout SinkReport) -> Void) { lock.lock(); change(&report); lock.unlock() }
}
