// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCore

/// 標準入力から受け取る、道具のウィンドウの出来事。
@Suite("ウィンドウの出来事を標準入力から受ける")
@MainActor
struct StandardInputEventsTests {
    /// 管を 1 本張って、書く側と読む側を渡す。
    private func withPipe(_ body: (StandardInputEvents, FileHandle) throws -> Void) rethrows {
        let pipe = Pipe()
        let reader = StandardInputEvents(descriptor: pipe.fileHandleForReading.fileDescriptor)
        defer { try? pipe.fileHandleForWriting.close() }
        try body(reader, pipe.fileHandleForWriting)
    }

    private func write(_ text: String, to handle: FileHandle) throws {
        try handle.write(contentsOf: Data(text.utf8))
    }

    @Test("書かれた行が、そのフレームの合流点へ入る")
    func deliversLines() throws {
        try withPipe { reader, writer in
            let state = InputState()
            try write(InputEvent.mouseMoved(x: 10, y: 20).wireLine, to: writer)
            reader.drain(into: state)
            state.beginFrame()
            #expect(state.x == 10)
            #expect(state.y == 20)
            #expect(reader.accepted == 1)
        }
    }

    /// **改行が来るまでは解かない。** 半分だけ届いた行を解こうとすると、その 1 件が
    /// 消えるうえに次の行の頭を食う。管は境目を保証しない。
    @Test("半分だけ届いた行は、残りが来てから 1 件として繋がる")
    func joinsSplitLines() throws {
        try withPipe { reader, writer in
            let state = InputState()
            let line = InputEvent.mouseDown(x: 5, y: 6, button: .left).wireLine
            let cut = line.index(line.startIndex, offsetBy: line.count / 2)
            try write(String(line[..<cut]), to: writer)
            reader.drain(into: state)
            #expect(reader.accepted == 0)

            try write(String(line[cut...]), to: writer)
            reader.drain(into: state)
            state.beginFrame()
            #expect(reader.accepted == 1)
            #expect(state.isMouseDown)
        }
    }

