// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCore
@testable import MokumeNetwork

/// TCP・UDP・WebSocket・OSC・シリアルで届いた値を記録に載せ、記録の再生ではポートを開かずに同じフレームへ届ける (#3572)。
///
/// 値は合成した `send` (入り口の列へ直に入れる) か疑似の受け口 (``FakeNetwork``) で入れ、実物のポートは開かない。
/// GPU を要する。
@Suite(
    "TCP・UDP・WebSocket・OSC・シリアルの記録と再生",
    .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct ReplayPortsTests {
    /// 文字列の入り口の種類。
    enum Kind: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case tcpServer, webSocketServer, tcpClient, webSocketClient, udp

        var testDescription: String { rawValue }

        /// 作る API が付ける入れ物の名前。
        var name: String {
            switch self {
            case .tcpServer: "tcp :65531"
            case .webSocketServer: "websocket :65530"
            case .tcpClient: "tcp client 127.0.0.1:65529"
            case .webSocketClient: "websocket client ws://127.0.0.1:65528/room"
            case .udp: "udp :65527"
            }
        }

        /// 公開の作る API。
        @MainActor
        func make(in sketch: any Sketch) throws -> TextPort {
            switch self {
            case .tcpServer: try sketch.createTCPServer(65531)
            case .webSocketServer: try sketch.createWebSocketServer(65530)
            case .tcpClient: try sketch.createTCPClient("127.0.0.1", 65529)
            case .webSocketClient: try sketch.createWebSocketClient("ws://127.0.0.1:65528/room")
            case .udp: try sketch.createUDP(listen: 65527, send: ("127.0.0.1", 65526))
            }
        }
    }

    private func scratch() throws -> URL { try TestScratch.directory("mokume-replay-ports") }

    /// 開いた受け口・繋ぎの名前を数える (疑似の手続きは別のスレッドから呼ばれうる)。
    nonisolated final class Opens: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func note(_ name: String) { lock.withLock { names.append(name) } }
        var count: Int { lock.withLock { names.count } }
    }

    /// `body` を、TCP・WebSocket の受け口と繋ぎ (``StreamSeams``) と UDP の受け口 (``DatagramSeams``) を疑似に差して回し、
    /// 実物を開くはずだった回数を返す。
    private func opening<Value>(_ body: () throws -> Value) throws -> (value: Value, opened: Int) {
        let opens = Opens()
        let network = FakeNetwork()
        let wire = FakeWire()
        let value = try StreamSeams.$current.withValue(StreamSeams(open: { opens.note($0) })) {
            try DatagramSeams.$current.withValue(DatagramSeams(acceptor: network.acceptor, connect: wire.connect)) {
                try body()
            }
        }
        return (value, opens.count + network.openedCount)
    }

    private func object(at url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func reasons(of written: [String: Any]) -> [String] {
        (written["unreproducible"] as? [[String: Any]])?.compactMap { $0["reason"] as? String } ?? []
    }

    /// 記録の外の値の名前を、回のフレーム番号ごとに並べる。
    private func externalNames(of written: [String: Any]) throws -> [Int: [String]] {
        let steps = try #require(written["steps"] as? [[String: Any]])
        var byFrame: [Int: [String]] = [:]
        for step in steps {
            guard let taken = step["external"] as? [[String: Any]], let frame = step["frame"] as? Int else { continue }
            byFrame[frame, default: []] += taken.compactMap { $0["name"] as? String }
        }
        return byFrame
    }

    /// ``OSCSketch`` を記録しながら回す。`body` はフレームの番号ごとに、`advance()` の前に呼ぶ。
    private func record(
        frames: Int, to url: URL, setup: @escaping (OSCSketch) -> Void, draw: @escaping (OSCSketch) -> Void,
        _ body: (Int) throws -> Void = { _ in }
    ) throws {
        OSCSketch.onSetup = setup
        OSCSketch.onDraw = draw
        defer { OSCSketch.onSetup = { _ in }; OSCSketch.onDraw = { _ in } }
        let runtime = try SketchRuntime(
            sketch: OSCSketch(), gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), persistsParams: false)
        try #require(runtime.startRecording(try #require(ReplayRequest(destination: url.path, generation: false))))
        for frame in 1...frames {
            try body(frame)
            try runtime.advance()
        }
        runtime.closePlugins()
    }

    /// 記録を ``OSCSketch`` で流す (期限は回数で持つ)。
    private func replay(
        _ url: URL, setup: @escaping (OSCSketch) -> Void, draw: @escaping (OSCSketch) -> Void
    ) throws -> ReplayPlayer.Report {
        OSCSketch.onSetup = setup
        OSCSketch.onDraw = draw
        defer { OSCSketch.onSetup = { _ in }; OSCSketch.onDraw = { _ in } }
        let written = try ReplayRecord.read(from: url)
        let player = ReplayPlayer(record: written, source: url.path, reportURL: nil)
        let runtime = try SketchRuntime(
            sketch: OSCSketch(), gpu: RenderDevice(), clock: .frameIndex(frameRate: written.frameRate), now: { 0 },
            onScreen: false, persistsParams: false, opensFacets: false, handover: player.clockStart)
        runtime.startReplaying(player)
        var advances = 0
        while !player.isFinished, advances < written.steps.count * 2 + 10 {
            player.beginAdvance(at: Double(advances))
            try runtime.advance()
            advances += 1
        }
        try #require(player.isFinished, "記録の終わりまで流せなかった: step \(player.nextOrdinal) / \(written.steps.count)")
        let result = try #require(runtime.finishReplaying())
        runtime.closePlugins()
        return result
    }

    @Test(
        "届いた文字列は記録に載り、再生では作る API がポートを開かず、同じフレームへ届いて照合が一致する",
        arguments: Kind.allCases)
    func aMessageIsRecordedAndReplayedWithoutAPort(_ kind: Kind) throws {
        let url = try scratch().appendingPathComponent("take.json")
        var port: TextPort?
        var heard: [Int: [String]] = [:]
        var failure: String?
        // どの実行も公開の作る API で足す。実物の受け口・繋ぎは開かず、開いた回数を数える
        let setup: (OSCSketch) -> Void = { sketch in
            do { port = try kind.make(in: sketch) } catch { failure = "\(error)" }
        }
        let draw: (OSCSketch) -> Void = { sketch in
            let messages = port?.messages ?? []
            if !messages.isEmpty { heard[sketch.frameCount] = messages }
            sketch.expose("messages", messages.joined(separator: ","))
        }

        // ふつうの実行
        let plain = try opening {
            OSCSketch.onSetup = setup
            defer { OSCSketch.onSetup = { _ in } }
            let runtime = try SketchRuntime(
                sketch: OSCSketch(), gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), persistsParams: false)
            try runtime.advance()
            runtime.closePlugins()
        }
        #expect(plain.opened == 1, "ふつうの実行で開いた回数: \(plain.opened)")

        // 記録している実行
        let recording = try opening {
            try record(frames: 5, to: url, setup: setup, draw: draw) { frame in
                if frame == 3 { port?.input.send("0.3") }
            }
        }
        #expect(failure == nil)
        #expect(recording.opened == 1, "記録している実行で開いた回数: \(recording.opened)")
        #expect(heard == [3: ["0.3"]])
        let written = try object(at: url)
        #expect(written["unreproducible"] == nil, "記録した入り口は名乗らない: \(reasons(of: written))")
        #expect(try externalNames(of: written) == [3: [kind.name]])

        // 記録の再生: 受け口も繋ぎも送り手も作らない
        port = nil
        heard = [:]
        let replaying = try opening { try replay(url, setup: setup, draw: draw) }
        let report = replaying.value
        #expect(failure == nil)
        #expect(replaying.opened == 0, "再生で受け口か繋ぎを開いた (\(replaying.opened) 回)")
        let made = try #require(port)
        #expect(made.clients == nil, "再生で送る先を持った")
        #expect(heard == [3: ["0.3"]], "同じフレームの supply() へ届く")
        #expect(report.matched, "\(String(describing: report.firstMismatch)) \(report.problem ?? "")")
        #expect(report.unreproducible.isEmpty, "\(report.unreproducible)")
    }

    @Test("createUDP(listen:send:) は、ふつうの実行と記録では受け口を 1 回作り、記録の再生では 1 回も作らない")
    func theUDPListenerIsOpenedOnceAndNeverWhenReplaying() throws {
        let url = try scratch().appendingPathComponent("take.json")
        var udp: UDPPort?
        var heard: [Int: [String]] = [:]
        let setup: (OSCSketch) -> Void = { sketch in udp = try? sketch.createUDP(listen: 6000) }
        let draw: (OSCSketch) -> Void = { sketch in
            let messages = udp?.messages ?? []
            if !messages.isEmpty { heard[sketch.frameCount] = messages }
            sketch.expose("messages", messages.joined(separator: ","))
        }
        let recording = FakeNetwork(port: 6000)
        try DatagramSeams.$current.withValue(DatagramSeams(acceptor: recording.acceptor, connect: nil)) {
            try record(frames: 5, to: url, setup: setup, draw: draw) { frame in
                // 3 枚目の前に受け口が開き、送り元から 1 つ届く (疑似の受け口は、返った時点で渡し終えている)
                guard frame == 3 else { return }
                recording.listener.play([.ready(port: 6000)])
                let flow = recording.flow(0)
                recording.listener.offer(flow)
                flow.deliver(Array("0.3\n".utf8))
            }
        }
        #expect(recording.openedCount == 1)
        #expect(heard == [3: ["0.3"]])
        let written = try object(at: url)
        #expect(written["unreproducible"] == nil, "\(reasons(of: written))")
        #expect(try externalNames(of: written) == [3: ["udp :6000"]])

        udp = nil
        heard = [:]
        let replaying = FakeNetwork(port: 6000)
        let report = try DatagramSeams.$current.withValue(DatagramSeams(acceptor: replaying.acceptor, connect: nil)) {
            try replay(url, setup: setup, draw: draw)
        }
        #expect(replaying.openedCount == 0, "再生で受け口を作った (\(replaying.openedCount) 回)")
        #expect(udp?.port == 6000, "スケッチから見えるポートの番号は同じ")
        #expect(heard == [3: ["0.3"]])
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    @Test("記録した列を流す入り口 (messages:) も名乗らなくなり、流しても同じフレームに同じ文字列が届く")
    func aRecordedSequenceIsNotNamedEither() throws {
        let url = try scratch().appendingPathComponent("take.json")
        var udp: UDPPort?
        var heard: [Int: [String]] = [:]
        let setup: (OSCSketch) -> Void = { sketch in udp = sketch.createUDP(messages: [["a"], [], ["b", "c"]]) }
        let draw: (OSCSketch) -> Void = { sketch in
            let messages = udp?.messages ?? []
            if !messages.isEmpty { heard[sketch.frameCount] = messages }
            // 流している列の状態は、フレームの数え方だけで決まる
            sketch.expose("state", udp?.state.rawValue ?? "")
            sketch.expose("messages", messages.joined(separator: ","))
        }
        try record(frames: 4, to: url, setup: setup, draw: draw)
        let expected = [1: ["a"], 3: ["b", "c"], 4: ["a"]]
        #expect(heard == expected)
        let written = try object(at: url)
        #expect(written["unreproducible"] == nil, "\(reasons(of: written))")
        heard = [:]
        let report = try replay(url, setup: setup, draw: draw)
        #expect(heard == expected && report.matched && report.unreproducible.isEmpty, "\(heard)")
    }

    /// 相手の数を外から決める、配る先の代わり。
    final class FakeClients: Broadcasting {
        var clientCount = 0
        func broadcast(_ text: String) {}
    }

    /// 記録の状態の変化を、回のフレーム番号ごとに `名前=状態+相手` の形で並べる。開始の分は 0 に入れる。
    private func states(of written: [String: Any]) throws -> [Int: [String]] {
        func describe(_ entries: Any?) -> [String] {
            ((entries as? [[String: Any]]) ?? []).map {
                "\($0["name"] as? String ?? "?")=\($0["state"] as? String ?? "?")+\($0["clients"] as? Int ?? 0)"
            }
        }
        var byFrame: [Int: [String]] = [:]
        let start = try #require(written["start"] as? [String: Any])
        if start["states"] != nil { byFrame[0] = describe(start["states"]) }
        for step in try #require(written["steps"] as? [[String: Any]]) where step["states"] != nil {
            byFrame[try #require(step["frame"] as? Int), default: []] += describe(step["states"])
        }
        return byFrame
    }

    /// 記録する実行では疑似の相手を持つ TCP のサーバを、再生では公開の作る API のサーバを足す。
    private func addServer(to sketch: OSCSketch, clients: FakeClients) -> TCPServer? {
        if sketch.isReplaying { return try? sketch.createTCPServer(5204) }
        let made = TCPServer(
            port: 5204, name: "tcp :5204", source: SilentSource(), clients: clients, owner: sketch)
        sketch.attach(made)
        return made
    }

    /// 何も入れず、状態も変えない出どころ。状態は検査が入れ物へ直に置く。
    final class SilentSource: MessageSource {
        func start(into queue: ExternalQueue<String>) {}
        func pump(into queue: ExternalQueue<String>) {}
        func stop() {}
    }

    @Test("TCP サーバの状態と相手の数は変わったフレームにだけ記録に載り、再生の同じフレームに返って絵の照合も一致する")
    func theStateAndTheClientsOfAServerAreReplayed() throws {
        let url = try scratch().appendingPathComponent("take.json")
        let clients = FakeClients()
        var server: TCPServer?
        var seen: [Int: String] = [:]
        let setup: (OSCSketch) -> Void = { sketch in server = self.addServer(to: sketch, clients: clients) }
        let draw: (OSCSketch) -> Void = { sketch in
            let count = server?.clientCount ?? -1
            let state = server?.state
            let line = "\(state?.rawValue ?? "") \(server?.report?.state.rawValue ?? "") \(count)"
            seen[sketch.frameCount] = line
            sketch.expose("seen", line)
            // 最後の 1 枚の絵も、状態と相手の数で変わる
            sketch.background(state == .running ? 200 : 20, Float(count) * 100, 0)
        }
        try record(frames: 7, to: url, setup: setup, draw: draw) { frame in
            switch frame {
            case 2: server?.input.setState(.running)
            case 4:
                clients.clientCount = 1
                server?.input.send("0.3")
            case 6: clients.clientCount = 2
            default: break
            }
        }
        let recorded = seen
        #expect(
            recorded == [
                1: "unavailable unavailable 0", 2: "running running 0", 3: "running running 0",
                4: "running running 1", 5: "running running 1", 6: "running running 2", 7: "running running 2",
            ])
        let written = try object(at: url)
        #expect(written["unreproducible"] == nil, "\(reasons(of: written))")
        #expect(
            try states(of: written) == [
                2: ["tcp :5204=running+0"], 4: ["tcp :5204=running+1"], 6: ["tcp :5204=running+2"],
            ])

        seen = [:]
        let replaying = try opening { try replay(url, setup: setup, draw: draw) }
        #expect(replaying.opened == 0, "再生でポートを開いた")
        #expect(seen == recorded, "\(seen)")
        let report = replaying.value
        #expect(report.matched, "\(String(describing: report.firstMismatch)) \(report.problem ?? "")")
        #expect(report.unreproducible.isEmpty, "\(report.unreproducible)")
    }

    @Test("どの種類の入り口も、開く・切れる・戻るの移り変わりが再生の同じフレームに返る", arguments: Kind.allCases)
    func theStateOfEveryKindIsReplayed(_ kind: Kind) throws {
        let url = try scratch().appendingPathComponent("take.json")
        var port: TextPort?
        var seen: [String] = []
        let setup: (OSCSketch) -> Void = { sketch in port = try? kind.make(in: sketch) }
        let draw: (OSCSketch) -> Void = { sketch in
            let line = "\(port?.state.rawValue ?? "") \(port?.report?.state.rawValue ?? "")"
            seen.append(line)
            sketch.expose("seen", line)
        }
        _ = try opening {
            try record(frames: 5, to: url, setup: setup, draw: draw) { frame in
                switch frame {
                case 2: port?.input.setState(.running)
                case 3: port?.input.setState(.disconnected)
                case 5: port?.input.setState(.running)
                default: break
                }
            }
        }
        let recorded = seen
        #expect(
            recorded == ["unavailable", "running", "disconnected", "disconnected", "running"].map { "\($0) \($0)" })
        let written = try object(at: url)
        #expect(written["unreproducible"] == nil, "\(reasons(of: written))")
        #expect(
            try states(of: written) == [
                2: ["\(kind.name)=running+0"], 3: ["\(kind.name)=disconnected+0"], 5: ["\(kind.name)=running+0"],
            ])
        seen = []
        let report = try opening { try replay(url, setup: setup, draw: draw) }.value
        #expect(seen == recorded, "\(seen)")
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    @Test("stop() と、外して足し直した結果は、記録・再生中も呼んだ直後に見え、同じになる")
    func stoppingIsSeenAtOnce() throws {
        let url = try scratch().appendingPathComponent("take.json")
        let clients = FakeClients()
        var server: TCPServer?
        var seen: [String] = []
        let setup: (OSCSketch) -> Void = { sketch in server = self.addServer(to: sketch, clients: clients) }
        let draw: (OSCSketch) -> Void = { sketch in
            guard let server else { return }
            let note = { seen.append("\(sketch.frameCount) \(server.state.rawValue) \(server.clientCount)") }
            note()
            switch sketch.frameCount {
            case 2:
                sketch.detach(server)
                note()
                sketch.attach(server)
                note()
            case 4:
                server.stop()
                note()
            case 5:
                // 利用者が止めたものは、足し直しても止まったまま
                sketch.attach(server)
                note()
            default: break
            }
            sketch.expose("seen", seen.joined(separator: ","))
        }
        try record(frames: 6, to: url, setup: setup, draw: draw) { frame in
            if frame == 2 {
                server?.input.setState(.running)
                clients.clientCount = 1
            }
            if frame == 4 { server?.input.setState(.running) }
        }
        let recorded = seen
        #expect(
            recorded == [
                "1 unavailable 0", "2 running 1", "2 stopped 0", "2 stopped 0", "3 stopped 1", "4 running 1",
                "4 stopped 0", "5 stopped 0", "5 stopped 0", "6 stopped 1",
            ])
        seen = []
        let report = try opening { try replay(url, setup: setup, draw: draw) }.value
        #expect(seen == recorded, "\(seen)")
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    @Test("フレームの途中を含むどの時機に状態が変わっても、100 回録って流した結果が毎回一致する")
    func anyTimingReplaysTheSame() throws {
        let directory = try scratch()
        let clients = FakeClients()
        let choices: [SourceState] = [.unavailable, .running, .disconnected, .denied]
        var server: TCPServer?
        var random = SplitMix(state: 0)
        var changedWhileDrawing = 0
        var seen: [String] = []
        // 出どころの側で、2 回に 1 回ほど何かが変わる。再生ではスケッチから見えない所で変わり続ける
        func shake() {
            guard random.next() % 2 == 0 else { return }
            server?.input.setState(choices[Int(random.next() % UInt64(choices.count))])
            clients.clientCount = Int(random.next() % 3)
        }
        let setup: (OSCSketch) -> Void = { sketch in
            server = self.addServer(to: sketch, clients: clients)
            for _ in 0..<2 {
                shake()
                seen.append("0 \(server?.state.rawValue ?? "") \(server?.clientCount ?? -1)")
            }
        }
        let draw: (OSCSketch) -> Void = { sketch in
            var reads: Set<String> = []
            let before = server?.input.state
            for _ in 0..<3 {
                reads.insert("\(server?.state.rawValue ?? "") \(server?.clientCount ?? -1)")
                shake()
            }
            if server?.input.state != before { changedWhileDrawing += 1 }
            #expect(reads.count == 1, "1 フレームの中で見える値が変わった: \(reads)")
            seen.append("\(sketch.frameCount) \(reads.sorted().joined(separator: "|"))")
            sketch.expose("seen", seen.last ?? "")
        }
        for trial in 0..<100 {
            let url = directory.appendingPathComponent("take-\(trial).json")
            random = SplitMix(state: UInt64(trial))
            clients.clientCount = 0
            seen = []
            try record(frames: 4, to: url, setup: setup, draw: draw) { _ in shake() }
            let recorded = seen
            seen = []
            let report = try opening { try replay(url, setup: setup, draw: draw) }.value
            guard seen == recorded, report.matched, report.unreproducible.isEmpty else {
                Issue.record("\(trial) 回目: 記録 \(recorded) 再生 \(seen) \(String(describing: report.firstMismatch))")
                return
            }
        }
        #expect(changedWhileDrawing > 100, "描いている途中で状態が変わった枚が少なく、時機を確かめていない (\(changedWhileDrawing))")
    }

    /// 種で決まる乱数。
    private struct SplitMix {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test("記録も再生もしていない実行では、状態の変化が次の供給を待たずに draw() の途中でも見える")
    func withoutARecordTheStateIsSeenAtOnce() throws {
        let clients = FakeClients()
        var server: TCPServer?
        var seen: [String] = []
        OSCSketch.onSetup = { sketch in server = self.addServer(to: sketch, clients: clients) }
        OSCSketch.onDraw = { _ in
            for state in [SourceState.running, .disconnected] {
                server?.input.setState(state)
                seen.append("\(server?.state.rawValue ?? "") \(server?.report?.state.rawValue ?? "")")
            }
        }
        defer { OSCSketch.onSetup = { _ in }; OSCSketch.onDraw = { _ in } }
        let runtime = try SketchRuntime(
            sketch: OSCSketch(), gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), persistsParams: false)
        try runtime.advance()
        runtime.closePlugins()
        #expect(seen == ["running running", "disconnected disconnected"])
    }

    @Test("OSC の受け口に届いたメッセージは記録に載り、再生ではポートを開かず送りもせず、同じフレームへ届く")
    func anOSCMessageIsRecordedAndReplayedWithoutAPort() throws {
        let url = try scratch().appendingPathComponent("take.json")
        var osc: OSCPort?
        var heard: [Int: [OSCMessage]] = [:]
        var failure: String?
        let setup: (OSCSketch) -> Void = { sketch in
            do { osc = try sketch.createOSC(listen: 6000, send: ("127.0.0.1", 6001)) } catch { failure = "\(error)" }
        }
        let draw: (OSCSketch) -> Void = { sketch in
            let messages = osc?.messages ?? []
            if !messages.isEmpty { heard[sketch.frameCount] = messages }
            sketch.expose("addresses", messages.map(\.address).joined(separator: ","))
            if sketch.frameCount == 4 { osc?.send("/echo", 1) }
        }
        let arrived = OSCMessage("/dial", Float(0.5), 3, "on")
        let packet = try OSCCodec.encode(arrived)

        let recording = FakeNetwork(port: 6000)
        let recordingWire = FakeWire()
        try DatagramSeams.$current.withValue(
            DatagramSeams(acceptor: recording.acceptor, connect: recordingWire.connect)
        ) {
            try record(frames: 5, to: url, setup: setup, draw: draw) { frame in
                // 3 枚目の前に受け口が開き、送り元から 1 つ届く (疑似の受け口は、返った時点で渡し終えている)
                guard frame == 3 else { return }
                recording.listener.play([.ready(port: 6000)])
                let flow = recording.flow(0)
                recording.listener.offer(flow)
                flow.deliver(packet)
            }
        }
        #expect(failure == nil)
        #expect(recording.openedCount == 1)
        #expect(!recordingWire.sent.isEmpty, "記録している実行は送る")
        #expect(heard == [3: [arrived]])
        let written = try object(at: url)
        #expect(written["unreproducible"] == nil, "\(reasons(of: written))")
        #expect(try externalNames(of: written) == [3: ["osc :6000"]])

        osc = nil
        heard = [:]
        let replaying = FakeNetwork(port: 6000)
        let replayingWire = FakeWire()
        let report = try DatagramSeams.$current.withValue(
            DatagramSeams(acceptor: replaying.acceptor, connect: replayingWire.connect)
        ) {
            try replay(url, setup: setup, draw: draw)
        }
        #expect(failure == nil)
        #expect(replaying.openedCount == 0, "再生で受け口を作った (\(replaying.openedCount) 回)")
        #expect(replayingWire.links.isEmpty, "再生で送り手を作った (\(replayingWire.links.count) 本)")
        #expect(osc?.port == 6000, "スケッチから見えるポートの番号は同じ")
        #expect(heard == [3: [arrived]], "同じフレームの supply() へ、同じ型の引数で届く")
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    @Test("OSC のメッセージは公開の Codable を持たずに、記録の形 (package の準拠) で記録と再生を往復する")
    func oscMessagesRoundTripWithoutAPublicCodable() throws {
        #expect(!(OSCMessage.self is any Codable.Type), "公開の型に Codable を足すと、利用者の準拠と衝突する")
        #expect(!(OSCValue.self is any Codable.Type))
        #expect(ReplayRecorder.isRecordable(OSCMessage.self))
        let message = OSCMessage(
            "/mix", arguments: [
                .int(1), .float(-0.5), .string("a"), .blob([1, 2]), .int64(5_000_000_000), .double(0.1), .bool(true),
                .null, .impulse,
            ])
        let data = try JSONEncoder().encode(message.externalRecord)
        #expect(String(decoding: data, as: UTF8.self).contains(#"{"float":-0.5}"#))
        let back = OSCMessage(externalRecord: try JSONDecoder().decode(OSCMessageRecord.self, from: data))
        #expect(back == message)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(OSCValueRecord.self, from: Data(#"{"int":1,"float":0.5}"#.utf8))
        }
    }

    /// `init` で機材の一覧を引くスケッチ (#3572)。
    final class ListingSketch: Sketch {
        nonisolated(unsafe) static var listing: () -> [SerialPort] = { [] }
        var ports: [SerialPort] = []
        init() { ports = serialPorts(listing: Self.listing) }
        static var settings: SketchSettings { SketchSettings(width: 8, height: 8) }
        func draw() {
            background(0, 0, 0)
            expose("ports", ports.map(\.id).joined(separator: ","))
        }
    }

    @Test("init で引いた機材の一覧も開始の一覧として記録に載り、再生では実物を調べずに記録の一覧を返す")
    func aListReadInInitIsRecordedAndReplayed() throws {
        let url = try scratch().appendingPathComponent("take.json")
        let lookups = Opens()
        ListingSketch.listing = {
            lookups.note("serialPorts")
            return [SerialPort(id: "/dev/cu.usbmodem1", name: "usbmodem1")]
        }
        defer { ListingSketch.listing = { [] } }
        let recording = try SketchRuntime(
            sketchType: ListingSketch.self, making: { ListingSketch() }, gpu: RenderDevice(),
            clock: .frameIndex(frameRate: 60), now: { 0 }, persistsParams: false, opensFacets: false,
            record: try #require(ReplayRequest(destination: url.path, generation: false)))
        for _ in 0..<2 { try recording.advance() }
        recording.closePlugins()
        #expect(lookups.count == 1)
        let written = try object(at: url)
        #expect(written["unreproducible"] == nil, "\(reasons(of: written))")
        let start = try #require(written["start"] as? [String: Any])
        #expect((start["devices"] as? [[String: Any]])?.map { $0["list"] as? String } == ["serialPorts"])

        let record = try ReplayRecord.read(from: url)
        let player = ReplayPlayer(record: record, source: url.path, reportURL: nil)
        let replaying = try SketchRuntime(
            sketchType: ListingSketch.self, making: { ListingSketch() }, gpu: RenderDevice(),
            clock: .frameIndex(frameRate: record.frameRate), now: { 0 }, persistsParams: false, opensFacets: false,
            handover: player.clockStart, replaying: player)
        var advances = 0
        while !player.isFinished, advances < record.steps.count * 2 + 10 {
            player.beginAdvance(at: Double(advances))
            try replaying.advance()
            advances += 1
        }
        let report = try #require(replaying.finishReplaying())
        replaying.closePlugins()
        #expect(lookups.count == 1, "再生で init の一覧が実物を調べた")
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    @Test("送るだけの OSC は、再生では送り手を作らない")
    func aSendOnlyOSCPortSendsNothingWhenReplaying() throws {
        let url = try scratch().appendingPathComponent("take.json")
        var osc: OSCPort?
        let setup: (OSCSketch) -> Void = { sketch in osc = try? sketch.createOSC(send: ("127.0.0.1", 6001)) }
        let draw: (OSCSketch) -> Void = { _ in osc?.send("/tick", 1) }
        let recordingWire = FakeWire()
        try DatagramSeams.$current.withValue(DatagramSeams(acceptor: nil, connect: recordingWire.connect)) {
            try record(frames: 2, to: url, setup: setup, draw: draw)
        }
        #expect(!recordingWire.sent.isEmpty, "記録している実行は送る")
        osc = nil
        let replayingWire = FakeWire()
        let report = try DatagramSeams.$current.withValue(DatagramSeams(acceptor: nil, connect: replayingWire.connect)) {
            try replay(url, setup: setup, draw: draw)
        }
        #expect(osc != nil)
        #expect(replayingWire.links.isEmpty, "再生で送り手を作った (\(replayingWire.links.count) 本)")
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    /// 開く手が呼ばれた回数を数え、受け付けないボーレートと答えて開き直させない手。
    private func countingOpener(_ opens: Opens) -> SerialDevice.Opener {
        { path, _ in
            opens.note(path)
            return .failure(.rejectedRate(code: EINVAL))
        }
    }

    @Test("シリアルの行と一覧は記録に載り、再生ではポートを開かず一覧も調べずに、同じフレームへ同じ行と一覧が届く")
    func serialLinesAndTheListAreReplayedWithoutThePort() throws {
        let url = try scratch().appendingPathComponent("take.json")
        let opens = Opens()
        let lookups = Opens()
        let opener = countingOpener(opens)
        let connected = [SerialPort(id: "/dev/cu.usbmodem1", name: "usbmodem1")]
        var serial: Serial?
        var listed: [[String]] = []
        var heard: [Int: [String]] = [:]
        var failure: String?
        let setup: (OSCSketch) -> Void = { sketch in
            let ports = sketch.serialPorts(listing: {
                lookups.note("serialPorts")
                return connected
            })
            listed.append(ports.map(\.id))
            guard let port = ports.first else { return }
            do {
                serial = try sketch.createSerial(port, baudRate: 9600, opener: opener, calledAs: "createSerial(_:baudRate:)")
            } catch { failure = "\(error)" }
        }
        let draw: (OSCSketch) -> Void = { sketch in
            let lines = serial?.lines ?? []
            if !lines.isEmpty { heard[sketch.frameCount] = lines }
            sketch.expose("lines", lines.joined(separator: ","))
        }

        try record(frames: 5, to: url, setup: setup, draw: draw) { frame in
            if frame == 3 { serial?.input.send("512") }
        }
        // 開く手は待ち行列の上で走る。止めるとき (`closePlugins()`) に待ち行列を流し終えているので、数は決まっている
        #expect(failure == nil)
        #expect(opens.count == 1 && lookups.count == 1, "記録している実行は開き (\(opens.count))、調べる (\(lookups.count))")
        #expect(listed == [["/dev/cu.usbmodem1"]])
        #expect(heard == [3: ["512"]])
        let written = try object(at: url)
        #expect(written["unreproducible"] == nil, "\(reasons(of: written))")
        #expect(try externalNames(of: written) == [3: ["serial: /dev/cu.usbmodem1"]])
        let start = try #require(written["start"] as? [String: Any])
        let devices = try #require(start["devices"] as? [[String: Any]])
        #expect(devices.map { $0["list"] as? String } == ["serialPorts"])

        serial = nil
        listed = []
        heard = [:]
        let report = try replay(url, setup: setup, draw: draw)
        #expect(failure == nil)
        #expect(opens.count == 1, "再生でポートを開いた")
        #expect(lookups.count == 1, "再生で繋がっているポートを調べた")
        #expect(listed == [["/dev/cu.usbmodem1"]], "記録した実行が見た一覧を返す")
        #expect(heard == [3: ["512"]])
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    @Test("シリアルと OSC の状態は再生の同じフレームに返り、記録した列を流す入り口は状態を記録に載せずに同じになる")
    func theStateOfSerialAndOSCIsReplayed() throws {
        let directory = try scratch()
        let opener = countingOpener(Opens())
        var serial: Serial?
        var osc: OSCPort?
        let setup: (OSCSketch) -> Void = { sketch in
            serial = try? sketch.createSerial(
                SerialPort(id: "/dev/cu.fake", name: "fake"), baudRate: 9600, opener: opener,
                calledAs: "createSerial(_:baudRate:)")
            osc = try? sketch.createOSC(listen: 6002)
        }
        var seen: [String] = []
        let readState: (OSCSketch) -> Void = { sketch in
            let line =
                "\(serial?.state.rawValue ?? "") \(serial?.report?.state.rawValue ?? "") "
                + "\(osc?.state.rawValue ?? "") \(osc?.report?.state.rawValue ?? "")"
            seen.append(line)
            sketch.expose("seen", line)
        }
        let state = directory.appendingPathComponent("state.json")
        try DatagramSeams.$current.withValue(DatagramSeams(acceptor: FakeNetwork(port: 6002).acceptor, connect: nil)) {
            try record(frames: 4, to: state, setup: setup, draw: readState) { frame in
                if frame == 2 { osc?.input.setState(.running) }
                if frame == 3 { serial?.input.setState(.running) }
                if frame == 4 { serial?.input.setState(.disconnected) }
            }
        }
        let recorded = seen
        #expect(
            recorded == [
                "unavailable unavailable unavailable unavailable", "unavailable unavailable running running",
                "running running running running", "disconnected disconnected running running",
            ])
        let holding = try object(at: state)
        #expect(holding["unreproducible"] == nil, "\(reasons(of: holding))")
        #expect(
            try states(of: holding) == [
                2: ["osc :6002=running+0"], 3: ["serial: /dev/cu.fake=running+0"],
                4: ["serial: /dev/cu.fake=disconnected+0"],
            ])
        seen = []
        let replayed = try DatagramSeams.$current.withValue(
            DatagramSeams(acceptor: FakeNetwork(port: 6002).acceptor, connect: nil)
        ) {
            try replay(state, setup: setup, draw: readState)
        }
        #expect(seen == recorded, "\(seen)")
        #expect(replayed.matched && replayed.unreproducible.isEmpty, "\(String(describing: replayed.firstMismatch))")

        // 記録した列を流す入り口は、状態がフレームの数え方だけで決まるので載せない。値は記録に載る
        let sequences = directory.appendingPathComponent("sequences.json")
        var heard: [String] = []
        let recordedSetup: (OSCSketch) -> Void = { sketch in
            serial = sketch.createSerial(lines: [["512"], [], ["7"]])
            osc = sketch.createOSC(messages: [[OSCMessage("/a", 1)], []])
        }
        let recordedDraw: (OSCSketch) -> Void = { sketch in
            let seen = "\(serial?.lines ?? []) \(osc?.messages.map(\.address) ?? []) \(serial?.state.rawValue ?? "")"
            heard.append(seen)
            sketch.expose("seen", seen)
        }
        try record(frames: 3, to: sequences, setup: recordedSetup, draw: recordedDraw)
        let first = heard
        let written = try object(at: sequences)
        #expect(written["unreproducible"] == nil, "\(reasons(of: written))")
        #expect(Set(try externalNames(of: written).values.joined()) == ["serial (recorded)", "osc (recorded)"])
        #expect(try states(of: written).isEmpty)
        heard = []
        let report = try replay(sequences, setup: recordedSetup, draw: recordedDraw)
        #expect(heard == first)
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }

    @Test("再生で受け口の代わりに立つ UDP のポートは、送ると記録を流していると 1 度だけ名乗り、送り先の案内はしない")
    func aReplayedUDPPortSaysItIsReplayingWhenSent() {
        let told = Told()
        let udp = UDPPort(
            port: 6000, name: "udp :6000", source: ReplayedSource(), outbound: nil, owner: nil, warn: told.append)
        udp.send("hit")
        udp.send("hit")
        #expect(told.lines.count == 1 && told.lines[0].contains("replays recorded messages"), "\(told.lines)")
        #expect(!told.lines[0].contains("createUDP(listen:send:)"))
    }
}
