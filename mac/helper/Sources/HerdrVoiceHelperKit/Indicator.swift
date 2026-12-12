import CoreGraphics
import Foundation

/// A standing problem of the app, shown in the indicator while it lasts (the menu has the details).
public enum IndicatorProblem: Equatable, Sendable {
    case modelLoading
    case modelFailed
    case keyTaken
    /// herdr-core on this Mac does not answer, or `hc` is not installed (`HerdrReach`).
    case herdrNotRunning

    public var words: String {
        switch self {
        case .modelLoading: return "Speech model loading…"
        case .modelFailed: return "Speech model failed to load"
        case .keyTaken: return "Talk key taken by another app"
        case .herdrNotRunning: return "Herdr is not running"
        }
    }

    public var symbol: String { self == .modelLoading ? "hourglass" : "exclamationmark.triangle" }
}

/// What the floating indicator shows: a symbol (an SF Symbol name), a line of words and maybe a few more. Made from the
/// client's state and the app's problems, so the mapping is tested without AppKit.
public struct IndicatorState: Equatable, Sendable {
    public enum Tone: Equatable, Sendable {
        /// Nothing happening: dimmed.
        case quiet
        case active
        /// The microphone is open: its own colour.
        case recording
        /// A problem stands.
        case warning
    }

    public enum DetailKind: Equatable, Sendable {
        /// Words being said: when they do not fit, their end is shown.
        case liveWords
        /// A hint, a notice or a problem: when it does not fit, its end is cut.
        case plain
    }

    public var symbol: String
    /// The session name of the agent named (or the helper's own word: "Herdr Voice", "Recording", "Hearing…").
    public var title: String
    /// The space before the title ("space · session"); the part that is cut when the line does not fit. nil: none.
    public var space: String?
    /// The count of the focused agent's unheard lines, shown as a small button beside the title; nil: no button.
    public var count: Int?
    public var detail: String?
    public var detailKind: DetailKind
    public var tone: Tone

    public init(symbol: String, title: String, space: String? = nil, count: Int? = nil, detail: String? = nil,
                detailKind: DetailKind = .plain, tone: Tone) {
        self.symbol = symbol; self.title = title; self.space = space; self.count = count; self.detail = detail
        self.detailKind = detailKind; self.tone = tone
    }

    /// How long a notice stays before the indicator goes back to the state.
    public static let noticeSeconds: TimeInterval = 6
    /// The title when no agent has the focus in the Herdr window.
    public static let fallbackTitle = "Herdr Voice"

    /// Whose line the voice is reading.
    public enum Reading: Equatable, Sendable {
        case nothing
        /// A line of the agent whose pane has the focus.
        case focusedAgent
        /// A line of another agent.
        case anotherAgent
    }

    public struct Input: Equatable, Sendable {
        public var phase: VoiceClient.Phase
        public var muted: Bool
        /// The agent being talked to, once known.
        public var talkingTo: AgentLabel?
        public var liveWords: String
        /// The agent whose pane has the focus in the Herdr window; nil when no pane has it, the pane is not an agent, or
        /// Herdr is not running.
        public var focus: AgentLabel?
        /// How many lines of the focused agent are unheard, the one of it being read here included (`linesLeft`).
        public var unheard: Int
        public var reading: Reading
        public var notice: String?
        public var noticeAt: Date?
        /// How long this notice is shown.
        public var noticeLasts: TimeInterval
        public var problems: [IndicatorProblem]
        /// The talk key in use, as "Option+Command".
        public var key: String

        public init(phase: VoiceClient.Phase = .idle, muted: Bool = false, talkingTo: AgentLabel? = nil, liveWords: String = "",
                    focus: AgentLabel? = nil, unheard: Int = 0, reading: Reading = .nothing, notice: String? = nil,
                    noticeAt: Date? = nil, noticeLasts: TimeInterval = IndicatorState.noticeSeconds,
                    problems: [IndicatorProblem] = [], key: String) {
            self.phase = phase; self.muted = muted; self.talkingTo = talkingTo; self.liveWords = liveWords; self.focus = focus
            self.unheard = unheard; self.reading = reading; self.notice = notice; self.noticeAt = noticeAt
            self.noticeLasts = noticeLasts; self.problems = problems; self.key = key
        }
    }

