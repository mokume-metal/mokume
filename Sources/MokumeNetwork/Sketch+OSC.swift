// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import MokumeCore
import MokumeDiagnostics

// OSC。**説明文の正本はこちら** ([ADR-0020] 決定 4)。
//
// 呼べば使える標準の機能である ([ADR-0041] の地図の「連携の口 (標準)」)。`plugins` には何も
// 書かない — 作る口が、走っているスケッチへ自分で入り口を足す (``SketchPart/attach(_:)-(Inlet)``)。
//
// 名前は Issue の作例の綴りに合わせた。手本 (Processing / p5.js) の本体に OSC は無いので、
// Swift の慣行に従う ([ADR-0020] 決定 1)。`create…` は手本の作る口 (`createCapture`) と揃える。
//
// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
// [ADR-0041]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0041-standard-scope-map.md
extension Sketch {

    /// OSC を受けるポートを開く。届いたメッセージは ``OSCPort/messages`` から読み (連続値は
    /// ``OSCPort/latest(_:)`` でアドレスから最新の 1 つを引ける)、``OSCPort/send(_:_:)`` で `send` の宛先へ送る。
    /// 送るだけなら ``createOSC(send:)``。
    ///
    /// ```swift
    /// final class Remote: Sketch {
    ///     var osc: OSCPort?
    ///     var size: Float = 0.5
    ///     func setup() throws { osc = try createOSC(listen: 9000, send: ("127.0.0.1", 7000)) }
    ///     func draw() {
    ///         for message in osc?.messages ?? [] where message.address == "/size" {
    ///             size = message.float(0) ?? size
    ///         }
    ///         circle(width / 2, height / 2, size * height)
    ///     }
    ///     func mousePressed() { osc?.send("/hit", 1) }
    /// }
    /// ```
    ///
    /// - **呼んだときだけポートを開く。** `import mokume` しただけでポートが開くことはない
    /// - **記録の再生 (`mokume replay`) ではポートを開かず、送りもしない。** 記録した実行が受けたメッセージが、同じフレームに
    ///   届く (``OSCPort`` の「記録と再生」)
    /// - このマシンのすべてのネットワークインターフェースで待ち受ける。別のマシンの TouchDesigner や、携帯の TouchOSC からも届く
    /// - **ちょうど 9216 バイトのパケットは破棄する。** macOS の受信ソケットは、ループバックで届いた 9216 バイトを
    ///   超える datagram を通知なしに 9216 バイトに切る (別のマシンから届いたものは全長で届き、バンドルとして読める)。
    ///   切れたものと見分けられないので、ちょうど 9216 バイトのものは丸ごと破棄して数え、次のフレームで
    ///   診断に出す。**送りは 1 つのパケットが 9212 バイトまで** (9216 バイト未満で、OSC のパケットは
    ///   4 バイトの倍数)。``OSCPort/send(_:_:)`` は、エンコードして 9216 バイト以上になるメッセージ
    ///   (大きな blob など) は送らず、警告する
    /// - 空の datagram (0 バイト) は読めないパケットとして数える。ただし macOS の受信ソケットは、空の
    ///   datagram を受けるとその送信元のストリームを閉じることがあり、そのとき空の直後 (1 ミリ秒ほどの間)
    ///   に同じ送信元から届いたものは、数えずに失われる。失われた数は分からないので、空でストリームが閉じたとき、
    ///   失われたかもしれないことを送信元ごとに 1 度だけ診断に出す (実際には何も失われていなくても出る)
    /// - **ポートを他のアプリが使っていても作れる。** ``OSCPort/state`` が
    ///   ``SourceState/unavailable`` になり、空けば受け始める
    /// - 送り先を自分のポート (`("127.0.0.1", listen と同じ番号)`) にすれば、自分で送って自分で
    ///   受けられる。相手が居なくても動きを確かめられる
    /// - バンドルせずに動かしている間は、受けるのに OS の許可は要らない。別のマシンとやりとりするとき、
    ///   macOS がローカルネットワークの許可を求めることがある。受けるほうが拒まれていれば
    ///   ``OSCPort/state`` が ``SourceState/denied`` を報告する
    /// - **送れないことは ``OSCPort/state`` に出ない** ([ADR-0028] 決定 4)。送れないとき (宛先で誰も
    ///   受けていない・このアプリにローカルネットワークの許可が無い・ネットワークが切断されている) は、1 度だけ
    ///   診断に出す。宛先に拒まれた後は、間 (既定 0.5 秒) を空けた次の送信まで拒まれずに終わって初めて
    ///   「送れた」と読み、また診断に出せるように戻る
    ///
    /// `setup()`・`draw()`・入力のコールバックの中で呼ぶ。
    ///
    /// - Parameters:
    ///   - port: 受けるポート (1〜65535)。
    ///   - destination: 送り先のホストとポート。省けば送らない。
    /// - Throws: ポートの番号が 1〜65535 に入っていない・送り先のホストが空のとき。使える値を
    ///   `setup()`・`draw()`・入力のコールバックの外 (実行の外で作ったスケッチの初期化子の中・終了処理の後・`Task` の中) で渡すと、
    ///   ポートを開く前に ``OSCFailure/notRunning(call:)`` (プロセスはクラッシュしない)。
    ///
    /// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
    public func createOSC(
        listen port: Int, send destination: (host: String, port: Int)? = nil
    ) throws(OSCFailure) -> OSCPort {
        guard Endpoint.usablePorts.contains(port) else { throw .invalidPort(port) }
        if let destination {
            guard Endpoint.usablePorts.contains(destination.port) else {
                throw .invalidPort(destination.port)
            }
            guard Endpoint.isUsable(host: destination.host) else {
                throw .invalidHost(destination.host)
            }
        }
        return try attached(OSCFailure.self, calledAs: #function) {
            // 記録の再生では、受け口も送り手も作らない (#3572)
            if isReplaying {
                return OSCPort(
                    port: port, name: "osc :\(port)", source: ReplayedSource(), outbound: nil, owner: self,
                    replaying: true)
            }
            let seams = DatagramSeams.current
            let outbound = destination.map {
                DatagramSender(
                    host: $0.host, port: $0.port, connect: seams.connect, warn: { Diagnostics.warn($0) })
            }
            return OSCPort(
                port: port, name: "osc :\(port)",
                source: NetworkOSCSource(port: port, acceptor: seams.acceptor, warn: { Diagnostics.warn($0) }),
                outbound: outbound, owner: self)
        }
    }

