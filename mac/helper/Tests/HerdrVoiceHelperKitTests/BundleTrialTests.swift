import Darwin
import Foundation
@testable import HerdrVoiceHelperKit
import XCTest

/// A trial of a BUILT bundle's server kit, run the way the helper runs it (`ServerKit`, `ServerRuntime`, `ServerLaunch`,
/// `ServerSupervisor`, `ServerPairing`, the speech link), without launching the app. Skipped unless
/// `HERDR_VOICE_TRIAL_APP` names a built `HerdrVoiceHelper.app`. It uses the server tests' stand-in `hc`
/// (`server/tests/hc`, through `HERDR_VOICE_HC`), throwaway state, data, home and config folders, and a free port; the real
/// `hc`, state folder and data folder are never used. It writes what it saw to `trial.log` in its scratch folder (never
/// the access key or a pairing code).
final class BundleTrialTests: XCTestCase {
    func testTheBuiltBundlesServerRunsAsTheHelperRunsIt() async throws {
        guard let app = ProcessInfo.processInfo.environment["HERDR_VOICE_TRIAL_APP"], !app.isEmpty else {
            throw XCTSkip("set HERDR_VOICE_TRIAL_APP to a built HerdrVoiceHelper.app")
        }
        let fm = FileManager.default
        let stamp = UUID().uuidString.lowercased().prefix(8)
        // the stand-in hc accepts only a fake hosts folder under the server tests' cache
        let serverCache = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches/herdr-voice-monorepo-build/server")
        let fake = serverCache.appendingPathComponent("trial-bundle-\(stamp)/fake")
        let root = TestBed.cacheRoot.appendingPathComponent("trial-bundle-\(stamp)")
        let home = root.appendingPathComponent("home"), stateDir = root.appendingPathComponent("state")
        let localData = fake.appendingPathComponent("hosts/local/data")
        for d in [home, stateDir, fake.appendingPathComponent("hosts/local/home"), localData] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        let config = root.appendingPathComponent("config.json")
        try Data("{}".utf8).write(to: config)
        var report: [String] = []
        func say(_ s: String) { report.append(s); print("trial: " + s) }
        defer { try? Data((report.joined(separator: "\n") + "\n").utf8).write(to: root.appendingPathComponent("trial.log")) }

        let resources = URL(fileURLWithPath: app).appendingPathComponent("Contents/Resources")
        let kit = try XCTUnwrap(ServerKit.inBundle(resources: resources), "the bundle carries no complete server kit")
        let runtime = try XCTUnwrap(ServerRuntime.find(kit: kit, home: home.path), "no bun")
        say("kit: \(kit.root.path)")
        say("runtime: \(runtime)")
        let state = ServerStateFolder(folder: stateDir)
        let port = try freePort()
        try ServerSettings.save(port: port, in: state)
        say("port: \(port) (saved in the throwaway state folder, as the settings window saves it)")

        let hc = TestBed.repo.appendingPathComponent("server/tests/hc").path
        // what the helper would have been started with, in this trial: a sealed home, the stand-in hc
        let base = ["HOME": home.path, "LANG": "en_US.UTF-8", "TMPDIR": root.path + "/", "HC_FAKE_DIR": fake.path,
                    "HERDR_VOICE_HC": hc, "HERDR_VOICE_DIR": localData.path, "HERDR_VOICE_CONFIG": config.path]

        func supervisor(_ env: [String: String], _ lines: Locked<[String]>) -> ServerSupervisor {
            ServerSupervisor(.init(
                launch: {
                    .success(ServerLaunch.make(kit: kit, bun: runtime.path, state: state, helperEnvironment: env, home: home.path,
                                               port: ServerSettings.read(state: state, environment: env).port))
                },
                secret: { try? state.key() },
                log: { l in lines.with { $0.append(l) } }))
        }
        func until(_ seconds: Double, _ ok: () async -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end { if await ok() { return true }; try? await Task.sleep(nanoseconds: 100_000_000) }
            return await ok()
        }
        /// The processes of a process group, each with the path of its program.
        func group(_ pgid: pid_t?) -> [String] {
            guard let pgid else { return [] }
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-A", "-o", "pid=,pgid="]
            let out = Pipe(); p.standardOutput = out
            try? p.run()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)   // drained before the wait
            p.waitUntilExit()
            return text.split(separator: "\n").compactMap { row -> String? in
                let f = row.split(separator: " ").compactMap { pid_t($0) }
                guard f.count == 2, f[1] == pgid else { return nil }
                var buf = [CChar](repeating: 0, count: 4096)
                let n = proc_pidpath(f[0], &buf, UInt32(buf.count))
                return "\(f[0]) \(n > 0 ? String(cString: buf) : "?")"
            }
        }

