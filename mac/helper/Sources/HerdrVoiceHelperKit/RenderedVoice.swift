import Foundation

// The rendered voice: a line is cut into pieces at sentence ends, each piece is rendered to a sound file in the system voice
// first (`say -o`, which was seen to give the whole sound every time), and the pieces are played back to back. A pause can
// only fall between pieces, so never in the middle of a sentence. The rules here are tested without sound: the renderer
// and the player are given from outside (`SystemVoiceRenderer` and the app's player; made-up ones in the tests).

/// One piece of a line: its text and where it is in the full line (UTF-16 units).
public struct SpeechPiece: Equatable, Sendable {
    public var range: NSRange
    public var text: String
    public init(range: NSRange, text: String) { self.range = range; self.text = text }
    public var end: Int { range.location + range.length }
}

/// A line cut into pieces. Every character belongs to exactly one piece, in order. Cuts fall at sentence starts
/// (Foundation's sentence enumeration, any script); a sentence longer than `longest` is cut again at the clause punctuation
/// nearest its middle (comma, semicolon, colon, a dash, and their full-width forms), again and again while a part is
/// still too long; with none it stays whole. A piece with no letter or digit (only punctuation, spaces, emoji) is joined to
/// the piece before it (to the next one when it is first). A line with no letter or digit at all is one piece.
public enum SpeechPieces {
    /// About this many UTF-16 units and a sentence is cut at a clause.
    public static let longest = 220

    public static func split(_ line: String, longest: Int = SpeechPieces.longest) -> [SpeechPiece] {
        let ns = line as NSString
        let n = ns.length
        guard n > 0 else { return [] }
        var starts = [0]
        ns.enumerateSubstrings(in: NSRange(location: 0, length: n), options: [.bySentences, .substringNotRequired]) { _, r, _, _ in
            if r.location > starts[starts.count - 1], r.location < n { starts.append(r.location) }
        }
        let sentences = zip(starts, starts.dropFirst() + [n]).map { NSRange(location: $0, length: $1 - $0) }
        let cut = sentences.flatMap { clauses($0, ns, longest) }
        return joinLetterless(cut, ns).map { SpeechPiece(range: $0, text: ns.substring(with: $0)) }
    }

    /// A range cut at the clause punctuation nearest its middle while it is longer than `longest`.
    static func clauses(_ r: NSRange, _ ns: NSString, _ longest: Int) -> [NSRange] {
        guard r.length > longest else { return [r] }
        let end = r.location + r.length, middle = r.location + r.length / 2
        var best: Int?
        for i in r.location..<end where isClauseMark(ns, i) {
            var p = i + 1
            while p < end, isSpace(ns.character(at: p)) { p += 1 }
            guard p > r.location, p < end else { continue }
            if best == nil || abs(p - middle) < abs(best! - middle) { best = p }
        }
        guard let p = best else { return [r] }
        return clauses(NSRange(location: r.location, length: p - r.location), ns, longest)
            + clauses(NSRange(location: p, length: end - p), ns, longest)
    }

    /// Comma, semicolon, colon (not between two digits, as in 1,000 or 10:30), the full-width forms and the ideographic
    /// comma, an en or em dash, and a hyphen with a space on both sides.
    static func isClauseMark(_ ns: NSString, _ i: Int) -> Bool {
        let c = ns.character(at: i)
        func digit(_ k: Int) -> Bool { k >= 0 && k < ns.length && (48...57).contains(ns.character(at: k)) }
        func space(_ k: Int) -> Bool { k >= 0 && k < ns.length && isSpace(ns.character(at: k)) }
        switch c {
        case 0x2C, 0x3A, 0x3B: return !(digit(i - 1) && digit(i + 1))       // , : ;
        case 0xFF0C, 0xFF1A, 0xFF1B, 0x3001: return true                       // ， ： ； 、
        case 0x2013, 0x2014: return true                                       // – —
        case 0x2D: return space(i - 1) && space(i + 1)                         // " - "
        default: return false
        }
    }

    static func isSpace(_ unit: unichar) -> Bool {
        guard let s = Unicode.Scalar(unit) else { return false }   // half of a surrogate pair
        return s.properties.isWhitespace
    }