    /// 受けずに、送るだけの OSC の入力ソースを作る。**受けるポートを開かない。**
    ///
    /// TouchDesigner や Max へ値を送るだけのスケッチが、使っていないポートを選ばずに済む。``OSCPort/send(_:_:)`` は
    /// ``createOSC(listen:send:)`` と同じ送信処理を通る。
    ///
    /// ```swift
    /// final class Sender: Sketch {
    ///     var osc: OSCPort?
    ///     func setup() throws { osc = try createOSC(send: ("127.0.0.1", 7000)) }
    ///     func draw() { osc?.send("/size", mouseX / width) }
    /// }
    /// ```
    ///
    /// - ``OSCPort/port`` は `nil`、``OSCPort/messages`` は常に空、``OSCPort/latest(_:)`` は常に `nil`
    /// - **記録の再生 (`mokume replay`) では送らない** (送っても何も出ず、1 度だけ警告する)
    /// - 受信ソケットではないので、`observe` の応答の `inputs` に行を出さない。``OSCPort/state`` は、動いている間は
    ///   ``SourceState/running``、止めたら ``SourceState/stopped``
    /// - **送れないことは ``OSCPort/state`` に出ない** ([ADR-0028] 決定 4)。送れないとき (宛先で誰も
    ///   受けていない・このアプリにローカルネットワークの許可が無い・ネットワークが切断されている) は、1 度だけ
    ///   診断に出す
    ///
    /// `setup()`・`draw()`・入力のコールバックの中で呼ぶ。
    ///
    /// - Parameter destination: 送り先のホストとポート。
    /// - Throws: 送り先のポートの番号が 1〜65535 に入っていない・ホストが空のとき。使える値を
    ///   `setup()`・`draw()`・入力のコールバックの外 (実行の外で作ったスケッチの初期化子の中・終了処理の後・`Task` の中) で渡すと、
    ///   ``OSCFailure/notRunning(call:)`` (プロセスはクラッシュしない)。
    ///
    /// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
    public func createOSC(send destination: (host: String, port: Int)) throws(OSCFailure) -> OSCPort {
        guard Endpoint.usablePorts.contains(destination.port) else {
            throw .invalidPort(destination.port)
        }
        guard Endpoint.isUsable(host: destination.host) else {
            throw .invalidHost(destination.host)
        }
        return try attached(OSCFailure.self, calledAs: #function) {
            // 記録の再生では、送り手を作らない (#3572)
            if isReplaying {
                return OSCPort(
                    port: nil, name: "osc (send only)", source: SendOnlySource(), outbound: nil, owner: self,
                    replaying: true)
            }
            return OSCPort(
                port: nil, name: "osc (send only)", source: SendOnlySource(),
                outbound: DatagramSender(
                    host: destination.host, port: destination.port, connect: DatagramSeams.current.connect,
                    warn: { Diagnostics.warn($0) }),
                owner: self)
        }
    }

