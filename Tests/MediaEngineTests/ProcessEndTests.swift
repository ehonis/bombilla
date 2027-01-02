import EditorCore
import EditorKit
import Foundation
@testable import MediaEngine
import Testing

/// Programs are waited for to their end, and never longer. Each of these would
/// wait for ever with the fault it is about, so each answer is awaited by the clock.
struct ProcessEndTests {
    /// A short program's end was missed about once in a hundred runs.
    @Test func timedHundredsOfShortRunsAllComeBack() async throws {
        let wrong = await Self.lanes(6, of: 50) { i in
            let r = try await HyperFramesHost.run(["/bin/sh", "-c", "echo out $0; echo err $0 >&2; exit $(($0 % 7))", "\(i)"], timeout: 60)
            return r.status == Int32(i % 7) && r.output == "out \(i)\nerr \(i)\n" ? nil : "\(r)"
        }
        #expect(wrong == [])
    }

    @Test func outputLargerThanAPipeArrivesWhole() async throws {
        let r = try await HyperFramesHost.run(["/bin/sh", "-c", "head -c 3000000 /dev/zero | tr '\\0' a; echo; echo end"], timeout: 120)
        #expect(r.status == 0 && r.output.utf8.count == 3_000_005 && r.output.hasSuffix("a\nend\n"))
    }

    @Test func timedAProgramThatIgnoresTheStopEndsAtItsLimit() async throws {
        let r = try #require(await Self.answer { try await HyperFramesHost.run(Self.deaf, timeout: 1) }).get()
        #expect(r.status == SIGKILL)
        #expect(await Self.gone(r.output))
    }

    @Test func timedAProgramThatIgnoresTheStopEndsAtACancel() async throws {
        let said = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-deaf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: said) }
        let r = await Self.answer(cancelWhen: { Self.ids(said).count == 2 }) {
            try await HyperFramesHost.run(Self.deaf, env: ["SAID": said.path], timeout: 60)
        }
        #expect(throws: CancellationError.self) { try #require(r).get() }
        #expect(await Self.gone((try? String(contentsOf: said, encoding: .utf8)) ?? ""))
    }

    /// As npx may: the program has ended, and a child still has its output open.
    @Test func timedAChildThatKeepsTheOutputOpenIsNotWaitedFor() async throws {
        let r = try #require(await Self.answer { try await HyperFramesHost.run(["/bin/sh", "-c", "sleep 30 & echo $!; exit 3"], timeout: 60) }).get()
        let child = try #require(Int32(r.output.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(r.status == 3)
        #expect(kill(child, 0) == 0, "a child left on purpose is left alone")
        kill(child, SIGKILL)
    }

    /// The program stops when told to, its child does not.
    @Test func timedAChildThatIgnoresTheStopIsKilledToo() async throws {
        let r = try #require(await Self.answer {
            try await HyperFramesHost.run(["/bin/sh", "-c", "(trap '' TERM; exec sleep 30) & echo $!; wait"], timeout: 1)
        }).get()
        #expect(r.status == SIGTERM)
        #expect(await Self.gone(r.output))
    }

    /// The same wait, for a Mac that cannot be reached and for an ssh that does not stop.
    @Test func timedAnotherMacThatDoesNotAnswerIsNotWaitedFor() async throws {
        let ssh = FileManager.default.temporaryDirectory.appendingPathComponent("bombilla-ssh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ssh) }
        func put(_ script: String) throws {
            try ("#!/bin/sh\n" + script).write(to: ssh, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        }
        var settings = UserSettings.defaults()
        settings.macs["studio"] = UserSettings.OtherMac(ssh: "nobody", tool: "/bombilla")
        var other = try MacLink("studio", settings: settings)
        other.ssh = ssh.path
        let link = other

        try put("read line; exit 255\n")
        let wrong = await Self.lanes(6, of: 50) { _ in
            do { _ = try await link.hello(); return "answered" }
            catch let e as EditorError { return e.message.hasPrefix("cannot reach studio") ? nil : e.message }
        }
        #expect(wrong == [])

        let said = URL(fileURLWithPath: ssh.path + ".said")
        defer { try? FileManager.default.removeItem(at: said) }
        try put("SAID='\(said.path)'\n" + Self.deaf[2])
        let r = await Self.answer(cancelWhen: { Self.ids(said).count == 2 }) { try await link.hello() }
        #expect(throws: CancellationError.self) { try #require(r).get() }
        #expect(await Self.gone((try? String(contentsOf: said, encoding: .utf8)) ?? ""))
    }

    // MARK: helpers

    /// It and its child ignore the request to stop, for at most a minute. Says who they are, also in the file SAID.
    static let deaf = ["/bin/sh", "-c", "trap '' TERM; sleep 30 & echo $$ $! | tee \"${SAID:-/dev/null}\"; for i in $(seq 60); do sleep 1; done"]

    static func ids(_ s: String) -> [Int32] { s.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) } }
    static func ids(_ f: URL) -> [Int32] { ids((try? String(contentsOf: f, encoding: .utf8)) ?? "") }

    /// Whether the two (or one) processes named in the text end within a few seconds.
    static func gone(_ text: String) async -> Bool {
        let all = ids(text)
        for _ in 0..<100 {
            if all.allSatisfy({ kill($0, 0) != 0 }) { return !all.isEmpty }
            try? await Task.sleep(for: .milliseconds(50))
        }
        for id in all { kill(id, SIGKILL) }
        return false
    }

    /// The answer of a call, or nil if it is not there after ten seconds. A call that hangs is left behind, as waiting for it would hang too.
    static func answer<T: Sendable>(cancelWhen: @Sendable () -> Bool = { false }, _ call: @escaping @Sendable () async throws -> T) async -> Result<T, any Error>? {
        let box = Box<Result<T, any Error>>()
        let task = Task {
            do { box.value = .success(try await call()) } catch { box.value = .failure(error) }
        }
        let start = ContinuousClock.now
        while start.duration(to: .now) < .seconds(10) {
            if let v = box.value { return v }
            if cancelWhen() { task.cancel() }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    /// Calls one after the other in several lanes at once; what went wrong in them. A lane ends with its first fault.
    static func lanes(_ n: Int, of count: Int, _ call: @escaping @Sendable (Int) async throws -> String?) async -> [String] {
        await withTaskGroup(of: String?.self) { group in
            for lane in 0..<n {
                group.addTask {
                    for i in lane * count..<(lane + 1) * count {
                        switch await answer({ try await call(i) }) {
                        case nil: return "run \(i) never came back"
                        case .failure(let e): return "run \(i): \(e)"
                        case .success(let fault): if let fault { return "run \(i): \(fault)" }
                        }
                    }
                    return nil
                }
            }
            return await group.reduce(into: []) { if let f = $1 { $0.append(f) } }
        }
    }

    final class Box<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var v: T?
        var value: T? { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
    }
}
