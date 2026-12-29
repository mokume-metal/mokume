// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import Synchronization
import Testing

@testable import MokumeCore
@testable import MokumeNetwork

/// 受け口が一度受けた相手のポートへ、同じプロセスから送る・繋ぐ。GPU は要らない。通信は 127.0.0.1 だけで行う。
///
/// Network.framework は、受けた相手のポートへ向かう `NWConnection` に、受け口の番号を局所の番号として使い回す。
/// その番号は受け口が使っている (UDP) か TIME_WAIT に残っている (TCP) ので、`EADDRINUSE` で塞がり、作り直しても
/// 抜けない。``PortListener`` が、受け口の側だけ `preferNoProxies` を真にして避ける (#4365)。
@Suite("受け口が受けた相手のポートへ、送る・繋ぐ", .serialized)
struct PeerPortTests {
    /// 送りも受けも 1 つの番号でする相手 (素の socket)。
    private nonisolated final class Peer: Sendable {
        let descriptor: Int32

        init(stream: Bool) throws {
            descriptor = socket(AF_INET, stream ? SOCK_STREAM : SOCK_DGRAM, 0)
            guard descriptor >= 0 else { throw PortHolder.Failure(call: "socket", code: errno) }
        }

        /// 127.0.0.1 の `port` へ繋ぐ (TCP)。
        func connect(to port: Int) throws {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(UInt16(port).bigEndian)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard result == 0 else { throw PortHolder.Failure(call: "connect", code: errno) }
        }

        /// 自分の番号。
        var port: Int {
            var address = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
            }
            return Int(UInt16(bigEndian: address.sin_port))
        }

        /// 届いていれば 1 通読む。待たない。
        func read() -> String? {
            var buffer = [UInt8](repeating: 0, count: 64)
            let count = recv(descriptor, &buffer, buffer.count, MSG_DONTWAIT)
            return count > 0 ? String(decoding: buffer.prefix(count), as: UTF8.self) : nil
        }

        func release() { close(descriptor) }
    }

    @Test("UDP: 受けるポートを開いたまま、受けた相手の送信元のポートへ送ると届く")
    func datagramsReachThePortTheySendFrom() async throws {
        let told = Told()
        let received = Mutex(0)
        let bound = Mutex<Int?>(nil)
        let listener = DatagramListener(
            port: 0, host: "127.0.0.1", retryAfter: 0.05,
            received: { _, _ in received.withLock { $0 += 1 } },
            changed: { if case .ready(let port) = $0 { bound.withLock { $0 = port } } })
        listener.start()
        defer { listener.stop() }
        try await requireWait("受け口が ready にならなかった") { bound.withLock { $0 } != nil }

        // connect で相手を受け口に絞ると、別の番号から来る返事を読めない。絞らずに送る
        let peer = try Peer(stream: false)
        defer { peer.release() }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(try #require(bound.withLock { $0 })).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let sent = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(peer.descriptor, "a", 1, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(sent == 1)
        try await requireWait("受け口が 1 通を読まなかった") { received.withLock { $0 } == 1 }

        let sender = DatagramSender(host: "127.0.0.1", port: peer.port, warn: told.append)
        defer { sender.stop() }
        sender.send(Array("b".utf8))
        var reply: String?
        try await requireWait(
            "受けた相手のポートへ送ったものが届かなかった", detail: { "知らせ: \(told.lines)・跡: \(sender.sendTrace)" }
        ) {
            reply = reply ?? peer.read()
            return reply != nil
        }
        #expect(reply == "b")
        #expect(told.lines.isEmpty)
    }

    @Test("TCP・WebSocket: 先に閉じた受け口の相手が使っていたポートで受け口を開くと、繋がる", arguments: [StreamListener.Kind.tcp, .webSocket])
    func clientsReachAPortAnEarlierPeerUsed(kind: StreamListener.Kind) async throws {
        let told = Told()
        // 受け口が先に閉じる。閉じた側 (受け口の番号) に TIME_WAIT が残る
        let first = StreamSource(kind: .tcp, port: 0, host: "127.0.0.1", retryAfter: 0.05, warn: told.append)
        let earlier = TCPServer(port: 0, name: "tcp :0", source: first, clients: first, owner: nil, warn: told.append)
        try earlier.open()
        let peer = try Peer(stream: true)
        try peer.connect(to: try await boundPort(of: earlier, source: first, told: told))
        let port = peer.port
        try await requireCounted(earlier, count: 1, told: told, what: "前の受け口が相手を数えなかった", others: { "" })
        earlier.close()
        // 受け口が閉じたことが届いてから、相手も閉じて番号を空ける
        try await requireWait("前の受け口が閉じたことが、相手に届かなかった") {
            var byte: UInt8 = 0
            return recv(peer.descriptor, &byte, 1, MSG_DONTWAIT) == 0
        }
        // 相手の番号を手放してから、その番号で開く。狙うのが「相手が使っていた番号」そのものなので、握ったままに
        // できない。間に何も挟まず、別の検査に番号を取られる隙間を狭くする
        peer.release()

        let source = StreamSource(kind: kind, port: port, host: "127.0.0.1", retryAfter: 0.05, warn: told.append)
        let server = TCPServer(
            port: port, name: "\(kind.label) :\(port)", source: source, clients: source, owner: nil, warn: told.append)
        try server.open()
        defer { server.close() }
        #expect(try await boundPort(of: server, source: source, told: told) == port)

        let target = kind == .tcp ? "127.0.0.1:\(port)" : "ws://127.0.0.1:\(port)"
        let outgoing = ClientSource(
            kind: kind,
            endpoint: kind == .tcp
                ? .hostPort(host: "127.0.0.1", port: .init(rawValue: UInt16(port))!)
                : .url(try #require(URL(string: target))),
            target: target, retryAfter: 0.05, warn: told.append)
        let client = TCPClient(
            target: target, name: target, source: outgoing, clients: outgoing, owner: nil, warn: told.append)
        try client.open()
        defer { client.close() }
        try await requireState(.running, what: "繋ぎ", told: told, tracing: outgoing) { client.state }
        // 知らせが空であることは求めない。相手が閉じた直後は番号の解放が終わっておらず、受け口が 1 度だけ
        // 使用中と名乗って開き直すことがある
        #expect(told.count(containing: "the address is in use") == 0, "知らせ: \(told.lines)")
    }
}
