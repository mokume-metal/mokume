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
    /// 何も入れず、状態だけを `running` にする出どころ。記録する実行で、実物のポートの代わりに据える。
    final class QuietSource: MessageSource {
        func start(into queue: ExternalQueue<String>) { queue.setState(.running) }
        func pump(into queue: ExternalQueue<String>) {}
        func stop() {}
    }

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
            // 流している列の状態は、フレームの数え方だけで決まる。読んでも名乗らない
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

    @Test("入り口の状態か相手の数を読むと、記録と再生の両方が、記録が状態を持たないと 1 度名乗る")
    func readingTheStateOfAPortIsNamed() throws {
        let directory = try scratch()
        var server: TCPServer?
        let setup: (OSCSketch) -> Void = { sketch in
            let made = TCPServer(
                port: 65531, name: "tcp :65531", source: QuietSource(), clients: nil, owner: sketch)
            sketch.attach(made)
            server = made
        }
        let named = ReplayRecorder.Reason.sourceState("tcp :65531")

        // 読まなければ名乗らない
        let quiet = directory.appendingPathComponent("quiet.json")
        try record(frames: 3, to: quiet, setup: setup, draw: { _ in _ = server?.messages })
        #expect(try object(at: quiet)["unreproducible"] == nil)

        // 状態を毎フレーム読む
        let state = directory.appendingPathComponent("state.json")
        let readState: (OSCSketch) -> Void = { sketch in sketch.expose("running", server?.state == .running) }
        try record(frames: 3, to: state, setup: setup, draw: readState)
        #expect(reasons(of: try object(at: state)) == [named])
        #expect(try replay(state, setup: setup, draw: readState).unreproducible == [named])

        // 相手の数を読む
        let count = directory.appendingPathComponent("count.json")
        try record(frames: 3, to: count, setup: setup, draw: { sketch in sketch.expose("n", server?.clientCount ?? -1) })
        #expect(reasons(of: try object(at: count)) == [named])

        // 報告 (状態を持つ) を読む
        let report = directory.appendingPathComponent("report.json")
        let readReport: (OSCSketch) -> Void = { sketch in
            sketch.expose("running", server?.report?.state == .running)
        }
        try record(frames: 3, to: report, setup: setup, draw: readReport)
        #expect(reasons(of: try object(at: report)) == [named])
        #expect(try replay(report, setup: setup, draw: readReport).unreproducible == [named])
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

    @Test("シリアルと OSC の状態を読むと記録と再生が名乗り、記録した列を流す入り口は名乗らずに値が記録に載る")
    func readingSerialAndOSCStateIsNamed() throws {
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
        let readState: (OSCSketch) -> Void = { sketch in
            sketch.expose("serial", serial?.state.rawValue ?? "")
            sketch.expose("osc", osc?.state.rawValue ?? "")
        }
        let state = directory.appendingPathComponent("state.json")
        try DatagramSeams.$current.withValue(DatagramSeams(acceptor: FakeNetwork(port: 6002).acceptor, connect: nil)) {
            try record(frames: 2, to: state, setup: setup, draw: readState)
        }
        let named = [
            ReplayRecorder.Reason.sourceState("serial: /dev/cu.fake"),
            ReplayRecorder.Reason.sourceState("osc :6002"),
        ]
        let recordedReasons = reasons(of: try object(at: state))
        #expect(Set(recordedReasons) == Set(named), "\(recordedReasons)")
        let replayed = try DatagramSeams.$current.withValue(
            DatagramSeams(acceptor: FakeNetwork(port: 6002).acceptor, connect: nil)
        ) {
            try replay(state, setup: setup, draw: readState)
        }
        #expect(Set(replayed.unreproducible) == Set(named))

        // 記録した列を流す入り口は、状態がフレームの数え方だけで決まるので名乗らない。値は記録に載る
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
