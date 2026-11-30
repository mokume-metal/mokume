// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCore
@testable import MokumeCoreTestSupport

/// 外とやりとりするファイルの規約 (ADR-0018)。GPU は要らない。
@Suite("観測のファイルの往復")
struct ObservationProtocolTests {
    /// 使い捨ての区画を作る。
    private func makeFacet() throws -> URL {
        let directory = try TestScratch.directory("mokume-observe")
        return directory
    }

    private func write(request: String, to facet: URL) throws {
        try AtomicFile.write(Data(request.utf8), to: facet.appendingPathComponent("request.json"))
    }

    /// 解けた要求。解けなかった・無いなら `nil`。**検査だけが使う** — 本体の区画は `switch` で
    /// 分け、`.unreadable` を書き落とせないようにしている (`PendingRequest`)。
    private static func request(_ pending: PendingRequest<ObservationRequest>?) -> ObservationRequest? {
        if case .request(let request) = pending { return request }
        return nil
    }

    private func report(id: String, image: String?, warnings: [String] = []) -> ObservationReport {
        ObservationReport(
            id: id,
            image: image,
            frame: 1,
            time: 0,
            size: .init(width: 4, height: 4),
            warnings: warnings)
    }

    @Test("区画が無ければ観測は働かない")
    func staysOffWithoutTheFacet() throws {
        let absent = TestScratch.path("mokume-absent", isDirectory: true)
        #expect(FrameObserver.makeIfEnabled(at: absent) == nil)
    }

    @Test("区画があれば観測が働く")
    func turnsOnWithTheFacet() throws {
        let facet = try makeFacet()
        #expect(FrameObserver.makeIfEnabled(at: facet) != nil)
    }

    @Test("要求が無いフレームは、最終更新時刻を見るだけで返る")
    func costsOnlyOneLookWhenNothingIsRequested() throws {
        let observer = FrameObserver(directory: try makeFacet())
        for _ in 0..<10 { #expect(observer.pendingRequest() == nil) }
        #expect(observer.pollCount == 10)
        // 要求が無い間は 1 度も中身を開かない
        #expect(observer.readCount == 0)
    }

    @Test("置かれた要求を拾い、同じ識別子は二度処理しない")
    func readsARequestOnceAndOnlyOnce() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: #"{"id":"a1"}"#, to: facet)

        let first = observer.pendingRequest()
        #expect(first?.id == "a1")
        #expect(Self.request(first)?.scale == 1)

        observer.finish(report(id: "a1", image: "frame-000.png"))

        // **同じ内容を置き直しても** (最終更新時刻は変わる) 応えた識別子なら処理しない。
        // 置き直さずに確かめると、最終更新時刻の判定だけで nil になってしまい、
        // 識別子を見ていなくてもこの検査は通ってしまう
        try write(request: #"{"id":"a1"}"#, to: facet)
        #expect(observer.pendingRequest() == nil)

        // 内容が同じでも、識別子が変われば新しい要求になる
        try write(request: #"{"id":"a2","scale":0.5}"#, to: facet)
        let second = observer.pendingRequest()
        #expect(second?.id == "a2")
        #expect(Self.request(second)?.scale == 0.5)
    }

    /// **知らない鍵があっても、要求は失敗させず撮る** (ADR-0018 決定 3。新しい書き手が足したキーを
    /// 古いスケッチが断らない)。ただし**黙って捨てない** — `scale` の綴りの誤りが、警告なしの等倍に
    /// なる (#2392)。応答の `warnings` に知らない名前を載せる。
    @Test("知らない鍵は無視して撮り、警告で名乗る")
    func ignoresUnknownKeysAndNamesThem() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: #"{"id":"a1","somethingNew":42}"#, to: facet)
        let pending = observer.pendingRequest()
        #expect(pending?.id == "a1")
        let request = try #require(Self.request(pending), "知らない鍵で要求が解けなくなった")
        #expect(request.unknownKeys == ["somethingNew"])
        let warnings = request.clamped().warnings
        #expect(warnings.count == 1, "\(warnings)")
        #expect(warnings.first?.contains("somethingNew") == true, "\(warnings)")
    }

    @Test("綴りを誤った鍵は、等倍で撮ったうえで名乗る")
    func namesAMisspelledKey() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: #"{"id":"x3","sacle":0.5}"#, to: facet)
        let request = try #require(Self.request(observer.pendingRequest()))
        #expect(request.id == "x3")
        #expect(request.scale == 1, "知らない鍵 sacle を scale として読んだ")
        #expect(request.clamped().warnings.contains { $0.contains("sacle") })
    }

