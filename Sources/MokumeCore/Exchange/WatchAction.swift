// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 区画 `watch` の要求の動作 (`Schemas/watch-request.schema.json` の `action`)。
///
/// **綴りはここ 1 つ** — 答える側 (見張りの `WatchRequest`) と置く側 (プレビューのボタン・``WatchRequestPlacer``) が
/// 別のモジュールにあり、片方だけ綴りを変えると、ボタンが置いた要求は `unknownAction` で断られる。
package nonisolated enum WatchAction: String, CaseIterable, Sendable {
    /// 試聴に入る。以後の保存はプレビューだけを新しい版にする。
    case audition
    /// 試聴の版を止めて、プレビューを本番の版に戻す。
    case leave
    /// 試聴の版を本番にして作品のウィンドウを乗り換え、前の本番を止める。試聴には居続ける。
    case send
    /// ソースの中身が変わっていなくても、保存したときと同じ作り直しと差し替えを 1 回起こす。
    case rebuild
    /// 作り直さずに、いまの版を最初から起こし直す。
    case restart
}

/// 区画 `watch` へ要求を置く (プレビューのボタン)。
///
/// **外から置くのと同じ形で置く** — `request.json` を原子的に置き、`id` は置くたびに変える。見張りは置いた主を区別せず、
/// 応答 (`report.json`) も同じように書く。ボタンにだけ近道を作ると、ボタンから押したときにだけ起きる不具合が生まれる
/// (つまみの ``RemoteParams`` と同じ規律)。
package struct WatchRequestPlacer {
    /// 区画 `watch` のディレクトリ。
    package let facet: URL

    package init(facet: URL) {
        self.facet = facet
    }

    /// 識別子の頭。応答や端末の行を読む人が、プレビューのボタンが置いた要求だと分かるように名乗る。
    package static let prefix = "preview-"

    /// 置いた結果。
    package enum Placement: Equatable, Sendable {
        /// 置いた。値は置いた要求の識別子。
        case placed(id: String)
        /// 前に置かれた要求に、見張りがまだ答えていない。**置かずに戻った** (上書きしない)。
        case waiting
        /// 置けなかった (置けなかったことは ``AtomicFile`` が 1 度だけ名乗る)。
        case failed
    }

    /// 要求を 1 つ置く。
    ///
    /// **まだ答えられていない要求があれば、上書きせずに ``Placement/waiting`` を返す。** 区画の要求は 1 枚なので、
    /// 上書きすると先の要求は応答も名乗りも無いまま消える — 見張りは 1 拍ごとに 1 本ずつ読み、出る要求の応答は子を止め終える
    /// まで書かない。答えられたかは、置かれた要求の `id` と応答の `id` を比べて読む (見張りの状態を写しては持たない)。
    /// `id` の読めない要求は見張りが答えないので、待たずに上書きする。
    package func place(_ action: WatchAction) -> Placement {
        let request = WorkDirectory.requestURL(under: facet)
        if let waiting = Self.id(in: request), waiting != Self.id(in: WorkDirectory.reportURL(under: facet)) {
            return .waiting
        }
        let id = Self.prefix + UUID().uuidString
        guard
            AtomicFile.publishJSON(
                Request(id: id, action: action.rawValue), to: request, "the request to the watcher")
        else { return .failed }
        return .placed(id: id)
    }

    /// ファイルの `id`。無い・読めない・`id` が文字列でなければ `nil`。
    private static func id(in url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(Identified.self, from: data))?.id
    }

    private struct Identified: Decodable {
        let id: String
    }

    /// 置く要求。読む側 (`WatchRequest`) と同じ形。
    private struct Request: Encodable {
        let id: String
        let action: String
    }
}
