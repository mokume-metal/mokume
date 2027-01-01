// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeCore

// 動画ファイル。**説明文の正本はこちら** ([ADR-0020] 決定 4)。
//
// 呼べば使える標準の機能である ([ADR-0042] 決定 1)。`plugins` には何も書かない —
// 作る口が、走っているスケッチへ自分で入り口を足す (``SketchPart/attach(_:)-(Inlet)``)。
//
// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
// [ADR-0042]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0042-camera-and-audio-standard.md
extension Sketch {

    /// 動画ファイルを開く。いま映っているコマは ``Movie/image`` に入る。
    ///
    /// 手元の動画を流しながら、その上にマウスで動く円を重ねる:
    ///
    /// ```swift
    /// final class Overlay: Sketch {
    ///     static var settings: SketchSettings { SketchSettings(width: 1280, height: 720) }
    ///     var clip: Movie?
    ///     func setup() throws {
    ///         clip = try createVideo("assets/clip.mov")
    ///         clip?.loop()
    ///     }
    ///     func draw() {
    ///         if let clip { image(clip.image, 0, 0, width, height) }
    ///         circle(mouseX, mouseY, 80)
    ///     }
    /// }
    /// ```
    ///
    /// - **作っただけでは流れない。** 最初のコマが映ったまま止まっている。``Movie/loop()`` か
    ///   ``Movie/play()`` で流す
    /// - **どのコマが映るかはスケッチの時刻で決まる。** 固定の時計で書き出す (`mokume render`) と、
    ///   何度書き出しても同じフレーム番号に同じコマが出る ([ADR-0028] 決定 7)
    /// - 画像の大きさは動画の大きさ (回転情報を適用した後の、見えている向きの大きさ)。色は動画が報告する色空間から作業空間へ変換してある ([ADR-0011])
    /// - 透過の動画 (ProRes 4444・アルファ付き HEVC) は、透明・半透明のまま映る。背景を描いてから
    ///   重ねれば、動画の透明な所で背景が見える
    /// - 縦に撮った動画など、回転情報 (`preferredTransform`) を持つ動画は、その向きを適用して正しい向きで映す
    ///   (90° 単位の回転と反転。それ以外の変換は適用しない)。``Movie/width``・``Movie/height``・``Movie/image`` の
    ///   大きさも適用した後の値
    /// - 流す速さは ``Movie/speed(_:)`` で変えられる。音は鳴らさない (同じファイルを `loadSound` で鳴らして合わせる方法は ``Movie`` の説明の「音」)
    ///
    /// 探す場所は ``SketchPart/loadImage(_:)`` と同じ (``SketchPart/assetURL(_:)``)。開くときに最初のコマまで読んで
    /// 確かめる。`setup()`・`draw()`・入力のコールバックの中で呼ぶ。
    ///
    /// **スケッチが並行処理でスレッドを埋めていると、動画を読む待ちが返らないことがある。**
    /// 最初のコマ (この API) と、フレームの時計で流している間の毎フレームのコマは、main で同期に読む (実時間の時計で
    /// 流している間は、先読みのワーカーが読む)。スケッチが `Task.detached` などで既定の優先度の処理をコア数ぶん以上、同期の待ち
    /// (`DispatchSemaphore.wait()` など) で塞ぐと、OS が動画を読むために使うスレッドまで走れなくなり、同期に読む間は
    /// ウィンドウごと止まり、先読みの間は映るコマが進まなくなる。これは本体の側では防げない限界である ([ADR-0010])。重い同期の
    /// 処理は、優先度を下げる (`Task.detached(priority: .utility)`) か、待たずに分ける。
    ///
    /// - Parameter file: 動画ファイルの名前。macOS が再生できる形式 (QuickTime の `.mov`・
    ///   MPEG-4 の `.mp4` / `.m4v` で、H.264・HEVC・ProRes など)。
    /// - Throws: 見つからない・見つかったが開けない (ディレクトリだった・読む権限が無い。解決した場所が載る
    ///   ``MovieFailure/unopenable(path:location:reason:)``)・動画として読めない・映像が入っていない・
    ///   画像として確保できないとき
    ///   (``MovieFailure``)。`setup()`・`draw()`・入力のコールバックの外 (実行の外で作ったスケッチの初期化子の中・終了処理の後・
    ///   `Task` の中・ホストのコード) で呼ぶと、ファイルを開く前に ``MovieFailure/notRunning(call:)`` (プロセスはクラッシュしない)。
    ///   スケッチ自身のメソッドとして呼んでも、外ではスケッチへ足せないので同じく投げる。
    ///
    /// [ADR-0010]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0010-concurrency-model.md
    /// [ADR-0011]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0011-color-model.md
    /// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
    public func createVideo(_ file: String) throws(MovieFailure) -> Movie {
        let call = #function
        // 映す絵を作る面を取れない・スケッチへ足せない所なら、`attachedOnSurface` がファイルを開く (最初のコマまで読む) 前に断る
        return try attachedOnSurface(MovieFailure.self, calledAs: call) { () throws(MovieFailure) -> Movie in
            let url: URL
            do throws(AssetFailure) {
                url = try assetURL(file)
            } catch {
                switch error {
                case .notFound(let path, let searched): throw MovieFailure.notFound(path: path, searched: searched)
                case .unreachable(let path, let location, let reason):
                    throw MovieFailure.unopenable(
                        path: path, location: location, reason: AssetOpening.unreachableReason(reason))
                }
            }
            let reader = try MovieReader(url: url, path: file)
            let image: Image
            do throws(ImageFailure) {
                image = try createImage(reader.width, reader.height, calledAs: call)
            } catch {
                // **大きさの失敗だけを言い換える。** 面を取れないことまで大きさの話にすると、利用者は
                // 置ける大きさを探しに行く (#2683 の反証 1)
                switch error {
                case .notRunning(let named): throw MovieFailure.notRunning(call: named)
                case .notFound, .unopenable, .undecodable, .unplaceable, .unwritable, .unreachable:
                    throw MovieFailure.unplaceable(width: reader.width, height: reader.height)
                }
            }
            return Movie(image: image, reader: reader, name: "video: \(file)", owner: self)
        }
    }
}