    static func hasLetterOrDigit(_ r: NSRange, _ ns: NSString) -> Bool {
        LineReading.holdsLetterOrDigit(ns.substring(with: r), from: 0)
    }

    static func joinLetterless(_ ranges: [NSRange], _ ns: NSString) -> [NSRange] {
        var out: [NSRange] = []
        var front: NSRange?
        for var r in ranges {
            if hasLetterOrDigit(r, ns) {
                if let f = front { r = NSUnionRange(f, r); front = nil }
                out.append(r)
            } else if let last = out.last {
                out[out.count - 1] = NSUnionRange(last, r)
            } else {
                front = front.map { NSUnionRange($0, r) } ?? r
            }
        }
        if let f = front { out.append(f) }
        return out
    }
}

/// How far a line has been heard while a rendered piece plays: the start of the piece plus a share of it in proportion to
/// the time played, moved forward to the end of the word that share ends in, never past the piece's end and never inside
/// a surrogate pair. UTF-16 units in the full line.
public enum HeardEstimate {
    public static func position(line: String, piece: NSRange, played: Double, duration: Double) -> Int {
        let ns = line as NSString
        let start = max(0, min(piece.location, ns.length))
        let end = max(start, min(piece.location + piece.length, ns.length))
        guard duration > 0, played > 0, end > start else { return start }
        let share = min(played / duration, 1)
        let p = start + Int((Double(end - start) * share).rounded(.down))
        guard p > start else { return start }
        guard p < end else { return end }
        var out = p
        ns.enumerateSubstrings(in: NSRange(location: start, length: end - start), options: [.byWords, .substringNotRequired]) { _, w, _, stop in
            if w.location < p, p < w.location + w.length { out = w.location + w.length; stop.pointee = true }
            else if w.location >= p { stop.pointee = true }
        }
        if out > 0, out < ns.length, (0xDC00...0xDFFF).contains(ns.character(at: out)),
           (0xD800...0xDBFF).contains(ns.character(at: out - 1)) { out += 1 }
        return min(out, end)
    }
}

/// One piece rendered, ready to play.
public struct RenderedPiece: Equatable, Sendable {
    /// The sound to play: a WAV file, with long silence at its ends trimmed.
    public var sound: Data
    /// How long `sound` plays.
    public var seconds: Double
    /// How long the rendered file was, before trimming.
    public var renderedSeconds: Double
    public var renderMs: Int
    /// Silence (below -50 dBFS) at the start and the end of the rendered file, before trimming.
    public var leadingSilenceMs: Int
    public var trailingSilenceMs: Int

    public init(sound: Data, seconds: Double, renderedSeconds: Double? = nil, renderMs: Int,
                leadingSilenceMs: Int = 0, trailingSilenceMs: Int = 0) {
        self.sound = sound; self.seconds = seconds; self.renderedSeconds = renderedSeconds ?? seconds
        self.renderMs = renderMs; self.leadingSilenceMs = leadingSilenceMs; self.trailingSilenceMs = trailingSilenceMs
    }
}

/// Renders pieces of a line to sound, one at a time, in the order asked.
@MainActor
public protocol PieceRendering: AnyObject {
    /// A line starts: a fresh private place for its sound.
    func beginLine()
    /// Renders one piece's text. `done` comes once, on the main actor, unless the line ends first.
    func render(_ text: String, done: @escaping @MainActor (Result<RenderedPiece, SpeechFileError>) -> Void)
    /// The line ended or was stopped: a render going on is dropped (its `done` never comes) and the line's files are
    /// removed. Safe to call more than once.
    func endLine()
}

/// Plays rendered pieces, one at a time.
@MainActor
public protocol PiecePlaying: AnyObject {
    /// A line starts: the device is picked for it. Returns what the log's speak line adds about where it plays.
    func beginLine() -> String
    /// Plays one sound from its start. `done` comes once when it has played to its end, never after `stop`. Returns why it
    /// cannot play, or nil when it plays.
    func play(_ piece: RenderedPiece, done: @escaping @MainActor () -> Void) -> String?
    func pause()
    func resume()
    func stop()
    /// Seconds of the current sound played; 0 when none plays.
    var played: Double { get }
}

