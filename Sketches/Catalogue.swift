// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import mokume

/// 参照スケッチ 1 本。名前はウィンドウを開く・書き出す・台帳の行の 3 つで同じものを使う。
///
/// **`main.swift` の外に置く。** あちらの global は top-level のコードが走る順に初期化
/// されるので、そのコードが走らない検査のプロセスから読むと、初期化される前の値を読む。
/// 別のファイルの global は最初に読まれたときに初期化される (台帳の検査が読む — #1377)。
nonisolated struct ReferenceSketch: Sendable, CustomStringConvertible {
    let name: String
    /// 外と実物でやりとりする (ポートを開く) か。**真なら書き出し (`--render`) と台帳では回さない。**
    ///
    /// 外から届いた値が絵に入りうるので、同じフレームが同じ絵になる約束 (台帳の指紋) を名乗れない
    /// ([ADR-0028] 決定 7 — 受け口を持つシーンを台帳に入れるのは、注入の道で回すときだけ)。
    /// ウィンドウを開いて走らせることはできる。書けることはビルドが、受け口の正しさは検査が見る。
    ///
    /// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
    let reachesOutside: Bool
    /// スケッチの型。実行を組み立てる側が、実体を作る前に設定をここから読む。
    /// 型そのものは変わらない値なので、どの隔離から読んでもよい。
    nonisolated(unsafe) let type: any Sketch.Type
    /// 実体を作る。**実行の中で呼ぶ** (``SketchRuntime`` の `making:` に渡す) — `init` で `let` のリソースを読むスケッチは、
    /// 実行の外で作ると読み込みが失敗する。
    let make: @MainActor @Sendable () throws -> any Sketch

    init<S: Sketch>(
        name: String, reachesOutside: Bool = false,
        make: @escaping @MainActor @Sendable () throws -> S
    ) {
        self.name = name
        self.reachesOutside = reachesOutside
        self.type = S.self
        self.make = make
    }

    var description: String { name }
}

/// 1 枚で書き出すときに描くフレームの番号。**台帳もこの番号の絵を指紋にする**ので、
/// 綴りはここ 1 箇所に置く。時計はフレーム番号から導くので、何度撮っても同じ絵になる
nonisolated let stillFrame = 45

