// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeCore
import MokumeMac
import MokumeTestSupport
import Testing
import mokume

@testable import MokumeCLI

/// プレビューの watch の欄 (#3567) の、見張りの側の約束。
///
/// ボタンは区画 `watch` に外と同じ要求を置くだけで (``WatchRequestPlacer``)、欄に描く状態は見張りが拍ごとに押し込む
/// (``WatchCommand/step(_:viewer:stopped:preview:status:)``)。ボタンと欄の見え方は `MokumeMacTests` の
/// `WatchControlsTests` が見る。**GPU もウィンドウも使わない** (``WatchAuditionTests/Harness`` と同じ替え玉)。
@Suite("プレビューのボタンは外と同じ要求を置き、見張りは試聴の状態をプレビューへ押し込む", .signalStateKept)
@MainActor
struct WatchPreviewControlsTests {
    typealias Harness = WatchAuditionTests.Harness

    private func pidOf(_ part: Any?) -> Int32? { ((part as? [String: Any])?["pid"] as? NSNumber)?.int32Value }

    /// ボタンを押したのと同じ口で要求を置き、1 拍回して応答を読む。
    private func press(_ action: WatchAction, on harness: Harness) async throws -> (id: String, report: [String: Any]) {
        let placement = WatchRequestPlacer(facet: harness.session.watchFacet).place(action)
        guard case .placed(let id) = placement else {
            Issue.record("置けなかった: \(placement)")
            throw PlaceFailure()
        }
        await harness.beat()
        return (id, try harness.report())
    }

    private struct PlaceFailure: Error {}

    @Test("ボタンが置いた要求に見張りが答え、入る・送る・出るが外から置いた要求と同じに効く")
    func thePlacedRequestsAreAnswered() async throws {
        let harness = try Harness()
        let production = try #require(await harness.save())

        let entered = try await press(.audition, on: harness)
        #expect(entered.id.hasPrefix(WatchRequestPlacer.prefix))
        #expect(entered.report["id"] as? String == entered.id, "置いた要求の応答ではない: \(entered.report)")
        #expect(entered.report["accepted"] as? Bool == true)
        #expect(harness.session.isAuditioning)

        let audition = try #require(await harness.save())
        #expect(production.isRunning, "試聴の保存で本番が止まった")

        let sent = try await press(.send, on: harness)
        #expect(sent.report["id"] as? String == sent.id)
        #expect(sent.report["accepted"] as? Bool == true, "\(sent.report)")
        #expect(harness.adopted == [audition.processIdentifier], "作品のウィンドウに送った版を採らせていない")

        // 出る: 送らずに試聴の版を捨てる
        let other = try Harness()
        let kept = try #require(await other.save())
        _ = try await press(.audition, on: other)
        let dropped = try #require(await other.save())
        let left = try await press(.leave, on: other)
        #expect(left.report["id"] as? String == left.id)
        #expect(left.report["accepted"] as? Bool == true, "\(left.report)")
        #expect(!other.session.isAuditioning)
        other.wait(dropped)
        #expect(!dropped.isRunning && kept.isRunning, "出ても試聴の子が残る・本番が止まった")
    }

    @Test("押すたびに識別子が変わり、続けて押した同じ動作も二度目として処理される")
    func everyPressIsANewRequest() async throws {
        let harness = try Harness()
        _ = await harness.save()
        let first = try await press(.rebuild, on: harness)
        let second = try await press(.rebuild, on: harness)
        #expect(first.id != second.id)
        #expect(second.report["id"] as? String == second.id, "二度目の要求に答えていない")
        #expect(second.report["accepted"] as? Bool == true)
    }

    @Test("拍の終わりの状態: 入る前・試聴中 (本番が応える)・本番が消えた後 (試聴の子が応える)・出た後")
    func theStatusFollowsTheRoles() async throws {
        let harness = try Harness()
        let production = try #require(await harness.save())
        #expect(harness.statuses.last == .notAuditioning)

        _ = try await harness.ask("audition")
        #expect(harness.statuses.last == .auditioning(facetsAnsweredBy: .production), "入った拍のうちに追い付いていない")
        _ = try #require(await harness.save())
        #expect(harness.statuses.last == .auditioning(facetsAnsweredBy: .production))

        harness.tell(production, "bye")
        await harness.beat()
        #expect(
            harness.statuses.last == .auditioning(facetsAnsweredBy: .audition),
            "本番が消えた後も、本番が応えると書いている")