        // 1. the local mode: the page over HTTPS, trusting the throwaway certificate authority
        let lines = Locked<[String]>([])
        let s = supervisor(base, lines)
        await s.setWanted(true)
        var up = await until(40) { await s.phase == .running }
        let phase = await s.phase
        say("local mode: phase \(phase)")
        XCTAssertTrue(up, "\(lines.get())")
        let leader = await s.childPid
        let procs = group(leader)
        say("processes of the kit while running: " + procs.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " | "))
        XCTAssertTrue(procs.contains { $0.hasSuffix(" " + runtime.path) }, "the runtime found is the one running")
        let curl = Process()
        curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        curl.arguments = ["-sS", "--max-time", "10", "--cacert", stateDir.appendingPathComponent("tls/ca.crt").path,
                          "-o", root.appendingPathComponent("page.html").path, "-w", "%{http_code}", "https://127.0.0.1:\(port)/"]
        let cOut = Pipe(), cErr = Pipe(); curl.standardOutput = cOut; curl.standardError = cErr
        try curl.run(); curl.waitUntilExit()
        let code = String(decoding: cOut.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let page = (try? String(contentsOf: root.appendingPathComponent("page.html"), encoding: .utf8)) ?? ""
        say("GET / with curl --cacert <state>/tls/ca.crt: HTTP \(code), \(page.count) characters, starts \"\(page.prefix(15))\", "
            + "curl stderr: \"\(String(decoding: cErr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))\"")
        XCTAssertEqual(code, "200")
        XCTAssertTrue(page.lowercased().contains("<html"))
        // the helper's speech link agrees with the server it runs (same folder, key, port and authority)
        do {
            let job = try await HTTPSpeechServer(state: state).next(wait: 0)
            say("speech link: asked for a job, answer \(job == nil ? "no job (as expected)" : "a job")")
        } catch { say("speech link: \(error.localizedDescription)"); XCTFail("speech link: \(error)") }
        do { _ = try await ServerPairing.link(state: state, port: port); XCTFail("no code in the local mode") } catch {
            say("pairing code in the local mode: refused: \(error.localizedDescription)")
        }
        await s.setWanted(false)
        let offPhase = await s.phase
        say("local mode: after off, phase \(offPhase), port answers: \(PortProbe.answers(port))")
        XCTAssertFalse(PortProbe.answers(port))
        say("event lines: " + lines.get().joined(separator: " | "))

        // 2. the network mode against a loopback-only bind (HERDR_VOICE_MODE and HERDR_VOICE_BIND passed through, as tests do)
        var net = base
        net["HERDR_VOICE_MODE"] = "network"; net["HERDR_VOICE_BIND"] = "127.0.0.1"
        let lines2 = Locked<[String]>([])
        let s2 = supervisor(net, lines2)
        await s2.setWanted(true)
        up = await until(40) { await s2.phase == .running }
        let netPhase = await s2.phase
        let leader2 = await s2.childPid
        say("network mode (loopback bind): phase \(netPhase)")
        XCTAssertTrue(up, "\(lines2.get())")
        do {
            let link = try await ServerPairing.link(state: state, port: port)
            let code = link.url.components(separatedBy: "#pair=").last ?? ""
            say("pairing link: \(link.address)#pair=<\(code.count) characters>, certificate at \(link.certURL ?? "-"), lasts \(link.lasts)")
            XCTAssertTrue(link.url.hasPrefix("https://127.0.0.1:\(port)/#pair="))
            XCTAssertEqual(link.certURL, "http://127.0.0.1:\(port + 1)/ca.crt")
        } catch { say("pairing: \(error.localizedDescription)"); XCTFail("pairing: \(error)") }
        await s2.setWanted(false)
        let netOff = await s2.phase
        say("network mode: after off, phase \(netOff), port \(port) answers: \(PortProbe.answers(port)), "
            + "port \(port + 1) answers: \(PortProbe.answers(port + 1))")
        XCTAssertFalse(PortProbe.answers(port))
        XCTAssertFalse(PortProbe.answers(port + 1))
        let left = await until(5) { group(leader).isEmpty && group(leader2).isEmpty }
        say("processes of either server's group left: \(left ? "none" : (group(leader) + group(leader2)).joined(separator: " | "))")
        XCTAssertTrue(left)
        say("event lines: " + lines2.get().joined(separator: " | "))
        let key = (try? state.key()) ?? "unset-key-value"
        XCTAssertFalse(report.contains { $0.contains(key) }, "the key is never in the report")
    }
}
