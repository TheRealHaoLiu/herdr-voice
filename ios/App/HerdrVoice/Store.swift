import Foundation
import HerdrVoiceCore

/// A machine the person added. Only public facts are kept here: the address, the account and the
/// pinned host keys. The private key is not here and never passes through this file.
struct SavedMachine: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var host: String
    var port: Int = 22
    var user: String
    /// OpenSSH public key lines the machine may present. Pinned: nothing else is trusted.
    var hostKeys: [String]
    /// Other addresses to try when `host` does not answer.
    var altHosts: [String] = []
    var coreId: String?

    var endpoint: SSHEndpoint { SSHEndpoint(host: host, port: port, user: user) }
    var endpoints: [SSHEndpoint] { ([host] + altHosts).map { SSHEndpoint(host: $0, port: port, user: user) } }
    var address: String { port == 22 ? "\(user)@\(host)" : "\(user)@\(host):\(port)" }
}

enum ThreadListMode: String, CaseIterable, Identifiable {
    case status, hierarchy
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// What the app remembers on the phone. No secrets.
enum Store {
    private static let d = UserDefaults.standard

    static var machines: [SavedMachine] {
        get { (d.data(forKey: "machines")).flatMap { try? JSONDecoder().decode([SavedMachine].self, from: $0) } ?? [] }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "machines") }
    }
    /// Identifies this installed copy in the shared notes.
    static let deviceId: String = {
        if let c = d.string(forKey: "deviceId") { return c }
        let c = "ios-" + UUID().uuidString.prefix(8).lowercased()
        d.set(c, forKey: "deviceId"); return c
    }()
    static var deviceName: String {
        get { d.string(forKey: "deviceName") ?? "iPhone" }
        set { d.set(newValue, forKey: "deviceName") }
    }
    static var keep: Int { get { d.object(forKey: "keep") as? Int ?? 50 } set { d.set(newValue, forKey: "keep") } }
    static var days: Int { get { d.object(forKey: "days") as? Int ?? 7 } set { d.set(newValue, forKey: "days") } }
    /// Minutes with no speech in either direction before the app lets go of the background session. 0 = never.
    static var quietMinutes: Int { get { d.object(forKey: "quiet") as? Int ?? 30 } set { d.set(newValue, forKey: "quiet") } }
    /// Drop phantom voice messages (near-silent clips, "thank you", "yeah"...) instead of sending them. On by default.
    static var phantomGuard: Bool { get { d.object(forKey: "phantomGuard") as? Bool ?? true } set { d.set(newValue, forKey: "phantomGuard") } }
    /// The phrase that means yes. Stored as typed; Core trims, caps and defaults it.
    static var yesPhrase: String { get { d.string(forKey: "yesPhrase") ?? "" } set { d.set(newValue, forKey: "yesPhrase") } }
    /// Mute for the whole app: nothing is read aloud and lines stay unheard.
    static var muted: Bool { get { d.bool(forKey: "muted") } set { d.set(newValue, forKey: "muted") } }
    /// Announcements are read aloud in any thread. On by default.
    static var announcements: Bool { get { d.object(forKey: "announcements") as? Bool ?? true } set { d.set(newValue, forKey: "announcements") } }
    /// Take sounds that are never words ("um", "uh") out of a spoken message before it is sent. On by default.
    /// Talk from the headset button: a trial, off at first. Its price: other apps' audio stops.
    static var headsetButton: Bool { get { d.bool(forKey: "headsetButton") } set { d.set(newValue, forKey: "headsetButton") } }
    /// Keep idle silence off the headset: the silent keep-alive loop plays through the phone's speaker while the app only waits.
    /// On unless the person turned it off. A key of its own: the older key held the value of a trial and is not read.
    static var idleSilenceOnSpeaker: Bool {
        get { d.object(forKey: "idleSilenceOffHeadset") as? Bool ?? true }
        set { d.set(newValue, forKey: "idleSilenceOffHeadset") }
    }
    /// One press of the headset button starts a recording (and the next press sends one the screen began). Off at first: where an
    /// accessory sends play and pause by itself, such as a car, it would start recordings.
    static var onePressStarts: Bool { get { d.object(forKey: "onePressStarts") as? Bool ?? false } set { d.set(newValue, forKey: "onePressStarts") } }
    /// What was typed in each thread and not sent (`Drafts` in Core), by thread id.
    static var drafts: Drafts {
        get { Drafts.decode(d.data(forKey: "drafts")) }
        set { d.set(newValue.encoded(), forKey: "drafts") }
    }
    /// The thread's name said at a press: on at first.
    static var headsetName: Bool { get { d.object(forKey: "headsetName") as? Bool ?? true } set { d.set(newValue, forKey: "headsetName") } }
    /// How long a recording the headset button started may be silent before it ends by itself, in seconds; 0 = never.
    static var silenceSeconds: Int { get { d.object(forKey: "silenceSeconds") as? Int ?? SilenceRule.defaultSeconds } set { d.set(newValue, forKey: "silenceSeconds") } }
    /// What becomes of a recording a long silence ended: sent, or kept in the thread as not sent (the start choice).
    static var silenceSends: Bool { get { d.bool(forKey: "silenceSends") } set { d.set(newValue, forKey: "silenceSends") } }
    /// The phrase that stops the agent (empty means its default, "Sierra Tango").
    static var stopPhrase: String { get { d.string(forKey: "stopPhrase") ?? "" } set { d.set(newValue, forKey: "stopPhrase") } }
    /// Favourite threads, by thread id, in the order in which they were starred.
    static var favourites: [String] { get { d.stringArray(forKey: "favourites") ?? [] } set { d.set(newValue, forKey: "favourites") } }
    /// One switch per kind of notification. All on by default.
    static var notifyPermission: Bool { get { d.object(forKey: "notifyPermission") as? Bool ?? true } set { d.set(newValue, forKey: "notifyPermission") } }
    static var notifyAnnouncement: Bool { get { d.object(forKey: "notifyAnnouncement") as? Bool ?? true } set { d.set(newValue, forKey: "notifyAnnouncement") } }
    /// The explanation before the system's question about notifications was shown (or declined with Not now).
    static var notifyExplained: Bool { get { d.bool(forKey: "notifyExplained") } set { d.set(newValue, forKey: "notifyExplained") } }
    /// The first message of sessions the app started that have not reported yet, by thread id: kept so it survives the app
    /// being closed, and sent once when the session reports.
    static var firstMessages: [String: String] {
        get { (d.dictionary(forKey: "firstMessages") as? [String: String]) ?? [:] }
        set { d.set(newValue, forKey: "firstMessages") }
    }
    /// Which of the phone's Chinese voices reads Chinese in an agent's line. Mainland Mandarin to start with.
    /// Kept by the voice's own identifier; nil until the person chooses (the best installed Mandarin voice is used then).
    static var englishVoiceId: String? { get { d.string(forKey: "englishVoiceId") } set { d.set(newValue, forKey: "englishVoiceId") } }
    static var chineseVoiceId: String? { get { d.string(forKey: "chineseVoiceId") } set { d.set(newValue, forKey: "chineseVoiceId") } }
    /// Machines that have connected at least once: a first connection that fails is explained differently
    /// (the likely cause is the local network permission) from one that fails after it worked.
    static var reached: Set<String> {
        get { Set(d.stringArray(forKey: "reached") ?? []) }
        set { d.set(Array(newValue), forKey: "reached") }
    }
    /// The Hierarchy view's folded nodes (machine, space and tab), remembered over a restart.
    static var folded: Set<String> {
        get { Set(d.stringArray(forKey: "folded") ?? []) }
        set { d.set(Array(newValue).sorted(), forKey: "folded") }
    }
    /// Folders of sessions the app started, per machine id, newest first: offered again by the new session screen.
    static var recentFolders: [String: [String]] {
        get { (d.dictionary(forKey: "recentFolders") as? [String: [String]]) ?? [:] }
        set { d.set(newValue, forKey: "recentFolders") }
    }
    /// A view that is no longer offered falls back to Status.
    static var listMode: ThreadListMode { get { ThreadListMode(rawValue: d.string(forKey: "listMode") ?? "") ?? .status } set { d.set(newValue.rawValue, forKey: "listMode") } }
}

