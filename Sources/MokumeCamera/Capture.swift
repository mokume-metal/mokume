// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeCore
import MokumeDiagnostics

/// カメラの画像を受け取る入力ソース。``Sketch/createCapture(_:_:device:mirrored:)`` が作り、実行中の
/// スケッチへ追加する。
///
/// 受け取った画像は ``image`` に入り、普通の ``Image`` として描ける (貼る・エフェクトを通す・
/// 3D に貼る — [ADR-0028] 決定 5)。毎フレーム呼ぶ API は無い。`draw()` の前に、届いた
/// 新しい 1 枚が ``image`` へ書かれている。
///
/// ```swift
/// final class Mirror: Sketch {
///     var camera: Capture?
///     func setup() throws { camera = try createCapture(640, 480, mirrored: true) }
///     func draw() {
///         guard let camera else { return }
///         image(camera.image, 0, 0)
///         if camera.state != .running { text("\(camera.state)", 20, 40) }
///     }
/// }
/// ```
///
/// ## 来ないことには理由がある
///
/// 画像が来ないとき、``state`` がその理由を報告する — 許可を待っている・拒まれた・カメラが
/// 無い・切断された。`observe` の応答の `inputs` にも同じものが載る ([ADR-0028] 決定 4)。
/// 許可を待ったまま 3 秒経っても 1 枚も来ないときと、許可を拒まれたときは、どのアプリの
/// 許可を見ればよいかを 1 度だけ警告する。
///
/// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
public final class Capture: Inlet, FrameDeterminedSource {
    /// 受け取った画像。大きさは作ったときに決まり、変わらない。
    public let image: Image
    /// 選んだカメラ。既定の 1 台を使っているなら `nil`。
    public let device: CaptureDevice?
    /// このフレームで新しい 1 枚が ``image`` に書かれたか。
    public private(set) var isNewFrame = false

    let input: ExternalInput<VideoFrame>
    private let source: any CaptureSource
    /// 届いた 1 枚の左右を入れ替えるか。機材の道も注入の道も、ここで当てる。
    private let mirrored: Bool
    @OwningSketch private var owner: (any Sketch)?
    /// 利用者が ``stop()`` を呼んだ。**足し直しの ``open()`` でも戻さない** (利用者の意思として粘る)。
    private var stoppedByUser = false
    private let now: () -> TimeInterval
    private let warn: (String) -> Void
    private var openedAt: TimeInterval?
    private var warnedWaiting = false
    private var warnedDenied = false

    /// 許可を待ったまま、何秒何も来なければ知らせるか。
    static let patience: TimeInterval = 3

    init(
        image: Image, device: CaptureDevice?, name: String, source: any CaptureSource,
        mirrored: Bool = false, owner: (any Sketch)?,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        warn: @escaping (String) -> Void = Diagnostics.warn
    ) {
        self.image = image
        self.device = device
        self.source = source
        self.mirrored = mirrored
        self.owner = owner
        self.now = now
        self.warn = warn
        input = ExternalInput(name: name, state: .waitingForPermission)
    }

    /// 入力元の状態。
    public var state: SourceState { input.state }
    /// 最後に画像が届いたフレーム。まだ 1 枚も届いていなければ `nil`。
    public var lastArrival: Arrival? { input.lastArrival }
    /// 幅 (画素)。``image`` の幅と同じ。
    public var width: Int { image.width }
    /// 高さ (画素)。``image`` の高さと同じ。
    public var height: Int { image.height }

    /// 止める。カメラを閉じ、以後 ``image`` は変わらない。
    ///
    /// **利用者が止めたものは、追加し直しても止まったままである。** ``SketchPart/attach(_:)-(Inlet)`` で追加し直しても、
    /// カメラを開かず ``image`` は変わらず、``state`` は ``SourceState/stopped`` のまま (止めたのは利用者の意思なので、
    /// 追加し直しで戻さない)。受け取り始めるには、新しく作る。
    ///
    /// **ランタイムが外した場合は別である。** ``SketchPart/detach(_:)-(Inlet)`` で外しただけ (``stop()`` は呼んで
    /// いない) なら、``SketchPart/attach(_:)-(Inlet)`` で追加し直せば、カメラを開き直してまた受け取る。実行が終わった
    /// ものは追加し直す先が無い。
    ///
    /// `setup()`・`draw()`・入力のコールバックの中から呼ぶ (``SketchPart/detach(_:)-(Inlet)`` と同じ)。
    /// 実行中のスケッチの中で開始した `Task` からも止まる。外 (実行の外で作ったスケッチの初期化子の中・終了処理の後) で呼ぶと何もせず、`Capture.stop()` のように型名を付けた名前で 1 度だけ警告する。
    public func stop() {
        // 印は、外す頼みが実行に届いたときだけ立てる。外で呼んで警告だけ出した回に立てると、走っているカメラが止まる
        if owner?.detach(self, calledAs: "Capture.stop()") == true { stoppedByUser = true }
    }

    // MARK: - Inlet

    public func open() throws {
        // 足し直しでも呼ばれる (``close()`` の後の 2 度目)。利用者が ``stop()`` したものは開き直さない
        guard !stoppedByUser else { return }
        openedAt = now()
        source.start(into: input)
    }

    public func supply() {
        source.pump(into: input)
        if let frame = input.take() {
            switch frame {
            case .converted(let picture): image.write(mirrored ? picture.horizontallyReflected() : picture)
            // 鏡映するカメラは面に乗せない (絵の列が CPU の道を選ぶ — ``CameraSource``)
            case .surface(let surface): image.write(surface)
            }
            isNewFrame = true
        } else {
            isNewFrame = false
        }
        noticeIfStuck()
    }

    public func close() {
        source.stop()
        input.setState(.stopped)
        // 届いて読まれなかった絵は捨てる。足し直した最初の ``supply()`` に、外す前の絵を出さない
        input.discardWaiting()
    }

    public var report: SourceReport? { input.report }

    /// 記録した列を流しているだけか (``Sketch/createCapture(frames:mirrored:)``)。列は 1 フレームに 1 枚ずつ進むので、
    /// 記録と再生でカメラを名乗らない (#3575)。
    package var isDeterminedByFrames: Bool { source is FramesSource }

    // MARK: - 知らせ

    /// 許可で止まっているなら、どこを見ればよいかを 1 度だけ言う。
    private func noticeIfStuck() {
        switch state {
        case .waitingForPermission:
            guard !warnedWaiting, lastArrival == nil, let openedAt,
                now() - openedAt >= Self.patience
            else { return }
            warnedWaiting = true
            warn(
                "The camera has been waiting for permission for \(Int(Self.patience)) seconds and "
                    + "no frame has arrived. macOS asks on behalf of \(Self.responsibleApp()): "
                    + "answer the dialog, or allow it in System Settings > Privacy & Security > Camera")
        case .denied:
            guard !warnedDenied else { return }
            warnedDenied = true
            warn(
                "Camera access is denied for \(Self.responsibleApp()), so no frame will arrive. "
                    + "Allow it in System Settings > Privacy & Security > Camera, then start the "
                    + "sketch again")
        default:
            break
        }
    }

    /// 許可を問われるアプリ。束ねた `.app` ならそれ自身、端末から動かしたなら端末のアプリ
    /// (許可は「責任を負うプロセス」に付く — #1957 の実測)。
    static func responsibleApp(
        bundle: String? = Bundle.main.bundleIdentifier,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if let bundle { return bundle }
        if let launcher = environment["__CFBundleIdentifier"] { return launcher }
        if let terminal = environment["TERM_PROGRAM"] { return terminal }
        return "the app that started this sketch"
    }
}
