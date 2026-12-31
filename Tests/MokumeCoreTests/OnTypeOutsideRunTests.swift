// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeDiagnostics
import MokumeTestSupport
import Testing

@testable import MokumeCore

/// 型の側の API (`Self.loadImage(_:)`・`Self.width` など) は、走っている実行の外から呼んでも、インスタンスの側と同じ約束を
/// 守る ([#4292]・ADR-0051 決定 2)。
///
/// 1 つずつ期待を書かず、同じ所から呼んだインスタンスの側と、投げるエラーの型と全文・警告の全文を比べる。面を作らずに
/// 投げることを見るので、GPU は要らない。走っている実行の中は `InitInRunTests` が見る。
///
/// [#4292]: https://github.com/mokume-metal/mokume/issues/4292
@MainActor
@Suite("走っている実行の外から呼んだ、型の側の API")
struct OnTypeOutsideRunTests {
    struct Part: SketchPart {}

    final class Plain: Sketch {
        init() {}
        func draw() {}
    }

    /// 設定の中で幅を読む書き間違い。
    final class ReadsWidthInSettings: Sketch {
        static var settings: SketchSettings { SketchSettings(width: width > 0 ? 640 : 320, height: 200) }
        init() {}
        func draw() {}
    }

    /// 実行の外で作られても、`init` で資源を読もうとするスケッチ。
    final class Loads: Sketch {
        let picture: Image
        init() throws { picture = try Self.loadImage("ship.png") }
        func draw() {}
    }

    /// 1 つの API の、2 つの側の呼び方。
    struct Call {
        let name: String
        let instance: (any SketchPart) throws -> Void
        let type: (any SketchPart.Type) throws -> Void
    }

    static let fragment = "return float4(1);"

    /// 投げる API の全部。`file` は、読めるファイルの場所を拡張子ごとに返す。
    static func calls(_ file: (String) -> String) -> [Call] {
        let svg = file("svg")
        let text = file("txt")
        let json = file("json")
        let array = file("array.json")
        let xml = file("xml")
        return [
            Call(name: "loadImage(_:)", instance: { _ = try $0.loadImage("a.png") }, type: { _ = try $0.loadImage("a.png") }),
            Call(
                name: "loadImage(_:extension:)", instance: { _ = try $0.loadImage("a", extension: "png") },
                type: { _ = try $0.loadImage("a", extension: "png") }),
            Call(name: "createImage(_:_:)", instance: { _ = try $0.createImage(4, 4) }, type: { _ = try $0.createImage(4, 4) }),
            Call(
                name: "createGraphics(_:_:)", instance: { _ = try $0.createGraphics(8, 8) },
                type: { _ = try $0.createGraphics(8, 8) }),
            Call(name: "loadShape(_:)", instance: { _ = try $0.loadShape(svg) }, type: { _ = try $0.loadShape(svg) }),
            Call(
                name: "loadModel(_:normalize:)", instance: { _ = try $0.loadModel("a.obj") },
                type: { _ = try $0.loadModel("a.obj") }),
            Call(name: "loadFont(_:)", instance: { _ = try $0.loadFont("a.ttf") }, type: { _ = try $0.loadFont("a.ttf") }),
            Call(
                name: "createShader(_:name:values:surfaces:numbers:)", instance: { _ = try $0.createShader(fragment) },
                type: { _ = try $0.createShader(fragment) }),
            Call(
                name: "loadShader(_:values:surfaces:numbers:)", instance: { _ = try $0.loadShader("a.metal") },
                type: { _ = try $0.loadShader("a.metal") }),
            Call(
                name: "makeEffect(_:name:values:)", instance: { _ = try $0.makeEffect(fragment) },
                type: { _ = try $0.makeEffect(fragment) }),
            Call(
                name: "loadEffect(_:values:)", instance: { _ = try $0.loadEffect("a.metal") },
                type: { _ = try $0.loadEffect("a.metal") }),
            Call(
                name: "makeNumbers(count:)", instance: { _ = try $0.makeNumbers(count: 4) },
                type: { _ = try $0.makeNumbers(count: 4) }),
            Call(
                name: "makeComputation(_:name:values:)", instance: { _ = try $0.makeComputation(fragment) },
                type: { _ = try $0.makeComputation(fragment) }),
            Call(
                name: "loadComputation(_:values:)", instance: { _ = try $0.loadComputation("a.metal") },
                type: { _ = try $0.loadComputation("a.metal") }),
            Call(
                name: "makeParticles(count:)", instance: { _ = try $0.makeParticles(count: 4) },
                type: { _ = try $0.makeParticles(count: 4) }),
            Call(name: "loadStrings(_:)", instance: { _ = try $0.loadStrings(text) }, type: { _ = try $0.loadStrings(text) }),
            Call(name: "loadBytes(_:)", instance: { _ = try $0.loadBytes(text) }, type: { _ = try $0.loadBytes(text) }),
            Call(name: "loadTable(_:header:)", instance: { _ = try $0.loadTable(text) }, type: { _ = try $0.loadTable(text) }),
            Call(
                name: "loadJSONObject(_:)", instance: { _ = try $0.loadJSONObject(json) },
                type: { _ = try $0.loadJSONObject(json) }),
            Call(
                name: "loadJSONArray(_:)", instance: { _ = try $0.loadJSONArray(array) },
                type: { _ = try $0.loadJSONArray(array) }),
            Call(name: "loadXML(_:)", instance: { _ = try $0.loadXML(xml) }, type: { _ = try $0.loadXML(xml) }),
        ]
    }

