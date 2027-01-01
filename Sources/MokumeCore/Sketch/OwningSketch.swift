// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// 音・カメラ・通信などの入り口が持つ、作ったスケッチへの弱い参照 (#4417)。
///
/// 入り口は、時計・フレーム番号・止める先・同じスケッチのものかを、作ったスケッチから引く。だが、スケッチの `init` が `let` を
/// 埋めている間は実体を渡せず、型の側の作る API (`Self.loadSound(_:)` など) は実行の代理 (``UnmadeSketch``) を渡す。
/// **代理を渡されたら、実体ができた後はその実体を返す。** `init` で作ったものと `setup()` で作ったものの持ち主が同じになる。
@propertyWrapper
package struct OwningSketch {
    private weak var sketch: (any Sketch)?
    /// 代理は強く持つ。代理は実体を弱く持つだけなので、実体の寿命は延びない。
    private var standIn: UnmadeSketch?

    package init(wrappedValue: (any Sketch)?) {
        if let standIn = wrappedValue as? UnmadeSketch {
            self.standIn = standIn
            sketch = nil
        } else {
            standIn = nil
            sketch = wrappedValue
            if let wrappedValue { activeRun(for: .frame)?.settleStandIn(as: wrappedValue) }
        }
    }

    package var wrappedValue: (any Sketch)? {
        get {
            if let standIn { return standIn.current }
            return sketch
        }
        set { self = Self(wrappedValue: newValue) }
    }
}

extension Sketch {
    /// 持ち主として比べるときの自分。代理なら、できていれば実体を返す (``OwningSketch``)。
    package var asOwner: (any Sketch)? { OwningSketch(wrappedValue: self).wrappedValue }

    /// 型の側の作る API が、インスタンスの側の本体を呼ぶための受け手 (#4417)。
    ///
    /// いま `init`・`setup()`・`draw()` などを呼んでいる実行のスケッチで、`init` の最中はその実行の代理になる。
    /// 実行の外では、どの実行にも結ばれていない代理を返す。作る API は、実行の外で作ったスケッチから呼ばれたときと同じに断る。
    package static var typeReceiver: any Sketch { activeRun(for: .frame)?.sketch ?? UnmadeSketch() }
}