    /// **読めない要求の応答にも、知らない鍵を名乗る** (#2392)。`sacle` の綴りの誤りに加えて別の鍵の型も
    /// 誤っているとき、直したのに次の応答で初めて `sacle` が出る、という 2 度手間にしない。
    @Test(
        "読めない要求の理由にも、知らない鍵を名乗る",
        arguments: [
            (#"{"id":"u","sacle":0.5,"count":2.5}"#, "count"),
            (#"{"id":"u","sacle":0.5,"scale":"0.5"}"#, "scale"),
            (#"{"id":"u","sacle":0.5,"every":true}"#, "every"),
        ] as [(String, String)])
    func namesAnUnknownKeyInAnUnreadableRequestToo(_ request: String, _ key: String) throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: request, to: facet)
        guard case .unreadable(_, let reason) = try #require(observer.pendingRequest()) else {
            Issue.record("読めないはずの要求が読めた")
            return
        }
        #expect(reason.contains(key), "\(reason)")
        #expect(reason.contains("sacle"), "知らない鍵が名乗られない: \(reason)")
    }

    @Test("知らない鍵が無ければ、警告は足さない")
    func namesNothingWhenEveryKeyIsKnown() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: #"{"id":"k1","scale":0.5,"count":2,"every":3}"#, to: facet)
        let request = try #require(Self.request(observer.pendingRequest()))
        #expect(request.unknownKeys.isEmpty)
        #expect(request.clamped().warnings.isEmpty)
    }

    /// 名乗る名前は書き手が置いた長さのままには写さない (数の字面を写さないのと同じ)。
    @Test("知らない鍵が多くても長くても、名乗りは伸び続けない")
    func boundsTheNamingOfUnknownKeys() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        let many = (0..<50).map { "\"extra\($0)\":1" }.joined(separator: ",")
        let long = String(repeating: "k", count: 5000)
        try write(request: "{\"id\":\"b1\",\"\(long)\":1,\(many)}", to: facet)
        let request = try #require(Self.request(observer.pendingRequest()))
        let warnings = request.clamped().warnings
        #expect(warnings.count == 1, "\(warnings)")
        #expect((warnings.first?.count ?? 0) < 400, "\(warnings.first?.count ?? 0) 文字")
        #expect(warnings.first?.contains("extra0") == true, "\(warnings)")
    }

    @Test("壊れた要求で走っているスケッチを止めない")
    func survivesAMalformedRequest() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: "{ this is not json", to: facet)
        #expect(observer.pendingRequest() == nil)
    }

    @Test("応答は原子的に置かれ、一時ファイルを残さない")
    func writesTheReportAtomically() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        observer.finish(report(id: "a1", image: nil))

        let names = try FileManager.default.contentsOfDirectory(atPath: facet.path)
        #expect(names.contains("report.json"))
        #expect(!names.contains { $0.hasSuffix(".tmp") })

        let written = try Data(contentsOf: facet.appendingPathComponent("report.json"))
        let decoded = try JSONSerialization.jsonObject(with: written) as? [String: Any]
        #expect(decoded?["id"] as? String == "a1")
        #expect(decoded?["schemaVersion"] as? Int == 2)
    }

    @Test("撮り始める前に、前回の目録と絵が消えている")
    func clearsTheStaleProductsBeforeCapturing() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        let stale = ["frame-000.png", "frame-001.png"].map(facet.appendingPathComponent)
        for url in stale { try Data("古い絵".utf8).write(to: url) }
        observer.finish(report(id: "a1", image: "frame-000.png"))

        observer.clearProducts()

        // 新しい識別子の目録と古い絵を、読み手が組にできない状態にする
        for url in stale { #expect(!FileManager.default.fileExists(atPath: url.path)) }
        #expect(
            !FileManager.default.fileExists(
                atPath: facet.appendingPathComponent("report.json").path))
    }

    /// 目録や絵の名前をディレクトリが使っていても、`removeItem` のように中身ごと消さない。
    /// 消さなかったものは、消した並びに入れない。
    @Test("撮り始める前の掃除は、目録や絵の名前のディレクトリを中身ごと消さない")
    func clearingKeepsDirectoriesThatUseTheNames() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        let report = facet.appendingPathComponent("report.json")
        let picture = facet.appendingPathComponent("frame-000.png")
        for directory in [report, picture] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("keep".utf8).write(to: directory.appendingPathComponent("inner.txt"))
        }
        let ordinary = facet.appendingPathComponent("frame-001.png")
        try Data("古い絵".utf8).write(to: ordinary)

        let removed = observer.clearProducts().map(\.lastPathComponent)

        #expect(removed == ["frame-001.png"], "残したものを消した並びに入れている: \(removed)")
        for directory in [report, picture] {
            let inner = directory.appendingPathComponent("inner.txt")
            #expect(FileManager.default.fileExists(atPath: inner.path), "\(directory.lastPathComponent) の中身が消えた")
        }
        #expect(!FileManager.default.fileExists(atPath: ordinary.path))
    }

    @Test("消すのは目録が先で、絵は後")
    func removesTheIndexBeforeTheImagesItPointsAt() throws {
        // 逆順だと、古い目録が指す絵だけが消えた状態を読み手が掴むウィンドウが空く
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        for name in ["frame-000.png", "frame-001.png"] {
            try Data("古い絵".utf8).write(to: facet.appendingPathComponent(name))
        }
        observer.finish(report(id: "a1", image: "frame-000.png"))

        let removed = observer.clearProducts().map(\.lastPathComponent)

        #expect(removed == ["report.json", "frame-000.png", "frame-001.png"])
    }

    @Test("撮る枚数と間隔は、範囲の端で切ったことが分かる形で切られる")
    func clampsTheCountAndIntervalOutLoud() {
        let asked = ObservationRequest(id: "a1", count: 5_000, every: 600)
        let limits = asked.clamped()
        #expect(limits.count == ObservationRequest.maximumCount)
        #expect(limits.every == ObservationRequest.maximumEvery)
        // **黙って切らない。** 頼んだ枚数と返った枚数の食い違いが応答から読めないと、
        // 読み手は「動きが途中で止まった」と「範囲の端で切られた」を区別できない
        #expect(limits.warnings.count == 2)
        #expect(limits.warnings.allSatisfy { $0.contains("5000") || $0.contains("600") })

        // 収まっている要求は素通し。ことわりも足さない
        let modest = ObservationRequest(id: "a2", count: 8, every: 3).clamped()
        #expect((modest.count, modest.every) == (8, 3))
        #expect(modest.warnings.isEmpty)

        // 0 や負の数を置かれても 1 枚以上・1 フレーム以上に寄せる (スキーマは
        // 弾くが、実装は書き手がスキーマを守ったことを当てにしない)
        let absurd = ObservationRequest(id: "a3", count: 0, every: -4).clamped()
        #expect((absurd.count, absurd.every) == (1, 1))
        // 切った理由は下限で、上限ではない (#1699)
        #expect(
            absurd.warnings == [
                "The number of shots went from 0 to 1 (the floor is 1)",
                "The interval went from -4 to 1 frames (the floor is 1)",
            ])
    }

    /// 縮小率・枚数・間隔を丸めたときの、値とことわりの原文 ([#1699]・[#1814])。
    ///
    /// 直す前は、枚数と間隔を下の端 (0・負 → 1) で丸めたときも上限を名乗り、縮小率は
    /// 範囲 `(0, 1]` の外でもことわりなしに実寸へ倒していた。読み手 (観測の応答を読む
    /// 機械・人) は、切られた理由を取り違えるか、切られたことに気付かない。
    ///
    /// [#1699]: https://github.com/mokume-metal/mokume/issues/1699
    /// [#1814]: https://github.com/mokume-metal/mokume/issues/1814
    nonisolated struct ClampCase: CustomTestStringConvertible, Sendable {
        var scale: Double = 1
        var count = 1
        var every = 1
        let expected: (scale: Double, count: Int, every: Int)
        let warnings: [String]

        var testDescription: String { "scale \(scale)・count \(count)・every \(every)" }

        static let all: [ClampCase] = [
            // 枚数: 上の端・下の端・範囲の中 (両端を含む)
            ClampCase(
                count: 5_000, expected: (1, 120, 1),
                warnings: ["The number of shots went from 5000 to 120 (the ceiling is 120)"]),
            ClampCase(
                count: 0, expected: (1, 1, 1),
                warnings: ["The number of shots went from 0 to 1 (the floor is 1)"]),
            ClampCase(
                count: -3, expected: (1, 1, 1),
                warnings: ["The number of shots went from -3 to 1 (the floor is 1)"]),
            ClampCase(count: 120, expected: (1, 120, 1), warnings: []),
            ClampCase(count: 1, expected: (1, 1, 1), warnings: []),
            // 間隔: 上の端・下の端・範囲の中 (両端を含む)
            ClampCase(
                every: 600, expected: (1, 1, 60),
                warnings: ["The interval went from 600 to 60 frames (the ceiling is 60)"]),
            ClampCase(
                every: -4, expected: (1, 1, 1),
                warnings: ["The interval went from -4 to 1 frames (the floor is 1)"]),
            ClampCase(
                every: 0, expected: (1, 1, 1),
                warnings: ["The interval went from 0 to 1 frames (the floor is 1)"]),
            ClampCase(every: 60, expected: (1, 1, 60), warnings: []),
            ClampCase(count: 8, every: 3, expected: (1, 8, 3), warnings: []),
            // 縮小率: 上の外・下の外 (0・負・数でない)・範囲の中 (上の端を含む)
            ClampCase(
                scale: 2, expected: (1, 1, 1),
                warnings: ["The scale went from 2.0 to 1.0 (the ceiling is 1.0)"]),
            ClampCase(
                scale: 0, expected: (1, 1, 1),
                warnings: ["The scale went from 0.0 to 1.0 (a scale must be above 0, so full size was used)"]),
            ClampCase(
                scale: -1, expected: (1, 1, 1),
                warnings: ["The scale went from -1.0 to 1.0 (a scale must be above 0, so full size was used)"]),
            ClampCase(
                scale: .nan, expected: (1, 1, 1),
                warnings: ["The scale went from nan to 1.0 (a scale must be above 0, so full size was used)"]),
            ClampCase(scale: 0.5, expected: (0.5, 1, 1), warnings: []),
            ClampCase(scale: 1, expected: (1, 1, 1), warnings: []),
        ]
    }

    @Test("丸めたことわりは、切った端を名乗る (#1699・#1814)", arguments: ClampCase.all)
    func namesTheBoundItClampedTo(_ clampCase: ClampCase) {
        let limits = ObservationRequest(
            id: "a1", scale: clampCase.scale, count: clampCase.count, every: clampCase.every
        ).clamped()
        #expect(limits.scale == clampCase.expected.scale)
        #expect((limits.count, limits.every) == (clampCase.expected.count, clampCase.expected.every))
        #expect(limits.warnings == clampCase.warnings)
    }

    @Test("撮った絵の名前は、名前順が撮った順になる")
    func namesTheImagesInCaptureOrder() {
        let names = (0..<12).map(FrameObserver.imageFileName(at:))
        #expect(names.first == "frame-000.png")
        #expect(names == names.sorted())
    }

    /// 与えた時刻でフレームを数えた集計器を作る。
    private static func tempo(recording moments: [Double]) -> FrameTempo {
        var tempo = FrameTempo()
        for moment in moments { tempo.record(now: moment) }
        return tempo
    }

    @Test("応答の鍵が、正典に置いた代表例と一致する")
    func staysInStepWithTheCanonicalExample() throws {
        // 実装 → 代表例 → スキーマの鎖のうち、ここは 1 本目を守る。実装に鍵を足して
        // 代表例を更新し忘れると落ちる (代表例とスキーマのずれは make ci-check が見る)
        let full = ObservationReport(
            id: "a1",
            image: "frame.png",
            frame: 1,
            time: 0.5,
            size: .init(width: 4, height: 4),
            warnings: [],
            stats: FrameStats.summarize(
                DisplayImage(width: 2, height: 2, bytes: [UInt8](repeating: 0, count: 16))),
            load: RuntimeLoad.sample(
                tempo: Self.tempo(recording: [0, 0.016, 0.033]), budget: FrameBudget(frameRate: 60),
                now: 0.033),
            values: ["angle": .float(1.0)],
            inputs: [
                SourceReport(
                    name: "camera", state: .running,
                    lastArrival: Arrival(frame: 1, time: 0.5, hostTime: 0))
            ],
            stamp: "b3f1a20c")
        let encoded = try JSONEncoder().encode(full)
        let produced = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]

        let exampleURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // MokumeCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // リポジトリ直下
            .appendingPathComponent("Schemas/examples/observe-report.json")
        let example =
            try JSONSerialization.jsonObject(with: Data(contentsOf: exampleURL)) as? [String: Any]

        #expect(Set(produced?.keys ?? [:].keys) == Set(example?.keys ?? [:].keys))
    }

    // MARK: - 要求を取りこぼさない (#221)

    @Test("置いている途中を掴んでも、要求は失われない")
    func keepsARequestThatCouldNotBeReadYet() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        let requestURL = facet.appendingPathComponent("request.json")
        try write(request: #"{"id":"a1"}"#, to: facet)

        // 書き手が置き終える前の状態を作る (読めないだけで、中身は正しい)。
        // 最終更新時刻は変わらないので、読めるようになった後も同じ 1 件である
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: requestURL.path)
        #expect(observer.pendingRequest() == nil)

        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644], ofItemAtPath: requestURL.path)
        #expect(observer.pendingRequest()?.id == "a1")
    }

    /// **型の違う値で解けない要求も、`id` を読めれば応える** ([#2550](https://github.com/mokume-metal/mokume/issues/2550)・
    /// #2392 の 2.)。撮らずに、前回の成果物を先に消し、理由を `warnings` に載せた目録を書く
    /// (ADR-0018 決定 3)。応えないと、書き手には「届いたが読めなかった」と「走っていない」の見分けが
    /// 付かない。
    @Test(
        "型の違う値で解けない要求にも、撮らずに id を echo し、理由を載せて応える",
        arguments: [
            (#"{"id":"x1","scale":"0.5"}"#, "scale"),
            (#"{"id":"x1","scale":true}"#, "scale"),
            // 整数でない数。Foundation が外へ出す誤りは場所が空で "The given data was not valid JSON."
            // と言う (JSON でない、は嘘) ので、読む鍵ごとに受けて鍵と理由を言い直す (#2805)。
            // 桁あふれの大きな数 (`1e19` など) は読めない要求にせず、範囲の丸めで撮る (下の検査)
            (#"{"id":"x1","count":2.5}"#, "count"),
            (#"{"id":"x1","every":0.5}"#, "every"),
            // 桁の多い端数つきの数も整数でない (#3959)。`JSONDecoder` の `Int` への読みは端数を捨てる
            (#"{"id":"x1","count":1.00000000000000000000001}"#, "count"),
            (#"{"id":"x1","every":12345678901234567.5}"#, "every"),
            (#"{"id":"x1","count":100000000000000000000000000000.5}"#, "count"),
        ] as [(String, String?)])
    func answersARequestThatCannotBeDecoded(_ request: String, _ key: String?) throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        // 前回の成果物が残っている
        try Data([0]).write(to: facet.appendingPathComponent("frame-000.png"))
        observer.finish(report(id: "old", image: "frame-000.png"))
        try write(request: request, to: facet)

        let pending = try #require(observer.pendingRequest(), "要求が黙って捨てられた")
        #expect(pending.id == "x1")
        #expect(Self.request(pending) == nil, "解けないのに、撮る要求として渡した")
        guard case .unreadable(let id, let reason) = pending else { return }
        if let key { #expect(reason.contains(key), "\(reason)") }
        // 構文の誤りではないのに「JSON でない」と言わない (スキーマは JSON でないものには応えないと書く)
        #expect(!reason.contains("not valid JSON"), "\(reason)")
        observer.refuse(id: id, reason: reason) { id, warnings in
            report(id: id, image: nil, warnings: warnings)
        }

        let written = try JSONSerialization.jsonObject(
            with: Data(contentsOf: facet.appendingPathComponent("report.json"))) as? [String: Any]
        #expect(written?["id"] as? String == "x1")
        #expect(written?["image"] == nil)
        let warnings = written?["warnings"] as? [String] ?? []
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("could not be read") == true, "\(warnings)")
        #expect(warnings.first?.contains(reason) == true, "\(warnings)")
        // 前回の絵は消してから書く。新しい id の目録と古い絵が組にならない
        #expect(!FileManager.default.fileExists(atPath: facet.appendingPathComponent("frame-000.png").path))
        // 応えた要求は二度拾わない
        try write(request: request, to: facet)
        #expect(observer.pendingRequest() == nil)
    }

    /// **省略できる欄の `null` は、省略と同じに読む** (#2392)。`time: null` は「時刻なし」で、断らない。
    /// MCP サーバはいまの `time`・`count`・`every` の `null` を断る。MCP サーバの側は #2393 で揃える。
    @Test(
        "省略できる欄の null は、書かなかった要求と同じに撮る",
        arguments: ["scale", "count", "every", "time"])
    func readsANullAsOmitted(_ key: String) throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: #"{"id":"n1","\#(key)":null}"#, to: facet)

        let request = try #require(Self.request(observer.pendingRequest()), "null で解けなかった")
        #expect(request == ObservationRequest(id: "n1"))
        #expect(request.time == nil)
        #expect(request.timeWarning == nil)
        #expect(request.clamped().warnings.isEmpty)
    }

    @Test("すべての欄が null でも、書かなかった要求と同じに撮る")
    func readsEveryNullAtOnce() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: #"{"id":"n2","scale":null,"count":null,"every":null,"time":null}"#, to: facet)
        let request = try #require(Self.request(observer.pendingRequest()))
        #expect(request == ObservationRequest(id: "n2"))
        #expect(request.timeWarning == nil)
    }

    /// `null` を受けても、**型の違う `time` は今までどおり断る** (「時刻なし」として成功させない)。
    @Test("time の型の違う値は、null を受けても断る", arguments: [#""5""#, "true", "[]", "1e400"])
    func stillRefusesATimeOfTheWrongType(_ value: String) throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: #"{"id":"t2","time":\#(value)}"#, to: facet)
        let request = try #require(Self.request(observer.pendingRequest()))
        #expect(request.timeWarning != nil, "time: \(value) を時刻なしとして通した")
    }

    /// **型に収まる整数・数の範囲を越えた大きな数は、読めない要求にしない** (#2805)。スキーマの integer / number は
    /// 桁に上限が無く、`1e19` は正しい型で範囲の外の値である。符号の側の端へ寄せ、範囲の丸め (枚数・間隔) と
    /// 実寸 (縮小率) で撮って `warnings` で名乗る — MCP サーバが同じ値を寄せるのと揃う (`Tools.seriesArgument`)。
    @Test(
        "範囲を越えた大きな数は、符号の側の端へ寄せて丸め、warnings で名乗って撮る",
        arguments: [
            (#"{"id":"x1","count":1e19}"#, "the ceiling is 120"),
            (#"{"id":"x1","count":123456789012345678901234567890}"#, "the ceiling is 120"),
            (#"{"id":"x1","count":-123456789012345678901234567890}"#, "the floor is 1"),
            (#"{"id":"x1","every":-1e400}"#, "the floor is 1"),
            (#"{"id":"x1","every":1e400}"#, "the ceiling is 60"),
            (#"{"id":"x1","scale":1e400}"#, "the ceiling is 1.0"),
            (#"{"id":"x1","scale":-1e400}"#, "full size was used"),
        ] as [(String, String)])
    func clampsABigNumberToTheEndOfItsSign(_ request: String, _ expected: String) throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: request, to: facet)
        let read = try #require(Self.request(observer.pendingRequest()), "読めない要求にした")
        #expect(read.id == "x1")
        let warnings = read.clamped().warnings
        #expect(warnings.count == 1, "\(warnings)")
        #expect(warnings.first?.contains(expected) == true, "\(warnings)")
        #expect(read.timeWarning == nil)
    }

    @Test("1e19 の枚数は、Int の上限と同じに丸める")
    func readsABigCountAsTheTopOfInt() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: #"{"id":"x1","count":1e19}"#, to: facet)
        let read = try #require(Self.request(observer.pendingRequest()))
        #expect(read.count == Int.max)
        let expected = ObservationRequest(id: "x1", count: Int.max).clamped()
        #expect(read.clamped().count == expected.count)
        #expect(read.clamped().warnings == expected.warnings)
    }

    /// 名乗りは**数の字面を写さない** (#2805)。桁が多いほど応答の 1 行が伸びると、書き手の置いた長さが
    /// そのまま返る。
    @Test("桁の多すぎる整数でも、名乗りは字面の長さに比例して伸びない")
    func doesNotEchoTheDigitsOfANumberThatDoesNotFit() throws {
        func warnings(ofDigits count: Int, key: String) throws -> [String] {
            let facet = try makeFacet()
            let observer = FrameObserver(directory: facet)
            try write(
                request: "{\"id\":\"x1\",\"\(key)\":" + String(repeating: "9", count: count) + "}",
                to: facet)
            return try #require(Self.request(observer.pendingRequest())).clamped().warnings
        }
        let few = try warnings(ofDigits: 30, key: "count")
        let many = try warnings(ofDigits: 5000, key: "count")
        #expect(many == few, "字面の長さで名乗りが変わる")
        #expect(many.joined().count < 200)
        #expect(!many.joined().contains("9999"), "数の字面を写した")
    }

    /// 整数でない数の理由も、字面を写さない。
    @Test("整数でない数の理由は、桁の多さで伸びない")
    func doesNotEchoTheDigitsOfAFraction() throws {
        func reason(_ fraction: String) throws -> String {
            let facet = try makeFacet()
            let observer = FrameObserver(directory: facet)
            try write(request: "{\"id\":\"x1\",\"count\":\(fraction)}", to: facet)
            guard case .unreadable(_, let reason) = try #require(observer.pendingRequest()) else {
                Issue.record("解けないはずの要求が解けた")
                return ""
            }
            return reason
        }
        let long = try reason("0." + String(repeating: "7", count: 5000))
        #expect(long.count < 200, "\(long.count) 文字")
        #expect(!long.contains("7777"), "数の字面を写した")
    }

    /// **`id` が読めない要求は、echo する相手が無いので応えない** (欠け・文字列でない・途中で切れた
    /// JSON・JSON でない)。
    @Test(
        "id が読めない要求は、応える相手として渡さない",
        arguments: [#"{"scale":0.5}"#, #"{"id":5,"scale":0.5}"#, #"{"id":"x1","scale":0.5"#, "not json"])
    func dropsARequestWithoutAReadableID(_ request: String) throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: request, to: facet)
        #expect(observer.pendingRequest() == nil)
        #expect(observer.readCount == 1)
        #expect(observer.pendingRequest() == nil)
        #expect(observer.readCount == 1)
    }

    @Test("解けない要求は 1 度だけ読んで捨てる")
    func readsAnUndecodableRequestOnlyOnce() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: "{ これは JSON ではない", to: facet)

        #expect(observer.pendingRequest() == nil)
        #expect(observer.readCount == 1)

        // 再読しても直らないものを毎フレーム開き直さない
        #expect(observer.pendingRequest() == nil)
        #expect(observer.readCount == 1)
    }

    @Test("連続して置き換えられても、1 つも取りこぼさない")
    func losesNothingAcrossManyReplacements() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)

        var answered: [String] = []
        for index in 1...100 {
            let id = "r\(index)"
            try write(request: #"{"id":"\#(id)"}"#, to: facet)
            guard let request = observer.pendingRequest() else { continue }
            observer.finish(report(id: request.id, image: nil))
            answered.append(request.id)
        }

        #expect(answered == (1...100).map { "r\($0)" })
    }

    @Test("応答を書けなくても、同じ要求を拾い直し続けない")
    func doesNotSpinOnARequestItCannotAnswer() throws {
        let facet = try makeFacet()
        let observer = FrameObserver(directory: facet)
        try write(request: #"{"id":"a1"}"#, to: facet)
        #expect(observer.pendingRequest()?.id == "a1")

        // 書き込み先を塞ぐ。応答は書けないが、応えようとしたことは残る
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: facet.path)
        observer.finish(report(id: "a1", image: nil))
        // **投げる代わりに名乗る。** かつては `throws` だったが、唯一の呼び手が `try?` で
        // 握り潰しており、置けなかったことがどこにも現れなかった (#989)
        #expect(AtomicFile.hasWarned(about: WorkDirectory.reportURL(under: facet)))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: facet.path)

        #expect(observer.pendingRequest() == nil)
    }

    // MARK: - 起動し直しても二度処理しない (#1143)
    //
    // プロセスの入れ替わりは、同じ区画で 2 つ目を作ることで表す。記録は応答そのもので、
    // **応答が同じ識別子を持っていれば応えた**、持っていなければ応えていない。

    @Test("起動し直しても、応えた要求は二度処理しない")
    func doesNotServeAnAnsweredRequestAfterRelaunch() throws {
        let facet = try makeFacet()
        let first = FrameObserver(directory: facet)
        try write(request: #"{"id":"a1"}"#, to: facet)
        let request = try #require(first.pendingRequest())
        first.finish(report(id: request.id, image: nil))

        let second = FrameObserver(directory: facet)
        for _ in 0..<10 { #expect(second.pendingRequest() == nil) }
        // 見送った要求を毎フレーム開き直さない — 要求が無いときと同じ費用へ戻る
        #expect(second.readCount == 1)
    }

    @Test("残っている応答と識別子が違えば、起動し直した先で拾う")
    func servesARequestTheReportDoesNotAnswer() throws {
        let facet = try makeFacet()
        let first = FrameObserver(directory: facet)
        try write(request: #"{"id":"a1"}"#, to: facet)
        let request = try #require(first.pendingRequest())
        first.finish(report(id: request.id, image: nil))
        // 誰も走っていない間に、次の要求が置かれた
        try write(request: #"{"id":"a2"}"#, to: facet)

        #expect(FrameObserver(directory: facet).pendingRequest()?.id == "a2")
    }

    @Test("撮り終える前に落ちた要求は、起動し直した先で応え直す")
    func reanswersARequestThatWasNeverFinished() throws {
        let facet = try makeFacet()
        let first = FrameObserver(directory: facet)
        try write(request: #"{"id":"a1"}"#, to: facet)
        first.finish(report(id: try #require(first.pendingRequest()).id, image: nil))
        try write(request: #"{"id":"a2"}"#, to: facet)
        #expect(first.pendingRequest()?.id == "a2")
        // 撮り始めに目録を消したところで落ちた。読み手は a2 の目録を待ったままである
        first.clearProducts()

        #expect(FrameObserver(directory: facet).pendingRequest()?.id == "a2")
    }

    @Test("応答を書けなかった要求は、起動し直した先で応え直す")
    func reanswersARequestWhoseReportWasNeverWritten() throws {
        let facet = try makeFacet()
        let first = FrameObserver(directory: facet)
        try write(request: #"{"id":"a1"}"#, to: facet)
        #expect(first.pendingRequest()?.id == "a1")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: facet.path)
        first.finish(report(id: "a1", image: nil))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: facet.path)

        // 応えようとした記録は、落ちたプロセスの中にしか無かった。読み手に応答は
        // 届いていないので、応え直すのが正しい
        #expect(FrameObserver(directory: facet).pendingRequest()?.id == "a1")
    }

    // MARK: - 重なった世代 (#1162)

    /// 見張りは切り替えの瞬間だけ 2 世代を重ねる。重なっている間に次の世代が要求を拾うと、
    /// 撮り始めに前の世代の絵を消し、2 つの列が区画の上で並走する
    /// ([#1162](https://github.com/mokume-metal/mokume/issues/1162))。
    @Test("別の世代が区画を持っている間は要求を拾わず、居なくなったら拾う")
    func waitsWhileAnotherGenerationHoldsTheFacet() throws {
        let facet = try makeFacet()
        let outgoing = try OtherGenerationFixture(holding: facet)
        let incoming = FrameObserver(directory: facet)
        try write(request: #"{"id":"a1"}"#, to: facet)

        for _ in 0..<5 {
            #expect(incoming.pendingRequest() == nil, "前の世代が居る間に、次の世代が要求を拾っている")
        }
        // 持っていない間は中身を開かない — 引き継いだ後に拾えるよう、見たことにもしない
        #expect(incoming.readCount == 0)

        outgoing.leave()
        #expect(incoming.pendingRequest()?.id == "a1")
    }

    /// 次の世代は作った時点で応答を 1 度読む。**その後に前の世代が応えた要求**は、作った
    /// 時点の記録には入っていない — 引き継いだ時点で読み直さないと、同じ識別子に 2 つの
    /// 世代が順に応える (受け渡しの端の二重応答)。
    @Test("前の世代が引き継ぐ前に応えた要求に、次の世代はもう一度応えない")
    func doesNotAnswerWhatTheOutgoingGenerationAnswered() throws {
        let facet = try makeFacet()
        let outgoing = try OtherGenerationFixture(holding: facet)
        let incoming = FrameObserver(directory: facet)
        try write(request: #"{"id":"a1"}"#, to: facet)
        // 次の世代が作られた後に、前の世代が応えた
        FrameObserver(directory: facet).finish(report(id: "a1", image: nil))

        outgoing.leave()
        for _ in 0..<5 {
            #expect(incoming.pendingRequest() == nil, "前の世代が応えた要求に、もう一度応えている")
        }
    }

    @Test("前の世代が応え終える前に居なくなった要求は、引き継いだ世代が応える")
    func answersWhatTheOutgoingGenerationLeftUnfinished() throws {
        let facet = try makeFacet()
        FrameObserver(directory: facet).finish(report(id: "a0", image: nil))
        let outgoing = try OtherGenerationFixture(holding: facet)
        let incoming = FrameObserver(directory: facet)
        try write(request: #"{"id":"a1"}"#, to: facet)
        #expect(incoming.pendingRequest() == nil)

        // 撮っている途中で落とされた。応答は前の要求のまま
        outgoing.leave()
        #expect(incoming.pendingRequest()?.id == "a1")
    }

    @Test("基準は作業ディレクトリで、環境から与えられれば上書きされる")
    func resolvesTheBaseDirectory() {
        let current = URL(
            fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        #expect(WorkDirectory.resolve(environment: [:]) == current)
        #expect(WorkDirectory.resolve(environment: ["MOKUME_WORK_DIR": ""]) == current)
        #expect(
            WorkDirectory.resolve(environment: ["MOKUME_WORK_DIR": "/tmp/sketch"]).path
                == "/tmp/sketch")
        // 相対で与えられたら、読み取り側の作業ディレクトリを基準に絶対化する
        #expect(
            WorkDirectory.resolve(environment: ["MOKUME_WORK_DIR": "work"]).path
                == current.appendingPathComponent("work").standardizedFileURL.path)
    }

    @Test("環境から与えられたかどうかを、道具が問い合わせられる")
    func reportsWhetherTheBaseWasGiven() {
        // 道具は自分の既定値 (スケッチのパッケージの場所) を持っているので、
        // 「与えられていない」と「作業ディレクトリ」を区別できる必要がある
        #expect(WorkDirectory.given(environment: [:]) == nil)
        #expect(WorkDirectory.given(environment: ["MOKUME_WORK_DIR": ""]) == nil)
        // 与えられたときの扱いは resolve と同じ規則 (絶対化まで含めて 1 箇所)
        for value in ["/tmp/sketch", "work", "~/sketch"] {
            #expect(
                WorkDirectory.given(environment: ["MOKUME_WORK_DIR": value])
                    == WorkDirectory.resolve(environment: ["MOKUME_WORK_DIR": value]))
        }
    }

    @Test("刻印は渡されたときだけ載る")
    func carriesTheStampOnlyWhenGiven() {
        #expect(SourceStamp.resolve(environment: [:]) == nil)
        #expect(SourceStamp.resolve(environment: ["MOKUME_SOURCE_STAMP": ""]) == nil)
        #expect(SourceStamp.resolve(environment: ["MOKUME_SOURCE_STAMP": "b3f1"]) == "b3f1")
    }
}
