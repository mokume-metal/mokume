// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCore
@testable import MokumeMac

/// プレビューの watch の欄 (#3567) の文言と、出すボタン。
///
/// 見張りの側 (要求への答え・押し込む状態) は `MokumeCLITests` の `WatchPreviewControlsTests` が見る。
@Suite("watch の欄は、いまの状態で意味を持つボタンと、試聴中の役を書く")
struct WatchControlsTextTests {
    @Test("試聴に入っていなければ入るだけ、入っていれば送る・出る。作り直す・起こし直すはいつも出る")
    func theButtonsFollowTheStatus() {
        #expect(WatchControlsText.auditionActions(for: .notAuditioning) == [.audition])
        for answerer in [WatchRole.production, .audition, nil] {
            #expect(WatchControlsText.auditionActions(for: .auditioning(facetsAnsweredBy: answerer)) == [.send, .leave])
        }
        #expect(WatchControlsText.buildActions == [.rebuild, .restart])
        // 5 つの動作のどれも、どこかの状態で押せる
        let shown = Set(
            WatchControlsText.auditionActions(for: .notAuditioning)
                + WatchControlsText.auditionActions(for: .auditioning(facetsAnsweredBy: .production))
                + WatchControlsText.buildActions)
        #expect(shown == Set(WatchAction.allCases))
    }

    @Test("試聴中は、試聴中であることと、区画に応えている役を書く。入っていなければ書かない")
    func theStatusLineNamesWhoAnswers() throws {
        #expect(WatchControlsText.status(.notAuditioning) == nil)
        #expect(WatchControlsText.titleSuffix(.notAuditioning) == nil)
        let production = try #require(WatchControlsText.status(.auditioning(facetsAnsweredBy: .production)))
        let audition = try #require(WatchControlsText.status(.auditioning(facetsAnsweredBy: .audition)))
        let nobody = try #require(WatchControlsText.status(.auditioning(facetsAnsweredBy: nil)))
        for line in [production, audition, nobody] {
            #expect(line.hasPrefix("Auditioning"), "\(line)")
            #expect(line.lowercased().contains("observation, input and knobs"), "\(line)")
        }
        #expect(production.contains("answered by the work's version"))
        #expect(audition.contains("answered by the version under audition"))
        #expect(nobody.contains("nothing is running"))
        #expect(WatchControlsText.titleSuffix(.auditioning(facetsAnsweredBy: .audition)) == "Auditioning")
    }

    @Test("ボタンには名前と説明があり、5 つで重ならない")
    func everyButtonHasAFace() {
        let labels = WatchAction.allCases.map(WatchControlsText.label)
        #expect(Set(labels).count == WatchAction.allCases.count)
        // 説明は名前から始まる — ポインタを重ねた人が、どのボタンの説明かを読み違えない
        for action in WatchAction.allCases {
            let help = WatchControlsText.help(action)
            #expect(help.hasPrefix(WatchControlsText.label(action) + ":"), "\(help)")
        }
    }

    @Test("置く要求は、見張りが読む形 ({id, action}) で、押すたびに識別子が変わる")
    func thePlacerWritesTheRequestShape() throws {
        let facet = try TestScratch.directory("mokume-watch-facet")
        defer { try? FileManager.default.removeItem(at: facet) }
        let placer = WatchRequestPlacer(facet: facet)
        let first = try #require(placer.place(.send))
        let request = try readRequest(in: facet)
        #expect(request == ["id": first, "action": "send"])
        let second = try #require(placer.place(.send))
        #expect(first != second)
        #expect(try readRequest(in: facet)["id"] == second)
    }
}

/// 区画 `watch` に置かれた要求を読む。
private func readRequest(in facet: URL) throws -> [String: String] {
    let data = try Data(contentsOf: WorkDirectory.requestURL(under: facet))
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
}

