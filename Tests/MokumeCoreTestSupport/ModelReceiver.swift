// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Darwin
import Foundation
import IOSurface

@testable import MokumeCore

/// 同じプロセスの中で受け手を模す ([#3920])。受信の port を作り、半精度の面を作って送り手へ繋ぐ。別のプロセスでの
/// 往復は #3922 の受け手が確かめる。
///
/// [#3920]: https://github.com/mokume-metal/mokume/issues/3920
@MainActor
final class ModelReceiver {
    let port: mach_port_t
    private(set) var surfaces: [IOSurfaceRef]
    /// 受け入れられたときの番号。
    private(set) var id: UInt32?

    init(width: Int, height: Int, count: Int, format: OSType = FrameLink.surfaceFormat) {
        var port: mach_port_t = 0
        mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &port)
        self.port = port
        surfaces = Self.makeSurfaces(width: width, height: height, count: count, format: format)
    }

    static func makeSurfaces(width: Int, height: Int, count: Int, format: OSType = FrameLink.surfaceFormat)
        -> [IOSurfaceRef]
    {
        (0..<count).compactMap { _ in
            IOSurfaceCreate(
                [
                    kIOSurfaceWidth: width, kIOSurfaceHeight: height, kIOSurfacePixelFormat: format,
                    kIOSurfaceBytesPerElement: 8,
                ] as [CFString: Any] as CFDictionary)
        }
    }

    /// 名乗る名前。`nil` なら名乗らない。
    var name: String?

    @discardableResult
    func connect(to service: mach_port_t, version: UInt32 = FrameLink.version) -> kern_return_t {
        FrameLink.connect(to: service, reply: port, surfaces: surfaces, version: version, name: name)
    }

    /// 面を作り直して繋ぎ直す (大きさの変更の後)。
    func reconnect(to service: mach_port_t, width: Int, height: Int) {
        surfaces = Self.makeSurfaces(width: width, height: height, count: surfaces.count)
        connect(to: service)
    }

    /// 届いているメッセージをすべて受ける。accepted なら番号を控える。
    func receiveAll() -> [FrameLink.Received] {
        var all: [FrameLink.Received] = []
        while let received = FrameLink.receive(on: port) {
            if received.kind == FrameLink.Kind.accepted.rawValue {
                var reader = received.payload.reader
                id = reader.uint32()
            }
            all.append(received)
        }
        return all
    }

    func release(slot: UInt32, to service: mach_port_t) {
        var payload = FrameLink.Payload()
        payload.append(id ?? 0)
        payload.append(slot)
        FrameLink.send(.release, to: service, payload: payload)
    }

    func disconnect(from service: mach_port_t) {
        var payload = FrameLink.Payload()
        payload.append(id ?? 0)
        FrameLink.send(.disconnect, to: service, payload: payload)
    }

    /// 受信の権利を壊す (受け手のプロセスが消えたのと同じ)。
    func die() {
        mach_port_mod_refs(mach_task_self_, port, MACH_PORT_RIGHT_RECEIVE, -1)
    }

    /// frame の中身。
    struct Frame: Equatable {
        var receiver: UInt32
        var slot: UInt32
        var frameCount: Int64
        var writes: Int64
        var hostTime: UInt64
    }

    static func frames(in messages: [FrameLink.Received]) -> [Frame] {
        messages.filter { $0.kind == FrameLink.Kind.frame.rawValue }.compactMap { message in
            var reader = message.payload.reader
            guard let receiver = reader.uint32(), let slot = reader.uint32(), let frameCount = reader.int64(),
                let writes = reader.int64(), let hostTime = reader.uint64()
            else { return nil }
            return Frame(receiver: receiver, slot: slot, frameCount: frameCount, writes: writes, hostTime: hostTime)
        }
    }

    static func refusals(in messages: [FrameLink.Received]) -> [UInt32] {
        messages.filter { $0.kind == FrameLink.Kind.refused.rawValue }.compactMap {
            var reader = $0.payload.reader
            return reader.uint32()
        }
    }

    /// 面の 1 画素 (半精度 4 成分)。
    static func pixel(of surface: IOSurfaceRef, x: Int, y: Int) -> [Float] {
        IOSurfaceLock(surface, .readOnly, nil)
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        let base = IOSurfaceGetBaseAddress(surface)
        let offset = y * IOSurfaceGetBytesPerRow(surface) + x * 8
        let components = base.advanced(by: offset).assumingMemoryBound(to: Float16.self)
        return (0..<4).map { Float(components[$0]) }
    }
}
