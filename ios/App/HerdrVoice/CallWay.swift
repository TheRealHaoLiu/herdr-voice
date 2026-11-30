// The call way: each recording is wrapped in an outgoing call of the app's own that goes
// nowhere, so that the phone hands the app the headset's hands-free microphone and a press of the headset's button ends the
// call. Two implementations of `CallFramework` (Core): the system's call framework, and a stand-in for the simulator and the
// tests. The order of steps is `HeadsetFlow` in Core; this file only carries out the framework's two requests and reports
// every answer by name.
//
// What this relies on (Apple's documentation, CallKit): `CXCallController.request(_:)` with a `CXStartCallAction` asks for the
// call; the provider's `perform` for it is where the audio session's category is set (not activated: the system activates it);
// `provider(_:didActivate:)` says the audio session is the app's to use; `reportOutgoingCall(with:startedConnectingAt:)` and
// `reportOutgoingCall(with:connectedAt:)` say the call is connecting and connected, so it never rings; a press of the headset's
// button or the call screen's End arrives as `CXEndCallAction`; `CXProviderConfiguration.includesCallsInRecents = false` keeps
// the call out of the list of recent calls. The background mode `voip` is listed in Info.plist because a report on the maker's
// forum says a start request from the background is refused without it; whether the phone needs it is for the phone to show.
import AVFoundation
import CallKit
import Foundation
import HerdrVoiceCore

/// The system's call framework.
final class CallKitFramework: NSObject, CXProviderDelegate, CallFramework {
    var onEvent: ((CallFrameworkEvent) -> Void)?
    var log: (String) -> Void = { _ in }
    /// Sets the audio session's category for the call; run in the start handler, before the system activates the session.
    var configureAudio: () -> Void = {}
    private let provider: CXProvider
    private let controller = CXCallController()
    private var callId: UUID?
    private var appAskedToEnd = false
    private var name = ""

    override init() {
        let c = CXProviderConfiguration()
        c.supportsVideo = false
        c.maximumCallGroups = 1
        c.maximumCallsPerCallGroup = 1
        c.supportedHandleTypes = [.generic]
        c.includesCallsInRecents = false   // not in the list of recent calls
        provider = CXProvider(configuration: c)
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    private static func describe(_ error: Error) -> String {
        let e = error as NSError
        return "\(e.domain) \(e.code): \(e.localizedDescription)"
    }

    func requestStart(name: String) {
        let id = UUID()
        callId = id; appAskedToEnd = false; self.name = name
        let action = CXStartCallAction(call: id, handle: CXHandle(type: .generic, value: name))
        action.isVideo = false
        log("callkit: request(CXStartCallAction) sent")
        controller.request(CXTransaction(action: action)) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.log("callkit: request(CXStartCallAction) answered with an error: \(Self.describe(error))")
                    self.callId = nil
                    self.onEvent?(.requestAnswered(error: Self.describe(error)))
                } else {
                    self.log("callkit: request(CXStartCallAction) answered: ok")
                    self.onEvent?(.requestAnswered(error: nil))
                }
            }
        }
    }

    func requestEnd() {
        guard let id = callId else {
            log("callkit: no call to end")
            DispatchQueue.main.async { self.onEvent?(.ended(byPerson: false)) }
            return
        }
        appAskedToEnd = true
        log("callkit: request(CXEndCallAction) sent")
        controller.request(CXTransaction(action: CXEndCallAction(call: id))) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    self.log("callkit: request(CXEndCallAction) answered with an error: \(Self.describe(error))")
                    self.provider.reportCall(with: id, endedAt: Date(), reason: .failed)
                    self.callId = nil
                    self.onEvent?(.ended(byPerson: false))
                } else {
                    self.log("callkit: request(CXEndCallAction) answered: ok")
                }
            }
        }
    }

    // MARK: CXProviderDelegate

    func providerDidBegin(_ provider: CXProvider) { log("callkit: providerDidBegin") }

    func providerDidReset(_ provider: CXProvider) {
        log("callkit: providerDidReset")
        callId = nil
        onEvent?(.ended(byPerson: false))
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        log("callkit: perform CXStartCallAction")
        configureAudio()
        let update = CXCallUpdate()
        update.localizedCallerName = name
        update.remoteHandle = action.handle
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        provider.reportCall(with: action.callUUID, updated: update)
        action.fulfill()
        log("callkit: CXStartCallAction fulfilled")
        // an outgoing call that is connected at once: it never rings
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: Date())
        provider.reportOutgoingCall(with: action.callUUID, connectedAt: Date())
        log("callkit: reported connecting and connected")
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        let byPerson = !appAskedToEnd
        log("callkit: perform CXEndCallAction (\(byPerson ? "not asked for by the app: the headset's button or the call screen" : "asked for by the app"))")
        action.fulfill()
        callId = nil
        onEvent?(.ended(byPerson: byPerson))
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        log("callkit: perform CXSetMutedCallAction (muted \(action.isMuted))")
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        log("callkit: perform CXSetHeldCallAction (on hold \(action.isOnHold))")
        action.fulfill()
    }

    func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        log("callkit: timedOutPerforming \(type(of: action))")
        onEvent?(.ended(byPerson: false))
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        log("callkit: provider didActivate the audio session (route: \(AudioRouteText.describe(audioSession)))")
        onEvent?(.audioActive)
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        log("callkit: provider didDeactivate the audio session")
        onEvent?(.audioDeactivated)
    }
}