    /// The person's own doing comes first (talking, then hearing), then a fresh notice, then the voice, then the rest.
    /// A standing problem takes the second line while nothing else needs it. Out of talking and hearing the title always
    /// names the agent whose pane has the focus in the Herdr window ("Herdr Voice" when none), never the agent being read,
    /// and the count of its unheard lines stands beside it. The speaker shows only while that agent's line is read.
    public static func make(_ i: Input, now: Date) -> IndicatorState {
        switch i.phase {
        case .starting, .recording:
            return IndicatorState(symbol: "mic.fill", title: i.talkingTo?.session ?? "Recording", space: i.talkingTo?.space,
                                  detail: i.liveWords.isEmpty ? nil : i.liveWords, detailKind: .liveWords, tone: .recording)
        case .hearing:
            if let a = i.talkingTo {
                return IndicatorState(symbol: "ellipsis", title: a.session, space: a.space, detail: "Hearing…", tone: .active)
            }
            return IndicatorState(symbol: "ellipsis", title: "Hearing…", tone: .active)
        case .idle:
            break
        }
        let title = i.focus?.session ?? fallbackTitle, space = i.focus?.space
        let count = i.focus != nil && i.unheard > 0 ? i.unheard : nil
        func state(_ symbol: String, _ detail: String?, _ tone: Tone) -> IndicatorState {
            IndicatorState(symbol: symbol, title: title, space: space, count: count, detail: detail, tone: tone)
        }
        if let n = i.notice, let at = i.noticeAt, now.timeIntervalSince(at) < i.noticeLasts {
            return state("text.bubble", n, .active)
        }
        let problem = i.problems.isEmpty ? nil : i.problems.map(\.words).joined(separator: "\n")
        let hint = "Hold \(i.key) to talk"
        if i.reading == .focusedAgent {
            return state("speaker.wave.2.fill", problem ?? hint, .active)
        }
        if i.muted {
            return state("speaker.slash", problem ?? "Muted. \(hint)", problem == nil ? .quiet : .warning)
        }
        if let first = i.problems.first(where: { $0 != .modelLoading }) ?? i.problems.first {
            return state(first.symbol, problem, first == .modelLoading ? .active : .warning)
        }
        return state("waveform", hint, .quiet)
    }

    /// When the indicator must look again because a notice runs out; nil when none is showing.
    public static func noticeEnds(_ i: Input, now: Date) -> Date? {
        guard i.phase == .idle, i.notice != nil, let at = i.noticeAt else { return nil }
        let end = at.addingTimeInterval(i.noticeLasts)
        return end > now ? end : nil
    }
}

extension IndicatorState.Input {
    /// The client's side of the input.
    @MainActor
    public init(client c: VoiceClient, problems: [IndicatorProblem], key: String) {
        let focused = c.focusedAgent
        let reading: IndicatorState.Reading = c.readingThread == nil ? .nothing
            : c.readingThread == focused?.address.description ? .focusedAgent : .anotherAgent
        self.init(phase: c.phase, muted: c.muted, talkingTo: c.talkingTo, liveWords: c.liveWords, focus: focused?.label,
                  unheard: focused.map { c.linesLeft($0.address) } ?? 0, reading: reading, notice: c.lastNotice,
                  noticeAt: c.lastNoticeAt, noticeLasts: c.lastNoticeLasts, problems: problems, key: key)
    }
}

/// Where the indicator goes on the screens. Frames are in screen coordinates (origin at the bottom left); screens are their
/// visible frames (without the menu bar and the Dock).
public enum IndicatorPlacement {
    /// The gap kept from the screen's edges.
    public static let margin: CGFloat = 16

    /// The bottom right of the main screen.
    public static func standard(size: CGSize, main: CGRect) -> CGRect {
        CGRect(x: main.maxX - margin - size.width, y: main.minY + margin, width: size.width, height: size.height)
    }

    /// The saved place when it is on a screen (pulled fully onto it), else the standard place.
    public static func restore(size: CGSize, saved: CGRect?, screens: [CGRect], main: CGRect) -> CGRect {
        guard let saved, let screen = screen(for: saved, among: screens) else { return standard(size: size, main: main) }
        return resized(saved, to: size, on: screen)
    }

    /// The screen a frame is on: the one holding its centre, else the one it overlaps most; nil when it is off every screen.
    public static func screen(for frame: CGRect, among screens: [CGRect]) -> CGRect? {
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        if let s = screens.first(where: { $0.contains(centre) }) { return s }
        let overlaps = screens.map { ($0, $0.intersection(frame)) }.filter { !$0.1.isNull && $0.1.width * $0.1.height > 0 }
        return overlaps.max { $0.1.width * $0.1.height < $1.1.width * $1.1.height }?.0
    }

    /// The frame at a new size, keeping in place the corner nearest the screen's edges (bottom right stays bottom right, so
    /// the panel grows up and to the left there), kept on the screen.
    public static func resized(_ frame: CGRect, to size: CGSize, on screen: CGRect) -> CGRect {
        let x = frame.midX > screen.midX ? frame.maxX - size.width : frame.minX
        let y = frame.midY < screen.midY ? frame.minY : frame.maxY - size.height
        return kept(CGRect(x: x, y: y, width: size.width, height: size.height), on: screen)
    }

    /// Moved just enough to be fully on the screen.
    public static func kept(_ r: CGRect, on screen: CGRect) -> CGRect {
        var o = r.origin
        o.x = min(max(o.x, screen.minX), screen.maxX - r.width)
        o.y = min(max(o.y, screen.minY), screen.maxY - r.height)
        return CGRect(origin: o, size: r.size)
    }
}
