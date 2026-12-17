// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import IOSurface
import MokumeTestSupport
import Testing

@testable import MokumeCore

/// 絵を渡す面の検査 (#703)。
///
/// **読む側は Metal を通さない。** 面の番号から `IOSurfaceLookup` で引き、素のバイトとして
/// 読む — 別のプロセスから読めることを言いたいので、書いた側のテクスチャを覗いては意味が
/// 無い。
enum SharedSurfaceReader {
    /// 番号で引いた面から、1 画素を読む。
    ///
    /// 半精度 4 成分が行ごとに並んでいる。**行の間隔は面が決める** (整列のため幅ぶんより
    /// 広いことがある) ので、必ず面に訊く。
    static func pixel(id: UInt32, x: Int, y: Int) -> (
        red: Float, green: Float, blue: Float, alpha: Float
    )? {
        guard let surface = IOSurfaceLookup(id) else { return nil }
        IOSurfaceLock(surface, .readOnly, nil)
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        guard let base = IOSurfaceGetBaseAddress(surface) as UnsafeMutableRawPointer? else {
            return nil
        }
        let bytesPerRow = IOSurfaceGetBytesPerRow(surface)
        let offset = y * bytesPerRow + x * SharedFrameSurface.bytesPerPixel
        let components = base.advanced(by: offset).assumingMemoryBound(to: Float16.self)
        return (
            Float(components[0]), Float(components[1]), Float(components[2]),
            Float(components[3])
        )
    }
}

/// 区画の名乗りだけを見る。**GPU は要らない。**
@Suite("絵を渡す面 (区画の名乗り)")
struct SharedFrameSurfaceFacetTests {
    @Test("区画の名前は一覧から取っている")
    func facetNameComesFromTheList() {
        #expect(StartupReads.viewport.key == "viewport")
        #expect(StartupReads.viewport.origin == .facet)
        // 区画で道具が決めるのはこれだけ — 他が .user であることまで見る
        #expect(StartupReads.viewport.decidedBy == .tool)
        for entry in StartupReads.all where entry.origin == .facet && entry.key != "viewport" {
            #expect(entry.decidedBy == .user, "\(entry.key) が道具の決めるものになっている")
        }
    }

    /// **番号だけで引ける印が載っていること。** 載っていないと `IOSurfaceLookup` は同じ
    /// プロセスからしか通らず、外から引くと黙って `nil` が返る — 症状は「ウィンドウは出ているのに
    /// 真っ白」としてしか現れない (#704)。同じプロセスからの検査では捕まらないので、
    /// せめて印が載っていることをここで見る。
    @Test("面には、番号だけで引ける印が載っている")
    func theSurfaceIsMarkedGlobal() {
        let properties = SharedFrameSurface.properties(width: 16, height: 8)
        let dictionary = properties as NSDictionary
        #expect(dictionary[SharedFrameSurface.globalKey] as? Bool == true)
        // 綴りは非推奨の定数と同じもの。**直に書いてあるので、ここで釘を刺す**
        #expect(SharedFrameSurface.globalKey as String == "IOSurfaceIsGlobal")
        #expect(dictionary[kIOSurfaceWidth] as? Int == 16)
        #expect(dictionary[kIOSurfaceHeight] as? Int == 8)
    }

    @Test("区画の場所は、基準を外から渡しても同じ形になる")
    func theFacetPathIsTheSameShapeUnderAnyBase() {
        let base = URL(fileURLWithPath: "/tmp/sketch", isDirectory: true)
        let facet = WorkDirectory.facet("viewport", under: base)
        #expect(facet.path == "/tmp/sketch/.mokume/viewport")
        // 既定の基準でも同じ規則を通る (綴りが 2 か所に分かれていない)
        #expect(
            WorkDirectory.facet("viewport")
                == WorkDirectory.facet("viewport", under: WorkDirectory.base))
    }
}

/// 置かれた番号を読む側の検査。**GPU は要らない。**
@Suite("絵を渡す面 (番号を読む)")
struct SharedFrameManifestTests {
    private func withManifest<T>(_ json: String?, _ body: (URL) throws -> T) throws -> T {
        let directory = try TestScratch.directory("mokume-manifest")
        defer { try? FileManager.default.removeItem(at: directory) }
        if let json {
            try Data(json.utf8).write(
                to: directory.appendingPathComponent(SharedFrameSurface.manifestName))
        }
        return try body(directory)
    }

    @Test("置かれた番号と大きさを読む")
    func readsWhatWasPublished() throws {
        try withManifest(#"{"schemaVersion":1,"ids":[7,8,9],"width":960,"height":540}"#) {
            let manifest = try #require(SharedFrameSurface.readManifest(at: $0))
            #expect(manifest.ids == [7, 8, 9])
            #expect(manifest.width == 960)
            #expect(manifest.height == 540)
            // 倍率を書かない子 (古いライブラリ) の目録も読む。ウィンドウの大きさには触らない
            #expect(manifest.windowScale == nil)
        }
    }

