// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT
//
// 参照スケッチ。**2D の面が実際に成立していることを、使って示す。**
//
// 検査は「壊れていないこと」を見るもので、「書けること」は見ていない。ここは逆で、
// 利用者が書く形のまま並べてある — 面に穴があれば、ここが書けなくなる。
//
// 使い方:
//   swift run reference-sketches            一覧
//   swift run reference-sketches <名前>      ウィンドウを開いて走らせる
//   swift run reference-sketches --render <置き場>              1 枚ずつ書き出す
//   swift run reference-sketches --render <置き場> --frames 150  連番で書き出す (動きの証跡用)
//
// 観測する範囲:
// - 静止画は共通の45枚目 (既定60 fpsなら約0.73秒)。配置の比較用で、状態遷移は見ない。
// - 連番は f.0000.png から。150枚で約2.5秒、300枚で約5秒を60 fpsで再生できる。
//   面の差し替え・ゲームパッドは150枚、周囲の3種類は300枚。各例の冒頭に見る区間がある。
// - --render は外部接続を除く全例を出す。名前で1例に絞る入口ではないため、枚数を増やすと
//   全例ぶんの描画時間・PNG保存量が増える。確認したい切り替わりの直後までに留める。
// - キー・マウス操作、非同期読込の成功後は名前を指定してウィンドウで見る。連番の枚数を増やしても
//   main actor に読み込み完了を受け取る番は回らない。ウィンドウで待つ実時間は固定の入力ではない。
// この案内は手動確認用。台帳の45枚目を遅らせたり、新しい必須検査を設けたりはしない。

import AppKit
import Foundation
import mokume

/// 失敗したら、何が足りないかと次にすることを出して落ちる。
///
/// **裸の `try` に任せない。** top-level の throw は Swift ランタイムの既定処理へ落ち、
/// `Fatal error: Error raised at top level: MokumeCore.RenderFailure.shaderSourceMissing(...)`
/// の形で内部の姿をそのまま出す (終了コードも 1 ではなく trap になる)。この入口は
/// リポジトリの開発者が絵を確かめるたびに通るので、配ったものへ通した規範
/// ([#527](https://github.com/mokume-metal/mokume/issues/527)) がここでも要る
/// ([#600](https://github.com/mokume-metal/mokume/issues/600))。
///
/// 名乗りを渡すのは、入口ごとに文脈が違うからである (起動と書き出し)。中身は失敗の側が
/// 持っているので、ここでは文面を組まない。
func exitReporting(_ headline: String, _ error: any Error) -> Never {
    FileHandle.standardError.write(Data("\(headline)\n\(error)\n".utf8))
    exit(1)
}

var arguments = Array(CommandLine.arguments.dropFirst())

if arguments.first == "--render" {
    // 解けない引数は使い方の誤りとして断る (#2490)。解き方は RenderArguments.swift
    let options: RenderArguments
    do {
        options = try RenderArguments.parse(Array(arguments.dropFirst()))
    } catch let failure as RenderArguments.Failure {
        FileHandle.standardError.write(Data("\(failure.message)\n".utf8))
        exit(2)
    } catch {
        exitReporting("参照スケッチの引数を読めませんでした。", error)
    }
    do {
        let directory = URL(fileURLWithPath: options.directory)
        // 連番で出すのは**動きの証跡のため**。立体は静止画だと向きが読めないことがある。
        // 観測の経路でも動きは撮れる (#312) が、あちらは走っているウィンドウを外から覗くので間隔が
        // 揃わない。ここは既に決定論でフレームを進めているので、同じ経路から連番を出せば
        // **撮り直しても 1 枚ずつ同じ絵になる** — 参照スケッチの証跡はこちらで採る
        let frames = options.frames
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let gpu = try RenderDevice()
        // ウィンドウを出さずに組むランタイムにも、画面の一覧とメニューバーの名乗りを差し込む (#3804)
        MacPlatform.install()
        // 外と実物でやりとりするものは書き出さない (ReferenceSketch.reachesOutside)
        for entry in catalogue where !entry.reachesOutside {
            // **つまみの保存を持たない** (#1832)。撮り直せば同じ絵になると名乗るので、撮った人の手元にだけ
            // 在る `.mokume/state/params.json` で絵が変わらず、先に撮ったスケッチの値を後のスケッチが戻さない
            let runtime = try SketchRuntime(
                sketchType: entry.type, making: entry.make, gpu: gpu, persistsParams: false)
            guard let frames else {
                // **同じ番号のフレームを描く。** 時計はフレーム番号から導くので、
                // 何度撮っても同じ絵になる
                for _ in 0..<stillFrame { try runtime.advance() }
                let url = directory.appendingPathComponent("\(entry.name).png")
                try runtime.target.writePNG(to: url)
                print("\(entry.name) → \(url.path)")
                continue
            }
            let folder = directory.appendingPathComponent(entry.name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for index in 0..<frames {
                try runtime.advance()
                let name = String(format: "f.%04d.png", index)
                try runtime.target.writePNG(to: folder.appendingPathComponent(name))
            }
            print("\(entry.name) → \(folder.path) (\(frames) 枚)")
        }
        exit(0)
    } catch {
        exitReporting("参照スケッチの書き出しに失敗しました。", error)
    }
}

guard let name = arguments.first, let entry = catalogue.first(where: { $0.name == name }) else {
    print("参照スケッチ:")
    for entry in catalogue { print("  \(entry.name)") }
    print("\nウィンドウを開く: swift run reference-sketches <名前>")
    print("書き出す: swift run reference-sketches --render <置き場> [--frames <枚数>]")
    exit(arguments.isEmpty ? 0 : 2)
}

do {
    // スケッチの組み立て (`entry.make()`) が画面の一覧を読んでもよいように、組み立てより前に差し込む (#3804)
    MacPlatform.install()
    let gpu = try RenderDevice()
    let application = try SketchApplication(sketchType: entry.type, making: entry.make, gpu: gpu)
    application.run()
} catch {
    exitReporting("参照スケッチを起動できませんでした。", error)
}