/// Where Herdr's own window keeps its spaces and tabs: the `herdr-app` note on herdr-core. Its format is
/// Herdr's own; anything unexpected simply gives no layout.
struct HerdrLayout: Equatable {
    struct Place: Equatable { var space: String; var tab: String; var order: Int }
    /// A space as the note names it: its id (what Herdr's labels carry) and its name.
    struct SpaceRef: Equatable, Identifiable { var id: String; var name: String }
    var places: [String: Place] = [:]
    var spaces: [SpaceRef] = []

    init() {}
    init(note: JSONValue) {
        var order = 0
        for space in note["spaces"]?.array ?? [] {
            let spaceName = space["name"]?.string ?? ""
            if let sid = space["id"]?.string, !sid.isEmpty { spaces.append(SpaceRef(id: sid, name: spaceName.isEmpty ? "Space \(spaces.count + 1)" : spaceName)) }
            for (i, tab) in (space["tabs"]?.array ?? []).enumerated() {
                let tabName = (tab["name"]?.string).flatMap { $0.isEmpty ? nil : $0 } ?? "Tab \(i + 1)"
                for t in Self.terminals(in: tab["root"]) {
                    places[t] = Place(space: spaceName, tab: tabName, order: order); order += 1
                }
            }
        }
    }
    private static func terminals(in node: JSONValue?) -> [String] {
        guard let node else { return [] }
        var out: [String] = []
        if let t = node["content"]?["terminal"]?.string { out.append(t) }
        for c in node["children"]?.array ?? [] { out += terminals(in: c) }
        return out
    }
}