nonisolated let catalogue: [ReferenceSketch] = [
    ReferenceSketch(name: "raster-and-edges") { try RasterAndEdges() },
    ReferenceSketch(name: "raster-and-edges-075") { try RasterAndEdgesAtThreeQuarters() },
    ReferenceSketch(name: "raster-and-edges-050") { try RasterAndEdgesAtHalf() },
    ReferenceSketch(name: "alpha-and-layers") { try AlphaAndLayers() },
    ReferenceSketch(name: "shapes-and-style") { ShapesAndStyle() },
    ReferenceSketch(name: "curves-and-vertices") { CurvesAndVertices() },
    ReferenceSketch(name: "curve-and-flight") { CurveAndFlight() },
    ReferenceSketch(name: "color-and-scale") { try ColorAndScale() },
    ReferenceSketch(name: "type-and-imagery") { try TypeAndImagery() },
    ReferenceSketch(name: "type-and-measure") { TypeAndMeasure() },
    ReferenceSketch(name: "type-and-weight") { try TypeAndWeight() },
    ReferenceSketch(name: "type-and-shaping") { TypeAndShaping() },
    ReferenceSketch(name: "type-and-path") { TypeAndPath() },
    ReferenceSketch(name: "textured-surfaces") { try TexturedSurfaces() },
    ReferenceSketch(name: "pixels-and-paint") { try PixelsAndPaint() },
    ReferenceSketch(name: "noise-and-seed") { try NoiseAndSeed() },
    ReferenceSketch(name: "surface-and-grain") { try SurfaceAndGrain() },
    ReferenceSketch(name: "band-and-pattern") { try BandAndPattern() },
    ReferenceSketch(name: "pattern-and-shape") { try PatternAndShape() },
    ReferenceSketch(name: "facing-and-view") { FacingAndView() },
    ReferenceSketch(name: "toon-and-bands") { try ToonAndBands() },
    ReferenceSketch(name: "surfaces-and-blend") { try SurfacesAndBlend() },
    ReferenceSketch(name: "field-and-flow") { try FieldAndFlow() },
    ReferenceSketch(name: "sparks-and-forces") { try SparksAndForces() },
    ReferenceSketch(name: "sparks-in-space") { SparksInSpace() },
    ReferenceSketch(name: "glow-and-detail") { GlowAndDetail() },
    ReferenceSketch(name: "sound-and-level") { SoundAndLevel() },
    ReferenceSketch(name: "beat-and-waveform") { BeatAndWaveform() },
    ReferenceSketch(name: "file-and-sound") { FileAndSound() },
    ReferenceSketch(name: "synth-and-filter") { SynthAndFilter() },
    ReferenceSketch(name: "table-and-text") { try TableAndText() },
    ReferenceSketch(name: "json-and-xml") { try JSONAndXML() },
    ReferenceSketch(name: "file-and-movie") { FileAndMovie() },
    ReferenceSketch(name: "gamepad-and-players") { GamepadAndPlayers() },
    ReferenceSketch(name: "midi-and-hue") { MIDIAndHue() },
    ReferenceSketch(name: "midi-and-beat") { MIDIAndBeat() },
    // 実物のポートを開く。ウィンドウで走らせるだけで、書き出しと台帳には入れない
    ReferenceSketch(name: "osc-and-reply", reachesOutside: true) { OSCAndReply() },
    ReferenceSketch(name: "net-and-reply", reachesOutside: true) { NetAndReply() },
    ReferenceSketch(name: "serial-and-knob", reachesOutside: true) { SerialAndKnob() },
    ReferenceSketch(name: "midi-and-note", reachesOutside: true) { MIDIAndNote() },
    ReferenceSketch(name: "parts-and-surfaces") { try PartsAndSurfaces() },
    ReferenceSketch(name: "effects-and-custom") { try EffectsAndCustom() },
    ReferenceSketch(name: "echo-and-feedback") { try EchoAndFeedback() },
    // 触って確かめるためのもの。**書き出しても触っていない 1 枚しか出ない**が、台帳には
    // 「走っても落ちない」の検査として載る。カタログを 2 つに割るほどの違いではない
    ReferenceSketch(name: "pointer-and-keys") { PointerAndKeys() },
    ReferenceSketch(name: "save-and-record") { SaveAndRecord() },
    ReferenceSketch(name: "time-and-scrub") { TimeAndScrub() },
    ReferenceSketch(name: "follow-and-turn") { FollowAndTurn() },
    ReferenceSketch(name: "knobs-and-values") { KnobsAndValues() },
    ReferenceSketch(name: "order-and-effects") { try OrderAndEffects() },
    ReferenceSketch(name: "trails-and-timing") { TrailsAndTiming() },
    ReferenceSketch(name: "gradients-and-state") { try GradientsAndState() },
    ReferenceSketch(name: "depth-and-labels") { try DepthAndLabels() },
    ReferenceSketch(name: "solids-and-light") { SolidsAndLight() },
    ReferenceSketch(name: "cornell-box") { CornellBox() },
    ReferenceSketch(name: "materials-and-surroundings") { MaterialsAndSurroundings() },
    ReferenceSketch(name: "crowd-and-model") { try CrowdAndModel() },
    ReferenceSketch(name: "grid-and-axes") { GridAndAxes() },
    ReferenceSketch(name: "parts-and-formats") { PartsAndFormats() },
    ReferenceSketch(name: "shapes-from-svg") { try ShapesFromSVG() },
    ReferenceSketch(name: "chance-and-choice") { ChanceAndChoice() },
    ReferenceSketch(name: "dash-and-grid") { DashAndGrid() },
    ReferenceSketch(name: "seeds-and-fields") { SeedsAndFields() },
    ReferenceSketch(name: "filter-and-gauge") { try FilterAndGauge() },
    ReferenceSketch(name: "capture-and-mirror") { CaptureAndMirror() },
    ReferenceSketch(name: "air-draw") { AirDraw() },
    // 遊べる作例。書き出しは触っていない (球が出る前の) 1 枚で、台帳には「走っても落ちない」として載る
    ReferenceSketch(name: "bricks-and-ball") { BricksAndBall() },
    ReferenceSketch(name: "jump-and-scroll") { JumpAndScroll() },
    // シーンごとの値の束を、いまの見た目から次へ移す作例。書き出しはキーを押す前の (シーン 1 の) 1 枚で、台帳には「走っても落ちない」として載る
    ReferenceSketch(name: "scenes-and-looks") { ScenesAndLooks() },
    // 入門の 2D。README とトップページの作例に載せる (#4264)
    ReferenceSketch(name: "dots-and-ripples") { DotsAndRipples() },
    ReferenceSketch(name: "noise-and-threads") { NoiseAndThreads() },
    ReferenceSketch(name: "branches-and-wind") { BranchesAndWind() },
    // 線への当たり。書き出しはポインタを動かす前の (面を回る点で問う) 1 枚
    ReferenceSketch(name: "path-and-pointer") { PathAndPointer() },
    // 2 本の曲線の交点。書き出しは橙の線が揺れている途中の 1 枚
    ReferenceSketch(name: "curves-and-crossings") { CurvesAndCrossings() },
]
