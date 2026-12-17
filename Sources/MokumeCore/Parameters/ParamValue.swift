// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// 実行したまま動かせる値の、外部に出る表現。
///
/// **型を値の隣に書く。** 値だけを裸で置くと、読み込み側は 1.0 が実数なのか整数なのかを
/// 推測することになる。型の出し方は観測が差し出す値と同じ形で、同じ意味の表現を
/// 2 つ持たない ([ADR-0030] 決定 4)。
///
/// [ADR-0030]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0030-parameter-surfaces.md
public nonisolated enum ParamValue: Equatable, Sendable {
    case float(Double)
    case int(Int)
    case bool(Bool)
    case string(String)
    case color(Color)
    case vector2(Vector2)
    case vector3(Vector3)

    /// 形式の中に出力する型の名前。
    public var typeName: String { paramType.rawValue }

    /// 名乗る型。**綴りの正典は ``ParamTypeName``** で、読む側も同じものを引く —
    /// 書いたものを自分で読めない状態が、この網羅 `switch` から先へ進めない。
    var paramType: ParamTypeName {
        switch self {
        case .float: .float
        case .int: .int
        case .bool: .bool
        case .string: .string
        case .color: .color
        case .vector2: .vec2
        case .vector3: .vec3
        }
    }

    /// 数として読めるか。
    ///
    /// **範囲が意味を持つかの判定には使わない** — 範囲は組にも成分ごとに効く
    /// (ノブは `KnobKind.forDeclaration(_:)`、外からの収めは `ParamBox` が持つ)。
    public var isNumber: Bool {
        switch self {
        case .float, .int: true
        case .bool, .string, .color, .vector2, .vector3: false
        }
    }

    /// 数の成分が、どれも有限か (NaN も無限も含まない)。数を持たない型 (真偽・文字) と整数は
    /// 常に真。
    ///
    /// **値を受け取る関所が見るのは、これ 1 つである** ([ADR-0030] 決定 3)。非有限の数は
    /// JSON に書けないので、載ったままにすると保存も応答も、他の値を含めて書けなくなる
    /// ([#2271](https://github.com/mokume-metal/mokume/issues/2271))。型ごとの分岐を関所に
    /// 持たせず、組と色の成分もここで数える。
    ///
    /// [ADR-0030]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0030-parameter-surfaces.md
    var hasOnlyFiniteNumbers: Bool {
        switch self {
        case .float(let number): number.isFinite
        case .int, .bool, .string: true
        case .color(let color):
            color.premultipliedRed.isFinite && color.premultipliedGreen.isFinite && color.premultipliedBlue.isFinite && color.alpha.isFinite
        case .vector2(let vector): vector.x.isFinite && vector.y.isFinite
        case .vector3(let vector): vector.x.isFinite && vector.y.isFinite && vector.z.isFinite
        }
    }

    /// 同じ型の零 (`0`・`Vector2(0, 0)`・4 成分とも 0 の色・`false`・空の文字)。
    ///
    /// **生まれのときの値が非有限だったときに、代わりに載せる値である** ([#2394])。前の値が無いので
    /// 値が変わる入口のように「保つ」ことができず、型だけから決まる値へ畳む。非有限になりうるのは
    /// 実数・組・色だけで、ほかの型の零は網羅のために置いている。
    ///
    /// [#2394]: https://github.com/mokume-metal/mokume/issues/2394
    var zero: ParamValue {
        switch self {
        case .float: .float(0)
        case .int: .int(0)
        case .bool: .bool(false)
        case .string: .string("")
        case .color: .color(Color(premultipliedRed: 0, green: 0, blue: 0, alpha: 0))
        case .vector2: .vector2(Vector2(0, 0))
        case .vector3: .vector3(Vector3(0, 0, 0))
        }
    }
}

/// 外部に出せる値。
///
/// 外部に出る型は最小に保つ ([ADR-0024] 決定 8)。単位を持つ値 (角度・時間・長さ) を
/// 型で分けないのは同じ規律で、単位は名前と説明が持つ。
///
/// [ADR-0024]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0024-extension-seams.md
public protocol ParamRepresentable: Sendable {
    /// 外部に出る表現。
    var paramValue: ParamValue { get }
    /// 外部から来た表現を、この型として読む。型が違えば `nil`。
    init?(paramValue: ParamValue)
}

extension Double: ParamRepresentable {
    public var paramValue: ParamValue { .float(self) }
    public init?(paramValue: ParamValue) {
        guard case .float(let value) = paramValue else { return nil }
        self = value
    }
}

extension Float: ParamRepresentable {
    /// `Float` と `Double` はどちらも `float` として出力される。外部に出る形は数値なので、
    /// 精度の違いを型の名前で分けても読み込み側にできることが増えない。
    public var paramValue: ParamValue { .float(Double(self)) }
    public init?(paramValue: ParamValue) {
        guard case .float(let value) = paramValue else { return nil }
        self = Float(value)
    }
}

extension Int: ParamRepresentable {
    public var paramValue: ParamValue { .int(self) }
    public init?(paramValue: ParamValue) {
        guard case .int(let value) = paramValue else { return nil }
        self = value
    }
}

extension Bool: ParamRepresentable {
    public var paramValue: ParamValue { .bool(self) }
    public init?(paramValue: ParamValue) {
        guard case .bool(let value) = paramValue else { return nil }
        self = value
    }
}

extension String: ParamRepresentable {
    public var paramValue: ParamValue { .string(self) }
    public init?(paramValue: ParamValue) {
        guard case .string(let value) = paramValue else { return nil }
        self = value
    }
}

extension Color: ParamRepresentable {
    /// 色は作業空間の表現そのものを出す。公開 API に出る色の型がそれである以上
    /// ([ADR-0020] 決定 6)、往復に変換を挟まない ([ADR-0030] 決定 4)。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    /// [ADR-0030]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0030-parameter-surfaces.md
    public var paramValue: ParamValue { .color(self) }
    public init?(paramValue: ParamValue) {
        guard case .color(let value) = paramValue else { return nil }
        self = value
    }
}

extension Vector2: ParamRepresentable {
    public var paramValue: ParamValue { .vector2(self) }
    public init?(paramValue: ParamValue) {
        guard case .vector2(let value) = paramValue else { return nil }
        self = value
    }
}

extension Vector3: ParamRepresentable {
    public var paramValue: ParamValue { .vector3(self) }
    public init?(paramValue: ParamValue) {
        guard case .vector3(let value) = paramValue else { return nil }
        self = value
    }
}
