// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeCore
@testable import MokumeMac

/// ホストのコード (`SketchView` の隣のボタンの処理など) から語彙を呼ぶ ([#3847])。
///
/// ホストのコードは `withActiveRuntime` の外で走るので、差している実行は無い。以前は実体のメソッドから
/// `width` を読んでも 0 になり、警告が出た。いまの規則 (``activeRun(for:from:)``):
///
/// - ``Sketch`` の実体は、自分に結ばれた実行を読む (``SketchHomes``)
/// - 部品は、映している実行が 1 つだけならそれを読む (案 Y)。無い・2 つ以上なら、いまどおり 0 と警告
/// - 描く口は、どちらでもいまどおり何もせず警告
///
/// **どの検査も `await` を挟まない。** 映している実行の印 (`markRunningForTesting`) はプロセスで 1 つなので、
/// 待つ間に他の検査へ番が回ると、その検査に印が見える。控え (``OutsideRun/current``) を差すので、載せた実行は
/// この検査の中でしか数えない。
///
/// [#3847]: https://github.com/mokume-metal/mokume/issues/3847
@MainActor
@Suite(
    "ホストのコードから呼んだ語彙",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct HostCallTests {
    /// Issue の例のスケッチ。ホストのボタンが `reset()` を呼ぶ。
    final class Game: Sketch {
        var x: Float = -1
        static var settings: SketchSettings { SketchSettings(width: 800, height: 600) }
        func reset() { x = width / 2 }
        func draw() { circle(x, height / 2, 40) }
    }

    /// 映すだけのスケッチ。
    final class Host: Sketch {
        static var settings: SketchSettings { SketchSettings(width: 640, height: 480) }
        func draw() {}
    }

    /// ホストのボタンから呼ぶ部品。
    struct Player: SketchPart {
        var x: Float = -1
        mutating func reset() { x = width / 2 }
        func paint() { circle(x, 10, 10) }
    }

    /// 走る前 (部品の `init()`) に面の大きさを読む部品。
    struct EarlyPlayer: SketchPart {
        var x: Float = -1
        init() { x = width / 2 }
    }

    /// `SketchView` が映しているのと同じ印を立てる。`body` は `await` を挟まずに返す。
    private func presenting(_ sketch: any Sketch, _ body: () throws -> Void) throws {
        let application = try SketchApplication(sketch: sketch, gpu: RenderDevice(), embedded: true)
        application.markRunningForTesting()
        defer { application.unmarkRunningForTesting() }
        try body()
    }

    @Test("走っているスケッチの実体のメソッドをフレームの外から呼ぶと、その実行の width を読み、警告しない")
    func instanceMethodReadsItsOwnRun() throws {
        let game = Game()
        let runtime = try SketchRuntime(sketch: game, gpu: try RenderDevice())
        try runtime.advance()
        let log = OutsideRun()
        OutsideRun.$current.withValue(log) { game.reset() }
        #expect(game.x == 400, "x = \(game.x)")
        #expect(log.messages.isEmpty, "警告は出ない: \(log.messages)")
        runtime.closePlugins()
    }

    @Test("映している実行が 1 つなら、部品のメソッドをフレームの外から呼んでもその width を読み、警告しない")
    func partReadsTheSolePresentedRun() throws {
        let log = OutsideRun()
        try OutsideRun.$current.withValue(log) {
            try presenting(Host()) {
                var player = Player()
                player.reset()
                #expect(player.x == 320, "x = \(player.x)")
            }
        }
        #expect(log.messages.isEmpty, "警告は出ない: \(log.messages)")
    }

    /// スケッチの型には結ばれた実行が無い。映しているのが同じ型の別の実体でも、その実行を代わりに使わない (#4292)。
    @Test("映している実行が 1 つのとき、部品の型の Self.width はそれを読み、スケッチの型の Self.width は拾わずに 0 を返す")
    func theTypeSideReadsTheSolePresentedRunOnlyFromAPart() throws {
        let log = OutsideRun()
        try OutsideRun.$current.withValue(log) {
            try presenting(Host()) {
                #expect(Player.width == 640)
                let graphics = try Player.createGraphics(8, 4)
                #expect(graphics.height == 4)
                #expect(log.messages.isEmpty, "警告は出ない: \(log.messages)")
                #expect(Host.width == 0)
                #expect(throws: RenderFailure.notRunning(call: "createGraphics(_:_:)")) {
                    try Host.createGraphics(8, 4)
                }
            }
        }
        #expect(log.messageForRead(of: "width")?.contains("0 was returned instead") == true, "\(log.messages)")
    }

    @Test("映している実行が無いとき、部品の init() で読んだ width はいまどおり 0 で、警告が 1 行出る")
    func readingBeforeAnyRunStillReturnsZero() {
        let log = OutsideRun()
        OutsideRun.$current.withValue(log) {
            let player = EarlyPlayer()
            #expect(player.x == 0)
        }
        #expect(log.messages.count == 1, "\(log.messages)")
        #expect(log.messageForRead(of: "width")?.contains("0 was returned instead") == true)
    }

    @Test("映している実行が 2 つ以上なら、部品はどちらも選ばず 0 を返して警告する")
    func twoPresentedRunsAreNotGuessed() throws {
        let first = try SketchRuntime(sketch: Host(), gpu: try RenderDevice())
        let second = try SketchRuntime(sketch: Game(), gpu: try RenderDevice())
        let log = OutsideRun()
        log.present(first)
        log.present(second)
        OutsideRun.$current.withValue(log) {
            var player = Player()
            player.reset()
            #expect(player.x == 0, "x = \(player.x)")
        }
        #expect(log.messageForRead(of: "width") != nil, "\(log.messages)")
        log.withdraw(first)
        #expect(log.solePresented === second, "降ろした後は、残った 1 つを読む")
    }

    @Test("映している実行が 1 つでも、フレームの外から描く口を呼ぶといまどおり何もせず警告する")
    func drawingFromTheHostStillDoesNothing() throws {
        let log = OutsideRun()
        try OutsideRun.$current.withValue(log) {
            try presenting(Host()) { Player().paint() }
        }
        #expect(log.messages.count == 1, "\(log.messages)")
        #expect(log.messages.first?.hasPrefix("circle") == true, "\(log.messages)")
    }

    @Test("止まった実行の実体は、映している別の実行を拾わず、0 を返して警告する")
    func stoppedSketchDoesNotPickAnotherRun() throws {
        let game = Game()
        let runtime = try SketchRuntime(sketch: game, gpu: try RenderDevice())
        try runtime.advance()
        runtime.closePlugins()
        let log = OutsideRun()
        try OutsideRun.$current.withValue(log) {
            try presenting(Host()) { game.reset() }
        }
        #expect(game.x == 0, "x = \(game.x)")
        #expect(log.messageForRead(of: "width") != nil, "\(log.messages)")
    }

    /// 資源を作る口も同じ規則で実行を引く (``SketchPart/resourceCanvas(_:_:)`` の ``RunPurpose/make``)。実体は、走っている
    /// 間はフレームの外からでも自分の実行の面で作り、後片付けの後は映している別の実行を拾わずに `notRunning` を投げる (#4196)。
    @Test("スケッチの実体の資源の口は、フレームの外でも走っている間は作れ、後片付けの後は notRunning を投げる")
    func instanceResourceFollowsItsOwnRun() throws {
        let game = Game()
        let runtime = try SketchRuntime(sketch: game, gpu: try RenderDevice())
        try runtime.advance()
        let log = OutsideRun()
        let made = try OutsideRun.$current.withValue(log) { try game.createImage(4, 4) }
        #expect(made.width == 4, "走っている間は作れる")
        #expect(log.messages.isEmpty, "警告は出ない: \(log.messages)")

        runtime.closePlugins()
        try OutsideRun.$current.withValue(log) {
            try presenting(Host()) {
                #expect(throws: ImageFailure.notRunning(call: "createImage(_:_:)")) {
                    try game.createImage(4, 4)
                }
            }
        }
        #expect(log.messages.count == 1, "投げる前に 1 度言う: \(log.messages)")
    }

    /// ``activeRun(for:from:)`` の `receiver` は、差している実行が無い読み取り・資源の口でだけ、ちょうど 1 回評価する。
    /// 評価は展開しない関数 (`activeRunOutsideFrame`) へ移したので、フレームの中で評価する・2 回評価する誤りを
    /// 数で縛る ([#3082])。フレームの中の描く口は 1 回ごとにここを通るので、評価が混ざると負担が増える。
    ///
    /// [#3082]: https://github.com/mokume-metal/mokume/issues/3082
    @Test("実行を引くときの receiver は、フレームの中では評価せず、外の読み取り・資源の口でだけちょうど 1 回評価する")
    func receiverIsEvaluatedOnlyOutsideTheFrameExactlyOnce() throws {
        let game = Game()
        let runtime = try SketchRuntime(sketch: game, gpu: try RenderDevice())
        defer { runtime.closePlugins() }
        try runtime.advance()
        var evaluated = 0
        func receiver() -> (any SketchPart)? {
            evaluated += 1
            return game
        }
        let purposes: [RunPurpose] = [.read, .make, .act, .attach, .frame]

        runtime.withActiveRuntime {
            for purpose in purposes {
                #expect(activeRun(for: purpose, from: receiver()) === runtime, "\(purpose)")
            }
        }
        #expect(evaluated == 0, "フレームの中では評価しない: \(evaluated) 回")

        for purpose in [RunPurpose.read, .make] {
            evaluated = 0
            #expect(activeRun(for: purpose, from: receiver()) === runtime, "\(purpose) は結ばれた実行を引く")
            #expect(evaluated == 1, "\(purpose) はフレームの外でちょうど 1 回評価する: \(evaluated) 回")
        }
        for purpose in [RunPurpose.act, .attach, .frame] {
            evaluated = 0
            #expect(activeRun(for: purpose, from: receiver()) == nil, "\(purpose) は差している実行だけを見る")
            #expect(evaluated == 0, "\(purpose) は外でも評価しない: \(evaluated) 回")
        }
    }
}