/// The voice the app reads lines in: rendered pieces played back to back (see the top of this file). The first piece plays
/// as soon as it is rendered; the next ones are rendered while earlier ones play, one at a time, in order. When the next
/// piece is not ready as one ends, the voice waits for it (that pause falls at a sentence end) and logs how long. A piece
/// that cannot be rendered or played hands the rest of the line, from that piece on, to `live` (the system voice read
/// live, with its own read-on net); before any sound that is the whole line. The client sees one line, ended once.
@MainActor
public final class RenderedVoice: VoiceOutput {
    public var onFinish: (() -> Void)?
    /// One line per event for the app's event log: counts and timings, never the text.
    public var log: (String) -> Void = { _ in }
    /// For the probe: the time from `speak` to the first sound of a line, in ms.
    public var onFirstSound: ((Int) -> Void)?
    public private(set) var isBusy = false
    public private(set) var isPaused = false
    /// For the probe, kept after the line ends: how far the last line was heard (UTF-16) and whether part of it was read live.
    public private(set) var lastHeard = 0
    public private(set) var lastWentLive = false
    /// For the probe: each wait between pieces of the last line, in ms.
    public private(set) var waits: [Int] = []

    private let renderer: PieceRendering
    private let player: PiecePlaying
    private let live: VoiceOutput
    private let clock: () -> Double

    private var line = ""
    private var pieces: [SpeechPiece] = []
    private var ready: [Int: RenderedPiece] = [:]
    private var nextRender = 0
    private var rendering = false
    /// The first piece that could not be rendered.
    private var failedAt: Int?
    private var nextPlay = 0
    private var playing: (index: Int, seconds: Double)?
    /// Where the live voice took over, in the full line.
    private var liveFrom: Int?
    /// The end of the pieces played to their end.
    private var heardBase = 0
    private var generation = 0
    private var startedAt = 0.0
    private var firstSoundMs: Int?
    private var waitingSince: Double?

    /// `clock`: seconds, only ever compared with itself (made up in the tests).
    public init(renderer: PieceRendering, player: PiecePlaying, live: VoiceOutput,
                clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.renderer = renderer; self.player = player; self.live = live; self.clock = clock
    }

    private var length: Int { (line as NSString).length }

    public var progress: VoiceProgress? {
        guard isBusy else { return nil }
        return VoiceProgress(text: line, heardText: (line as NSString).substring(to: heard()))
    }

    private func heard() -> Int {
        if let from = liveFrom {
            let h = live.progress.map { ($0.heardText as NSString).length } ?? 0
            return min(from + h, length)
        }
        if let p = playing {
            return HeardEstimate.position(line: line, piece: pieces[p.index].range, played: player.played, duration: p.seconds)
        }
        return heardBase
    }

    public func speak(_ text: String) {
        if isBusy { log("voice: speak over a line still busy (\(where_()))") }
        _ = halt()   // the client never speaks over a line; if it ever did, the old one ends without a second onFinish
        generation += 1
        line = text; pieces = SpeechPieces.split(text)
        ready = [:]; nextRender = 0; rendering = false; failedAt = nil; nextPlay = 0; playing = nil; liveFrom = nil
        heardBase = 0; firstSoundMs = nil; waitingSince = nil; waits = []; lastHeard = 0; lastWentLive = false
        isBusy = true; isPaused = false
        startedAt = clock()
        let on = player.beginLine()
        guard !pieces.isEmpty else {
            log("voice: speak (rendered), \(EventLog.size(text)), nothing to render; read live")
            goLive(from: 0)
            return
        }
        log("voice: speak (rendered), \(EventLog.size(text)), \(pieces.count) piece\(pieces.count == 1 ? "" : "s")\(on)")
        renderer.beginLine()
        renderNext()
    }

    public func pause() {
        guard isBusy, !isPaused else { return }
        log("voice: pause (\(where_()))")
        isPaused = true
        if liveFrom != nil { live.pause() } else if playing != nil { player.pause() } else { waitingSince = nil }
    }

    public func resume() {
        guard isPaused else { return }
        log("voice: resume (\(where_()))")
        isPaused = false
        if liveFrom != nil { live.resume() } else if playing != nil { player.resume() } else { advance() }
    }

    /// Stops for good.
    public func stop() {
        if isBusy { log("voice: stop (\(where_()))") }
        if halt() { onFinish?() }
    }

    // MARK: the sequence