/// The simulator's stand-in and the tests': the same answers, on timers, with the failures chosen by debug steps.
final class StubCallFramework: CallFramework {
    enum Mode: String { case ok, refuse, noAudio, endsByItself }
    var onEvent: ((CallFrameworkEvent) -> Void)?
    var log: (String) -> Void = { _ in }
    var mode = Mode.ok
    private var live = false

    private func later(_ seconds: Double, _ work: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func requestStart(name: String) {
        log("callkit (stand-in): request(CXStartCallAction) sent, mode \(mode.rawValue)")
        if mode == .refuse {
            later(0.05) { self.log("callkit (stand-in): request answered with an error"); self.onEvent?(.requestAnswered(error: "stand-in: refused")) }
            return
        }
        live = true
        later(0.05) { self.log("callkit (stand-in): request answered: ok"); self.onEvent?(.requestAnswered(error: nil)) }
        if mode == .noAudio { return }
        later(0.3) {
            guard self.live else { return }
            self.log("callkit (stand-in): provider didActivate the audio session")
            self.onEvent?(.audioActive)
        }
        if mode == .endsByItself {
            later(1.2) {
                guard self.live else { return }
                self.live = false
                self.log("callkit (stand-in): the system ended the call")
                self.onEvent?(.ended(byPerson: false)); self.onEvent?(.audioDeactivated)
            }
        }
    }

    func requestEnd() {
        log("callkit (stand-in): request(CXEndCallAction) sent")
        guard live else { later(0.05) { self.onEvent?(.ended(byPerson: false)) }; return }
        live = false
        later(0.1) { self.log("callkit (stand-in): perform CXEndCallAction (asked for by the app)"); self.onEvent?(.ended(byPerson: false)) }
        later(0.25) { self.log("callkit (stand-in): provider didDeactivate the audio session"); self.onEvent?(.audioDeactivated) }
    }

    /// Debug step `hangup`: the person presses the headset's button, or End on the call screen.
    func personHangsUp() {
        guard live else { log("callkit (stand-in): no call to hang up"); return }
        live = false
        log("callkit (stand-in): perform CXEndCallAction (not asked for by the app: the headset's button or the call screen)")
        onEvent?(.ended(byPerson: true))
        later(0.15) { self.log("callkit (stand-in): provider didDeactivate the audio session"); self.onEvent?(.audioDeactivated) }
    }
}

/// Hands the flow's steps to the app (the runner's effects must not be main-actor isolated; the app's handler is).
final class FlowEffectsBridge: HeadsetFlowEffects {
    var handler: (HeadsetStep) -> Void = { _ in }
    func perform(_ step: HeadsetStep) { handler(step) }
}
