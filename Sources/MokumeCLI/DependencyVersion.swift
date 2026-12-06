// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import Synchronization

/// スケッチが依存として解決している mokume の版。
///
/// ## なぜ 1 箇所に置くのか
///
/// 読み手は 2 つある — 版ごとの資産 (公開 API の一覧) を取りに行く側と、動かないときの
/// 切り分けの口である。**それぞれが自分で読むと、`Package.resolved` の形が変わった日に
/// 片方だけが追随する。**
///
/// ## なぜ切り分けの口が要るのか
///
/// 起動の瞬間に決まるものの一覧は「依存している mokume はこの面を持たない」とまで名乗る
/// ([DependencyFacets]) のに、**いくつなのかを言わない**。読み手は持っていないことは分かるが、
/// どこまで上げればよいかを知れない ([#684](https://github.com/mokume-metal/mokume/issues/684))。
///
/// ## 断定できないときは断定しない
///
/// パスで指した依存には pin が無いので `nil` を返す。開発中はこの形になる。
///
/// **main actor には置かない。** 見張りの作り直しは巡回とは別の糸から進むので、
/// そこから辿るものが隔離されていると待ちが main actor へ戻ってしまう
/// ([#1067](https://github.com/mokume-metal/mokume/issues/1067)・ADR-0010 決定 4)。
nonisolated enum DependencyVersion {
    /// 依存の識別子。
    static let identity = "mokume"

    /// 何で固定されているか。
    ///
    /// **版と改訂を分ける。** 版が読めないことには 2 つの意味があり (ブランチや改訂で固定した /
    /// そもそもまだ解決されていない)、混ぜるとビルドの置き場の鍵が**違う改訂の mokume を
    /// 同じ部屋へ入れる** — 実測で、そうすると互いを作り直させ続けて増分ビルドが 1.6 秒
    /// から 8 秒へ落ちる ([#1055](https://github.com/mokume-metal/mokume/issues/1055))。
    enum Pin: Equatable {
        /// 版で固定されている。
        case version(String)
        /// ブランチまたは改訂で固定されている。
        case revision(String)
    }

    /// 依存の版が、何から分かるか (分からないなら、なぜか)。
    ///
    /// **「版が引けない」には、打つ手の違う理由がある** (#3419)。`mokume new` 直後の未解決を
    /// 「パスで指している」と決めつけると、利用者を本体の開発手順へ送ってしまう。確かめられる事実
    /// (`Package.swift` と `Package.resolved` の有無・pin の種類) だけで分け、分からない境目は
    /// 断定しない。
    enum State: Equatable {
        /// 版で固定されている。
        case version(String)
        /// ブランチまたは改訂で固定されている。リリースの版ではないので、公開 API の一覧の資産が無い。
        case revision(String)
        /// `Package.swift` はあるが `Package.resolved` が無い。**作ったばかりのスケッチの形。**
        /// パスで指している場合も、解決するまでは同じ形なので区別できない。
        case unresolved
        /// `Package.resolved` は読めたが mokume の pin が引けない。**なぜ引けないかを、読めた事実で持つ**
        /// (``Unpinned``)。パス依存は pin を持たないので、本体の開発のときもこの形になる (mokume に依存していない
        /// 場合も)。
        case notPinned(Unpinned)
        /// `Package.resolved` はあるが読めない (壊れている・読み取れない・知らない形式)。
        /// **pin が無いのか読めないだけなのかが分からない**ので、パスで指しているとは言えない。
        case unreadable
        /// pin は読めたが、版・改訂の文字列が mokume の名前に使える形でない (手で書き換えた・壊れた `Package.resolved`)。
        /// **弾いた値を持つ** — 人が端末で読む `doctor` だけが値を名乗る (``shown(_:limit:)``)。
        /// **MCP の答えには値を出さない**: `Package.resolved` は第三者のリポジトリから来うる文字列で、
        /// LLM のクライアントが読む文に入れたくない。SwiftPM がこの形を受けるかどうかは、ここでは決めつけない
        /// (版は SemVer で落とすが、改訂は文字列のまま受けるだけで、弾く保証は無い)。
        case malformed(Pin)
        /// `Package.swift` が無い。スケッチの場所で立っていない。
        case noPackage
    }

    /// mokume の pin が引けない理由 (``State/notPinned(_:)``)。**読めた事実だけで分ける** (#3419)。
    enum Unpinned: Equatable {
        /// `Package.resolved` に `mokume` の pin も、ほかの pin も無い。宣言は読んでいない。パスで指した依存は
        /// pin を持たないので、本体の開発のときもこの形になる。
        case noPin
        /// `mokume` の pin が無く、宣言 (`Package.swift`) を読めなかったので、別の名前の依存 (fork・ミラー) が
        /// mokume かを決められない。`toolchain` は、読めなかったのが道具立てが使えない・古いためと分かったときの
        /// 理由の 1 文 (``Toolchain/reason(for:)``)。分からなければ `nil` (#4263)。
        case declarationUnread(toolchain: String?)
        /// 宣言のどの依存も product ``product`` を引いていない。
        case notDeclared
        /// product ``product`` を、どのパッケージかを名指さずに引いている (`dependencies: ["mokume"]`・`package:` の
        /// 無い `.product(name: "mokume")`)。どの依存かを宣言だけでは決められない。
        case providerUnnamed
        /// product ``product`` を引く依存はちょうど 1 つだが、その pin が無い。`path` はパスで指した依存か
        /// (パスの依存は pin を持たない)。
        case providerNotPinned(identity: String, path: Bool)
        /// 2 つ以上の依存が product ``product`` を引いている (identity の昇順)。どちらとも決めない。
        case ambiguous([String])
    }

    /// 依存の版の状態。pin が読めればそれが先で、読めなければ置かれているファイルから分ける。
    ///
    /// **pin の文字列が版・改訂の形でないものは `.malformed` にする** (``isVersion(_:)``・``isRevision(_:)``)。
    /// 名前に使うと `/` や `..` で置き場の外を指すので、鍵にもパスにも使わない。
    ///
    /// - Parameter declaration: 宣言をどう得るか (``Declaration``)。**呼び手が既に読んだ (読もうとした) なら渡す** —
    ///   `dump-package` を重ねて起こさない (#3984・#1067)。
    static func state(forPackageAt package: URL, declaration: Declaration = .notRead()) -> State {
        let reason: Unpinned
        switch lookup(forPackageAt: package, declaration: declaration) {
        case .pinned(.version(let version)): return .version(version)
        case .pinned(.revision(let revision)): return .revision(revision)
        case .malformed(let pin): return .malformed(pin)
        case .absent(let unpinned): reason = unpinned
        }
        let manager = FileManager.default
        guard manager.fileExists(atPath: package.appendingPathComponent("Package.swift").path)
        else { return .noPackage }
        let resolved = package.appendingPathComponent("Package.resolved")
        guard manager.fileExists(atPath: resolved.path) else { return .unresolved }
        // pin が引けなかったのは、読めたうえで無いのか、そもそも読めないのかのどちらか
        return SwiftPM.read(SwiftPM.Resolved.self, at: resolved) == nil ? .unreadable : .notPinned(reason)
    }

    /// 解決された版。読めなければ `nil`。
    ///
    /// 形式は SwiftPM の版 2 以降 (`pins` が根にある) を読む。ひな形は tools-version 6.2 を
    /// 宣言するので、それより古い形式は書かれない。
    ///
    /// - Parameter declaration: ``state(forPackageAt:declaration:)`` と同じ。
    static func resolved(forPackageAt package: URL, declaration: Declaration = .notRead()) -> String? {
        if case .version(let version) = pin(forPackageAt: package, declaration: declaration) { return version }
        return nil
    }

    /// 何で固定されているか。固定が読めなければ (形が版・改訂でないものも) `nil`。
    ///
    /// - Parameter declaration: ``state(forPackageAt:declaration:)`` と同じ。
    static func pin(forPackageAt package: URL, declaration: Declaration = .notRead()) -> Pin? {
        if case .pinned(let pin) = lookup(forPackageAt: package, declaration: declaration) { return pin }
        return nil
    }

    /// pin の引き方。**版・改訂の文字列は、名前に使う前にここで検める。**
    private enum Lookup {
        case pinned(Pin)
        /// mokume の pin が引けない (`Package.resolved` が無い・読めない場合も。そのときの理由は ``Unpinned/noPin``)。
        case absent(Unpinned)
        /// pin はあるが、版・改訂の形でない (手で書き換えた・壊れた `Package.resolved`)。弾いた値を持つ。
        case malformed(Pin)
    }

    private static func lookup(forPackageAt package: URL, declaration: Declaration) -> Lookup {
        let url = package.appendingPathComponent("Package.resolved")
        guard let resolved = SwiftPM.read(SwiftPM.Resolved.self, at: url) else { return .absent(.noPin) }
        let pinned: String
        switch pinnedIdentity(in: resolved, forPackageAt: package, declaration: declaration) {
        case .success(let identity): pinned = identity
        case .failure(let reason): return .absent(reason.unpinned)
        }
        // 版が在るのに形が違うなら、改訂へ落とさず弾く (版で固定した pin は改訂も持つ)
        if let version = resolved.version(of: pinned) {
            return isVersion(version) ? .pinned(.version(version)) : .malformed(.version(version))
        }
        if let revision = resolved.revision(of: pinned) {
            return isRevision(revision) ? .pinned(.revision(revision)) : .malformed(.revision(revision))
        }
        return .absent(.noPin)
    }

    /// ``Unpinned`` を `Result` の失敗に載せる包み。
    private struct UnpinnedReason: Error { let unpinned: Unpinned }

    /// mokume の pin の identity。**どの依存を mokume と見るかは、ここだけで決める** (#4199)。
    ///
    /// - identity が ``identity`` の pin があれば、それ (雛形の形。宣言は読まない)。**宣言より先に見る** —
    ///   fork を直接引き、依存の依存として本家も `Package.resolved` に載る形は、道具立てが同じ名前の target を
    ///   持つ 2 つのパッケージを 1 つのグラフに入れないので組めない (#4199)
    /// - 無ければ、宣言で product ``product`` を引いている依存の identity。fork やミラーから引くと、
    ///   identity は URL の最後の部品 (`mokume-fork`) になる。**引いている依存がちょうど 1 つのときだけ**
    ///   決める — 2 つあれば、どちらの版とも言わない
    /// - 決められなければ、その理由 (``Unpinned``)
    private static func pinnedIdentity(
        in resolved: SwiftPM.Resolved, forPackageAt package: URL, declaration: Declaration
    ) -> Result<String, UnpinnedReason> {
        if resolved.pins.contains(where: { $0.identity == identity }) { return .success(identity) }
        guard !resolved.pins.isEmpty else { return .failure(UnpinnedReason(unpinned: .noPin)) }
        let found: Provider
        switch declaration {
        case .read(let declared): found = provider(in: declared)
        case .unreadable: found = .unread(toolchain: nil)
        case .notRead(let makeProcess): found = declaredProvider(forPackageAt: package, makeProcess: makeProcess)
        }
        let reason: Unpinned
        switch found {
        case .one(let provider, let path):
            if resolved.pins.contains(where: { $0.identity == provider }) { return .success(provider) }
            reason = .providerNotPinned(identity: provider, path: path)
        case .notDeclared: reason = .notDeclared
        case .unnamed: reason = .providerUnnamed
        case .many(let providers): reason = .ambiguous(providers)
        case .unread(let toolchain): reason = .declarationUnread(toolchain: toolchain)
        }
        return .failure(UnpinnedReason(unpinned: reason))
    }

    /// mokume のライブラリの product の名前。
    static let product = "mokume"

    /// 宣言をどう得るか。
    enum Declaration {
        /// 呼び手が読んだ宣言。子は起こさない。
        case read(SwiftPM.Package)
        /// 呼び手が読もうとして読めなかった。**同じ失敗を繰り返す子は起こさず**、宣言を読めない理由にする。
        case unreadable
        /// 呼び手は読んでいない。要るときだけ ``declaredProvider(forPackageAt:timeout:makeProcess:now:)`` で読む。
        /// `makeProcess` は宣言を読む子を作る口で、**検査が替え玉の子を渡せる形にしてある。**
        case notRead(makeProcess: (URL) -> Process = dumpProcess(scratch:))

        /// 呼び手が読もうとした結果 (読めなければ `nil`) から。
        init(_ declared: SwiftPM.Package?) {
            self = declared.map { .read($0) } ?? .unreadable
        }
    }

    /// 宣言から読んだ、product ``product`` を引いている依存。
    enum Provider: Equatable {
        /// ちょうど 1 つ。identity (小文字) と、パスで指した依存か。
        case one(identity: String, path: Bool)
        /// どの依存も引いていない。
        case notDeclared
        /// パッケージを名指さずに引いている (名指した依存は無い)。
        case unnamed
        /// 2 つ以上 (identity の昇順)。
        case many([String])
        /// 宣言を読めなかった。`toolchain` は ``Unpinned/declarationUnread(toolchain:)`` と同じ。
        case unread(toolchain: String?)
    }

    /// 読んだ宣言から、product ``product`` を引いている依存を求める。子は起こさない。
    ///
    /// 名指した依存がちょうど 1 つなら、名指さない参照があってもそれにする — 道具立ては同じ product を持つ 2 つの
    /// パッケージを 1 つのグラフに入れないので、名指さない参照も同じ依存を指す。
    private static func provider(in declared: SwiftPM.Package) -> Provider {
        let (providers, unnamed) = declared.providers(ofProduct: product)
        guard let first = providers.first else { return unnamed ? .unnamed : .notDeclared }
        guard providers.count == 1 else { return .many(providers.keys.sorted()) }
        return .one(identity: first.key, path: first.value)
    }

    /// 宣言を読んで、product ``product`` を引いている依存を求める。
    ///
    /// **`swift package dump-package` を起こすのは `Package.swift` が在るときだけ** — 無い場所で打つと、
    /// 道具立ては親のディレクトリのパッケージを読みに行く。
    ///
    /// **読んだ結果は、宣言のファイル (`Package.swift` と版ごとの `Package@swift-*.swift`) の属性ごとに
    /// 持ち回る** — 起こすのは数百 ms〜数秒かかり、版は作り直しのたびと `doctor` の中で何度も読まれる。
    /// どれかを書き換え・足し・消せば読み直す (道具立ては版ごとの宣言があればそちらを読む)。**確定として持ち回るのは、
    /// 宣言を読めて答えが決まった回だけ。** 読めなかった回 (期限で殺した・起こせなかった・0 以外で終えた) は、失敗した
    /// 時刻を控えて ``failedReadInterval`` の間は同じ鍵で読み直さず、間が過ぎた後の呼びで 1 回だけ読み直す — 1 回の
    /// `doctor`・MCP の 1 回の答えの中では子は 1 回しか起きず、長く生きる `watch` や MCP は宣言を触らなくても回復する。
    ///
    /// **同時に呼ばれても、読むのは 1 本ずつ** (読む間は鍵を持ったまま)。後から来た呼びは、先の読みが控えた答えを
    /// 受ける。CLI のプロセスが扱うパッケージは高々数個なので、別のパッケージの読みも同じ鍵で待たせる。
    ///
    /// **置き場の錠を取らない。** 道具立ては置き場 (`.build`) ごとの錠を取ってから宣言を読むので、同じ場所で
    /// `swift build` や `swift test` が走っている間は待たされる — その `swift test` の中から読めば、互いを
    /// 待って止まる。宣言を読むだけなので、使い捨ての置き場 (`--scratch-path`) を渡して錠を分け、読み終えたら
    /// 消す。**待つ側も期限を持つ** (``declarationTimeout``)。越えたら子を殺し、宣言を読めない側へ倒れる。
    ///
    /// - Parameters:
    ///   - makeProcess: 置き場を受けて、宣言を読む子を作る口。**検査が替え玉の子 (決まった答えを返す・止まり続ける) を
    ///     渡し、起こした数を数える形にしてある。**
    ///   - now: いまの時刻。**検査が時計を進めるために渡せる形にしてある。**
    static func declaredProvider(
        forPackageAt package: URL, timeout: TimeInterval = declarationTimeout,
        makeProcess: (URL) -> Process = dumpProcess(scratch:),
        now: () -> DispatchTime = { DispatchTime.now() }
    ) -> Provider {
        readLock.lock()
        defer { readLock.unlock() }
        guard let stamp = ManifestStamp(of: package) else { return .unread(toolchain: nil) }
        let current = now()
        if let kept = declaredProviders.withLock({ $0[stamp.path] }), kept.stamp == stamp {
            guard let failedAt = kept.failedAt, current >= failedAt + failedReadInterval else { return kept.provider }
        }
        let kept: KeptProvider
        switch readDeclaration(of: package, timeout: timeout, makeProcess: makeProcess) {
        case .success(let declared):
            kept = KeptProvider(stamp: stamp, provider: provider(in: declared), failedAt: nil)
        case .failure(let unread):
            kept = KeptProvider(stamp: stamp, provider: .unread(toolchain: unread.toolchain), failedAt: current)
        }
        declaredProviders.withLock { $0[stamp.path] = kept }
        return kept.provider
    }

    /// 宣言を読めなかった後、同じ宣言を読み直さない間。
    static let failedReadInterval: DispatchTimeInterval = .seconds(30)

    /// 宣言を読む子を 1 本ずつにする鍵。
    private static let readLock = NSLock()

    /// 宣言を読む子を待つ上限 (秒)。読むのは 1 秒前後 (同じ機械でビルドが重なると 3 秒ほど) なので、それより
    /// 十分長く、道具が固まって見えない長さにする。
    static let declarationTimeout: TimeInterval = 15

    /// 宣言を読む子 (`swift package --scratch-path <置き場> dump-package`)。
    ///
    /// **SwiftPM のサンドボックスを外す旗 (`--disable-sandbox`) は渡さない** — 宣言はスケッチの `Package.swift` を
    /// コンパイルして走らせて読むので、`doctor`・MCP が信頼していない場所を診るときも、道具立てのサンドボックスの
    /// 中で評価させる。環境は、スケッチを組むときに `swift` を起こす所 (``RunCommand/swift(_:in:capturing:errors:running:progress:)``)
    /// と同じく親から継ぐ。標準入力は ``BundleCommand/ask(_:timeout:running:)`` が閉じる。
    nonisolated static func dumpProcess(scratch: URL) -> Process {
        let process = Process()
        process.executableURL = RunCommand.envURL
        process.arguments = ["swift", "package", "--scratch-path", scratch.path, "dump-package"]
        return process
    }

    /// 宣言を読めなかった理由。
    private struct Unread: Error {
        /// 道具立てが使えない・古いと分かったときの理由の 1 文。
        let toolchain: String?
    }

    /// 使い捨ての置き場で宣言を読む。標準エラーは捨てる — 古い形の宣言の警告を、`doctor` の出力や MCP の答えに
    /// 混ぜない (``BundleCommand/ask(_:timeout:running:)`` が捨てる)。
    ///
    /// **子が自分で 0 以外で終えたら、道具立てが使えない・古いのかを聞き直す** (``RunCommand/toolchainFailure(of:ending:diagnosing:)``)。
    /// 起こせなかった・期限で殺した回は聞き直さない。聞き直しは、宣言を読み始めてから `timeout` の締め切りまでに限る。
    private static func readDeclaration(
        of package: URL, timeout: TimeInterval, makeProcess: (URL) -> Process
    ) -> Result<SwiftPM.Package, Unread> {
        guard
            let scratch = try? FileManager.default.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: package, create: true)
        else { return .failure(Unread(toolchain: nil)) }
        defer { try? FileManager.default.removeItem(at: scratch) }
        let process = makeProcess(scratch)
        process.currentDirectoryURL = package
        // 聞き直しも含めて、呼び手の期限 (`timeout`) を越えない (読む間は ``readLock`` を持っている)
        let deadline = DispatchTime.now() + timeout
        let answer = BundleCommand.ask(process, timeout: timeout)
        if let declared = RunCommand.declaration(from: answer).package { return .success(declared) }
        guard answer.status != BundleCommand.unansweredStatus, answer.status != 0,
            let failure = RunCommand.toolchainFailure(
                of: process, ending: ChildEnding(of: process), deadline: deadline)
        else { return .failure(Unread(toolchain: nil)) }
        return .failure(Unread(toolchain: Toolchain.reason(for: failure)))
    }

    /// 宣言を読んだときの、宣言のファイルの属性。
    private struct ManifestStamp: Equatable {
        /// 1 つのファイルの属性。
        struct File: Equatable {
            let name: String
            let size: Int64
            let seconds: Int
            let nanoseconds: Int
            let number: UInt64
            let device: Int64
        }

        let path: String
        /// `Package.swift` と、版ごとの宣言 (`Package@swift-*.swift`) を名前の順に。
        let files: [File]

        /// `Package.swift` が通常のファイルとして無ければ `nil`。
        init?(of package: URL) {
            guard let main = Self.file(named: "Package.swift", in: package) else { return nil }
            let versioned = ((try? FileManager.default.contentsOfDirectory(atPath: package.path)) ?? [])
                .filter { $0.hasPrefix("Package@swift-") && $0.hasSuffix(".swift") }
                .sorted()
                .compactMap { Self.file(named: $0, in: package) }
            path = package.standardizedFileURL.path
            files = [main] + versioned
        }

        private static func file(named name: String, in package: URL) -> File? {
            var status = stat()
            guard stat(package.appendingPathComponent(name).path, &status) == 0,
                (status.st_mode & S_IFMT) == S_IFREG
            else { return nil }
            return File(
                name: name, size: Int64(status.st_size), seconds: Int(status.st_mtimespec.tv_sec),
                nanoseconds: Int(status.st_mtimespec.tv_nsec), number: UInt64(status.st_ino),
                device: Int64(status.st_dev))
        }
    }

    /// 持ち回る読みの結果。`failedAt` は読めなかった時刻 (読めて決まった回は `nil`)。
    private struct KeptProvider {
        let stamp: ManifestStamp
        let provider: Provider
        let failedAt: DispatchTime?
    }

    /// パッケージの場所ごとの、宣言から求めた依存。
    private static let declaredProviders = Mutex<[String: KeptProvider]>([:])

    /// pin が引けない理由 (``Unpinned``) の文。**読めた事実だけを言う** (#3419)。`doctor` の依存の行と MCP の
    /// 案内が使い、呼び手ごとに文の写しを持たない。「パスで指している」と言うのは、宣言でそう読めたときと、何も
    /// 読む物が無いとき (``Unpinned/noPin``) だけ。
    ///
    /// - Parameter naming: 依存の名前を出すか。名前は宣言から来るので、人が端末で読む `doctor` だけが逃がして出す
    ///   (MCP の答えには出さない — ``State/malformed(_:)`` と同じ扱い)。
    static func explanation(of reason: Unpinned, naming: Bool) -> String {
        let library = "the `\(product)` library"
        switch reason {
        case .noPin:
            return "no pin in Package.resolved (pointing at a path does this)"
        case .declarationUnread(let toolchain?):
            return "Package.resolved has no pin for `\(identity)`, and Package.swift could not be read, because "
                + toolchain
        case .declarationUnread(nil):
            return "Package.resolved has no pin for `\(identity)`, and Package.swift could not be read to tell "
                + "whether another dependency (a fork or a mirror) provides \(library)"
        case .notDeclared:
            return "no dependency in Package.swift provides \(library), and Package.resolved has no pin "
                + "for `\(identity)`"
        case .providerUnnamed:
            return "Package.resolved has no pin for `\(identity)`, and Package.swift takes \(library) without "
                + "naming its package, so which dependency provides it cannot be told from Package.swift alone"
        case .providerNotPinned(let provider, path: true):
            let named = naming ? " (`\(shown(provider))`)" : ""
            return "\(library) comes from a dependency pointed at by path\(named), which has no pin"
        case .providerNotPinned(let provider, path: false):
            let named = naming ? "`\(shown(provider))`, " : ""
            return "Package.resolved has no pin for \(named)the dependency that provides \(library) "
                + "(building the sketch writes it once the dependencies can be fetched)"
        case .ambiguous(let providers):
            let named = naming ? " (" + providers.map { "`\(shown($0))`" }.joined(separator: ", ") + ")" : ""
            return "more than one dependency provides \(library)\(named), so which pin is mokume's is not decided"
        }
    }

    /// 名前の 1 段にしてよい文字列の長さの上限 (UTF-8 のバイト数)。ファイル名は 255 バイトまでで、
    /// `mokume-api-v<版>.md` や置き場の名前の枠を足しても収まる値。版は `1.2.3`・`0.5.0-beta.1` の長さ、
    /// 改訂は 40 字 (SHA-256 でも 64 字) なので、これを超えるものは実在の値ではない。
    static let maximumLength = 128

    /// 版の形か。**先頭が数字で、数字・`.`・`-`・`+`・英字 (ASCII) だけ、``maximumLength`` 字まで**
    /// (`1.2.3`・`0.5.0-beta.1`・`1.0.0+build`)。
    ///
    /// 版は `mokume-api-v<版>.md` や置き場の名前の 1 段、資産の URL に入る。`/`・`..`・空・制御文字を通すと、
    /// 取り置きや置き場が `.mokume/reference/` や共有の根の外へ出るので、この形でない文字列は版として扱わない。
    /// **名前を作る口はどれもこの判定を通る** (``BuildDirectory/keySegment(pin:)``・取り置きの名前・資産の URL)。
    /// 道具の版 (``ToolVersion``・Homebrew の revision の `_` を許す) とは別の物で、写しではない。
    static func isVersion(_ text: String) -> Bool {
        guard text.utf8.count <= maximumLength, let first = text.unicodeScalars.first,
            ("0"..."9").contains(first)
        else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            ("0"..."9").contains(scalar) || ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
                || scalar == "." || scalar == "-" || scalar == "+"
        }
    }

    /// 改訂の形か。**16 進数の字だけ、``maximumLength`` 字まで** (リポジトリの改訂)。名前の 1 段
    /// (`rev-<先頭 12 字>`) に入るので、版と同じ理由で検める。
    static func isRevision(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= maximumLength
            && text.unicodeScalars.allSatisfy {
                ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0)
            }
    }

    /// 弾いた値を、端末に出せる形にする (`doctor` だけが使う。MCP の答えには値を出さない)。
    ///
    /// **正しい版・改訂は ASCII の英数字と `.`・`-`・`+` だけ**なので、値を出す側は「ASCII の印字できる文字のうち
    /// `` ` `` と `\` 以外はそのまま、それ以外はすべて `\u{..}`」に逃がす。囲みのバッククォートを抜けられず、
    /// 文字どおりの `\u{1b}` と本物の ESC は見分けがつき、空白の仲間 (U+00A0・U+3000)・右から左の文字・
    /// 多バイトの字も逃がされる。
    ///
    /// - Parameter limit: **逃がした後の** 字数の上限。越えたら `…` で切る (逃がした 1 字は
    ///   `\u{..}` の長さで数え、途中で割らない)。
    static func shown(_ text: String, limit: Int = 80) -> String {
        var shown = ""
        var length = 0
        for scalar in text.unicodeScalars {
            let piece =
                if (0x20...0x7e).contains(scalar.value), scalar != "`", scalar != "\\" {
                    String(scalar)
                } else {
                    "\\u{\(String(scalar.value, radix: 16))}"
                }
            if length + piece.count > limit { return shown + "…" }
            shown += piece
            length += piece.count
        }
        return shown
    }

    /// 弾いた pin の種類 (`version`・`revision`)。値は含まない。
    static func kind(of pin: Pin) -> String {
        switch pin {
        case .version: "version"
        case .revision: "revision"
        }
    }

    /// 弾いた pin を、`doctor` の文にする (`version `../../x``)。値を含むので、端末へ出す口だけが使う。
    static func describe(_ pin: Pin) -> String {
        switch pin {
        case .version(let version): "version `\(shown(version))`"
        case .revision(let revision): "revision `\(shown(revision))`"
        }
    }

    /// 弾いた理由の文 (どんな形なら受けるか)。値は含まない。
    static func rule(for pin: Pin) -> String {
        switch pin {
        case .version:
            "a version must start with a digit and contain only digits, letters, `.`, `-` and `+` (at most \(maximumLength) characters)"
        case .revision:
            "a revision must be hexadecimal digits only (at most \(maximumLength) characters)"
        }
    }
}