    /// 記録したメッセージの列を、受けたかのように流す。**ポートを開かない。**
    ///
    /// `messages[i]` が、作ってから i 番目のフレームで ``OSCPort/messages`` に入る。最後まで
    /// 行けば最初に戻る。どのメッセージが入るかはフレームの数え方だけで決まるので、同じ列からは
    /// 何度回しても同じメッセージが同じフレームに届く — OSC で動かすスケッチを相手なしで
    /// 確かめるときや、展示の前にリハーサルするときに使う ([ADR-0028] 決定 6・7)。
    ///
    /// **取り外して追加し直しても、i 番目のフレームには `messages[i]` が入る** (取り外していた間の分は届かない。時刻どおり・[#3152](https://github.com/mokume-metal/mokume/issues/3152))。
    ///
    /// ```swift
    /// final class Replay: Sketch {
    ///     var osc: OSCPort?
    ///     var size: Float = 0.5
    ///     func setup() {
    ///         // 1 フレームごとに大きさを送ってきたかのように流す
    ///         osc = createOSC(messages: (0..<60).map { [OSCMessage("/size", Float($0) / 60)] })
    ///     }
    ///     func draw() {
    ///         for message in osc?.messages ?? [] where message.address == "/size" {
    ///             size = message.float(0) ?? size
    ///         }
    ///         circle(width / 2, height / 2, size * height)
    ///     }
    /// }
    /// ```
    ///
    /// 送り先は持たない。``OSCPort/send(_:_:)`` を呼んでも何も出ない (1 度だけ警告する)。
    ///
    /// `setup()`・`draw()`・入力のコールバックの外 (実行の外で作ったスケッチの初期化子の中・終了処理の後・`Task` の中) で呼ぶと、何も届かない
    /// ポートを返し、この API の名前で 1 度だけ警告する。
    ///
    /// - Parameter messages: フレームごとに届くメッセージ。何も届かないフレームは空の並びにする。
    ///
    /// [ADR-0028]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0028-external-inputs.md
    public func createOSC(messages: [[OSCMessage]]) -> OSCPort {
        let osc = OSCPort(
            port: nil, name: "osc (recorded)", source: RecordedSource(batches: messages, owner: self),
            outbound: nil, owner: self)
        attach(osc, calledAs: #function, returning: "a port that never receives anything")
        return osc
    }
}