    /// **倍率は絵の出る出ないに関わらない。** 開けない値を理由に目録ごと捨てると、ウィンドウの
    /// 大きさの話で絵が消える (#1624)。
    @Test("ウィンドウの倍率を読み、開けない値は頼まれていないものとして読む")
    func readsTheWindowScale() throws {
        try withManifest(
            #"{"schemaVersion":1,"ids":[7],"width":320,"height":180,"windowScale":4}"#
        ) {
            #expect(SharedFrameSurface.readManifest(at: $0)?.windowScale == 4)
        }
        for bad in ["0", "-1", "\"big\"", "null"] {
            try withManifest(
                #"{"schemaVersion":1,"ids":[7],"width":16,"height":8,"windowScale":"#
                    + bad + "}"
            ) {
                let manifest = try #require(
                    SharedFrameSurface.readManifest(at: $0), "倍率 \(bad) で目録ごと捨てた")
                #expect(manifest.windowScale == nil, "倍率 \(bad)")
            }
        }
    }

    /// **全画面の頼みは任意の欄である** ([#2188](https://github.com/mokume-metal/mokume/issues/2188))。書かない古い
    /// ライブラリの子の目録も読み、形が違う・使えない値は、目録ごと捨てずに「頼まれていない」として読む。
    @Test("全画面の頼みを読み、無い・読めない値は頼まれていないものとして読む")
    func readsTheFullScreenDisplay() throws {
        let head = #"{"schemaVersion":1,"ids":[7],"width":16,"height":8,"fullScreenDisplay":"#
        try withManifest(head + #"{"number":2,"name":"LG ULTRAWIDE","screenID":77}}"#) {
            let manifest = try #require(SharedFrameSurface.readManifest(at: $0))
            #expect(
                manifest.fullScreenDisplay
                    == SharedFrameSurface.FullScreenDisplay(
                        number: 2, name: "LG ULTRAWIDE", screenID: 77))
        }
        try withManifest(#"{"schemaVersion":1,"ids":[7],"width":16,"height":8}"#) {
            #expect(SharedFrameSurface.readManifest(at: $0)?.fullScreenDisplay == nil)
        }
        for bad in [
            "2", #""LG""#, "null", "{}", #"{"number":0,"name":"x","screenID":3}"#,
            #"{"number":2,"name":"x","screenID":0}"#, #"{"number":2,"name":"x","screenID":-1}"#,
            #"{"number":"2","name":"x","screenID":3}"#, #"{"number":2,"screenID":3}"#,
        ] {
            try withManifest(head + bad + "}") {
                let manifest = try #require(
                    SharedFrameSurface.readManifest(at: $0), "全画面の頼み \(bad) で目録ごと捨てた")
                #expect(manifest.fullScreenDisplay == nil, "全画面の頼み \(bad)")
                #expect(manifest.ids == [7], "絵の番号まで読めなくなった")
            }
        }
    }

    /// **書き手の子の番号は任意の欄である** ([#2982](https://github.com/mokume-metal/mokume/issues/2982))。
    /// 書かない古いライブラリの子の目録も読み、読めない値は目録ごと捨てずに「印が無い」として読む。
    @Test("書き手の子の番号を読み、無い・読めない値は印が無いものとして読む")
    func readsTheWriterPid() throws {
        try withManifest(#"{"schemaVersion":1,"ids":[7],"width":16,"height":8,"pid":4242}"#) {
            #expect(SharedFrameSurface.readManifest(at: $0)?.pid == 4242)
        }
        try withManifest(#"{"schemaVersion":1,"ids":[7],"width":16,"height":8}"#) {
            let manifest = try #require(SharedFrameSurface.readManifest(at: $0))
            #expect(manifest.pid == nil, "欄の無い目録は印が無い")
            #expect(manifest.ids == [7] && manifest.width == 16 && manifest.height == 8)
        }
        for bad in ["0", "-3", "1.5", "\"x\"", "null", "99999999999"] {
            try withManifest(
                #"{"schemaVersion":1,"ids":[7],"width":16,"height":8,"pid":"# + bad + "}"
            ) {
                let manifest = try #require(
                    SharedFrameSurface.readManifest(at: $0), "番号 \(bad) で目録ごと捨てた")
                #expect(manifest.pid == nil, "番号 \(bad)")
                #expect(manifest.ids == [7])
            }
        }
    }

    /// **知らない版は読まない。** 推測で解くと、食い違いが絵の壊れ方として出る。
    @Test("版が違えば読まない")
    func refusesAnUnknownVersion() throws {
        try withManifest(#"{"schemaVersion":2,"ids":[7],"width":16,"height":8}"#) {
            #expect(SharedFrameSurface.readManifest(at: $0) == nil)
        }
    }

    @Test("番号が空・大きさが 0 なら読まない")
    func refusesAnEmptyOrDegenerateManifest() throws {
        try withManifest(#"{"schemaVersion":1,"ids":[],"width":16,"height":8}"#) {
            #expect(SharedFrameSurface.readManifest(at: $0) == nil)
        }
        try withManifest(#"{"schemaVersion":1,"ids":[7],"width":0,"height":8}"#) {
            #expect(SharedFrameSurface.readManifest(at: $0) == nil)
        }
    }

    @Test("置かれていなければ読まない")
    func refusesAMissingManifest() throws {
        try withManifest(nil) { #expect(SharedFrameSurface.readManifest(at: $0) == nil) }
    }
}