        _ = try await harness.ask("leave")
        #expect(harness.statuses.last == .notAuditioning)
    }

    @Test("試聴中に本番も試聴の子も走っていなければ、応える子は居ないと書く")
    func nobodyAnswersWhenNothingRuns() async throws {
        let harness = try Harness()
        let production = try #require(await harness.save())
        _ = try await harness.ask("audition")
        harness.tell(production, "bye")
        await harness.beat()
        #expect(harness.statuses.last == .auditioning(facetsAnsweredBy: nil))
    }

    @Test("区画 `watch` を作れなかった見張りは、要求に答えていないと言う (ボタンを出さない)")
    func aWatcherWithoutTheFacetDoesNotServe() throws {
        let harness = try Harness()
        #expect(harness.session.servesRequests)
        harness.session.closeRequests()
        #expect(!harness.session.servesRequests)
    }

    // MARK: - 断った要求の行

    @Test("行の無かった断りも、端末とプレビューに理由の 1 行で名乗る")
    func refusalsAreNamedInThePreview() async throws {
        let empty = try Harness()
        let noProduction = try await press(.audition, on: empty)
        #expect(noProduction.report["reason"] as? String == "noProduction")
        #expect(
            empty.previewLines.last
                == WatchSession.declinedLine(action: "audition", reason: .noProduction, detail: nil))
        #expect(empty.previewLines.last?.contains("nothing is running in the work's window") == true)

        let harness = try Harness()
        _ = await harness.save()
        _ = try await press(.leave, on: harness)
        #expect(harness.previewLines.last == "Did not leave — the watcher is not auditioning")
        _ = try await press(.send, on: harness)
        #expect(harness.previewLines.last?.hasPrefix("Not sent — the watcher is not auditioning") == true)

        _ = try await press(.audition, on: harness)
        harness.previewLines.removeAll()
        _ = try await press(.audition, on: harness)
        #expect(harness.previewLines == ["Did not enter the audition — the watcher is already auditioning"])

        let unknown = try await harness.ask("promote")
        #expect(unknown["reason"] as? String == "unknownAction")
        #expect(harness.previewLines.last?.contains("\"promote\"") == true)
    }

    @Test("理由ごとの行を持つ断り (送る・起こし直す) は、その行だけを 1 度名乗る")
    func refusalsWithTheirOwnLineAreNotDoubled() async throws {
        let harness = try Harness()
        _ = await harness.save()
        _ = try await press(.audition, on: harness)
        harness.previewLines.removeAll()
        let declined = try await press(.send, on: harness)
        #expect(declined.report["reason"] as? String == "noTarget")
        #expect(harness.previewLines == [WatchSession.sendDeclinedLine])
    }

    // MARK: - 作り直しの最中 (反証 1・3)

    @Test("作り直しの最中に断った要求の行は、結末の行の口へ渡す (回る印を止める口へ渡さない)")
    func refusalsDuringARebuildGoAside() async throws {
        let harness = try Harness()
        _ = await harness.save()
        harness.asideKeepsSpinner = true
        let building = try await harness.holdBuild()
        harness.previewLines.removeAll()
        let left = try await press(.leave, on: harness)
        #expect(left.report["reason"] as? String == "notAuditioning")
        let line = WatchSession.declinedLine(action: "leave", reason: .notAuditioning, detail: nil)
        #expect(harness.asideLines == [line], "\(harness.asideLines)")
        #expect(!harness.previewLines.contains(line), "回る印を止める口へ出した: \(harness.previewLines)")
        harness.releaseRebuild()
        await building.value
    }

    @Test("要求に答えた拍は、続けて作り直しを待つ間も、答えた時点の状態を押し込んでいる")
    func theStatusIsPushedRightAfterAnswering() async throws {
        let harness = try Harness()
        _ = try #require(await harness.save())
        guard case .placed = WatchRequestPlacer(facet: harness.session.watchFacet).place(.audition) else {
            Issue.record("置けなかった")
            return
        }
        harness.statuses.removeAll()
        // 入る要求と保存を同じ拍で読ませ、その拍を作り直しの門で止める
        let building = try await harness.holdBuild()
        #expect(harness.session.isAuditioning)
        #expect(
            harness.statuses == [.auditioning(facetsAnsweredBy: .production)],
            "作り直しを待つ拍が、答えた状態を押し込んでいない: \(harness.statuses)")
        harness.releaseRebuild()
        await building.value
    }

    @Test("受けた要求には断りの行を足さない")
    func acceptedRequestsSayNoRefusal() async throws {
        let harness = try Harness()
        _ = await harness.save()
        harness.previewLines.removeAll()
        let entered = try await press(.audition, on: harness)
        #expect(entered.report["accepted"] as? Bool == true)
        #expect(!harness.previewLines.contains { $0.hasPrefix("Did not") || $0.hasPrefix("Declined") })
    }
}
