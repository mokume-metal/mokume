// swift-tools-version: 6.2
// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CompilerPluginSupport
import PackageDescription

// ターゲットの並びは ADR-0016 の層そのもの。依存は必ず下の層へ向かい、
// 逆流したコードはビルドが通らない (検査を別に持たなくてよい)。
// 具体のモジュール列挙は固定しない — 何が独立領域になるかは実装するまで
// 確定しないため、ここにあるのは各層の最初の 1 つだけ。

let package = Package(
    name: "mokume",
    // ADR-0009: macOS 26 (Tahoe) 以上・Apple Silicon 専用・Metal 4 世代のみ
    platforms: [.macOS("26.0")],
    products: [
        // 入口は読み手ごとに 1 つ (ADR-0048 決定 1。ADR-0016 決定 2 を置き換えた)。内部の割り方は書き味に
        // 漏らさない。mokume はスケッチを書く人の入口
        .library(name: "mokume", targets: ["mokume"]),
        // ADR-0048 決定 1: SwiftUI に埋め込む人の入口。`SketchView` と、その署名に要る型だけを名指しで出す
        // (MokumeCore を丸ごと再エクスポートしない — SwiftUI と同じ名前の型を埋め込むファイルへ持ち込まない)
        .library(name: "MokumeUI", targets: ["MokumeUI"]),
        .library(name: "MokumeHost", targets: ["MokumeHost"]),
        // 道具。**実行ファイルの名前は product の名前で決まる**ので、ライブラリと
        // 同じ名前は置けない (同名で両方を宣言すると、ビルドは通るのに実行ファイルが
        // 作られない — 実測)。配布のときに mokume という名前で入れる
        .executable(name: "mokume-cli", targets: ["MokumeCLI"]),
    ],
    dependencies: [
        // ADR-0013 決定 2 が原則 5 の明示的な例外として引き受けた 1 件。macro を
        // 書くために要るもので、これ以上の外部依存を開く前例にはしない
        .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "603.0.0")
    ],
    targets: [
        // 層: 基盤 — 何にも依存しない
        .target(name: "MokumeDiagnostics", swiftSettings: .mokume),
        // macro の実装。ビルドの間だけ走る道具で、利用者へ配るものには入らない
        .macro(
            name: "MokumeMacros",
            dependencies: [
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
            ],
            // 既定の隔離を main actor にしない。ここはビルドの間だけ走るコードで、
            // スケッチの気楽さのための既定 (ADR-0010 決定 1) が効く場所ではない
            swiftSettings: .tool),
        // 層: 描画コア — 基盤にのみ依存する
        .target(
            name: "MokumeCore",
            dependencies: ["MokumeDiagnostics", "MokumeMacros"],
            // **シェーダの断片は 1 つずつ写す。**
            //
            // `.process` でディレクトリごと渡すと、Swift 6.4 の道具立ては `.metal` を
            // **資源ではなくソースと読んで 1 ファイルずつコンパイルしようとする** —
            // 断片は単独では組めない (前置きが持つ宣言が見えない) ので、Xcode 27 の
            // 機械では build 段で止まる ([#1268])。ここの断片は実行時に文面を
            // 組み合わせて `makeLibrary(source:)` するもので、**組み上がった
            // metallib は要らない**。
            //
            // **ディレクトリ単位の `.copy` は使えない。** `Drawing/Shaders` と
            // `Display/Shaders` は名前が同じなので `multiple resources named
            // 'Shaders'` で弾かれる。1 つずつ写せば、束ねた中身は `.process` の
            // ときと同じ**平らな 9 ファイル**になり、探す側 (`ModuleResources`) は
            // 何も変わらない。
            //
            // **足したら、ここに 1 行足す。** ディレクトリごと拾っていたものを手書きの
            // 一覧にしたので、書き忘れは「組めるのに実行時に見つからない」形で出る —
            // それを見る検査が `ModuleResourcesTests` にある。
            //
            // [#1268]: https://github.com/mokume-metal/mokume/issues/1268
            resources: [
                .copy("Display/Shaders/Present.metal"),
                .copy("Drawing/Shaders/Common.metal"),
                .copy("Drawing/Shaders/Compute.metal"),
                .copy("Drawing/Shaders/Computations/Particles.metal"),
                .copy("Image/ImageInput.metal"),
                .copy("Rendering/DrawBack.metal"),
                .copy("Drawing/Shaders/Effect.metal"),
                .copy("Drawing/Shaders/Effects/Builtin.metal"),
                .copy("Drawing/Shaders/Kinds.metal"),
                .copy("Drawing/Shaders/Noise.metal"),
                .copy("Drawing/Shaders/Shapes.metal"),
                .copy("Drawing/Shaders/UnitShape.metal"),
            ],
            swiftSettings: .mokume),
        // 層: コア依存 — 描画コアの上に載り、外とやりとりする領域 (ADR-0042 決定 3)。
        // MokumeCore の public に加えて package の道も使う。package の道は外のパッケージに届かないので、
        // 使う道の名指しと外へ開く引き金は ADR-0042 決定 3 の改訂 (2026-11-07) に置く (#3803)。
        // 利用者が選んで import する product にはせず、
        // アンブレラが再エクスポートする。MokumeCamera は外から来る映像 (カメラと動画ファイル) を
        // 持つ — 動画は 1 枚を絵にする変換 (FrameConverter) をカメラと共有するので、同じ所に置く (#1960)
        .target(
            name: "MokumeCamera", dependencies: ["MokumeCore", "MokumeDiagnostics"],
            swiftSettings: .mokume),
        .target(
            name: "MokumeAudio", dependencies: ["MokumeCore", "MokumeDiagnostics"],
            swiftSettings: .mokume),
        // 通信 (OSC と、TCP・UDP・WebSocket・シリアルの文字列)。OSC と TCP・UDP・WebSocket はポートを開く層を
        // 共有する。シリアルは行の切り方 (LineSplitter) と記録した列の流し方を TCP と共有するので、同じ所に置く (#1961)
        .target(
            name: "MokumeNetwork", dependencies: ["MokumeCore", "MokumeDiagnostics"],
            swiftSettings: .mokume),
        // ゲームパッド (GameController)。映像・音・通信のどれとも依存も意味も重ならないので分ける (#1965)
        .target(
            name: "MokumeGamepad", dependencies: ["MokumeCore"],
            swiftSettings: .mokume),
        // MIDI (CoreMIDI)。機材とのやりとりで、他のどのターゲットとも依存も意味も重ならないので分ける (#1963)
        .target(
            name: "MokumeMIDI", dependencies: ["MokumeCore", "MokumeDiagnostics"],
            swiftSettings: .mokume),
        // ゲーム (シーン・アーケード物理・カメラの追従など)。ゲームの作りが要る口で、他のどのターゲットとも
        // 依存も意味も重ならないので分ける (ADR-0045・#3588)
        .target(
            name: "MokumeGame", dependencies: ["MokumeCore"],
            swiftSettings: .mokume),
        // 映像から取り出す (Vision。手の関節点から)。結果を最新の 1 つの入り口で受ける。MokumeCamera には依存しない —
        // 受ける入力は Image と到着の記録で、カメラも動画も自作の絵も区別しない (ADR-0014 の改訂 (2026-10-23)・#3586)
        .target(
            name: "MokumeVision", dependencies: ["MokumeCore", "MokumeDiagnostics"],
            swiftSettings: .mokume),
        // macOS の単独のウィンドウで走らせる外枠 (`Sketch.main()`・ウィンドウ・表示リンク・カーソル・つまみの UI)。
        // MokumeCore は OS の UI 部品 (AppKit・SwiftUI) を知らない — その部品に触るのはここだけ (#3804)。
        // 利用者が選んで import する product にはせず、アンブレラが macOS のときだけ再エクスポートする
        .target(
            name: "MokumeMac", dependencies: ["MokumeCore", "MokumeDiagnostics"],
            swiftSettings: .mokume),
        // アンブレラ — 全モジュールを再エクスポートする
        .target(
            name: "mokume",
            dependencies: [
                "MokumeCore", "MokumeCamera", "MokumeAudio", "MokumeNetwork", "MokumeGamepad", "MokumeMIDI",
                "MokumeGame", "MokumeVision", .target(name: "MokumeMac", condition: .when(platforms: [.macOS])),
            ],
            swiftSettings: .mokume),
        // 入口: SwiftUI に埋め込む人 (ADR-0048 決定 1・2)。アンブレラは再エクスポートしない — スケッチを
        // 書くファイルに `SketchView` を、埋め込むファイルにスケッチ用の型を、互いに持ち込まない。
        // macOS の `SketchView` が包む `NSView` (`SketchHostView`) は外枠と同じ部品で動くので MokumeMac にある
        .target(
            name: "MokumeUI",
            dependencies: ["MokumeCore", .target(name: "MokumeMac", condition: .when(platforms: [.macOS]))],
            swiftSettings: .mokume),
        // 入口: 道具・外のパッケージ (ADR-0048 決定 1・3)。ウィンドウを出さずにスケッチを走らせる口だけを持つ。
        // アンブレラは再エクスポートしない — スケッチを書く人の補完に、実行の口を並べない。
        // MokumeMac に依存するのは、画面の一覧とメニューバーの名乗りを差し込むためだけで (#3804)、ウィンドウを開く口は持たない
        .target(
            name: "MokumeHost",
            dependencies: ["MokumeCore", .target(name: "MokumeMac", condition: .when(platforms: [.macOS]))],
            swiftSettings: .mokume),
        // 道具 — スケッチを作って走らせる。テンプレートはソースとして持ち、
        // 生成物はコミットしない (ADR-0001 原則 8)。OS の事情の文面は本体と同じ関数で引くので
        // MokumeDiagnostics を直に使う (アンブレラは再輸出しない・#2839)
        .executableTarget(
            name: "MokumeCLI",
            dependencies: ["mokume", "MokumeDiagnostics"],
            // Examples は `mokume examples` / `new --from` が読む作例の束 (#2436)。説明文から
            // scripts/bundle-examples.py が作る生成物で、コミットしない (README の 1 枚だけを置く)
            resources: [.copy("Templates"), .copy("Examples")],
            swiftSettings: .mokume),
        // 開発時に測るための道具。product には含めない (利用者へ配るものではない)
        // 参照スケッチ。2D の面が実際に成立していることを、使って示す。
        // product には含めない — 利用者へ配るものではなく、面を確かめるためのもの。
        // 台帳の検査 (MokumeCoreTests) がこれに依存し、全スケッチの絵を指紋にする (#1377)
        // data/ はスケッチが読むテキスト (CSV など) で、束ねる資源ではない。参照スケッチは
        // 入口ごとに作業ディレクトリが違うので、ソースの隣を名指しして読む (TableAndText.swift)
        .executableTarget(
            name: "reference-sketches", dependencies: ["mokume"], path: "Sketches",
            exclude: ["data"], swiftSettings: .mokume),
        // 使い捨ての切り分け (#2427)。merge しない
        .executableTarget(name: "hang-2427", dependencies: ["MokumeCore"], exclude: ["run.py"], swiftSettings: .mokume),
        .executableTarget(name: "frame-rate-probe", dependencies: ["mokume"], swiftSettings: .mokume),
        // 本体の中の最小の受け手 (ADR-0049 決定 7・#3922)。走っているスケッチへ別のプロセスとして繋ぎ、受けた出来事を出す。
        // product には含めない。`FrameLinkContractTests` が子として起こす
        .executableTarget(
            name: "frame-receiver", dependencies: ["MokumeCore"], path: "Tests/FrameReceiver",
            swiftSettings: .mokume),
        // 検査が入力を seed つきで生成して縮める道具 (#3207 の提案 1・#3216)。product には含めない。
        // 検査の target だけが依存する (依存は足さず Foundation だけ)
        .target(name: "MokumeProbe", path: "Tests/MokumeProbe", swiftSettings: .mokume),
        // 検査が一時の場所に作る区画の持ち主 (#3298)。product には含めない。検査の target だけが
        // 依存する (依存は足さず Foundation だけ)
        .target(name: "MokumeTestSupport", path: "Tests/MokumeTestSupport", swiftSettings: .mokume),
        // 複数の検査の target が共有する、MokumeCore に触る手伝い (#4109)。product には含めない。
        // MokumeCore は素の import で読む (`@testable` にすると、`-enable-testing` なしの release の
        // `swift build` が組めなくなる)。要る内部の宣言は MokumeCore の側で `package` にする。
        // 使う側は `@testable import MokumeCoreTestSupport` する (手伝いの宣言は internal のまま)
        .target(
            name: "MokumeCoreTestSupport", dependencies: ["MokumeCore"], path: "Tests/MokumeCoreTestSupport",
            swiftSettings: .mokume),
        .testTarget(
            name: "MokumeCoreTests",
            dependencies: [
                "mokume", "reference-sketches", "frame-receiver", "MokumeProbe", "MokumeTestSupport",
                "MokumeCoreTestSupport",
            ],
            // 台帳は検査が自分の場所から読むテキストで、束ねる資源ではない
            exclude: ["scene-ledger.txt"], swiftSettings: .mokumeTests),
        // macOS のウィンドウの外枠 (MokumeMac) と、それを包む SketchView の検査 (#3804・#4109)。ウィンドウを開く
        // 検査はここにだけ在り、ウィンドウの透明化とアニメーションの止めは、この target の読み込み時の初期化が掛ける
        // (TestWindowAnimations.swift)
        .testTarget(
            name: "MokumeMacTests",
            dependencies: [
                "mokume", "MokumeMac", "MokumeUI", "reference-sketches", "frame-receiver", "MokumeTestSupport",
                "MokumeCoreTestSupport",
            ],
            swiftSettings: .mokumeTests),
        .testTarget(
            name: "MokumeCLITests", dependencies: ["MokumeCLI", "MokumeProbe", "MokumeTestSupport"],
            swiftSettings: .mokumeTests),
        // 計測の道具の引数の解き方 (#2490)。道具の最上位は走らせるとウィンドウを開くので、
        // 解き方だけを ProbeArguments.swift に出して、ここから呼ぶ
        .testTarget(
            name: "FrameRateProbeTests", dependencies: ["frame-rate-probe"],
            swiftSettings: .mokumeTests),
        .testTarget(
            name: "MokumeCameraTests",
            dependencies: ["mokume", "MokumeCamera", "MokumeTestSupport"],
            swiftSettings: .mokumeTests),
        .testTarget(
            name: "MokumeAudioTests",
            dependencies: ["mokume", "MokumeAudio", "MokumeTestSupport"],
            swiftSettings: .mokumeTests),
        .testTarget(
            name: "MokumeNetworkTests",
            dependencies: ["mokume", "MokumeNetwork", "MokumeTestSupport"],
            swiftSettings: .mokumeTests),
        .testTarget(
            name: "MokumeGamepadTests", dependencies: ["mokume", "MokumeGamepad"],
            swiftSettings: .mokumeTests),
        .testTarget(
            name: "MokumeMIDITests", dependencies: ["mokume", "MokumeMIDI", "MokumeTestSupport"],
            swiftSettings: .mokumeTests),
        .testTarget(
            name: "MokumeGameTests", dependencies: ["mokume", "MokumeGame", "MokumeDiagnostics", "MokumeTestSupport"],
            swiftSettings: .mokumeTests),
        .testTarget(
            name: "MokumeVisionTests", dependencies: ["mokume", "MokumeVision"],
            swiftSettings: .mokumeTests),
        // 埋め込むファイルが `import SwiftUI` と `import MokumeUI` だけで組めることを、組んで確かめる (#3872)。
        // スケッチは別のファイルで `import mokume` して書く — 埋め込む人の書き方そのもの
        .testTarget(
            name: "MokumeUITests", dependencies: ["MokumeUI", "mokume"],
            swiftSettings: .mokumeTests),
        // ウィンドウなしで走らせる口が `import MokumeHost` だけのファイルで使えることを、組んで確かめる (#3870)。
        // スケッチは別のファイルで `import mokume` して書く — 外のパッケージの書き方そのもの
        .testTarget(
            name: "MokumeHostTests", dependencies: ["MokumeHost", "mokume"],
            swiftSettings: .mokumeTests),

    ]
)

