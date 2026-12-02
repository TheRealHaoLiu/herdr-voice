// One recording from the microphone chosen in the settings window, through an AVCaptureSession of its own: the device is
// found by its CoreAudio UID (`AVCaptureDevice(uniqueID:)`; for audio devices on macOS the capture device's unique ID is the
// CoreAudio UID), its buffers come to an AVCaptureAudioDataOutput in the device's own format and go to a SampleSink of this
// recording, which makes the 16 kHz mono floats. The system default input is never changed. Everything that touches the
// session runs on `queue`, never on the main thread: `open()` (which `AudioCapture` waits for with a time limit) and
// `close()` (which nobody waits for). A new one is made for every recording, as the default path makes a new engine.
import AVFoundation
import CoreMedia
import HerdrVoiceHelperKit

final class ChosenMicrophone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let uid: String
    /// The device's name as the settings keep it, for the event log.
    let name: String
    /// What this recording heard, in 16 kHz mono.
    let sink = SampleSink()
    /// The session's queue: `open()` and `close()` run here.
    let queue = DispatchQueue(label: "local.herdr-voice.chosen-microphone")
    private let buffers = DispatchQueue(label: "local.herdr-voice.chosen-microphone.buffers")
    private let session = AVCaptureSession()
    /// The last buffer's format description and the AVAudioFormat made from it (only touched on `buffers`). More than two
    /// channels with no channel layout get an unlabelled one (`CaptureFormat`): without it there is no AVAudioFormat, and
    /// every buffer was dropped here.
    private var lastDescription: CMFormatDescription?
    private var lastFormat: AVAudioFormat?
    private var layoutAdded = false

    struct Failure: Error { let words: String }
    struct Format { let rate: Double; let channels: Int }

    init(uid: String, name: String) { self.uid = uid; self.name = name }

    /// On `queue`: finds the device, wires the session and starts it. The device's format on success.
    func open() -> Result<Format, Failure> {
        guard let device = AVCaptureDevice(uniqueID: uid) else { return .failure(Failure(words: "there is no capture device with its UID")) }
        guard device.hasMediaType(.audio) else { return .failure(Failure(words: "it is not a microphone for AVFoundation")) }
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) } catch {
            return .failure(Failure(words: "it could not be opened: \(error.localizedDescription)"))
        }
        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: buffers)
        session.beginConfiguration()
        guard session.canAddInput(input) else { session.commitConfiguration(); return .failure(Failure(words: "the capture session refused it")) }
        session.addInput(input)
        guard session.canAddOutput(output) else {
            session.commitConfiguration(); return .failure(Failure(words: "the capture session refused its output"))
        }
        session.addOutput(output)
        session.commitConfiguration()
        session.startRunning()
        guard session.isRunning else { return .failure(Failure(words: "the capture session did not start")) }
        var format = Format(rate: 0, channels: 0)
        if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(device.activeFormat.formatDescription)?.pointee {
            format = Format(rate: asbd.mSampleRate, channels: Int(asbd.mChannelsPerFrame))
        }
        return .success(format)
    }

    /// Stops the session on its queue, after whatever is running there; returns at once.
    func close() {
        queue.async { [session] in
            if session.isRunning { session.stopRunning() }
            for o in session.outputs { session.removeOutput(o) }
            for i in session.inputs { session.removeInput(i) }
        }
    }

    // On `buffers`.
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
        if lastDescription == nil || !CMFormatDescriptionEqual(description, otherFormatDescription: lastDescription) {
            lastDescription = description
            let made = CaptureFormat.make(description)
            lastFormat = made?.format
            layoutAdded = made?.layoutAdded ?? false
        }
        guard let format = lastFormat else { return }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        pcm.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                                  into: pcm.mutableAudioBufferList)
        guard status == noErr else { return }
        sink.add(pcm, layoutAdded: layoutAdded)
    }
}
