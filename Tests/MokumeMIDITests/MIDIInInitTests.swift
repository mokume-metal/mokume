// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCore
@testable import MokumeMIDI

/// `init` で型の側から選んだ MIDI の機材 (``Sketch/midiDevices()``・``Sketch/createMIDI(_:)`` など) は、記録の再生でも
/// 同じ一覧から同じに作れる (#4417)。
///
/// 記録は偽の CoreMIDI (``FakeMIDIBackend``) で `setup()` から録る。再生は CoreMIDI に触れないので、公開の API をそのまま
/// `init` から呼ぶ。GPU を要する。
@Suite(
    "init で選んだ MIDI の機材の再生",
    .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
struct MIDIInInitTests {
    final class Keys: Sketch {
        static var settings: SketchSettings { .size(8, 8) }
        let listed: [String]
        let midi: MIDIPort?
        let out: MIDIOutput?
        private(set) var heard: [Int: [MIDIMessage]] = [:]

        init() {
            let inputs = Self.midiDevices()
            let outputs = Self.midiOutputs()
            listed = (inputs + outputs).map(\.name)
            midi = inputs.first.map { Self.createMIDI($0) }
            out = outputs.first.map { Self.createMIDIOutput($0) }
        }

        func draw() {
            background(0, 0, 0)
            guard let midi else { return }
            if !midi.messages.isEmpty { heard[frameCount] = midi.messages }
        }
    }

    @Test("setup() で録った一覧とメッセージが、init で作った入力へ同じフレームに届く")
    func recordedDevicesAreChosenInInit() throws {
        let url = try TestScratch.directory("mokume-midi-in-init").appendingPathComponent("take.json")
        let backend = FakeMIDIBackend()
        backend.current = [FakeMIDIBackend.source(1, "Pad")]
        backend.currentDestinations = [FakeMIDIBackend.source(2, "Synth", endpoint: 2)]
        let hub = MIDIHub(backend: backend)
        var port: MIDIPort?
        MIDISketch.onSetup = { sketch in
            let inputs = sketch.midiDevices(from: hub)
            let outputs = sketch.midiOutputs(from: hub)
            port = inputs.first.map { sketch.createMIDI($0, hub: hub, calledAs: "createMIDI(_:)") }
            _ = outputs.first.map { sketch.createMIDIOutput($0, hub: hub, calledAs: "createMIDIOutput(_:)") }
        }
        defer { MIDISketch.onSetup = { _ in } }
        let recorder = try SketchRuntime(
            sketch: MIDISketch(), gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), persistsParams: false)
        try #require(recorder.startRecording(try #require(ReplayRequest(destination: url.path, generation: false))))
        for frame in 1...4 {
            if frame == 3 { port?.inbox.receive(.noteOn(channel: 1, note: 64, velocity: 90)) }
            try recorder.advance()
        }
        recorder.closePlugins()

        let written = try ReplayRecord.read(from: url)
        let player = ReplayPlayer(record: written, source: url.path, reportURL: nil)
        let runtime = try SketchRuntime(
            sketchType: Keys.self, making: { Keys() }, gpu: RenderDevice(),
            clock: .frameIndex(frameRate: written.frameRate), now: { 0 }, persistsParams: false, opensFacets: false,
            handover: player.clockStart, replaying: player)
        var advances = 0
        while !player.isFinished, advances < written.steps.count * 2 + 10 {
            player.beginAdvance(at: Double(advances))
            try runtime.advance()
            advances += 1
        }
        try #require(player.isFinished)
        let report = try #require(runtime.finishReplaying())
        let keys = try #require(runtime.sketch as? Keys)
        runtime.closePlugins()
        #expect(keys.listed == ["Pad", "Synth"])
        #expect(keys.out != nil)
        #expect(keys.heard == [3: [.noteOn(channel: 1, note: 64, velocity: 90)]])
        #expect(report.matched && report.unreproducible.isEmpty, "\(String(describing: report.firstMismatch))")
    }
}