@Suite(
    "絵を渡す面",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
@MainActor
struct SharedFrameSurfaceTests {
    /// 区画を 1 つ作って渡す。後片付けまで面倒を見る。
    private func withFacet<T>(_ body: (URL) throws -> T) throws -> T {
        let directory = try TestScratch.directory("mokume-viewport")
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    /// 面へ載せる速さ。**枚数だけ動かして、他は測れているところに固定する** — この suite が
    /// 見ているのは運び方であって、数え方 (`FrameTempoTests`) ではない。
    static func numbers(frame: Int = 1, rate: Double? = 60, frameTimeMs: Double? = 16.7)
        -> FrameNumbers
    {
        FrameNumbers(
            frameCount: frame, time: Double(frame) / 60, frameRate: rate, frameTimeMs: frameTimeMs)
    }

    /// 積んである投入の結末がすべて届くまで待つ。
    ///
    /// **名乗りは焼きの結末を見てから** ([#2735])。結末は合図より遅れて届くので、待たずに続けて書くと、
    /// 名乗りが 1 回遅れたり、届かないまま次の書き込みが来た面を見送ったりする。本番の書き込みは
    /// リフレッシュごとなので結末は届いている。ここの検査は運び方と中身を見るので、その間合いを作る。
    ///
    /// [#2735]: https://github.com/mokume-metal/mokume/issues/2735
    static func awaitOutcomes(_ gpu: RenderDevice) {
        _ = gpu.droppedWork(after: 0, through: gpu.submissionCount)
    }

    /// 与えた色で埋めた絵を、面へ 1 枚差し出す。
    ///
    /// **控えも名乗らせてから返す。** 公開は 1 枚遅れる (#748) ので、書いただけでは最後の
    /// 1 枚が読み手から見えない — ここの検査が見ているのは運び方と中身であって、遅れ方
    /// (下の「枚数は〜」と `FrameSyncTests`) ではない。
    private func written(
        color: Color, size: (width: Int, height: Int) = (16, 8), times: Int = 1,
        in directory: URL
    ) throws -> SharedFrameSurface {
        let gpu = try RenderDevice()
        let source = try RenderTarget(gpu: gpu, width: size.width, height: size.height)
        try source.fill(with: color)
        let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
        let shared = try SharedFrameSurface(
            gpu: gpu, width: size.width, height: size.height, at: directory)
        try shared.publishManifest()
        for frame in 1..<(times + 1) {
            Self.awaitOutcomes(gpu)
            try shared.write(source, using: presenter, numbers: Self.numbers(frame: frame))
        }
        Self.awaitOutcomes(gpu)
        try shared.publishPending()
        return shared
    }

    @Test("区画が無ければ作らない")
    func withoutFacetItIsNotMade() throws {
        let gpu = try RenderDevice()
        let missing = TestScratch.path("mokume-viewport", isDirectory: true)
        #expect(SharedFrameSurface.makeIfEnabled(gpu: gpu, width: 16, height: 8, at: missing) == nil)
    }

    /// 作れなかった理由を黙って捨てない (#2263)。ウィンドウへ倒すのは正しいが、理由が無いと
    /// 見張りのウィンドウに絵が来ない原因を辿れない。**寸法の関所で落とす** — GPU の確保より
    /// 前に投げるので、資源を食わずに失敗を注入できる。
    @Test("区画が在るのに面を作れなければ、型と理由を 1 行言って nil を返す")
    func failingToMakeTheSurfaceSaysWhy() throws {
        let gpu = try RenderDevice()
        var warnings: [String] = []
        let made = try withFacet { directory in
            SharedFrameSurface.makeIfEnabled(
                gpu: gpu, width: 0, height: 8, at: directory, owner: "test",
                warn: { warnings.append($0) })
        }
        #expect(made == nil)
        try #require(warnings.count == 1, "理由を言わずに nil を返した")
        let line = warnings[0]
        #expect(!line.contains("\n"))
        #expect(line.contains("RenderFailure"))
        #expect(line.contains(RenderFailure.invalidSize(width: 0, height: 8).headline))
    }

    @Test("面から読んだ画素が、同じ経路で普通のテクスチャへ書いたものと一致する")
    func surfaceMatchesTheOrdinaryDestination() throws {
        let color = Color.linear(red: 0.25, green: 0.5, blue: 0.75)
        let gpu = try RenderDevice()
        let source = try RenderTarget(gpu: gpu, width: 16, height: 8)
        try source.fill(with: color)
        let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)

        // 行き先が普通のテクスチャのとき
        let ordinary = try RenderTarget(gpu: gpu, width: 16, height: 8)
        try presenter.draw(source, into: ordinary.texture)
        let expected = try ordinary.readPixels()[8, 4]

        // 行き先が共有の面のとき
        let shared = try withFacet { try written(color: color, in: $0) }
        let actual = try #require(SharedSurfaceReader.pixel(id: shared.ids[0], x: 8, y: 4))

        #expect(actual.red == expected.premultipliedRed)
        #expect(actual.green == expected.premultipliedGreen)
        #expect(actual.blue == expected.premultipliedBlue)
        #expect(actual.alpha == expected.alpha)
    }

    @Test("面はキャンバスと同じ大きさなので、帯が 1 画素も入らない")
    func noLetterboxIsBakedIn() throws {
        // 2:1 の絵。ウィンドウへ出すときは帯が要る比だが、面は同じ大きさなので入らない
        let shared = try withFacet {
            try written(color: .linear(red: 1, green: 1, blue: 1), size: (32, 16), in: $0)
        }
        for point in [(0, 0), (31, 0), (0, 15), (31, 15), (16, 8)] {
            let pixel = try #require(
                SharedSurfaceReader.pixel(id: shared.ids[0], x: point.0, y: point.1))
            #expect(pixel.red == 1, "\(point) が帯になっている")
        }
    }

    @Test("1.0 を超える明るさが、面の上に残る")
    func valuesAboveTheDisplayRangeSurvive() throws {
        // 8 bit へ落とす断片へ差し替えると、ここが 1.0 に切られて赤くなる
        let shared = try withFacet {
            try written(color: .linear(red: 4, green: 2, blue: 1.5), in: $0)
        }
        let pixel = try #require(SharedSurfaceReader.pixel(id: shared.ids[0], x: 8, y: 4))
        #expect(pixel.red == 4)
        #expect(pixel.green == 2)
        #expect(pixel.blue == 1.5)
    }

    @Test("面を順に使うので、書いたばかりの面と直前の面が別になる")
    func consecutiveFramesLandOnDifferentSurfaces() throws {
        let shared = try withFacet {
            try written(color: .linear(red: 0.5, green: 0.5, blue: 0.5), times: 2, in: $0)
        }
        #expect(shared.ids.count == SharedFrameSurface.slotCount)
        #expect(Set(shared.ids).count == shared.ids.count, "面の番号が重複している")
        // **読み手が 1 枚遅れていても書き手が空きを選べる枚数**が要る (2 枚では足りない)
        #expect(SharedFrameSurface.slotCount >= 3, "面が足りない — 読み手の掴んでいる面へ戻る")
        // 2 枚書いたので、いちばん新しいのは 1 枚目とは別の面
        let newest = try #require(SharedFrameSurface.newest(among: shared.ids))
        #expect(newest.frame == 2)
        #expect(newest.id != shared.ids[0], "2 枚続けて同じ面へ書いている")
    }

    @Test("1 枚も書いていない面は、読み手に掴まれない")
    func unwrittenSurfacesAreNotPicked() throws {
        try withFacet { directory in
            let gpu = try RenderDevice()
            let shared = try SharedFrameSurface(gpu: gpu, width: 16, height: 8, at: directory)
            #expect(SharedFrameSurface.newest(among: shared.ids) == nil)
        }
    }

    /// **1 枚遅れで名乗る** (#748)。焼く投入を待たないので、書いた絵は次の書き込みで出る。
    @Test("枚数は書くたびに 1 つずつ増え、名乗るのは 1 つ前に書いた絵である")
    func theFrameCountRisesByOneAFrameLate() throws {
        try withFacet { directory in
            let gpu = try RenderDevice()
            let source = try RenderTarget(gpu: gpu, width: 16, height: 8)
            try source.fill(with: .linear(red: 0, green: 0, blue: 0))
            let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
            let shared = try SharedFrameSurface(gpu: gpu, width: 16, height: 8, at: directory)

            try shared.write(source, using: presenter, numbers: Self.numbers(frame: 1))
            #expect(SharedFrameSurface.newest(among: shared.ids) == nil, "書いたその場で名乗っている")

            for written in 2...(SharedFrameSurface.slotCount + 2) {
                Self.awaitOutcomes(gpu)
                try shared.write(source, using: presenter, numbers: Self.numbers(frame: written))
                let newest = try #require(SharedFrameSurface.newest(among: shared.ids))
                #expect(newest.frame == written - 1)
            }
            // 控えを名乗らせれば、最後に書いた 1 枚が出る
            Self.awaitOutcomes(gpu)
            try shared.publishPending()
            let last = try #require(SharedFrameSurface.newest(among: shared.ids))
            #expect(last.frame == SharedFrameSurface.slotCount + 2)
            #expect(shared.pendingID == nil)
            try gpu.settle()
        }
    }

    /// **焼きを GPU が打ち切ったら、その面を名乗らない** ([#2735])。合図は打ち切りでも進むので、
    /// 待てただけで名乗ると、読み手は前に焼いた絵か書いていない面を最新として掴む。名乗らなければ
    /// 読み手は前に名乗った面を出し続け、次に焼いた面が名乗る。
    ///
    /// 打ち切りは GPU を止めずに作る (`dropsNextSubmissionForTesting` は結末の記録だけを打ち切りに
    /// する)。打ち切りの無い側では、今までどおり書いた 1 枚を名乗る。
    ///
    /// [#2735]: https://github.com/mokume-metal/mokume/issues/2735
    @Test("焼きを GPU が打ち切ったら、その面は名乗らず、次に焼いた面が名乗る。無ければ名乗る",
        arguments: [true, false])
    func aDroppedBurnIsNotNamed(dropped: Bool) throws {
        try withFacet { directory in
            let gpu = try RenderDevice()
            let source = try RenderTarget(gpu: gpu, width: 16, height: 8)
            try source.fill(with: .linear(red: 0, green: 0, blue: 0))
            let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
            let shared = try SharedFrameSurface(gpu: gpu, width: 16, height: 8, at: directory)
            try shared.write(source, using: presenter, numbers: Self.numbers(frame: 1))
            Self.awaitOutcomes(gpu)
            try shared.publishPending()
            let first = try #require(SharedFrameSurface.newest(among: shared.ids))

            // 次の投入は 2 枚目の焼き (控えは名乗り済みなので、書き込みの頭は何も投入しない)
            if dropped { gpu.dropsNextSubmissionForTesting = DroppedWorkReadersTests.victim }
            try shared.write(source, using: presenter, numbers: Self.numbers(frame: 2))
            let burnt = try #require(shared.pendingID)
            Self.awaitOutcomes(gpu)
            try shared.publishPending()
            let named = try #require(SharedFrameSurface.newest(among: shared.ids))
            #expect(
                named.frame == (dropped ? 1 : 2) && named.id == (dropped ? first.id : burnt),
                "名乗った面が違う (枚数 \(named.frame)・面 \(named.id)・1 枚目 \(first.id)・焼いた面 \(burnt))")
            #expect(shared.pendingID == nil, "打ち切られた面を控えに残している")

            // 次の書き込み。打ち切られていても、次に焼いた面が名乗る
            try shared.write(source, using: presenter, numbers: Self.numbers(frame: 3))
            let following = try #require(shared.pendingID)
            Self.awaitOutcomes(gpu)
            try shared.publishPending()
            let next = try #require(SharedFrameSurface.newest(among: shared.ids))
            // 枚数は書き込みの通し番号なので、名乗らなかった 2 枚目のぶん飛ぶ
            #expect(next.frame == 3 && next.id == following)
            try gpu.settle()
        }
    }

    /// **名乗るときに結末の届くのを待たない** ([#2735] の反証)。毎フレーム main actor で通る口なので、
    /// 結末がまだ届いていない焼きは名乗りを次の書き込みまで遅らせ、次の書き込みでも届いていなければ
    /// 見送る。結末を失った焼き (届かないまま) は名乗らない。
    ///
    /// 届かない結末は `losesNextOutcomeForTesting` で作る (GPU の仕事は普通に走り、結末の記録だけが
    /// 欠ける)。待てば ``RenderDevice/outcomeWaitLimit`` まで眠り、待ちを数える (`outcomeWaits`) ので、
    /// 待たなかったことは時間と数の両方で見る。
    ///
    /// [#2735]: https://github.com/mokume-metal/mokume/issues/2735
    @Test("結末の届いていない焼きは、待たずに名乗りを遅らせ、届かないまま次の書き込みが来たら名乗らない")
    func anUnsettledBurnIsDeferredWithoutWaiting() throws {
        try withFacet { directory in
            let gpu = try RenderDevice()
            gpu.outcomeWaitLimit = .seconds(2)
            let source = try RenderTarget(gpu: gpu, width: 16, height: 8)
            try source.fill(with: .linear(red: 0, green: 0, blue: 0))
            let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
            let shared = try SharedFrameSurface(gpu: gpu, width: 16, height: 8, at: directory)
            try shared.write(source, using: presenter, numbers: Self.numbers(frame: 1))
            Self.awaitOutcomes(gpu)

            // 2 枚目の焼きの結末は届かない。1 枚目はこの書き込みの頭で名乗る
            gpu.losesNextOutcomeForTesting = true
            try shared.write(source, using: presenter, numbers: Self.numbers(frame: 2))
            let unsettled = try #require(shared.pendingID)
            let first = try #require(SharedFrameSurface.newest(among: shared.ids))
            #expect(first.frame == 1)
            try gpu.settle()

            let waits = gpu.outcomeWaits
            let started = ContinuousClock.now
            try shared.publishPending()
            let took = ContinuousClock.now - started
            #expect(gpu.outcomeWaits == waits, "名乗る口が結末の届くのを待った")
            #expect(took < .milliseconds(500), "名乗る口が \(took) 止まった")
            #expect(
                SharedFrameSurface.newest(among: shared.ids)?.id == first.id,
                "結末の届いていない面を名乗った")
            #expect(shared.pendingID == unsettled, "結末の届いていない面の名乗りを遅らせていない")

            // 次の書き込み。届かないままなので、後に焼いた面を残して見送る
            try shared.write(source, using: presenter, numbers: Self.numbers(frame: 3))
            let following = try #require(shared.pendingID)
            #expect(following != unsettled && following != first.id, "読み手の掴む面か、控えの面へ焼いた")
            // 3 枚目の結末だけが届くのを待つ (2 枚目の結末を失ったものと記さない)
            let last = gpu.submissionCount
            let deadline = ContinuousClock.now + .seconds(2)
            while gpu.undelivered(last) == nil, ContinuousClock.now < deadline {}
            try #require(gpu.undelivered(last) == false, "3 枚目の結末が届かない (これでは何も測れない)")

            try shared.write(source, using: presenter, numbers: Self.numbers(frame: 4))
            let named = try #require(SharedFrameSurface.newest(among: shared.ids))
            #expect(named.id == following && named.frame == 3, "結末を失った面を名乗ったか、後の面を名乗っていない")
            #expect(gpu.outcomeWaits == waits)
            try gpu.settle()
        }
    }

    /// **名乗れない焼きが続いても、読み手が最新として掴んでいる面へは焼かない** ([#2735])。名乗りを
    /// 遅らせる・見送ると最新の面が進まないので、焼く面を書き込みごとに回すだけでは、回りが最新の面に
    /// 追い付く。読み手はその面を GPU の完了を待たずに差し出すので、焼けば途中の絵を読ませる。
    ///
    /// [#2735]: https://github.com/mokume-metal/mokume/issues/2735
    @Test("名乗れない焼きが続いても、読み手が最新として掴んでいる面へは焼かない")
    func burnsNeverLandOnTheNamedSurfaceWhileNamingStalls() throws {
        try withFacet { directory in
            let gpu = try RenderDevice()
            let source = try RenderTarget(gpu: gpu, width: 16, height: 8)
            try source.fill(with: .linear(red: 0, green: 0, blue: 0))
            let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
            let shared = try SharedFrameSurface(gpu: gpu, width: 16, height: 8, at: directory)
            try shared.write(source, using: presenter, numbers: Self.numbers(frame: 1))
            Self.awaitOutcomes(gpu)

            // 以後の焼きは、どれも結末が届かない (名乗れない)
            for frame in 2...(SharedFrameSurface.slotCount + 2) {
                gpu.losesNextOutcomeForTesting = true
                try shared.write(source, using: presenter, numbers: Self.numbers(frame: frame))
                try gpu.settle()
                let newest = try #require(SharedFrameSurface.newest(among: shared.ids))
                #expect(newest.frame == 1, "\(frame) 回目: 結末の届かない面を名乗った")
                #expect(shared.pendingID != newest.id, "\(frame) 回目: 最新として名乗っている面へ焼いた")
            }
            #expect(shared.burnsDeferred > 0, "焼く面の回りが最新の面に届いていない — この検査は何も見ていない")
            gpu.losesNextOutcomeForTesting = false
        }
    }

    /// **公開を 1 枚遅らせても、読み手が掴んだ面の猶予を縮めない** (#748 の完了条件 3)。
    ///
    /// 読み手 (`SharedFrameStage`) は掴んだ面を GPU の完了を待たずに差し出すので、掴んだ
    /// 面が書き直されるまでの書き込み回数が「途中の絵を読ませない」ことの実体である。遅らせる
    /// 前は掴んだ面が 3 回目の書き込みで書き直されていた — 面が 3 枚のまま遅らせると 2 回目に
    /// 縮むので、`slotCount` を 3 に戻すとここが赤くなる。
    @Test("読み手が最新として掴んだ面は、続く 2 回の書き込みでは書き直されない")
    func theNewestSurfaceSurvivesTheNextTwoWrites() throws {
        try withFacet { directory in
            let gpu = try RenderDevice()
            let source = try RenderTarget(gpu: gpu, width: 16, height: 8)
            try source.fill(with: .linear(red: 0, green: 0, blue: 0))
            let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
            let shared = try SharedFrameSurface(gpu: gpu, width: 16, height: 8, at: directory)

            var grabbed: [UInt32?] = []
            for frame in 1...(SharedFrameSurface.slotCount * 3) {
                // 読み手は書き込みの合間に掴む
                grabbed.append(SharedFrameSurface.newest(among: shared.ids)?.id)
                Self.awaitOutcomes(gpu)
                try shared.write(source, using: presenter, numbers: Self.numbers(frame: frame))
                let burning = try #require(shared.pendingID, "書いたのに控えが無い")
                // **いま焼いている面は、公開済みの最新面ではない**
                if let newest = SharedFrameSurface.newest(among: shared.ids) {
                    #expect(burning != newest.id, "\(frame) 回目: 最新として名乗っている面を焼いている")
                }
                // **直前 2 回の書き込みの前に掴まれた面も焼かない**
                for held in grabbed.suffix(2).compactMap({ $0 }) {
                    #expect(burning != held, "\(frame) 回目: 読み手が掴んだばかりの面へ戻っている")
                }
            }
            #expect(grabbed.compactMap { $0 }.count > SharedFrameSurface.slotCount, "掴んだ面が少なく、何も見ていない")
            try gpu.settle()
        }
    }

    /// **数字は絵と同じ面に乗って運ばれる** (#718)。道具は面を選ぶために毎リフレッシュ
    /// 属性を引いているので、そこへ相乗りさせれば往復が 1 回も増えない。
    @Test("面に載った速さが、番号から読める")
    func theSurfaceCarriesTheTempo() throws {
        try withFacet { directory in
            let gpu = try RenderDevice()
            let source = try RenderTarget(gpu: gpu, width: 16, height: 8)
            try source.fill(with: .linear(red: 0, green: 0, blue: 0))
            let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
            let shared = try SharedFrameSurface(gpu: gpu, width: 16, height: 8, at: directory)
            try shared.write(
                source, using: presenter,
                numbers: FrameNumbers(
                    frameCount: 7, time: 0.25, frameRate: 59.5, frameTimeMs: 16.8,
                    overBudgetFrames: 2, heaviestFrame: 5))
            Self.awaitOutcomes(gpu)
            try shared.publishPending()

            let newest = try #require(SharedFrameSurface.newest(among: shared.ids))
            let read = try #require(SharedFrameSurface.numbers(of: newest.id))
            #expect(read.frameCount == 7)
            #expect(read.time == 0.25)
            #expect(read.frameRate == 59.5)
            #expect(read.frameTimeMs == 16.8)
            // 予算を越えた数といちばん重いフレームも、同じ面で運ばれる (#2601)
            #expect(read.overBudgetFrames == 2)
            #expect(read.heaviestFrame == 5)
        }
    }

    /// **測れていない値は鍵ごと省く** (ADR-0030 決定 7)。0 を載せると「測ったら 0 だった」と
    /// 読めてしまう。
    @Test("測れていない速さは、面に載らない")
    func unmeasuredValuesAreAbsent() throws {
        try withFacet { directory in
            let gpu = try RenderDevice()
            let source = try RenderTarget(gpu: gpu, width: 16, height: 8)
            try source.fill(with: .linear(red: 0, green: 0, blue: 0))
            let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
            let shared = try SharedFrameSurface(gpu: gpu, width: 16, height: 8, at: directory)
            try shared.write(
                source, using: presenter,
                numbers: Self.numbers(frame: 1, rate: nil, frameTimeMs: nil))
            Self.awaitOutcomes(gpu)
            try shared.publishPending()

            let newest = try #require(SharedFrameSurface.newest(among: shared.ids))
            let read = try #require(SharedFrameSurface.numbers(of: newest.id))
            // 数え上げ (枚数・時刻) はいつでも在る。測るもの 2 つだけが無い
            #expect(read.frameCount == 1)
            #expect(read.frameRate == nil)
            #expect(read.frameTimeMs == nil)
            #expect(read.heaviestFrame == nil)
            let surface = try #require(IOSurfaceLookup(newest.id))
            let key = SharedFrameSurface.TempoAttribute.frameRate as CFString
            #expect(IOSurfaceCopyValue(surface, key) == nil, "0 ではなく鍵ごと無いこと")
        }
    }

    /// 面は使い回されるので、**前に載った値が残ると止まった瞬間の数字を名乗り続ける。**
    @Test("測れなくなったら、前に載っていた速さは消える")
    func aMeasuredValueIsRemovedWhenItStops() throws {
        try withFacet { directory in
            let gpu = try RenderDevice()
            let source = try RenderTarget(gpu: gpu, width: 16, height: 8)
            try source.fill(with: .linear(red: 0, green: 0, blue: 0))
            let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
            let shared = try SharedFrameSurface(gpu: gpu, width: 16, height: 8, at: directory)
            // 面を 1 周させてから、同じ面へ「測れていない」を書く
            for frame in 1...SharedFrameSurface.slotCount {
                Self.awaitOutcomes(gpu)
                try shared.write(source, using: presenter, numbers: Self.numbers(frame: frame))
            }
            Self.awaitOutcomes(gpu)
            try shared.publishPending()
            let reused = shared.ids[0]
            #expect(try #require(SharedFrameSurface.numbers(of: reused)).frameRate != nil)

            Self.awaitOutcomes(gpu)
            try shared.write(
                source, using: presenter,
                numbers: Self.numbers(
                    frame: SharedFrameSurface.slotCount + 1, rate: nil, frameTimeMs: nil))
            Self.awaitOutcomes(gpu)
            try shared.publishPending()
            let newest = try #require(SharedFrameSurface.newest(among: shared.ids))
            #expect(newest.id == reused, "面が 1 周していない — この検査が何も見ていない")
            #expect(try #require(SharedFrameSurface.numbers(of: reused)).frameRate == nil)
        }
    }

    /// **警告の件数と最後の 1 行も、絵と同じ面で運ばれる** ([#3087](https://github.com/mokume-metal/mokume/issues/3087))。
    /// 言っていなければ鍵ごと省き (最後の 1 行)、面が使い回されても前の文面は残らない。
    @Test("警告の件数と最後の 1 行が面で運ばれ、言っていなければ文面は載らず、使い回しでも残らない")
    func theSurfaceCarriesTheWarnings() throws {
        try withFacet { directory in
            let gpu = try RenderDevice()
            let source = try RenderTarget(gpu: gpu, width: 16, height: 8)
            try source.fill(with: .linear(red: 0, green: 0, blue: 0))
            let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
            let shared = try SharedFrameSurface(gpu: gpu, width: 16, height: 8, at: directory)
            // 面を 1 周させる。最初の面にだけ警告を載せ、1 周して戻ってきた同じ面には載せない
            for frame in 1...SharedFrameSurface.slotCount {
                var numbers = Self.numbers(frame: frame)
                if frame == 1 {
                    numbers.warningCount = 3
                    numbers.lastWarning = "Transforms are written again every frame — 日本語も"
                }
                Self.awaitOutcomes(gpu)
                try shared.write(source, using: presenter, numbers: numbers)
            }
            Self.awaitOutcomes(gpu)
            try shared.publishPending()
            let reused = shared.ids[0]
            let carried = try #require(SharedFrameSurface.numbers(of: reused))
            #expect(carried.warningCount == 3)
            #expect(carried.lastWarning == "Transforms are written again every frame — 日本語も")

            // 1 周して同じ面へ「何も言っていない」を書く
            Self.awaitOutcomes(gpu)
            try shared.write(
                source, using: presenter, numbers: Self.numbers(frame: SharedFrameSurface.slotCount + 1))
            Self.awaitOutcomes(gpu)
            try shared.publishPending()
            let newest = try #require(SharedFrameSurface.newest(among: shared.ids))
            #expect(newest.id == reused, "面が 1 周していない — この検査が何も見ていない")
            let cleared = try #require(SharedFrameSurface.numbers(of: reused))
            #expect(cleared.warningCount == 0)
            #expect(cleared.lastWarning == nil, "前の文面が残っている")
            let surface = try #require(IOSurfaceLookup(reused))
            let key = SharedFrameSurface.TempoAttribute.lastWarning as CFString
            #expect(IOSurfaceCopyValue(surface, key) == nil, "文面は鍵ごと無いこと")
        }
    }

    /// **書き手が、読み手の出す長さに切ってから載せる** ([#3087](https://github.com/mokume-metal/mokume/issues/3087))。
    /// 属性は毎フレーム書き直すので、上限の無い文面を載せ続けない。長さの上限は読み手と 1 つの定数 (``WarningSummary/lineLimit``)。
    @Test("長い警告の文面は、読み手の出す長さに切って載せる。改行は畳む")
    func theSurfaceCutsALongWarningBeforeCarryingIt() throws {
        try withFacet { directory in
            let gpu = try RenderDevice()
            let source = try RenderTarget(gpu: gpu, width: 16, height: 8)
            try source.fill(with: .linear(red: 0, green: 0, blue: 0))
            let presenter = try FramePresenter(gpu: gpu, pixelFormat: RenderTarget.pixelFormat)
            let shared = try SharedFrameSurface(gpu: gpu, width: 16, height: 8, at: directory)
            var numbers = Self.numbers(frame: 1)
            numbers.warningCount = 1
            numbers.lastWarning = "head\nsecond line " + String(repeating: "x", count: 5000)
            try shared.write(source, using: presenter, numbers: numbers)
            Self.awaitOutcomes(gpu)
            try shared.publishPending()
            let newest = try #require(SharedFrameSurface.newest(among: shared.ids))
            let carried = try #require(SharedFrameSurface.numbers(of: newest.id))
            let last = try #require(carried.lastWarning)
            #expect(last.count == WarningSummary.lineLimit, "載せた長さ: \(last.count)")
            #expect(last.hasPrefix("head second line xxx"), "頭を残していない・改行を畳んでいない")
            #expect(last.hasSuffix("…"))
            // 読み手が通しても変わらない (書き手の切り方と読み手の切り方は同じ)
            #expect(WarningSummary.line(last) == last)
        }
    }

    @Test("面の番号と大きさが区画に置かれる")
    func theManifestCarriesTheIdsAndSize() throws {
        try withFacet { directory in
            let shared = try written(color: .linear(red: 0, green: 0, blue: 0), in: directory)
            let url = directory.appendingPathComponent(SharedFrameSurface.manifestName)
            let object =
                try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
            #expect(object?["schemaVersion"] as? Int == 1)
            #expect(object?["width"] as? Int == 16)
            #expect(object?["height"] as? Int == 8)
            #expect(object?["ids"] as? [UInt32] == shared.ids)
        }
    }
}
