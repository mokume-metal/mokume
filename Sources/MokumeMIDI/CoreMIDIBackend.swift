// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CoreMIDI
import Foundation
import MokumeCore
import MokumeDiagnostics
import Synchronization

/// 実機の CoreMIDI。**CoreMIDI に触れるのはこの型だけ**である (継ぎ目 ``MIDIBackend`` の本物)。
///
/// UMP の口 (`MIDIInputPortCreateWithProtocol`・MIDI 1.0 の写像) で受け、UMP の口 (`MIDISendEventList`) で
/// 送る。古い口 (`MIDIInputPortCreate`・`MIDISend`) は使わない。許可は要らない。
///
/// 受け取りの口 (入力ポートのブロック) は CoreMIDI が呼ぶスレッドで走るので、**`@Sendable` にして
/// main actor へ隔離しない** (動的な隔離の検査で落ちない・[ADR-0042] 決定 7)。機材ごとの受け取り先は、
/// 接続のたびに振る番号 (`refCon`) で引く。
///
/// [ADR-0042]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0042-camera-and-audio-standard.md
final class CoreMIDIBackend: MIDIBackend {
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var outputPort = MIDIPortRef()
    private var ready = false
    private var outputReady = false
    /// 送れなかったと言った出力。
    private var warnedOutputs: Set<Int32> = []
    /// 接続の番号から受け取り先を引く表。受け取りの口 (任意のスレッド) が読む。
    private let handlers = HandlerTable()
    /// 接続している端点ごとの接続の番号。
    private var tags: [Int32: Int] = [:]
    private var nextTag = 1
    /// 繋げなかったと言った機材。
    private var warned: Set<Int32> = []

    func start(changed: @escaping @Sendable () -> Void) {
        let made = MIDIClientCreateWithBlock("mokume" as CFString, &client) { @Sendable _ in
            // 追加・削除・変更のどれでも、一覧を引き直せば足りる (差は係が取る)
            changed()
        }
        guard made == noErr else {
            Diagnostics.warn("midi: could not start CoreMIDI (error \(made)); no MIDI devices will be listed")
            return
        }
        let table = handlers
        let created = MIDIInputPortCreateWithProtocol(client, "mokume input" as CFString, ._1_0, &port) {
            @Sendable list, refCon in
            let tag = Int(bitPattern: refCon)
            guard let handler = table.handler(for: tag) else { return }
            for packet in list.unsafeSequence() {
                let stamp = packet.pointee.timeStamp
                handler(Self.words(of: packet), stamp == 0 ? mach_absolute_time() : stamp)
            }
        }
        guard created == noErr else {
            Diagnostics.warn("midi: could not open an input port (error \(created)); no MIDI will be received")
            return
        }
        ready = true
        let output = MIDIOutputPortCreate(client, "mokume output" as CFString, &outputPort)
        guard output == noErr else {
            Diagnostics.warn("midi: could not open an output port (error \(output)); no MIDI will be sent")
            return
        }
        outputReady = true
    }

    /// パケットの語の並び。写さずにパケットの中を指すので、パケットが有効な間だけ使う。
    nonisolated static func words(of packet: UnsafePointer<MIDIEventPacket>) -> UnsafeBufferPointer<UInt32> {
        let start = UnsafeRawPointer(packet).advanced(by: wordsOffset).assumingMemoryBound(to: UInt32.self)
        return UnsafeBufferPointer(start: start, count: Int(packet.pointee.wordCount))
    }

    /// `MIDIEventPacket` の語の並びの位置。時刻 (8 バイト) と語の数 (4 バイト) の後に続く (詰めて並ぶ C の構造体)。
    private nonisolated static let wordsOffset = 12

    func sources() -> [MIDISourceInfo] {
        guard ready else { return [] }
        return (0..<MIDIGetNumberOfSources()).compactMap { Self.info(MIDIGetSource($0), fallback: "MIDI source") }
    }

    func destinations() -> [MIDISourceInfo] {
        guard outputReady else { return [] }
        return (0..<MIDIGetNumberOfDestinations()).compactMap {
            Self.info(MIDIGetDestination($0), fallback: "MIDI destination")
        }
    }