    /// 呼んで残ったもの。投げたエラーの型と全文、出た警告の全文。
    struct Outcome: Equatable {
        var failure: String?
        var warnings: [String]
    }

    private func outcome(_ body: () throws -> Void) -> Outcome {
        let log = OutsideRun()
        var failure: String?
        Diagnostics.$digest.withValue(WarningDigest()) {
            OutsideRun.$current.withValue(log) {
                do { try body() } catch { failure = "\(type(of: error)): \(error)" }
            }
        }
        return Outcome(failure: failure, warnings: log.messages)
    }

    private func files() throws -> (directory: URL, file: (String) -> String) {
        let directory = TestScratch.path("mokume-on-type", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let contents = [
            "svg": #"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><circle cx="5" cy="5" r="4"/></svg>"#,
            "txt": "a,b\n1,2\n", "json": #"{"a": 1}"#, "array.json": "[1, 2]", "xml": "<a><b/></a>",
        ]
        for (kind, text) in contents {
            try Data(text.utf8).write(to: directory.appendingPathComponent("file.\(kind)"))
        }
        return (directory, { directory.appendingPathComponent("file.\($0)").path })
    }

    @Test("外から呼ぶと、インスタンスの側と同じエラーを投げ、同じ警告を 1 度だけ出す (スケッチの型・部品の型)")
    func theTypeSideFailsLikeTheInstanceSide() throws {
        let (directory, file) = try files()
        defer { try? FileManager.default.removeItem(at: directory) }
        let receivers: [(any SketchPart, any SketchPart.Type)] = [(Plain(), Plain.self), (Part(), Part.self)]
        var notRunning = 0
        for call in Self.calls(file) {
            for (value, type) in receivers {
                let expected = outcome { try call.instance(value) }
                let actual = outcome {
                    try call.type(type)
                }
                #expect(actual == expected, "\(type).\(call.name): \(actual) / インスタンスの側: \(expected)")
                // 2 度呼んでも、警告は増えない
                let twice = outcome {
                    try? call.type(type)
                    try call.type(type)
                }
                #expect(twice == expected, "\(type).\(call.name) を 2 度: \(twice)")
                if expected.warnings.contains(where: { $0.hasPrefix(call.name) }) { notRunning += 1 }
            }
        }
        // 比べる相手が空振りしていないこと: キャンバスから作る 15 個は、API の名前を名乗って断る (データを読む 6 個は、
        // キャンバスが要らないので外でも読める)。書体を読む API だけは、その前にファイルを探して断る
        #expect(notRunning >= 14 * 2, "走っていないと断った組が少なすぎる: \(notRunning)")
    }

    @Test("外から width・height を読むと、0 を返して 1 度だけ警告する (スケッチの型・部品の型)")
    func sizesOutsideTheRunAreZero() {
        for type in [Plain.self, Part.self] as [any SketchPart.Type] {
            let log = OutsideRun()
            OutsideRun.$current.withValue(log) {
                #expect(type.width == 0)
                #expect(type.width == 0)
                #expect(type.height == 0)
            }
            #expect(log.messages.count == 2, "\(type): \(log.messages)")
            #expect(log.messageForRead(of: "width")?.contains("0 was returned instead") == true)
            #expect(log.messageForRead(of: "height")?.contains("0 was returned instead") == true)
        }
    }

    @Test("static var settings の中で width と書くと、落ちずに 0 を読み、1 度だけ警告する")
    func theWidthInSettingsIsZero() {
        let log = OutsideRun()
        OutsideRun.$current.withValue(log) {
            #expect(ReadsWidthInSettings.settings.width == 320)
        }
        #expect(log.messageForRead(of: "width") != nil, "\(log.messages)")
    }

    @Test("実行の外で作った実体の init の Self.loadImage は、notRunning を投げる")
    func anInstanceMadeOutsideTheRunThrows() {
        OutsideRun.$current.withValue(OutsideRun()) {
            #expect(throws: ImageFailure.notRunning(call: "loadImage(_:)")) { try Loads() }
        }
    }

    @Test("Task.detached の中から呼んでも、落ちずに notRunning を投げ、width は 0 になる")
    func aDetachedTaskThrows() async {
        let (failure, width) = await Task.detached { await Self.fromDetachedTask() }.value
        #expect(failure == .notRunning(call: "createImage(_:_:)"))
        #expect(width == 0)
    }

    private static func fromDetachedTask() async -> (ImageFailure?, Float) {
        do {
            _ = try Plain.createImage(4, 4)
            return (nil, Plain.width)
        } catch {
            return (error, Plain.width)
        }
    }
}
