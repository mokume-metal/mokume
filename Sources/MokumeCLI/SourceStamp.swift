// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import CryptoKit
import Foundation
import Synchronization

/// 監視しているソースの世代。
///
/// **中身から導く。** 時刻や連番で振ると「編集して元に戻した」ときに別の世代を
/// 名乗ってしまい、読み手は反映されていない変更を反映済みと読む。中身から導けば、
/// 変われば必ず変わり、変わらなければ変わらない。
///
/// **main actor に置かない。** 世代を取る仕事は資材の中身まで読むので、大きな資材では
/// 数百 ms かかる (512 MiB で約 263 ms)。見張りはこれを main actor の外で走らせる
/// ([#2518](https://github.com/mokume-metal/mokume/issues/2518)・``WatchSession/Hooks/live(resolver:running:dependencies:stamps:keepTime:recording:progress:assetBundles:rebuilding:)``)。
nonisolated enum SourceStamp {
    /// 数えるファイル。ここに無い変更は作り直しを起こさない (資材の置き場は別に数える ―
    /// ``sources(in:)``)。
    ///
    /// **断片 (`.metal`) は数えない。** 断片は走らせたまま差し替わるので、作り直して
    /// 起動し直すと**差し替わる様子そのものが見られなくなる** — 保存のたびにウィンドウが
    /// 開き直り、絵は最初から始まる。監視は 2 つあってよく、見るものを分ければよい:
    /// 作り直しが要る変更はここが、走らせたまま差し替わる変更は走っている側が見る。
    static let watchedExtensions: Set<String> = ["swift"]

    /// 資材の置き場の中でも数えないもの。**断片は置き場の中でも数えない** — #279 の決定
    /// (作り直さずに走らせたまま差し替える) を置き場の中でも保つ。
    ///
    /// **置き場の断片は、見張りの下でも走らせたまま差し替わる**
    /// ([#2517](https://github.com/mokume-metal/mokume/issues/2517))。見張りの子の作業ディレクトリは
    /// スケッチの根なので、そのままでは断片の在処がビルドが束へ写した写しに解け、元のファイルを
    /// 保存しても写しは変わらない (#2312 の完了条件 5)。そこで見張りが子へ置き場の元の在処
    /// (``StartupReads/assetOrigin``) を渡し、子は置き場の断片だけを元から読む — 断片の見張りが
    /// 元を見るので、保存は作り直さずに差し替わる。`mokume run` と束ねた `.app` には渡らず、
    /// 置き場の断片は束の写しに解けたままである。
    static let unwatchedAssetExtensions: Set<String> = ["metal"]

    /// いまの世代。読めるファイルが 1 つも無ければ `nil`。
    ///
    /// **控えを持たない 1 回きりの読み**で、毎回すべてを読む。巡回のように繰り返し呼ぶ側は
    /// ``Reader`` を 1 つ持ち回る — 名乗る世代は同じで、読む量だけが違う。
    static func current(for directory: URL) -> String? {
        Reader().current(for: directory)
    }

    /// 監視するファイルを集める。
    ///
    /// **資材の置き場 (`Sources/<target>/assets/`) の下も数える**
    /// ([#2312](https://github.com/mokume-metal/mokume/issues/2312))。資材は
    /// `resources: [.copy("assets")]` でビルドに入って束へ写され、走っているスケッチはその
    /// 写しを読む — 数えないと、資材だけを変えた保存では作り直さず、古い写しを読み続ける。
    /// 置き場の名前は走らせる前の宣言の検査と同じ 1 つ (``ResourceDeclaration/directoryName``)
    /// を使う。隠しファイルと断片 (``unwatchedAssetExtensions``) は数えない。
    ///
    /// **`Sources` の下の `.swift` は、ディレクトリへのシンボリックリンクの中も数える** (#3993。
    /// 歩き方は ``SourceTree/files(under:extensions:descendingIntoPackages:shouldContinue:)``)。
    /// SwiftPM が組むものは見張る。ただし包みの中は数えない (#2519)。置き場の中は資材として 1 度だけ
    /// 数え (`.swift` も)、置き場の中のシンボリックリンクは、ファイルへのものもディレクトリへのものも
    /// 数えない (#2519)。
    static func sources(in directory: URL) -> [URL] {
        var found: [URL] = []
        let manifest = directory.appendingPathComponent("Package.swift")
        if FileManager.default.fileExists(atPath: manifest.path) { found.append(manifest) }

        let sources = directory.appendingPathComponent("Sources", isDirectory: true)
        found += SourceTree.files(
            under: sources, extensions: watchedExtensions, descendingIntoPackages: false)
        found += assets(under: sources)
        return found.sorted { $0.path < $1.path }
    }

    /// 資材の置き場の下の、数えるファイル。
    ///
    /// **包みの中まで降りる**。`.copy` は置き場を丸ごと写すので、包みの形をしたディレクトリの
    /// 中身もビルドに入る。
    private static func assets(under sources: URL) -> [URL] {
        guard
            let targets = try? FileManager.default.contentsOfDirectory(
                at: sources, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return [] }
        var found: [URL] = []
        for target in targets {
            let place = target.appendingPathComponent(
                ResourceDeclaration.directoryName, isDirectory: true)
            found += regularFiles(under: place).filter {
                !unwatchedAssetExtensions.contains($0.pathExtension.lowercased())
            }
        }
        return found
    }

    /// `place` の下の通常のファイル。隠しファイル (名前が `.` で始まるもの・`UF_HIDDEN` の印の
    /// 付いたもの) と隠しディレクトリの中は挙げない — `FileManager` の `.skipsHiddenFiles` と同じ範囲。
    ///
    /// **`fts(3)` で歩く。** 列挙の 1 回の `lstat` で種類と印が揃い、ファイルごとに `URL` の属性を
    /// 引き直さない。巡回のたびに置き場の全ファイルを歩くので、千単位の資材では
    /// `FileManager.enumerator` の 1 件ごとの重さが巡回の周期を越える (#4168)。
    ///
    /// **シンボリックリンクは辿らない** (`FTS_PHYSICAL`)。`place` そのものがリンクなら中へ降りず、
    /// 置き場の中のリンクはファイルへのものもディレクトリへのものも挙げない (#2519)。
    /// `place` そのものが通常のファイルなら何も挙げない (`fts` は根も 1 件として返す)。
    ///
    /// **パスの名前の Unicode の形を変えない。** `fts` には `place.path` をそのまま渡し、挙がった
    /// パスはバイト列のまま `URL` にする。`URL(fileURLWithPath:)` も `withUnsafeFileSystemRepresentation`
    /// も名前を分解形 (NFD) に直すので、合成形 (NFC) で保存された名前のパスが変わり、世代に混ぜる
    /// パスの文字列が `FileManager.enumerator` の挙げるものとずれる。
    private static func regularFiles(under place: URL) -> [URL] {
        guard let copy = strdup(place.path) else { return [] }
        defer { free(copy) }
        var roots: [UnsafeMutablePointer<CChar>?] = [copy, nil]
        guard let walker = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return [] }
        defer { fts_close(walker) }
        var found: [URL] = []
        while let entry = fts_read(walker) {
            // 根 (置き場そのもの) は数えず、隠しの印も問わない
            guard entry.pointee.fts_level > 0 else { continue }
            let info = Int32(entry.pointee.fts_info)
            if isHidden(entry) {
                if info == FTS_D { fts_set(walker, entry, FTS_SKIP) }
                continue
            }
            guard info == FTS_F else { continue }
            found.append(
                URL(
                    fileURLWithFileSystemRepresentation: entry.pointee.fts_path,
                    isDirectory: false, relativeTo: nil))
        }
        return found
    }

    private static func isHidden(_ entry: UnsafeMutablePointer<FTSENT>) -> Bool {
        let name = entry.pointee.fts_path + (Int(entry.pointee.fts_pathlen) - Int(entry.pointee.fts_namelen))
        if name.pointee == CChar(UInt8(ascii: ".")) { return true }
        guard let status = entry.pointee.fts_statp else { return false }
        return status.pointee.st_flags & UInt32(UF_HIDDEN) != 0
    }

    /// 世代を読む。**属性の変わらないファイルは読み直さない。**
    ///
    /// 巡回は 0.25 秒ごとに来るので、毎回すべての中身を読むと、資材の置き場に置かれた動画や
    /// モデルのような大きなファイルを読み続けることになる (#2312)。ファイルごとに中身の要約と
    /// 属性 (大きさ・更新時刻・ボリュームとファイル番号) を控え、属性が前回と同じなら控えの要約を使う。
    /// **世代は中身から導いたまま** — 要約は中身から作り、属性は読み直すかを決めるだけに使う。
    /// 編集して元に戻せば、同じ世代を名乗る。
    ///
    /// ファイル番号も見るのは、置き換え (別のファイルを書いてから名前を付け替える保存) で
    /// 大きさと更新時刻がたまたま揃っても、読み直すため。
    ///
    /// **読んだ時刻に近い更新時刻の控えは信じない** (``racyWindow``)。更新時刻の刻みが粗い
    /// ボリューム (HFS+ は 1 秒・FAT は 2 秒) では、読んだのと同じ刻みの中で同じ大きさのまま
    /// 上書きされると、属性が揃ったまま中身だけが変わる。控えが無かった頃は毎回中身を読んで
    /// いたので、「変われば必ず変わる」をそこで後退させない (版管理の道具が「読んだ直後の
    /// 書き換え」に対して取るのと同じ守り)。
    ///
    /// **控えは錠の内側に置く。** 見張りは世代を main actor の外で取るので、読み手は巡回ごとに
    /// 別のスレッドから呼ばれる (#2518)。1 回の読みは錠を握ったまま走らせ、2 つの手が控えを
    /// 同時に触る形を型で書けなくする。見張りは世代を待っている間の巡回を弾くので重ならないが、
    /// 読み手の正しさをそれに頼らない。
    final class Reader: Sendable {
        /// 更新時刻からこれだけ経ってから読んだファイルだけ、控えを信じる。**最も粗い刻み
        /// (FAT の 2 秒) に合わせる。** 保存した直後の数回の巡回だけ読み直しが続く。
        static let racyWindow: TimeInterval = 2

        /// 控え。**いま数えているファイルの分だけを持つ** (消えたファイルの分は次の読みで落とす)。
        private let kept = Mutex<[String: Kept]>([:])
        /// 中身の要約を取る口。**検査から呼んだ回数を数えられる形にしてある。**
        private let summarize: @Sendable (URL) -> Data?

        private struct Kept: Sendable {
            let attributes: Attributes
            let digest: Data
            /// 要約を取った時刻。控えを信じてよいかを ``racyWindow`` で決める。
            let readAt: Date
        }

        private struct Attributes: Equatable, Sendable {
            let size: Int
            let modified: Date
            let number: Int
            /// ファイル番号はボリュームの中でしか一意でない。リンクの先を見るので、別のボリュームの
            /// 同じ番号のファイルへ付け替えられうる。
            let volume: Int
        }

        init(summarize: @escaping @Sendable (URL) -> Data? = Reader.digest(of:)) {
            self.summarize = summarize
        }

        /// 中身の要約 (SHA-256)。読めなければ `nil`。
        ///
        /// **少しずつ読む。** 丸ごと読むと、置き場の動画やモデルの大きさぶんの記憶を巡回の中で
        /// 取る。写像 (`mmap`) で読む形は採らない — 読んでいる間に別の手がファイルを切り詰めると、
        /// 道具ごと落ちる (SIGBUS)。
        static func digest(of file: URL) -> Data? {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                // 終わりに着くと `nil` (空のこともある) が返る。読めなかったときだけ投げる
                let chunk: Data?
                do { chunk = try handle.read(upToCount: 1 << 20) } catch { return nil }
                guard let chunk, !chunk.isEmpty else { break }
                hasher.update(data: chunk)
            }
            return Data(hasher.finalize())
        }

        /// いまの世代。読めるファイルが 1 つも無ければ `nil`。
        func current(for directory: URL) -> String? {
            kept.withLock { kept in
                let files = SourceStamp.sources(in: directory)
                guard !files.isEmpty else { return nil }
                var hasher = SHA256()
                var next: [String: Kept] = [:]
                for file in files {
                    guard let digest = digest(of: file, kept: kept, keeping: &next) else { continue }
                    // 名前も混ぜる。中身が同じファイルの名前だけが変わった場合も別の世代になる
                    hasher.update(data: Data(file.path.utf8))
                    hasher.update(data: digest)
                }
                kept = next
                return hasher.finalize().map { String(format: "%02x", $0) }.joined().prefix(12)
                    .description
            }
        }

        /// 中身の要約。属性が控えと同じで、控えが更新時刻から十分に後に取られていれば、読まずに
        /// 控えを返す。読めなければ `nil`。
        ///
        /// **属性は読む前に取る。** 取ってから読むまでの間に書き換わっても、控えの属性は
        /// 古いほうなので、次の読みで食い違って読み直す (取り違えは読み直しの側へ倒れる)。
        private func digest(
            of file: URL, kept: [String: Kept], keeping next: inout [String: Kept]
        ) -> Data? {
            let attributes = Self.attributes(of: file)
            if let attributes, let previous = kept[file.path], previous.attributes == attributes,
                previous.readAt.timeIntervalSince(attributes.modified) >= Self.racyWindow
            {
                next[file.path] = previous
                return previous.digest
            }
            let readAt = Date()
            guard let summary = summarize(file) else { return nil }
            if let attributes {
                next[file.path] = Kept(attributes: attributes, digest: summary, readAt: readAt)
            }
            return summary
        }

        /// 属性。**中身を読む先と同じものから取る** — シンボリックリンクは辿った先の属性を取る
        /// ([#3983](https://github.com/mokume-metal/mokume/issues/3983))。中身は ``digest(of:)`` が
        /// リンクを辿って読むのに、`attributesOfItem` はリンク自体の属性を返すので、先だけを
        /// 書き換えた保存では属性が揃ったままになり、持ち回る読み手は古い控えを返し続けていた。
        ///
        /// 辿るのは `stat(2)` — 途中のリンクも終わりのリンクも、毎回その時点の先まで辿る。
        /// **辿れなければ `nil`** で、控えを使わず読み直す側へ倒れる (切れたリンクは中身も読めない
        /// ので数えない)。
        private static func attributes(of file: URL) -> Attributes? {
            var status = stat()
            guard stat(file.path, &status) == 0 else { return nil }
            let modified = status.st_mtimespec
            return Attributes(
                size: Int(status.st_size),
                modified: Date(
                    timeIntervalSince1970: TimeInterval(modified.tv_sec)
                        + TimeInterval(modified.tv_nsec) / 1_000_000_000),
                number: Int(truncatingIfNeeded: status.st_ino),
                volume: Int(status.st_dev))
        }
    }
}
