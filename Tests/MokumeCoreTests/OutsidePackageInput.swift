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

extension Sketch {
    /// 外のパッケージの作る API。**記録の再生ではポートを開かない** — 値は、入れ物の取り出しが記録から返す。
    func createOutsideUDP(opening openPort: @escaping () -> Void) -> OutsideUDP {
        let port = OutsideUDP(opening: openPort)
        if !isReplaying { port.listen() }
        attach(port)
        return port
    }
}
