// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// 型の側の語彙 (`Self.loadImage(_:)`・`Self.width` など) が、インスタンスの側の本体を呼ぶための受け手 ([#4292])。
///
/// `init` で `let` のプロパティを埋める式は `self` を使えないので、同じ API を型からも呼べるようにする (ADR-0051 決定 2)。
/// 本体を 2 つ持たないので、投げるエラー・警告・記録に載ることが、インスタンスの側と揃う。
///
/// 実行の外から呼ばれたとき、どの実行を見るかは ``activeRun(for:from:)`` が ``ofSketch`` で決める。
///
/// [#4292]: https://github.com/mokume-metal/mokume/issues/4292
struct TypeVocabulary: SketchPart {
    /// 呼んだ型が ``Sketch`` か。スケッチの型から呼んだときは、差している実行だけを見る — インスタンスの側も自分に
    /// 結ばれた実行だけを見るので、映している別の実体の実行を拾わない。
    let ofSketch: Bool
}

extension SketchPart {
    private static var onType: TypeVocabulary { TypeVocabulary(ofSketch: Self.self is any Sketch.Type) }

    /// 出す幅 (座標の単位) を、型から読む。`init` で `let` のプロパティを決める式で使う (``Sketch/init()``)。
    ///
    /// ```swift
    /// final class Half: Sketch {
    ///     static var settings: SketchSettings { .size(800, 600) }
    ///     let half: Float
    ///     init() { half = Self.width / 2 }   // 400
    ///     func draw() { circle(half, half, 40) }
    /// }
    /// ```
    ///
    /// 返す値は、スケッチの中で読む ``width`` と同じ。**`static var settings` の中で `width` と書くと、
    /// これが読まれる。** 大きさを決めている最中なので、0 を返して 1 度だけ警告する。
    public static var width: Float { onType.width }

    /// 出す高さ (座標の単位) を、型から読む。扱いは ``Self.width`` と同じ。
    public static var height: Float { onType.height }

    /// 画像を読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadImage(_:)`` と同じ。
    public static func loadImage(_ path: String) throws(ImageFailure) -> Image {
        try onType.loadImage(path)
    }

    /// 拡張子の無い画像を、種類を添えて読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadImage(_:extension:)`` と同じ。
    public static func loadImage(_ path: String, extension: String) throws(ImageFailure) -> Image {
        try onType.loadImage(path, extension: `extension`)
    }

    /// 空の画像を作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createImage(_:_:)`` と同じ。
    public static func createImage(_ width: Int, _ height: Int) throws(ImageFailure) -> Image {
        try onType.createImage(width, height)
    }

    /// オフスクリーンの描画先を作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createGraphics(_:_:)`` と同じ。
    public static func createGraphics(_ width: Int, _ height: Int) throws(RenderFailure) -> Canvas {
        try onType.createGraphics(width, height)
    }

    /// SVG を図形として読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadShape(_:)`` と同じ。
    public static func loadShape(_ path: String) throws(DataFailure) -> Shape {
        try onType.loadShape(path)
    }

    /// 3D モデルを読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadModel(_:normalize:)`` と同じ。
    public static func loadModel(_ path: String, normalize: Bool = true) throws(ModelFailure) -> Model {
        try onType.loadModel(path, normalize: normalize)
    }

    /// フォントファイルを読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadFont(_:)`` と同じ。
    public static func loadFont(_ path: String) throws(FontFailure) -> Font {
        try onType.loadFont(path)
    }

    /// 塗りのシェーダを、本体の文字列から作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createShader(_:name:values:surfaces:numbers:)`` と同じ。
    public static func createShader(
        _ body: String, name: String = "shader", values: [String: ShaderValue] = [:],
        surfaces: [String: ShaderSurface] = [:], numbers: [String: Numbers] = [:]
    ) throws(ShaderFailure) -> Shader {
        try onType.createShader(
            body, name: name, values: values, surfaces: surfaces, numbers: numbers)
    }

    /// 塗りのシェーダをファイルから読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadShader(_:values:surfaces:numbers:)`` と同じ。
    public static func loadShader(
        _ path: String, values: [String: ShaderValue] = [:],
        surfaces: [String: ShaderSurface] = [:], numbers: [String: Numbers] = [:]
    ) throws(ShaderFailure) -> Shader {
        try onType.loadShader(
            path, values: values, surfaces: surfaces, numbers: numbers)
    }

    /// 効果のシェーダを、本体の文字列から作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``makeEffect(_:name:values:)`` と同じ。
    public static func makeEffect(
        _ body: String, name: String = "effect", values: [String: ShaderValue] = [:]
    ) throws(ShaderFailure) -> EffectShader {
        try onType.makeEffect(body, name: name, values: values)
    }

    /// 効果のシェーダをファイルから読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadEffect(_:values:)`` と同じ。
    public static func loadEffect(
        _ path: String, values: [String: ShaderValue] = [:]
    ) throws(ShaderFailure) -> EffectShader {
        try onType.loadEffect(path, values: values)
    }

    /// 計算シェーダが読み書きする数の並びを作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``makeNumbers(count:)`` と同じ。
    public static func makeNumbers(count: Int) throws(RenderFailure) -> Numbers {
        try onType.makeNumbers(count: count)
    }

    /// 計算シェーダを、本体の文字列から作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``makeComputation(_:name:values:)`` と同じ。
    public static func makeComputation(
        _ body: String, name: String = "computation", values: [String: ShaderValue] = [:]
    ) throws(ShaderFailure) -> Computation {
        try onType.makeComputation(body, name: name, values: values)
    }

    /// 計算シェーダをファイルから読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadComputation(_:values:)`` と同じ。
    public static func loadComputation(
        _ path: String, values: [String: ShaderValue] = [:]
    ) throws(ShaderFailure) -> Computation {
        try onType.loadComputation(path, values: values)
    }

    /// 粒子を作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``makeParticles(count:)`` と同じ。
    public static func makeParticles(count: Int) throws(RenderFailure) -> Particles {
        try onType.makeParticles(count: count)
    }

    /// テキストファイルを行の配列として読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadStrings(_:)`` と同じ。
    public static func loadStrings(_ path: String) throws(DataFailure) -> [String] {
        try onType.loadStrings(path)
    }

    /// ファイルの中身をバイトの配列として読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadBytes(_:)`` と同じ。
    public static func loadBytes(_ path: String) throws(DataFailure) -> [UInt8] {
        try onType.loadBytes(path)
    }

    /// CSV・TSV を表として読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadTable(_:header:)`` と同じ。
    public static func loadTable(_ path: String, header: Bool = false) throws(DataFailure) -> Table {
        try onType.loadTable(path, header: header)
    }

    /// JSON のオブジェクトを読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadJSONObject(_:)`` と同じ。
    public static func loadJSONObject(_ path: String) throws(DataFailure) -> JSONObject {
        try onType.loadJSONObject(path)
    }

    /// JSON の配列を読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadJSONArray(_:)`` と同じ。
    public static func loadJSONArray(_ path: String) throws(DataFailure) -> JSONArray {
        try onType.loadJSONArray(path)
    }

    /// XML を読む (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``loadXML(_:)`` と同じ。
    public static func loadXML(_ path: String) throws(DataFailure) -> XML {
        try onType.loadXML(path)
    }
}