/// プレビューの列に watch の欄が出て、作品のウィンドウと `run` の面には出ない (ADR-0032 決定 6)。
@Suite(
    "watch の欄はプレビューの列にだけ出る",
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
@MainActor
struct WatchControlsPreviewTests {
    /// 区画を作って渡す。後片付けまで面倒を見る。
    private func withFacets<T>(_ body: (_ viewport: URL, _ params: URL, _ watch: URL) throws -> T) throws -> T {
        let directory = try TestScratch.directory("mokume-viewport")
        defer { try? FileManager.default.removeItem(at: directory) }
        let params = directory.appendingPathComponent("params", isDirectory: true)
        let watch = directory.appendingPathComponent("watch", isDirectory: true)
        try FileManager.default.createDirectory(at: params, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: watch, withIntermediateDirectories: true)
        return try body(directory, params, watch)
    }

    @Test("区画 `watch` を渡したプレビューは、つまみの宣言が無くても欄を出し、押すと要求を置く")
    func thePreviewPlacesRequests() throws {
        try withFacets { viewport, params, watch in
            let preview = try SharedFramePreview(
                gpu: try RenderDevice(), facet: viewport, params: params, watch: watch, title: "欄")
            preview.open()
            defer { preview.close() }
            #expect(preview.knobCount == 0)
            #expect(preview.watchControlsStatus == .notAuditioning)

            preview.pressWatch(.audition)
            let request = try readRequest(in: watch)
            #expect(request["action"] == "audition")
            #expect(request["id"]?.hasPrefix(WatchRequestPlacer.prefix) == true)
        }
    }

    @Test("押し込んだ状態を欄と題に出し、状態の行のぶん面が伸びる。出れば元に戻す")
    func thePreviewShowsTheStatus() throws {
        try withFacets { viewport, params, watch in
            let preview = try SharedFramePreview(
                gpu: try RenderDevice(), facet: viewport, params: params, watch: watch, title: "Bricks — Preview")
            preview.open()
            defer { preview.close() }
            let before = try #require(preview.panelHeight)

            preview.showWatch(.auditioning(facetsAnsweredBy: .production))
            #expect(preview.watchControlsStatus == .auditioning(facetsAnsweredBy: .production))
            #expect(preview.stage.window?.title == "Bricks — Preview — Auditioning")
            let during = try #require(preview.panelHeight)
            #expect(during > before, "状態の行が出ても面の枠が伸びない (\(before) → \(during))")

            // 渡している相手も同じ題に並ぶ
            preview.showReceivers(["mapper"])
            #expect(preview.stage.window?.title == "Bricks — Preview — Auditioning — Frames to mapper")

            preview.showWatch(.notAuditioning)
            preview.showReceivers([])
            #expect(preview.watchControlsStatus == .notAuditioning)
            #expect(preview.stage.window?.title == "Bricks — Preview")
            #expect(preview.panelHeight == before)
        }
    }

    @Test("区画 `watch` を渡さなければ欄は出ず、押しても何も置かない")
    func withoutTheFacetThereAreNoControls() throws {
        try withFacets { viewport, params, watch in
            let preview = try SharedFramePreview(
                gpu: try RenderDevice(), facet: viewport, params: params, title: "欄なし")
            preview.open()
            defer { preview.close() }
            #expect(preview.hasPanel)
            #expect(preview.watchControlsStatus == nil)
            preview.pressWatch(.audition)
            preview.showWatch(.auditioning(facetsAnsweredBy: .production))
            #expect(preview.watchControlsStatus == nil)
            #expect(!FileManager.default.fileExists(atPath: WorkDirectory.requestURL(under: watch).path))
        }
    }

    @Test("作品のウィンドウには何も載らず、`run` のつまみの面にも欄は無い")
    func theWorkWindowAndRunHaveNoControls() throws {
        try withFacets { viewport, params, watch in
            let gpu = try RenderDevice()
            let preview = try SharedFramePreview(gpu: gpu, facet: viewport, params: params, watch: watch, title: "欄")
            let artwork = try SharedFrameWindow(gpu: gpu, facet: viewport, title: "作品")
            preview.open()
            artwork.open()
            defer {
                preview.close()
                artwork.close()
            }
            #expect(preview.watchControlsStatus != nil)
            #expect(try #require(artwork.stage.window?.contentView).subviews.isEmpty)
            // `run` の面は見張りへの操作を渡さずに作る (``KnobOverlay/makeIfNeeded(for:numbers:)``)
            #expect(KnobOverlay(boxes: []).watchStatus == nil)
        }
    }
}
