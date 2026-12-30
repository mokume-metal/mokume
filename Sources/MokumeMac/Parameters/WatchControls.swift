// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore
import SwiftUI

/// 見張り (`mokume watch`) の試聴の状態。プレビューの watch の欄が描く (#3567)。
///
/// **見張りが拍ごとに押し込む値で、プレビューは描くだけである。** 役を決めるのは見張りで、プレビューの側に試聴の状態機械を
/// 持たない — 持つと、外から置いた要求で入った・本番が自分で消えた、のような見張りだけが知る変化に追い付かない。
package enum WatchStatus: Equatable, Sendable {
    /// 試聴に入っていない。
    case notAuditioning
    /// 試聴中。区画 (観測・入力・つまみ) に応えている子の役。応える子が走っていなければ `nil`。
    case auditioning(facetsAnsweredBy: WatchRole?)
}

/// 見張りの下の子の役。
package enum WatchRole: Equatable, Sendable {
    /// 作品のウィンドウが映す版。
    case production
    /// 試聴の版 (プレビューが映す)。
    case audition
}

/// watch の欄に出す値の置き場。
///
/// 状態が変わると欄の丈が変わる (状態の行が出入りする) ので、警告の欄 (``WarningFeed``) と同じく、重ねる側
/// (``KnobOverlay``) が押し込んで枠を測り直す。
@MainActor
@Observable
final class WatchFeed {
    var status: WatchStatus = .notAuditioning
    /// ボタンが押されたとき。区画 `watch` へ要求を置く (``WatchRequestPlacer``)。
    @ObservationIgnored let place: (WatchAction) -> Void

    init(place: @escaping (WatchAction) -> Void) {
        self.place = place
    }
}

/// watch の欄の文言と、出すボタン。**欄の見え方はここで決まる**ので、検査はここを読む。
///
/// 文言は端末に出る行と同じく、道具の言葉 (英語) で書く (ADR-0038)。
enum WatchControlsText {
    /// 試聴の操作のボタン。入っていなければ入るだけ、入っていれば送る・出る。
    ///
    /// **いまの状態で意味を持つものだけを出す。** 出さないボタンの要求は見張りが断るだけで、押しても何も変わらない。
    /// 押した拍と状態が届く拍の間に置いた要求は、見張りが断って理由を名乗る。
    static func auditionActions(for status: WatchStatus) -> [WatchAction] {
        switch status {
        case .notAuditioning: [.audition]
        case .auditioning: [.send, .leave]
        }
    }

    /// 試聴と関係なく出すボタン。
    static let buildActions: [WatchAction] = [.rebuild, .restart]

    /// ボタンの名前。
    static func label(_ action: WatchAction) -> String {
        switch action {
        case .audition: "Audition"
        case .leave: "Leave"
        case .send: "Send"
        case .rebuild: "Rebuild"
        case .restart: "Restart"
        }
    }

    /// ボタンに添える説明 (ポインタを重ねると出る)。
    static func help(_ action: WatchAction) -> String {
        switch action {
        case .audition:
            "Audition: from now on, saving changes only this preview, and the work's window keeps running "
                + "the version it has"
        case .leave:
            "Leave: stop the version under audition, and show the work's version here again"
        case .send:
            "Send: the work's window switches to the version under audition. Saving still changes only "
                + "this preview"
        case .rebuild:
            "Rebuild: build the sources as they are and swap the new version in, as saving does"
        case .restart:
            "Restart: start the running version again from the beginning, without building"
        }
    }

    /// 状態の行。試聴に入っていなければ `nil` (行ごと出さない)。
    static func status(_ status: WatchStatus) -> String? {
        switch status {
        case .notAuditioning:
            nil
        case .auditioning(.production?):
            "Auditioning — saving changes only this preview, and the work's window keeps its version. "
                + "Observation, input and knobs are answered by the work's version"
        case .auditioning(.audition?):
            "Auditioning — the work's version has stopped, so observation, input and knobs are answered "
                + "by the version under audition"
        case .auditioning(nil):
            "Auditioning — nothing is running to answer observation, input and knobs. Change the source "
                + "and save, or press Rebuild, to start a version under audition"
        }
    }

    /// ボタンを押したが、前に置かれた要求に見張りがまだ答えていないので置かなかったときの行 (``WatchRequestPlacer``)。
    /// 見張りの端末には出ない、プレビューの中だけの出来事なので、行はここで持つ。
    static let waitingLine =
        "Not asked — the watcher has not answered the previous request yet. Press again once it has"

    /// ウィンドウの題に添える語。**列を畳んでも見える**ように、試聴中はここにも出す。
    static func titleSuffix(_ status: WatchStatus) -> String? {
        status == .notAuditioning ? nil : "Auditioning"
    }
}

/// watch の欄: 試聴の操作と作り直しの操作のボタン、試聴中の状態の行。
///
/// **キーは割り当てない** — プレビューのキーは子へ渡る入力なので、スケッチのキーと取り合う (ADR-0032 決定 4)。
struct WatchControlsSection: View {
    let feed: WatchFeed

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("watch")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
            HStack(spacing: 6) {
                ForEach(WatchControlsText.auditionActions(for: feed.status), id: \.self) { button($0) }
                Spacer(minLength: 0)
                ForEach(WatchControlsText.buildActions, id: \.self) { button($0) }
            }
            if let line = WatchControlsText.status(feed.status) {
                Text(line)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func button(_ action: WatchAction) -> some View {
        Button(WatchControlsText.label(action)) { feed.place(action) }
            .buttonStyle(.bordered)
            .help(WatchControlsText.help(action))
    }
}
