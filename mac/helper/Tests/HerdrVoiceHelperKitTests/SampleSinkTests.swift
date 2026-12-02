import AVFoundation
import CoreMedia
@testable import HerdrVoiceHelperKit
import XCTest

/// The sink that turns the microphone's buffers into 16 kHz mono, with made-up buffers only: a 440 Hz tone at 48 kHz, in
/// buffers of 1024 frames as a tap gives them. No microphone is opened.
final class SampleSinkTests: XCTestCase {
    static let amplitude: Float = 0.5

    static func tone(_ frame: Int) -> Float { amplitude * Float(sin(2 * Double.pi * 440 * Double(frame) / 48000)) }

    /// A format description as `AVCaptureAudioDataOutput` gives one: linear PCM at 48 kHz and no channel layout.
    func captureDescription(channels: UInt32, _ sample: AVAudioCommonFormat, interleaved: Bool) -> CMAudioFormatDescription {
        let bytes: UInt32 = sample == .pcmFormatInt16 ? 2 : 4
        var flags: AudioFormatFlags = kAudioFormatFlagIsPacked
            | (sample == .pcmFormatFloat32 ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger)
        if !interleaved { flags |= kAudioFormatFlagIsNonInterleaved }
        let perFrame = interleaved ? bytes * channels : bytes
        var asbd = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: flags,
                                               mBytesPerPacket: perFrame, mFramesPerPacket: 1, mBytesPerFrame: perFrame,
                                               mChannelsPerFrame: channels, mBitsPerChannel: bytes * 8, mReserved: 0)
        var d: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                                    magicCookie: nil, extensions: nil, formatDescriptionOut: &d)
        XCTAssertEqual(status, noErr)
        return d!
    }

    /// The format the capture path makes from such a description.
    func captureFormat(channels: UInt32, _ sample: AVAudioCommonFormat, interleaved: Bool) -> (format: AVAudioFormat, layoutAdded: Bool) {
        let made = CaptureFormat.make(captureDescription(channels: channels, sample, interleaved: interleaved))
        XCTAssertNotNil(made, "\(channels) ch \(sample.rawValue) interleaved \(interleaved)")
        return made!
    }

    /// Three unlabelled channels with a layout that names none of them.
    func unlabelled(_ tag: AudioChannelLayoutTag, _ sample: AVAudioCommonFormat, interleaved: Bool) -> AVAudioFormat {
        AVAudioFormat(commonFormat: sample, sampleRate: 48000, interleaved: interleaved,
                      channelLayout: AVAudioChannelLayout(layoutTag: tag)!)
    }

    /// A buffer holding `value(channel, frame)` for frames `start..<start + frames`, in any of the three sample formats.
    func buffer(_ format: AVAudioFormat, frames: Int, start: Int, _ value: (Int, Int) -> Float) -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        b.frameLength = AVAudioFrameCount(frames)
        let step = b.stride
        for c in 0..<Int(format.channelCount) {
            for f in 0..<frames {
                let v = value(c, start + f)
                let (p, i) = format.isInterleaved ? (0, f * step + c) : (c, f)
                switch format.commonFormat {
                case .pcmFormatFloat32: b.floatChannelData![p][i] = v
                case .pcmFormatInt16: b.int16ChannelData![p][i] = Int16(max(-32768, min(32767, (v * 32768).rounded())))
                case .pcmFormatInt32: b.int32ChannelData![p][i] = Int32((Double(v) * 2_147_483_647).rounded())
                default: XCTFail("no such sample format here")
                }
            }
        }
        return b
    }

    /// `seconds` of buffers of 1024 frames starting at frame `from`.
    func buffers(_ format: AVAudioFormat, seconds: Double, from: Int = 0, _ value: (Int, Int) -> Float) -> [AVAudioPCMBuffer] {
        let total = Int(48000 * seconds)
        return stride(from: 0, to: total, by: 1024).map { buffer(format, frames: min(1024, total - $0), start: from + $0, value) }
    }

    /// The level after the converter's first moments.
    func level(_ samples: ArraySlice<Float>) -> Loudness { Loudness(Array(samples.dropFirst(200))) }

    func assertTone(_ samples: [Float], amplitude: Float = SampleSinkTests.amplitude, _ what: String,
                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(Double(samples.count), 16000, accuracy: 64, "one second at 16 kHz: \(what)", file: file, line: line)
        let l = level(samples[...])
        XCTAssertEqual(l.peak, amplitude, accuracy: amplitude * 0.05, "peak: \(what)", file: file, line: line)
        XCTAssertEqual(l.rms, amplitude / 2.0.squareRoot().float, accuracy: amplitude * 0.05, "RMS: \(what)", file: file, line: line)
    }

    // MARK: three channels

    func testThreeChannelsWithoutALayoutFromCaptureComeThrough() {
        for (sample, interleaved) in [(AVAudioCommonFormat.pcmFormatFloat32, false), (.pcmFormatFloat32, true),
                                      (.pcmFormatInt16, false), (.pcmFormatInt16, true), (.pcmFormatInt32, false)] {
            let what = "3 ch \(sample == .pcmFormatFloat32 ? "Float32" : sample == .pcmFormatInt16 ? "Int16" : "Int32"), "
                + (interleaved ? "interleaved" : "non-interleaved")
            let (format, added) = captureFormat(channels: 3, sample, interleaved: interleaved)
            XCTAssertTrue(added, what)
            XCTAssertEqual(format.channelCount, 3, what)
            XCTAssertEqual(format.isInterleaved, interleaved, what)
            let sink = SampleSink()
            for b in buffers(format, seconds: 1, { _, f in Self.tone(f) }) { sink.add(b, layoutAdded: added) }
            assertTone(sink.take(), what)
            let given = sink.given()
            XCTAssertEqual(given.buffers, 47, what)
            XCTAssertEqual(given.gaveNothing, 0, what)
            XCTAssertEqual(given.formats.map(\.layout), [.added], what)
            XCTAssertEqual(given.channelPeaks.count, 3, what)
            for p in given.channelPeaks { XCTAssertEqual(p, Self.amplitude, accuracy: 0.01, what) }
        }
    }

    func testThreeUnlabelledChannelsAsTheEngineMayGiveThemComeThrough() {
        for tag in [kAudioChannelLayoutTag_DiscreteInOrder | 3, kAudioChannelLayoutTag_Unknown | 3] {
            for (sample, interleaved) in [(AVAudioCommonFormat.pcmFormatFloat32, false), (.pcmFormatInt16, true)] {
                let format = unlabelled(tag, sample, interleaved: interleaved)
                let sink = SampleSink()
                for b in buffers(format, seconds: 1, { _, f in Self.tone(f) }) { sink.add(b) }
                assertTone(sink.take(), "tag \(tag), \(sample.rawValue), interleaved \(interleaved)")
                XCTAssertEqual(sink.given().formats.map(\.layout), [.unlabelled])
            }
        }
    }

    func testAToneOnOneChannelOfThreeComesThroughAtAThird() {
        let (format, added) = captureFormat(channels: 3, .pcmFormatFloat32, interleaved: false)
        let sink = SampleSink()
        for b in buffers(format, seconds: 1, { c, f in c == 0 ? Self.tone(f) : 0 }) { sink.add(b, layoutAdded: added) }
        assertTone(sink.take(), amplitude: Self.amplitude / 3, "only the first of three channels")
        let peaks = sink.given().channelPeaks
        XCTAssertEqual(peaks[0], Self.amplitude, accuracy: 0.01)
        XCTAssertEqual(peaks[1], 0)
        XCTAssertEqual(peaks[2], 0)
    }

    // MARK: one and two channels

    func testOneAndTwoChannelsStillWork() {
        let formats: [(AVAudioFormat, String)] = [
            (AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!, "1 ch Float32"),
            (captureFormat(channels: 1, .pcmFormatInt16, interleaved: true).format, "1 ch Int16"),
            (AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!, "2 ch Float32"),
            (captureFormat(channels: 2, .pcmFormatInt16, interleaved: true).format, "2 ch Int16 interleaved"),
        ]
        for (format, what) in formats {
            XCTAssertFalse(captureFormat(channels: format.channelCount, .pcmFormatFloat32, interleaved: false).layoutAdded)
            let sink = SampleSink()
            for b in buffers(format, seconds: 1, { _, f in Self.tone(f) }) { sink.add(b) }
            assertTone(sink.take(), what)
        }
    }

    /// What the sink did before this change, kept here to compare with: the converter straight from the buffer's format.
    func oldWay(_ buffers: [AVAudioPCMBuffer]) -> [Float] {
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        var converter: AVAudioConverter?, from: AVAudioFormat?, kept: [Float] = []
        for buffer in buffers {
            if converter == nil || from != buffer.format { from = buffer.format; converter = AVAudioConverter(from: buffer.format, to: target) }
            guard let converter else { continue }
            let room = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 64
            let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: room)!
            var given = false
            var problem: NSError?
            converter.convert(to: out, error: &problem) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true; status.pointee = .haveData; return buffer
            }
            guard problem == nil, out.frameLength > 0 else { continue }
            kept += UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength))
        }
        return kept
    }

    func testMonoComesOutAsItDidBefore() {
        for format in [AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!,
                       captureFormat(channels: 1, .pcmFormatInt16, interleaved: true).format] {
            let input = buffers(format, seconds: 1, { _, f in Self.tone(f) })
            let sink = SampleSink()
            for b in input { sink.add(b) }
            XCTAssertEqual(sink.take(), oldWay(input), "format \(format)")
        }
    }

    // MARK: a change of format while recording

    func testAFormatChangeInTheMiddleOfARecording() {
        let one = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let (three, added) = captureFormat(channels: 3, .pcmFormatFloat32, interleaved: false)
        let sink = SampleSink()
        for b in buffers(one, seconds: 0.5, { _, f in Self.tone(f) }) { sink.add(b) }
        for b in buffers(three, seconds: 0.5, from: 24000, { _, f in Self.tone(f) }) { sink.add(b, layoutAdded: added) }
        let samples = sink.take()
        assertTone(samples, "1 ch then 3 ch")
        let second = level(samples[8000...])
        XCTAssertEqual(second.peak, Self.amplitude, accuracy: 0.025, "the second half, from three channels")
        XCTAssertEqual(sink.given().formats.map(\.channels), [1, 3])
    }

    func testAResetForgetsWhatItWasGiven() {
        let sink = SampleSink()
        for b in buffers(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!, seconds: 0.1, { _, f in Self.tone(f) }) {
            sink.add(b)
        }
        XCTAssertGreaterThan(sink.given().buffers, 0)
        sink.reset()
        XCTAssertEqual(sink.given(), SinkReport())
        XCTAssertEqual(sink.take(), [])
    }

    func testTheDeliveredFormatInWords() {
        let (f, added) = captureFormat(channels: 3, .pcmFormatInt16, interleaved: true)
        XCTAssertEqual(DeliveredFormat(f, layoutAdded: added).words,
                       "48000 Hz, 3 ch, interleaved, Int16, no channel layout (an unlabelled one was added)")
        XCTAssertEqual(DeliveredFormat(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!).words,
                       "48000 Hz, 1 ch, non-interleaved, Float32, no channel layout")
        XCTAssertEqual(DeliveredFormat(unlabelled(kAudioChannelLayoutTag_DiscreteInOrder | 3, .pcmFormatFloat32, interleaved: false)).words,
                       "48000 Hz, 3 ch, non-interleaved, Float32, unlabelled channel layout")
        let lrc = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, interleaved: false,
                                channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_3_0_A)!)
        XCTAssertEqual(DeliveredFormat(lrc).layout, .labelled(kAudioChannelLayoutTag_MPEG_3_0_A))
    }

    // MARK: what the old approach did with three channels

    /// The old sink handed every buffer to `AVAudioConverter(from: buffer.format, to: 16 kHz mono)`. This records what that
    /// does with three channels, as observed on the build Mac.
    func testWhatTheOldApproachDoesWithThreeChannels() {
        // No channel layout: there is no AVAudioFormat for it at all, so the chosen microphone's buffers were dropped before
        // they reached the sink (the capture path made its format with `AVAudioFormat(cmAudioFormatDescription:)`).
        XCTAssertNil(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 3, interleaved: false))
        let direct: AVAudioFormat? = AVAudioFormat(cmAudioFormatDescription: captureDescription(channels: 3, .pcmFormatFloat32,
                                                                                                 interleaved: false))
        XCTAssertNil(direct)
        // An unlabelled layout: the converter is made and reports no error, but its channel map takes no channel, and what
        // comes out is silence.
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        for tag in [kAudioChannelLayoutTag_DiscreteInOrder | 3, kAudioChannelLayoutTag_Unknown | 3] {
            let format = unlabelled(tag, .pcmFormatFloat32, interleaved: false)
            guard let converter = AVAudioConverter(from: format, to: target) else { return XCTFail("no converter for tag \(tag)") }
            XCTAssertEqual(converter.channelMap, [-1], "tag \(tag)")
            let input = buffer(format, frames: 4800, start: 0) { _, f in Self.tone(f) }
            let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 2000)!
            var given = false
            var problem: NSError?
            let status = converter.convert(to: out, error: &problem) { _, s in
                if given { s.pointee = .noDataNow; return nil }
                given = true; s.pointee = .haveData; return input
            }
            // it used all the input it was given, as with any other buffer (the old sink did not look at the status)
            XCTAssertEqual(status, .inputRanDry, "tag \(tag)")
            XCTAssertNil(problem, "tag \(tag)")
            XCTAssertGreaterThan(out.frameLength, 1000, "tag \(tag)")
            let kept = Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
            XCTAssertEqual(Loudness(kept).peak, 0, "tag \(tag): silence")
        }
    }
}

private extension Double {
    var float: Float { Float(self) }
}
