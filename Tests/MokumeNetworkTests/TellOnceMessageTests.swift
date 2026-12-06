// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Testing

@testable import MokumeNetwork

/// 理由ごとに 1 度だけ知らせる口 (`tellOnce`) は、知らせ済みの理由では文面を組み立てない (#4255)。
/// 送れない状態の間は `send` ごとに呼ばれるので、組み立てた文面を捨てるだけになる。
@Suite("1 度だけ知らせる口の文面")
@MainActor
struct TellOnceMessageTests {
    /// 組み立てられた回数を数える文面。
    final class Composer {
        private(set) var count = 0
        func message() -> String {
            count += 1
            return "message \(count)"
        }
    }

    @Test("受け口の状態は、知らせ済みの理由で文面を組み立てない")
    func listenerStatus() {
        let told = Told()
        let status = ListenerStatus(label: "OSC", port: 9000, retryAfter: 1, warn: told.append)
        let composer = Composer()
        status.tellOnce("reason", composer.message())
        status.tellOnce("reason", composer.message())
        status.tellOnce("other", composer.message())
        #expect(composer.count == 2)
        #expect(told.lines == ["message 1", "message 2"])
    }

    @Test("繋ぎ先の状態は、知らせ済みの理由で文面を組み立てない")
    func connectorStatus() {
        let told = Told()
        let status = ConnectorStatus(label: "TCP client", target: "127.0.0.1:7000", retryAfter: 1, warn: told.append)
        let composer = Composer()
        status.tellOnce("reason", composer.message())
        status.tellOnce("reason", composer.message())
        status.tellOnce("other", composer.message())
        #expect(composer.count == 2)
        #expect(told.lines == ["message 1", "message 2"])
    }

    @Test("OSC のポートは、知らせ済みの理由で文面を組み立てない")
    func oscPort() {
        let told = Told()
        let osc = OSCPort(
            port: nil, name: "osc", source: RecordedSource<OSCMessage>(batches: []), outbound: nil, owner: nil,
            warn: told.append)
        let composer = Composer()
        osc.tellOnce("reason", composer.message())
        osc.tellOnce("reason", composer.message())
        osc.tellOnce("other", composer.message())
        #expect(composer.count == 2)
        #expect(told.lines == ["message 1", "message 2"])
    }

    @Test("文字列のポートは、知らせ済みの理由で文面を組み立てない")
    func textPort() {
        let told = Told()
        let udp = UDPPort(
            port: nil, name: "udp", source: RecordedSource<String>(batches: []), outbound: nil, owner: nil,
            warn: told.append)
        let composer = Composer()
        udp.tellOnce("reason", composer.message())
        udp.tellOnce("reason", composer.message())
        udp.tellOnce("other", composer.message())
        #expect(composer.count == 2)
        #expect(told.lines == ["message 1", "message 2"])
    }
}