    /// 読み取りの置き場は持ち続けて使い回す (#4255)。watch の子は毎フレーム 2 回読みに行くので、読むたびに
    /// 取り直すと、何も届いていないフレームでも 4 KB ずつ確保と解放を繰り返す。
    @Test("何も届いていない管を続けて読みに行っても確保が起きず、その後に届いた行はそのまま通る")
    func readingAnIdlePipeDoesNotAllocate() throws {
        try withPipe { reader, writer in
            let state = InputState()
            // 1 度目の読みで、溜まりが持つものを作り終えておく
            try write(InputEvent.mouseMoved(x: 1, y: 2).wireLine, to: writer)
            reader.drain(into: state)
            let allocations = try #require(
                ThreadAllocations.count {
                    // 範囲の for-in は、最適化しない組み立てでは 1 周ごとに確保するので、while で回す
                    var index = 0
                    while index < 100 {
                        reader.drain(into: state)
                        _ = reader.takeDeparture()
                        index += 1
                    }
                }, "確保を数える口が無い")
            #expect(allocations == 0, "何も届いていない読みで確保 \(allocations) 回")
            // 数える口が確保を数えられること (0 のまま通らないこと) を、同じスレッドの確保で確かめる
            var made: [UInt8] = []
            let control = try #require(ThreadAllocations.count { made = [UInt8](repeating: 0, count: 4096) })
            #expect(control >= 1 && made.count == 4096)

            try write(InputEvent.mouseMoved(x: 3, y: 4).wireLine + "{壊れている\n", to: writer)
            reader.drain(into: state)
            state.beginFrame()
            #expect(reader.accepted == 2)
            #expect(reader.ignored == 1)
            #expect(state.x == 3)
            #expect(state.y == 4)
        }
    }

    /// **まとめて届いた行が、順序も件数も欠けずに通る** ([#2383])。読み位置を添字で進める形に
    /// したので、読み取りの切れ目が行の途中に来る場合 (残りを次の刻みへ回す) と、壊れた行が
    /// まとまりの途中に混ざる場合を、1 つの流れで見る。
    ///
    /// [#2383]: https://github.com/mokume-metal/mokume/issues/2383
    @Test("まとめて届いた行は、切れ目が行の途中に来ても順序と件数が変わらない")
    func keepsOrderAndCountWhenManyLinesArriveInPieces() throws {
        try withPipe { reader, writer in
            let state = InputState()
            let count = 2_500
            var stream = ""
            var broken = 0
            for index in 0..<count {
                // 500 件ごとに、解けない行を混ぜる
                if index % 500 == 250 {
                    stream += "{壊れている\n"
                    broken += 1
                }
                stream += InputEvent.scrolled(dx: Float(index + 1), dy: 0).wireLine
            }
            // 行の長さと噛み合わない 997 バイトで切り、そのたびに引き取る
            let bytes = Array(stream.utf8)
            var offset = 0
            while offset < bytes.count {
                let end = min(offset + 997, bytes.count)
                try writer.write(contentsOf: Data(bytes[offset..<end]))
                reader.drain(into: state)
                offset = end
            }
            var delivered: [InputCallback] = []
            state.beginFrame { delivered.append($0) }

            #expect(reader.accepted == count)
            #expect(reader.ignored == broken)
            #expect(delivered == (0..<count).map { .mouseWheel(deltaX: Float($0 + 1), deltaY: 0) })
        }
    }

    /// **捨てるのはその 1 件だけ。** 送り手が新しい種別を足しても、古い受け手に当たった
    /// ときに落ちるのはその 1 行で、走っているスケッチは止まらない (ADR-0018 決定 3)。
    @Test("解けない行は、その 1 件だけ捨てて残りを通す")
    func ignoresOnlyTheBrokenLine() throws {
        try withPipe { reader, writer in
            let state = InputState()
            try write("{壊れている\n", to: writer)
            try write("{\"type\":\"知らない\"}\n", to: writer)
            try write("{\"type\":\"mouseDown\"}\n", to: writer)  // 位置が無いので解けない
            try write(InputEvent.mouseMoved(x: 7, y: 8).wireLine, to: writer)
            reader.drain(into: state)
            state.beginFrame()
            #expect(reader.ignored == 3)
            #expect(reader.accepted == 1)
            #expect(state.x == 7)
        }
    }

    /// **ウィンドウから来ても、直に入れたときと同じ扱いを受ける。**
    ///
    /// 合流が 1 箇所なら、送られた出来事が実操作と違う扱いを受けることは構造的に
    /// 起きない ([ADR-0018](https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0018-observation-and-control-surface.md) 決定 1)。
    /// 引きずった量は**押した瞬間の飛び**を含まない — そこが崩れると、触って回すものが
    /// 押した瞬間に飛ぶ。
    @Test("押した瞬間に飛ばない — 直に入れたときと同じだけ引きずる")
    func dragMatchesTheDirectPath() throws {
        try withPipe { reader, writer in
            let events: [InputEvent] = [
                .mouseMoved(x: 0, y: 0),
                .mouseDown(x: 100, y: 50, button: .left),
                .mouseMoved(x: 120, y: 60),
            ]
            let viaPipe = InputState()
            for event in events { try write(event.wireLine, to: writer) }
            reader.drain(into: viaPipe)
            viaPipe.beginFrame()

            let direct = InputState()
            for event in events { direct.enqueue(event) }
            direct.beginFrame()

            #expect(viaPipe.dragX == direct.dragX)
            #expect(viaPipe.dragY == direct.dragY)
            // 押下のぶん (0,0 → 100,50) は入らず、押したまま動いたぶんだけ
            #expect(viaPipe.dragX == 20)
            #expect(viaPipe.dragY == 10)
        }
    }

    /// **同じ出来事の並びは、同じ呼び出しの並びを生む。**
    ///
    /// ウィンドウは 1 件ずつ複数フレームに散り、外から送る経路は 1 フレームにまとめて届く。
    /// 出来事ごとに配れば、どちらも同じ列になる — [#218](https://github.com/mokume-metal/mokume/issues/218)
    /// が置いた「合流点は 1 つ」の約束が、状態だけでなく呼び出しの側でも成り立つ
    /// ([#723](https://github.com/mokume-metal/mokume/issues/723))。
    @Test("配られる呼び出しの並びが、直に入れたときと同じ")
    func callbacksMatchTheDirectPath() throws {
        try withPipe { reader, writer in
            let events: [InputEvent] = [
                .mouseMoved(x: 0, y: 0),
                .mouseDown(x: 100, y: 50, button: .left),
                .mouseMoved(x: 120, y: 60),
                .mouseUp(x: 120, y: 60, button: .left),
            ]
            let viaPipe = InputState()
            for event in events { try write(event.wireLine, to: writer) }
            reader.drain(into: viaPipe)
            var fromPipe: [InputCallback] = []
            viaPipe.beginFrame { fromPipe.append($0) }

            let direct = InputState()
            for event in events { direct.enqueue(event) }
            var fromDirect: [InputCallback] = []
            direct.beginFrame { fromDirect.append($0) }

            #expect(fromPipe == fromDirect)
            #expect(
                fromPipe == [
                    .mouseMoved, .mouseMovedBy(deltaX: 0, deltaY: 0), .mousePressed,
                    .mouseDragged, .mouseDraggedBy(deltaX: 20, deltaY: 10), .mouseReleased, .mouseClicked,
                ])
        }
    }

    /// 移動・引きずり・キーも同じ機構に載る。**ウィンドウは 1 件ずつ複数フレームに散り、外から
    /// 送る経路は 1 フレームにまとめて届く**が、出来事ごとに配れば列は一致する。
    @Test("移動とキーも、直に入れたときと同じ呼び出しになる")
    func motionAndKeyCallbacksMatchTheDirectPath() throws {
        try withPipe { reader, writer in
            let events: [InputEvent] = [
                .mouseMoved(x: 10, y: 10),
                .mouseDown(x: 10, y: 10, button: .left),
                .mouseMoved(x: 40, y: 30),
                .mouseUp(x: 40, y: 30, button: .left),
                .keyDown(code: .a, characters: "a", isRepeat: false),
                .keyDown(code: .arrowUp, characters: "\u{F700}", isRepeat: false),
                .keyUp(code: .a),
            ]
            let viaPipe = InputState()
            for event in events { try write(event.wireLine, to: writer) }
            reader.drain(into: viaPipe)
            var fromPipe: [InputCallback] = []
            viaPipe.beginFrame { fromPipe.append($0) }

            let direct = InputState()
            for event in events { direct.enqueue(event) }
            var fromDirect: [InputCallback] = []
            direct.beginFrame { fromDirect.append($0) }

            #expect(fromPipe == fromDirect)
            #expect(
                fromPipe == [
                    .mouseMoved, .mouseMovedBy(deltaX: 10, deltaY: 10), .mousePressed,
                    .mouseDragged, .mouseDraggedBy(deltaX: 30, deltaY: 20),
                    .mouseReleased, .mouseClicked,
                    .keyPressed, .keyTyped, .keyPressed, .keyReleased,
                ])
        }
    }

    /// **待たない。** 塞ぐ読み方をすると、次の 1 件が来るまでフレームが進まなくなる。
    @Test("何も来ていなければ、待たずに戻る")
    func doesNotBlockWhenEmpty() throws {
        try withPipe { reader, _ in
            let state = InputState()
            reader.drain(into: state)
            #expect(reader.accepted == 0)
            #expect(!reader.isClosed)
        }
    }

    // MARK: - 道具が居なくなったこと (#1427)

    /// **管が畳まれたら、1 度だけ知らせる。** 畳まれたのはウィンドウの持ち主 (道具) が消えたという
    /// ことで、残った子には人が止める入口が無い ([#1427])。見に来るのは刻みごとなので、印を
    /// 下ろさないと刻みの数だけ終わりを頼む。
    ///
    /// [#1427]: https://github.com/mokume-metal/mokume/issues/1427
    @Test("書き口が閉じたら、居なくなったことを 1 度だけ返す")
    func reportsTheDepartureOnce() throws {
        let pipe = Pipe()
        let reader = StandardInputEvents(descriptor: pipe.fileHandleForReading.fileDescriptor)
        #expect(!reader.takeDeparture(), "書き口が開いているのに、居なくなったと言った")

        try pipe.fileHandleForWriting.close()
        #expect(reader.takeDeparture())
        #expect(!reader.takeDeparture(), "同じ畳まれ方を 2 度返した")
    }

    /// **気付くために読み進めても、入力を失わない。** 気付くのは入力を集めに来ない刻み
    /// (止めている間) にもなるので、読み進めたぶんは次に集めたときに配る。
    @Test("閉じる直前に書かれた行は、気付いた後に集めても配られる")
    func keepsLinesReadWhileNoticing() throws {
        let pipe = Pipe()
        let reader = StandardInputEvents(descriptor: pipe.fileHandleForReading.fileDescriptor)
        try write(InputEvent.mouseMoved(x: 7, y: 9).wireLine, to: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        #expect(reader.takeDeparture())

        let state = InputState()
        reader.drain(into: state)
        state.beginFrame()
        #expect(reader.accepted == 1)
        #expect(state.x == 7)
    }

    /// 直に走らせた子の標準入力 (端末) を横取りしないことは、**合図が 1 つ**であること
    /// から従う ([ADR-0032](https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0032-window-ownership.md) 決定 1・4)。
    /// 管を作るのは出口を共有面に決めた `SketchApplication` だけで、起こし方を読むのは
    /// ``SharedFrameSurface/launchOwner`` 1 つである。
    ///
    /// **区画の在る無しは合図にならない** ([#2028](https://github.com/mokume-metal/mokume/issues/2028))。
    /// 区画は同じ場所の誰からも見えるので、在るだけで「道具に起こされた」と読むと、居合わせた
    /// 実行が道具のウィンドウと管を奪う。区画が在っても合図が無ければ、共有面へは差し出さない。
    @Test("合図はウィンドウを持つ道具が渡す名乗りで、区画が在るだけでは共有面にならない")
    func theSignalIsTheOwnerTheToolPasses() throws {
        let key = StartupReads.viewportOwner.key
        #expect(SharedFrameSurface.owner(environment: [:]) == nil)
        #expect(SharedFrameSurface.owner(environment: [key: "  "]) == nil, "空白だけの名乗りを合図と読んだ")
        #expect(SharedFrameSurface.owner(environment: [key: " mokume watch "]) == "mokume watch")

        let facet = TestScratch.path("mokume-viewport", isDirectory: true)
        #expect(!SharedFrameSurface.isEnabled(at: facet, owner: nil))
        #expect(!SharedFrameSurface.isEnabled(at: facet, owner: "mokume watch"), "区画が無いのに共有面にした")
        try FileManager.default.createDirectory(at: facet, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: facet) }
        #expect(!SharedFrameSurface.isEnabled(at: facet, owner: nil), "区画が在るだけで道具に起こされたと読んだ")
        #expect(SharedFrameSurface.isEnabled(at: facet, owner: "mokume watch"))
    }

    /// **合図の名前と出どころは一覧が正典** (#380)。道具が決め、環境変数で子へ渡す —
    /// `StartupReads.Decider.tool` の定義どおりである。
    @Test("合図は、道具が環境変数で渡すものとして一覧に載っている")
    func theSignalIsListedAsTheToolsEnvironmentVariable() {
        let entry = StartupReads.viewportOwner
        #expect(entry.origin == .environment)
        #expect(entry.decidedBy == .tool)
        #expect(StartupReads.all.contains(entry))
    }
}
