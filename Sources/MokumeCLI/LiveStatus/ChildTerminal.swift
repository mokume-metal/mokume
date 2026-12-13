// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Dispatch
import Foundation
import MokumeCore

/// 子 1 つの標準出力・標準エラーを受ける擬似端末 (#3423)。
///
/// **子から見れば今と同じく端末である。** `isatty` は真のままで、`print` は行ごとに書き出される
/// (管で受けると緩衝されて遅れて出る)。標準入力はつながない — 子の入力は今のまま
/// (`run` は道具の端末、`watch` は道具のウィンドウの管)。
///
/// 出力の後処理 (`OPOST`) を切ってあるので、子の `\n` はそのまま届き、道具が本当の端末へ書くときに
/// 端末の側で `\r\n` になる。子の出力はバイトのまま端末へ流す (UTF-8 として読み直さない)。
///
/// どちらの端も `FD_CLOEXEC` で開く。同じ時に別の `Process` が起きても子の端を継がず、子が終われば
/// 読み終わる。子へは `Process` が標準出力・標準エラーへ複製して渡すので、子の側には効かない。
///
/// `@unchecked Sendable` の根拠: 読み手の状態 (`stream`・`carry`・`pid`) は自分の列 (`queue`) でだけ触る。
/// `slave` は起こす前後に呼び手の糸でだけ触る。
nonisolated final class ChildTerminal: @unchecked Sendable {
    /// 道具が読む側。
    let master: Int32
    /// 子へ渡す側。起こした後は道具の側で閉じる (閉じないと子が終わっても読み終わらない)。
    private var slave: FileHandle?
    private weak var console: LiveConsole?
    private let queue = DispatchQueue(label: "mokume.child-terminal")
    private var source: (any DispatchSourceRead)?
    private var stream = StatusStream()
    /// UTF-8 の途中で割れた末尾 (別の書き手の行が文字の途中に挟まらないように持ち越す)。
    private var carry: [UInt8] = []
    private var pid: Int32 = 0
    /// 読み終えた (書き手が全部閉じた) ときに立つ。
    private let drained = DispatchSemaphore(value: 0)

    private init(master: Int32, slave: FileHandle, console: LiveConsole) {
        self.master = master
        self.slave = slave
        self.console = console
    }

    /// 開く。開けなければ `nil`。
    static func open(columns: Int, console: LiveConsole) -> ChildTerminal? {
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else { return nil }
        guard fcntl(master, F_SETFD, FD_CLOEXEC) == 0, grantpt(master) == 0, unlockpt(master) == 0,
            let name = ptsname(master)
        else {
            Darwin.close(master)
            return nil
        }
        let slave = Darwin.open(name, O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard slave >= 0 else {
            Darwin.close(master)
            return nil
        }
        var attributes = termios()
        if tcgetattr(slave, &attributes) == 0 {
            attributes.c_oflag &= ~tcflag_t(OPOST)
            _ = tcsetattr(slave, TCSANOW, &attributes)
        }
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
        let terminal = ChildTerminal(
            master: master, slave: FileHandle(fileDescriptor: slave, closeOnDealloc: true), console: console)
        terminal.resize(columns: columns)
        return terminal
    }

    /// 子へ渡す側の記述子 (検査)。起こした後は `nil`。
    var slaveDescriptor: Int32? { slave?.fileDescriptor }

    /// 子の標準出力・標準エラーをこの端末につなぐ。`process.run()` の前に呼ぶ。
    func attach(to process: Process) {
        process.standardOutput = slave
        process.standardError = slave
    }

    /// 子を起こした。道具の側の `slave` を閉じて読み始める。
    func launched(pid: Int32) {
        try? slave?.close()
        slave = nil
        queue.async { self.pid = pid }
        console?.terminalLaunched(pid: pid)
        let source = DispatchSource.makeReadSource(fileDescriptor: master, queue: queue)
        source.setEventHandler { [weak self] in self?.drain() }
        let master = master
        source.setCancelHandler { Darwin.close(master) }
        self.source = source
        source.resume()
    }

    /// 起こせなかった。何も読まずに閉じる。
    func abandon() {
        try? slave?.close()
        slave = nil
        Darwin.close(master)
        console?.terminalClosed(self, pid: 0)
        drained.signal()
    }

    /// 大きさを本当の端末に合わせる。行数は本当の端末から読む。
    func resize(columns: Int) {
        var size = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) != 0 || size.ws_row == 0 { size.ws_row = 24 }
        size.ws_col = UInt16(clamping: columns)
        _ = ioctl(master, TIOCSWINSZ, &size)
    }

    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(master, $0.baseAddress, $0.count) }
        if count > 0 {
            deliver(stream.feed(Data(buffer[0..<count])))
            return
        }
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        // 0 (書き手が全部閉じた) か EIO (同じ意味を macOS はこう返す)
        finish()
    }

    private func deliver(_ pieces: [StatusStream.Piece]) {
        for piece in pieces {
            switch piece {
            case .text(let data):
                carry.append(contentsOf: data)
                let cut = Self.completeUTF8Prefix(Data(carry))
                guard cut > 0 else { continue }
                console?.child(Array(carry.prefix(cut)), from: pid)
                carry = Array(carry.dropFirst(cut))
            case .record(let record):
                // 名乗りが子と違う答えは、子が起こした孫のもの (頼みの変数を継いでいる)。子の速さではない
                guard record.pid == pid else { continue }
                console?.answered(record, from: pid)
            }
        }
    }

    private func finish() {
        if let rest = stream.finish() { carry.append(contentsOf: rest) }
        if !carry.isEmpty { console?.child(carry, from: pid) }
        carry = []
        source?.cancel()
        source = nil
        console?.terminalClosed(self, pid: pid)
        drained.signal()
    }

    /// 読み終えるまで待つ。子が終わった後に呼ぶ — 子が最後に書いた行を、状態欄を畳む前に流し切る。
    /// 子が起こした孫が端末を持ち続けることがあるので、待つのは `timeout` 秒まで。
    @discardableResult
    func waitUntilDrained(timeout: Double) -> Bool {
        drained.wait(timeout: .now() + timeout) == .success
    }

    /// 先頭から、UTF-8 の文字の途中で切れていないところまでのバイト数。
    static func completeUTF8Prefix(_ data: Data) -> Int {
        let bytes = Array(data.suffix(4))
        var back = 0
        // 末尾から続きのバイト (10xxxxxx) を数え、その前の先頭のバイトが求める長さと比べる
        while back < bytes.count, bytes[bytes.count - 1 - back] & 0xC0 == 0x80 { back += 1 }
        guard back < bytes.count else { return data.count }
        let lead = bytes[bytes.count - 1 - back]
        let needed: Int =
            lead & 0x80 == 0 ? 1 : lead & 0xE0 == 0xC0 ? 2 : lead & 0xF0 == 0xE0 ? 3 : lead & 0xF8 == 0xF0 ? 4 : 1
        return needed > back + 1 ? data.count - back - 1 : data.count
    }
}