extension [SwiftSetting] {
    /// 全ターゲット共通の言語設定。
    ///
    /// - ADR-0009: Swift 6 言語モード (並行性の検査はエラーとして働く)
    /// - ADR-0010 決定 1: スケッチは main actor 既定 — ターゲット単位の既定隔離を
    ///   main actor にすることで、利用者のコードに並行性の注釈が現れない
    ///
    /// **検査のターゲットにも同じ既定が効く。** 注釈の無い suite は main actor の上で 1 本ずつ
    /// 走るので、CPU だけで済む suite は `nonisolated struct` にして並列に走らせる。main actor の
    /// 口を呼ぶ検査と、GPU を使う入れ子の suite だけに `@MainActor` を付ける (#3196)
    ///
    /// **隔離に触ったら、下限の Xcode でも組む。** ホストの `ci-check` は下限の Xcode (runner
    /// image の既定。版はそのログの `/Applications/Xcode_*.app` で分かる) で組むので、手元の既定が
    /// 新しいと、下限でだけ拒まれる隔離の誤り (例: `[#IsolatedConformances]`・#3199) が手元を
    /// 素通りする。下限の Xcode が手元にあれば `DEVELOPER_DIR=<下限の Xcode>/Contents/Developer
    /// swift build --build-tests --scratch-path <.build と別の置き場>` で確かめる (`.build` を
    /// 共有すると、版の違うコンパイラの成果物が混ざって両方の組み直しになる)
    static var mokume: [SwiftSetting] {
        [.swiftLanguageMode(.v6), .defaultIsolation(MainActor.self)]
    }