    private func renderNext() {
        guard isBusy, failedAt == nil, !rendering, nextRender < pieces.count else { return }
        let i = nextRender, g = generation
        nextRender += 1
        rendering = true
        renderer.render(pieces[i].text) { [weak self] result in self?.rendered(i, result, g) }
    }

    private func rendered(_ i: Int, _ result: Result<RenderedPiece, SpeechFileError>, _ g: Int) {
        guard g == generation, isBusy else { return }
        rendering = false
        let piece = pieces[i]
        switch result {
        case .success(let r):
            ready[i] = r
            let trimmed = Int(((r.renderedSeconds - r.seconds) * 1000).rounded())
            log("voice: piece \(i + 1) of \(pieces.count) rendered, \(piece.range.length) chars, render \(r.renderMs) ms, "
                + "sound \(Self.seconds(r.seconds)) s" + (trimmed > 0 ? " (\(trimmed) ms of silence trimmed)" : ""))
        case .failure(let e):
            failedAt = i
            log("voice: piece \(i + 1) of \(pieces.count) could not be rendered (\(e.why)); the rest of the line, from char "
                + "\(piece.range.location), will be read live")
        }
        advance()
        renderNext()
    }

    /// Plays the next piece, hands the rest to the live voice, finishes, or waits: whichever is due.
    private func advance() {
        guard isBusy, !isPaused, playing == nil, liveFrom == nil else { return }
        guard nextPlay < pieces.count else { finishLine(); return }
        if let r = ready.removeValue(forKey: nextPlay) {
            if let since = waitingSince {
                let ms = Int(((clock() - since) * 1000).rounded())
                waits.append(ms)
                log("voice: waited \(ms) ms for piece \(nextPlay + 1) of \(pieces.count)")
                waitingSince = nil
            }
            play(nextPlay, r)
        } else if failedAt == nextPlay {
            waitingSince = nil
            goLive(from: pieces[nextPlay].range.location)
        } else if nextPlay > 0, waitingSince == nil {
            waitingSince = clock()
        }
    }

    private func play(_ i: Int, _ r: RenderedPiece) {
        let g = generation
        playing = (i, r.seconds)
        if let why = player.play(r, done: { [weak self] in self?.pieceEnded(i, g) }) {
            playing = nil
            failedAt = i
            log("voice: piece \(i + 1) of \(pieces.count) could not be played (\(why)); the rest of the line, from char "
                + "\(pieces[i].range.location), is read live")
            goLive(from: pieces[i].range.location)
            return
        }
        if firstSoundMs == nil {
            let ms = Int(((clock() - startedAt) * 1000).rounded())
            firstSoundMs = ms
            log("voice: first sound \(ms) ms after speak")
            onFirstSound?(ms)
        }
    }

    private func pieceEnded(_ i: Int, _ g: Int) {
        guard g == generation, isBusy, playing?.index == i else { return }
        playing = nil
        heardBase = pieces[i].end
        nextPlay = i + 1
        advance()
    }

    private func goLive(from position: Int) {
        renderer.endLine()   // nothing more is rendered for this line
        liveFrom = position
        lastWentLive = true
        let rest = (line as NSString).substring(from: position)
        let g = generation
        if position > 0 || !pieces.isEmpty {
            log("voice: reading live from char \(position) of \(length), \((rest as NSString).length) chars")
        }
        live.onFinish = { [weak self] in self?.liveEnded(g) }
        live.speak(rest)
        if isPaused { live.pause() }
    }

    private func liveEnded(_ g: Int) {
        guard g == generation, isBusy else { return }
        finishLine()
    }

    private func finishLine() {
        let wasLive = liveFrom
        // Rendered to the end: the whole line. Partly live: the rendered part (the live voice logs its own heard position).
        let heardTo = wasLive ?? heardBase
        lastHeard = heardTo
        var tail = ""
        if !waits.isEmpty { tail += ", \(waits.count) wait\(waits.count == 1 ? "" : "s") between pieces, longest \(waits.max() ?? 0) ms" }
        if let f = wasLive { tail += ", the rest read live from char \(f)" }
        log("voice: finish (rendered, \(msSinceStart()) ms, \(pieces.count) pieces, heard to char \(heardTo) of \(length), "
            + "first sound \(firstSoundMs.map { "\($0) ms" } ?? "none")\(tail))")
        if wasLive != nil { live.onFinish = nil }
        generation += 1
        isBusy = false; isPaused = false; playing = nil; liveFrom = nil; ready = [:]
        renderer.endLine()
        onFinish?()
    }

