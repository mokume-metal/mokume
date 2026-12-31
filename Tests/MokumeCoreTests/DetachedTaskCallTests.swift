// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeCore

/// 走っているスケッチ自身のメソッドを `Task.detached` から呼んだとき、どの API が働くか (#4228)。
///
/// 外から呼んだときの警告 (``OutsideRun``・``OutsideCall``) は、実際に働く呼び場所だけを勧める。ここは、文面が
/// 前提にする振る舞いを固める — 読み取りとリソースの API は自分の実行を引いて働き、描く API・追加する API・`canvas`・
/// ダイアログの API は働かない。働く側が増減したら、文面も合わせて直す。
///
/// `Task.detached` はタスクローカル値を受け継がないので、控え (``OutsideRun/current``) は中で差し直す。
@MainActor
@Suite(
    "スケッチ自身のメソッドを Task.detached から呼ぶ",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct DetachedTaskCallTests {
    final class Plain: Sketch {
        static var settings: SketchSettings { SketchSettings(width: 16, height: 8) }
        init() {}
        func draw() {}
    }

    /// 1 フレーム進めたスケッチの実体を、`Task.detached` の中の `body` へ渡す。戻り値は、その間に言った警告の控え。
    private func detached(_ body: @escaping @MainActor (Plain) async throws -> Void) async throws -> OutsideRun {
        let sketch = Plain()
        let runtime = try SketchRuntime(sketch: sketch, gpu: RenderDevice())
        defer { runtime.closePlugins() }
        try runtime.advance()
        let log = OutsideRun()
        try await Task.detached { try await Self.call(body, on: sketch, logging: log) }.value
        return log
    }

    /// `Task.detached` の中身。閉包へ `@MainActor` を付けて直に書くと、いまのコンパイラの隔離の検査が扱えずに断る。
    private static func call(
        _ body: @MainActor (Plain) async throws -> Void, on sketch: Plain, logging log: OutsideRun
    ) async throws {
        #expect(runningSketch == nil, "前提: 差している実行が無い")
        #expect(LaunchingSketch.canvas == nil, "前提: 持ち越した描画先が無い")
        try await OutsideRun.$current.withValue(log) { try await body(sketch) }
    }

    @Test("読み取りとリソースの API は、自分の実行を引いて働き、警告しない")
    func readsAndResourcesWork() async throws {
        let log = try await detached { sketch in
            #expect(sketch.width == 16)
            #expect(sketch.height == 8)
            #expect(sketch.frameCount > 0)
            let made = try sketch.createImage(4, 2)
            let screen = try sketch.get()
            #expect(made.width == 4)
            #expect(screen.width == 16)
        }
        #expect(log.messages.isEmpty, "\(log.messages)")
    }

    /// 走らせる前の実体には結ばれた実行が無い。自分のメソッドとして呼んでも引けないので、文面は「走っている」スケッチと言う。
    @Test("まだ走らせていないスケッチの実体から呼ぶと、実行が見つからない")
    func aSketchThatHasNotStartedFindsNoRun() async throws {
        let log = try await detached { _ in
            #expect(Plain().width == 0)
        }
        #expect(log.messageForRead(of: "width")?.contains("before the run starts") == true, "\(log.messages)")
    }

    /// 型から呼ぶと、結ばれた実行を引ける実体が無い。文面が挙げる場合の 1 つ。
    @Test("スケッチの型から呼ぶと、実行が見つからない")
    func theTypeSideFindsNoRun() async throws {
        let log = try await detached { _ in
            #expect(Plain.width == 0)
            #expect(throws: ImageFailure.notRunning(call: "createImage(_:_:)")) { try Plain.createImage(4, 2) }
        }
        #expect(log.messageForRead(of: "width")?.contains("through the sketch's type (Self)") == true)
        #expect(log.message(for: "createImage(_:_:)")?.contains("through the sketch's type (Self)") == true)
    }

    /// `createShape` 自身は描画先を引けるが、中の描く API が何もしないので、できる形は空になる。`setup()` を勧める
    /// 文面のままでよい理由。
    @Test("描く API は何もせず、createShape・createPath も空を返す")
    func drawingDoesNothing() async throws {
        let log = try await detached { sketch in
            sketch.circle(4, 4, 4)
            #expect(sketch.createShape { sketch.circle(4, 4, 4) }.isEmpty)
            let path = sketch.createPath {
                sketch.beginShape()
                sketch.vertex(0, 0)
                sketch.vertex(4, 0)
                sketch.vertex(0, 4)
                sketch.endShape()
            }
            #expect(path.subpaths.isEmpty)
        }
        #expect(log.message(for: "circle(_:_:_:)")?.contains("so it did nothing") == true, "\(log.messages)")
    }

    /// `canvas` は引けないと止まるので、止まる判定が見るもの (``RunPurpose/act``) を確かめる。追加する API
    /// (``RunPurpose/attach``) と、最後に描いたフレームへ倒れる読み取り (``RunPurpose/frame``) も同じ。
    @Test("canvas・追加する API・フレームを見る API は、実行を引けない")
    func theCurrentRunIsNotReachable() async throws {
        _ = try await detached { sketch in
            for purpose in [RunPurpose.act, .attach, .frame] {
                #expect(activeRun(for: purpose, from: sketch) == nil, "\(purpose)")
            }
        }
    }

    @Test("ダイアログの API は、頼まずに nil を返して警告する")
    func dialogsAreNotAsked() async throws {
        let log = try await detached { sketch in
            let input = await sketch.selectInput("pick")
            let output = await sketch.selectOutput("pick")
            let folder = await sketch.selectFolder("pick")
            #expect(input == nil)
            #expect(output == nil)
            #expect(folder == nil)
        }
        #expect(
            log.messages == [
                OutsideCall.selectInput.notice, OutsideCall.selectOutput.notice, OutsideCall.selectFolder.notice,
            ])
    }

    /// 値の型の読み取りはスケッチの実体を知らないので、映しているスケッチが無ければ、自分のスケッチのメソッドの中から
    /// でも実行が見つからない。文面が「スケッチ自身から読む」と勧めない理由。
    @Test("Countdown は、映しているスケッチが無ければ実行が見つからない")
    func aCountdownDoesNotKnowTheSketch() async throws {
        let log = try await detached { _ in
            #expect(Countdown(seconds: 2).remaining == 2)
        }
        #expect(log.messageForRead(of: "Countdown.remaining")?.hasSuffix("Use it inside draw()") == true)
    }
}