    /// 検査のターゲットの設定。`mokume` と同じで、**環境変数 `MOKUME_TESTS_WITHOUT_WMO=1` のときだけ**
    /// release で whole-module 最適化 (WMO) を外す (#3750)。立てるのは `release.yml` の
    /// `release-check` だけである。
    ///
    /// release の WMO は 1 モジュールを 1 本のフロントエンドで逐次に組むので、検査の大半を抱える
    /// `MokumeCoreTests` がホストのランナー (3 コア) の 1 コアだけで 35 分余り走り、60 分の上限で
    /// 切れた (#3743)。外すとファイルごとのフロントエンドに割れて 3 コアに広がり、同じ時刻の 2 台で
    /// job 全体が 56.6 → 33.4 分になった (総仕事量は user で +8%)。
    /// その後の検査の伸びで、外しても 11-23 に 60 分を越えた (#4171)。根の直し (`MokumeCoreTests`
    /// を割る、#3750 の案 B) は #4172 で決める。
    ///
    /// - **`-O` は保つ。** `-Onone` にすると release でだけ走る検査の判定 (`isDebugBuild`) が真に
    ///   なり、その検査が黙って飛ぶ
    /// - **既定にはしない。** Swift 6.4 の既定のビルド系 (swiftbuild) は release を WMO と決め打ちして
    ///   出力を計画するので、この旗で組めなくなる (#2596)。手元の `make test-release` は既定のまま
    ///   組む。ホストのランナーの既定が swiftbuild に変わると `release-check` が組めなくなり、
    ///   起票の job が拾う。そのときはここを外して別の手 (#3750 の案 B) に移る
    /// - 検査のターゲットだけに掛ける。製品のターゲットは WMO のまま組む
    static var mokumeTests: [SwiftSetting] {
        guard Context.environment["MOKUME_TESTS_WITHOUT_WMO"] == "1" else { return mokume }
        return mokume + [.unsafeFlags(["-no-whole-module-optimization"], .when(configuration: .release))]
    }

    /// ビルドの間だけ走るコードの言語設定 (macro の実装)。
    ///
    /// スケッチのための既定隔離は載せない — macro の展開はコンパイラの中で走り、
    /// main actor は存在しない。
    static var tool: [SwiftSetting] { [.swiftLanguageMode(.v6)] }
}
