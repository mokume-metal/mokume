// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore

// 外のパッケージが書く入力ソースの形 (#3572)。**このファイルは `@testable` で読み込まない** — 使うのは、外のパッケージから
// 見える公開 API (`Inlet`・`ExternalQueue`・`SketchPart.isReplaying`・`attach(_:)`) だけである。

/// UDP で文字列を受ける入力ソースに当たるもの。実物のポートを開く手続きは、数えられる形で外から渡す。
final class OutsideUDP: Inlet {
    let input = ExternalQueue<String>(name: "outside udp", state: .unavailable)
    private(set) var messages: [String] = []
    private let openPort: () -> Void

    init(opening openPort: @escaping () -> Void) {
        self.openPort = openPort
    }

    /// 実物のポートを開く。
    func listen() {
        openPort()
        input.setState(.running)
    }

    func supply() { messages = input.take() }
    func close() { input.discardWaiting() }
    var report: SourceReport? { input.report }
}

/// 束 (`plugins`) で足す入力ソース。**`open()` の中で再生かを読み**、再生でなければ実物のポートを開く。
///
/// 再生かを読む道は 2 つある: 持ち主のスケッチの実体を持って、その ``SketchPart/isReplaying`` を読む
/// (`owner` を渡したとき) か、入力ソース自身が ``SketchPart`` を名乗って読む (`owner` が `nil` のとき)。
final class PluginDoorbell: Inlet, SketchPart {
    let input = ExternalQueue<String>(name: "plugin doorbell", state: .unavailable)
    private(set) var messages: [String] = []
    weak var owner: (any Sketch)?
    /// `open()` で読んだ値。
    private(set) var sawReplaying: Bool?
    private(set) var opened = 0

    func open() throws {
        let replaying = owner?.isReplaying ?? isReplaying
        sawReplaying = replaying
        if !replaying {
            opened += 1
            input.setState(.running)
        }
    }

    func supply() { messages = input.take() }
    func close() { input.discardWaiting() }
    var report: SourceReport? { input.report }
}

/// ``PluginDoorbell`` を足す束。
struct DoorbellPlugin: Plugin {
    let inlets: [PluginDoorbell]
    func register(into registry: PluginRegistry) {
        for inlet in inlets { registry.add(inlet: inlet) }
    }
}

extension Sketch {
    /// 外のパッケージの作る API。**記録の再生ではポートを開かない** — 値は、入れ物の取り出しが記録から返す。
    func createOutsideUDP(opening openPort: @escaping () -> Void) -> OutsideUDP {
        let port = OutsideUDP(opening: openPort)
        if !isReplaying { port.listen() }
        attach(port)
        return port
    }
}
