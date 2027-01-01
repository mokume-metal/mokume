// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore

// 通信とシリアルを、型の側からも作れるようにする (#4417・ADR-0051 決定 2)。**説明文の正本はインスタンスの側。**
extension Sketch {
    /// TCP で繋いでくる相手を待つポートを開く (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createTCPServer(_:)`` と同じ。
    public static func createTCPServer(_ port: Int) throws(NetworkFailure) -> TCPServer {
        try typeReceiver.createTCPServer(port)
    }

    /// 記録した文字列の列を、TCP のポートの代わりに流す (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createTCPServer(messages:)`` と同じ。
    public static func createTCPServer(messages: [[String]]) -> TCPServer {
        typeReceiver.createTCPServer(messages: messages)
    }

    /// WebSocket で繋いでくる相手を待つポートを開く (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createWebSocketServer(_:)`` と同じ。
    public static func createWebSocketServer(_ port: Int) throws(NetworkFailure) -> WebSocketServer {
        try typeReceiver.createWebSocketServer(port)
    }

    /// 記録した文字列の列を、WebSocket のポートの代わりに流す (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createWebSocketServer(messages:)`` と同じ。
    public static func createWebSocketServer(messages: [[String]]) -> WebSocketServer {
        typeReceiver.createWebSocketServer(messages: messages)
    }

    /// TCP のサーバへ繋ぐ (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createTCPClient(_:_:)`` と同じ。
    public static func createTCPClient(_ host: String, _ port: Int) throws(NetworkFailure) -> TCPClient {
        try typeReceiver.createTCPClient(host, port)
    }

    /// 記録した文字列の列を、TCP の接続の代わりに流す (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createTCPClient(messages:)`` と同じ。
    public static func createTCPClient(messages: [[String]]) -> TCPClient {
        typeReceiver.createTCPClient(messages: messages)
    }

    /// WebSocket のサーバへ繋ぐ (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createWebSocketClient(_:)`` と同じ。
    public static func createWebSocketClient(_ url: String) throws(NetworkFailure) -> WebSocketClient {
        try typeReceiver.createWebSocketClient(url)
    }

    /// 記録した文字列の列を、WebSocket の接続の代わりに流す (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createWebSocketClient(messages:)`` と同じ。
    public static func createWebSocketClient(messages: [[String]]) -> WebSocketClient {
        typeReceiver.createWebSocketClient(messages: messages)
    }

    /// UDP のポートを開く (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createUDP(listen:send:)`` と同じ。
    public static func createUDP(
        listen port: Int, send destination: (host: String, port: Int)? = nil
    ) throws(NetworkFailure) -> UDPPort {
        try typeReceiver.createUDP(listen: port, send: destination)
    }

    /// 記録した文字列の列を、UDP のポートの代わりに流す (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createUDP(messages:)`` と同じ。
    public static func createUDP(messages: [[String]]) -> UDPPort {
        typeReceiver.createUDP(messages: messages)
    }

    /// OSC を受けるポートを開く (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createOSC(listen:send:)`` と同じ。
    public static func createOSC(
        listen port: Int, send destination: (host: String, port: Int)? = nil
    ) throws(OSCFailure) -> OSCPort {
        try typeReceiver.createOSC(listen: port, send: destination)
    }

    /// OSC を送るだけの口を作る (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createOSC(send:)`` と同じ。
    public static func createOSC(send destination: (host: String, port: Int)) throws(OSCFailure) -> OSCPort {
        try typeReceiver.createOSC(send: destination)
    }

    /// 記録したメッセージの列を、OSC のポートの代わりに流す (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createOSC(messages:)`` と同じ。
    public static func createOSC(messages: [[OSCMessage]]) -> OSCPort {
        typeReceiver.createOSC(messages: messages)
    }

    /// 接続されているシリアルポートの一覧 (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``serialPorts()`` と同じ。
    public static func serialPorts() -> [SerialPort] {
        typeReceiver.serialPorts()
    }

    /// シリアルポートを開く (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値・エラーは、インスタンスの ``createSerial(_:baudRate:)`` と同じ。
    public static func createSerial(_ port: SerialPort, baudRate: Int) throws(SerialFailure) -> Serial {
        try typeReceiver.createSerial(port, baudRate: baudRate)
    }

    /// 記録した行の列を、シリアルポートの代わりに流す (型から呼ぶ形。``Sketch/init()`` を参照)。引数・返す値は、インスタンスの ``createSerial(lines:)`` と同じ。
    public static func createSerial(lines: [[String]]) -> Serial {
        typeReceiver.createSerial(lines: lines)
    }
}