    func send(_ events: [MIDIScheduledWord], to destination: MIDISourceInfo) -> Bool {
        guard outputReady else { return false }
        var status = noErr
        for event in events where status == noErr {
            // 1 つのリストに 1 語ずつ入れる。時刻の違う語を 1 つのパケットにまとめない
            var list = MIDIEventList()
            let packet = MIDIEventListInit(&list, ._1_0)
            var word = event.word
            // 1 語は空のリストに必ず収まる
            _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, event.time, 1, &word)
            status = MIDISendEventList(outputPort, destination.endpoint, &list)
        }
        guard status == noErr else {
            // 抜かれた端点へ送ると失敗する。同じ機材のことは、送れるまで 1 度だけ言う
            if warnedOutputs.insert(destination.uniqueID).inserted {
                Diagnostics.warn("midi: could not send to \"\(destination.name)\" (error \(status))")
            }
            return false
        }
        warnedOutputs.remove(destination.uniqueID)
        return true
    }

    func flush(_ destination: MIDISourceInfo) {
        guard outputReady else { return }
        MIDIFlushOutput(destination.endpoint)
    }

    /// 端点 1 つの一覧に載せる情報。外されている・読めない端点は `nil`。
    private static func info(_ endpoint: MIDIEndpointRef, fallback: String) -> MIDISourceInfo? {
        guard endpoint != 0 else { return nil }
        // 外されている機材 (挿していないが設定には残っているもの) は使えない。読めなければ、外されていないものとして扱う
        var offline: Int32 = 0
        if MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyOffline, &offline) != noErr { offline = 0 }
        guard offline == 0 else { return nil }
        // 一意な番号が読めない端点を 0 に潰すと、複数の機材が 1 台にまとまる。端点そのものの番号で代える
        // (挿し直すと変わるので、挿し直しは別の機材に見えるが、まとまるよりよい)
        var uniqueID: Int32 = 0
        if MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueID) != noErr {
            uniqueID = Int32(bitPattern: endpoint)
        }
        var name: Unmanaged<CFString>?
        let display: String? =
            MIDIObjectGetStringProperty(endpoint, kMIDIPropertyDisplayName, &name) == noErr
            ? name?.takeRetainedValue() as String? : nil
        return MIDISourceInfo(
            uniqueID: uniqueID, name: display.flatMap { $0.isEmpty ? nil : $0 } ?? fallback,
            endpoint: endpoint)
    }

    func connect(_ source: MIDISourceInfo, handler: @escaping MIDIWordHandler) -> Bool {
        guard ready else { return false }
        let tag = nextTag
        nextTag += 1
        handlers.set(handler, for: tag)
        let status = MIDIPortConnectSource(port, source.endpoint, UnsafeMutableRawPointer(bitPattern: tag))
        guard status == noErr else {
            handlers.set(nil, for: tag)
            // 引き直すたびに繋ぎ直すので、同じ機材のことは 1 度だけ言う
            if warned.insert(source.uniqueID).inserted {
                Diagnostics.warn("midi: could not connect \"\(source.name)\" (error \(status)); it will be tried again")
            }
            return false
        }
        tags[source.uniqueID] = tag
        warned.remove(source.uniqueID)
        return true
    }

    func disconnect(_ source: MIDISourceInfo) {
        guard ready, let tag = tags.removeValue(forKey: source.uniqueID) else { return }
        // 抜かれた端点は既に無いことが多い。失敗しても、受け取り先を外せば届かない
        MIDIPortDisconnectSource(port, source.endpoint)
        handlers.set(nil, for: tag)
    }
}

/// 接続の番号から受け取り先を引く表。CoreMIDI の受け取りの口 (任意のスレッド) が読み、主の側が書く。
private nonisolated final class HandlerTable: Sendable {
    private let table = Mutex<[Int: MIDIWordHandler]>([:])

    func handler(for tag: Int) -> MIDIWordHandler? { table.withLock { $0[tag] } }

    func set(_ handler: MIDIWordHandler?, for tag: Int) { table.withLock { $0[tag] = handler } }
}