    private func halt() -> Bool {
        let was = isBusy
        if was { lastHeard = heard() }
        generation += 1
        isBusy = false; isPaused = false
        player.stop()
        playing = nil
        renderer.endLine()
        if liveFrom != nil {
            live.onFinish = nil   // its stop must not end the line a second time; stop() reports it once
            live.stop()
            liveFrom = nil
        }
        ready = [:]; waitingSince = nil
        return was
    }

    /// Where the line is, for the log.
    private func where_() -> String {
        var state: String
        if let f = liveFrom { state = "read live from char \(f)" }
        else if let p = playing { state = "playing piece \(p.index + 1) of \(pieces.count)" }
        else if nextPlay < pieces.count, firstSoundMs != nil { state = "waiting for piece \(nextPlay + 1) of \(pieces.count)" }
        else { state = "before the first sound, \(pieces.count) pieces" }
        return "rendered, \(msSinceStart()) ms, \(state), heard to char \(heard()) of \(length)"
    }

    private func msSinceStart() -> Int { Int(((clock() - startedAt) * 1000).rounded()) }

    static func seconds(_ s: Double) -> String { String(format: "%.2f", s) }
}

/// Which voice reads lines: `rendered` (the default) or `live`, the system voice read live as before. Read once at the
/// start, from the `voiceEngine` setting; no window control. `defaults write local.herdr-voice.helper voiceEngine live`.
public enum VoiceEngineSetting: String, Equatable, Sendable {
    case rendered, live

    public static let key = "voiceEngine"

    /// The engine in the settings; anything but `live` is `rendered`.
    public static func current(_ store: SettingsStore) -> VoiceEngineSetting {
        (store.object(forKey: key) as? String).flatMap(VoiceEngineSetting.init(rawValue:)) ?? .rendered
    }
}

/// `HerdrVoiceHelper --voice-render-probe [--silent] [--text "<text>"] [--out <file>]`. With `--silent` it plays nothing:
/// it cuts the text into pieces and renders each as the app would, writing the counts, times and silences. Without it the
/// text is read through the real rendered voice, with sound.
public struct VoiceRenderProbeArguments: Equatable, Sendable {
    public var silent: Bool
    /// The text; nil is `sampleText`.
    public var text: String?
    /// Where the lines go (an absolute path); nil is standard output.
    public var out: String?

    /// About 60 words in 5 sentences.
    public static let sampleText = "The morning train left a few minutes late, but nobody on board seemed to mind. "
        + "Outside the window, the fields were still covered in a thin layer of frost. "
        + "A conductor walked slowly down the aisle, checking tickets and wishing people a good day. "
        + "Somewhere near the back, a child was laughing at a picture book. "
        + "By sunrise, the train had made up the lost time."

    public init(silent: Bool, text: String? = nil, out: String? = nil) {
        self.silent = silent; self.text = text; self.out = out
    }

    public static func parse(_ args: [String]) -> Result<VoiceRenderProbeArguments, MicrophoneProbeArguments.Wrong> {
        var silent = false, text: String?, out: String?, seen = false
        var i = 0
        func value() -> String? {
            guard i + 1 < args.count, !args[i + 1].hasPrefix("--"), !args[i + 1].isEmpty else { return nil }
            i += 1
            return args[i]
        }
        while i < args.count {
            let flag = args[i]
            switch flag {
            case "--voice-render-probe":
                guard !seen else { return .failure(.init(words: "--voice-render-probe is given twice")) }
                seen = true
            case "--silent":
                silent = true
            case "--text":
                guard let v = value() else { return .failure(.init(words: "--text needs a text")) }
                text = v
            case "--out":
                guard let v = value(), v.hasPrefix("/") else { return .failure(.init(words: "--out needs an absolute file path")) }
                out = v
            default:
                return .failure(.init(words: "unknown argument \(flag)"))
            }
            i += 1
        }
        return .success(VoiceRenderProbeArguments(silent: silent, text: text, out: out))
    }
}
