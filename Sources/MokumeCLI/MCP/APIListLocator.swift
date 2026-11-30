// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import mokume

/// 公開 API の一覧の在処。
///
/// **MCP サーバでは組み立てない。** 組み立てるのは `make api-list` の仕事で、その結果は版ごとに
/// Release の資産として配られる (一覧はリポジトリへ置かない — ADR-0001 原則 8)。ここがするのは
/// 取り置きを先に見て、無ければ**依存として解決された版**のものを取ってきて取り置くことだけ。
/// 組み立てを MCP サーバの中で起こすと、1 回の呼び出しが数分のビルドになる。
///
/// 取り置きが要るのは、**MCP サーバが毎回ネットワークに依存しないため**である。手元にあるものを
/// 読める限り、飛行機の中でもスケッチは書ける。
///
/// **取り置きの名前は、依存の同一性に追随する** (``cacheURL(for:)``)。版は `mokume-api-v<版>.md`、
/// ブランチ・改訂は `mokume-api-rev-<改訂の先頭 12 字>.md` で、依存を上げれば別の名前になり、古い一覧は
/// 返らない。**追随できない (鍵が無い) 状態だけ共通名 `mokume-api.md`** を読み、そこから返す回は
/// 答えが鍵の無いことを名乗る (``Source/cached(_:keyed:)``・#3478)。
///
/// **口ごとの説明と例 (``Asset/details``・``readDetails()``) も、同じ計算で同じ版から得る** (#3420)。
/// 名前は `mokume-api-details-…json` で、鍵の分け方・取りに行く期限・版が引けない案内は索引と同じ。
/// **依存の版の資産が得られなければ失敗し、別の版 (最新・共通名の他の版) の詳細で穴埋めしない。**
struct APIListLocator {
    /// 資産の置き場。
    static let releases = "https://github.com/mokume-metal/mokume/releases/download"
    /// 依存の識別子。**完全一致で選ぶ** — 前方一致にすると、別の依存 (`mokume-*`) が先に
    /// 並んでいるときに取り違える。綴りの正典は [DependencyVersion]。
    static let identity = DependencyVersion.identity
    /// 取ってくるのを諦めるまで。MCP サーバは同期で答えるので、上限が無いと応答ごと固まる。
    /// **呼んでから返るまでの総時間**の上限で、少しずつ返し続ける応答でも越えたら取り消す
    /// (``download(_:limit:)``・#2407)。
    nonisolated static let fetchLimit: TimeInterval = 10

    /// 作業ディレクトリ (`Facets` と同じ基準)。
    let directory: URL
    /// 取ってくる手。検査から差し替える。
    var fetch: (URL) throws -> Data = { try APIListLocator.download($0) }

    /// どこから得たか。**応答に載せる** — 取り置きを読んでいるのか、いま取ってきたのかが
    /// 分からないと、古いものを新しいと信じる余地が残る。
    enum Source {
        /// 取り置きから。`keyed` は、その名前に依存の版・改訂が入っているか。**入っていない (共通名) 一覧は、
        /// 何から組んだものか分からない**ので、答えがそう名乗る (#3478)。
        case cached(URL, keyed: Bool, asset: Asset = .index)
        case downloaded(URL, from: URL)

        var text: String {
            switch self {
            case .cached(let url, let keyed, let asset):
                // 頭の `cached (…)` は変えない (検査も読み手も頭で見ている)
                keyed
                    ? "cached (\(url.path))"
                    : """
                    cached (\(url.path)) — a \(asset.noun) put here by hand, tied to no version or revision, \
                    so it may differ from the dependency in use
                    """
            case .downloaded(let url, let remote): "fetched and cached (\(remote) → \(url.path))"
            }
        }
    }

    /// 得られなかったとき。**次の一手を持つ** — MCP サーバの失敗は、そこで手が止まらない形にする。
    struct Missing: Error {
        let advice: String
        /// 得られなかった理由の種類。**答えに添える手を分けるために持つ** — 版が引けないのは
        /// MCP サーバがスケッチでない場所で立ったせいでもありうるが、取りに行けない・読めないのは
        /// 場所のせいではない (#2487)。
        var cause: Cause

        enum Cause: Equatable {
            /// 依存の版が引けない (`Package.resolved` に pin が無い)
            case versionUnknown
            /// 資産を取ってこられなかった
            case fetchFailed
            /// 取ってきたものが読めなかった
            case unreadable
        }
    }

    /// 取り置きの区画。`.mokume/` は ADR-0018 決定 2 の共通の屋根で、ひな形の `.gitignore` が
    /// 既に外している。
    ///
    /// **屋根の綴りは持たない。** 共通の屋根である以上、綴りの正典は ``WorkDirectory`` 1 つで
    /// ある — 手打ちすると、屋根を動かした日にここだけが取り残される (#814)。
    var facet: URL { WorkDirectory.facet(Self.facetName, under: directory) }

    /// 取り置きの区画の名前。
    static let facetName = "reference"

    /// 依存の版の状態。**読み方は [DependencyVersion] が持つ** (`doctor` と写しを作らない)。
    func versionState() -> DependencyVersion.State { DependencyVersion.state(forPackageAt: directory) }

    /// 取り置く・取ってくる資産の種類。**同じ版の同じ公開シンボルから組んだ 2 つ**で、取り置きの名前の鍵・
    /// 取りに行く期限・版が引けないときの案内は、どちらも同じ計算を通る。
    enum Asset: Equatable {
        /// 宣言の索引 (`mokume-api-v<版>.md`)
        case index
        /// 口ごとの説明と例 (`mokume-api-details-v<版>.json`・#3420)
        case details

        /// 名前の頭。
        var stem: String { self == .index ? "mokume-api" : "mokume-api-details" }
        /// 名前の拡張子。
        var fileExtension: String { self == .index ? "md" : "json" }
        /// 案内の主語。
        var subject: String { self == .index ? "The public API list" : "The per-symbol details of the public API" }
        /// 案内の中で指す名前。
        var noun: String { self == .index ? "list" : "details file" }
        /// 資産が付いていない版があるときの、その事情。
        var absenceNote: String {
            self == .index
                ? "the list started shipping after v0.1.0"
                : "the details file is attached to the releases that include the change that builds it (mokume PR #3602); earlier versions have none"
        }
    }

    /// 取ってきた・取り置いたものを受け入れるか。**受け入れなければ、取り置きは無いものとして取りに行く。**
    /// 受け入れるときは、判定で読んだ値をそのまま持ち帰る (同じものを 2 度読まない)。
    enum Reading<Value> {
        case accepted(Value)
        /// `detail` は、読めなかった理由 (案内に添える)
        case rejected(detail: String?)
    }

    /// 取れなかったことを覚えておく長さ (秒)。**5 分。**
    ///
    /// 長さの根拠: リリースは `release` ジョブの後に `api-surface` ジョブが資産を付けるので、出た直後の数分は
    /// 本物の版でも資産が 404 になる (`release.yml`)。そのウィンドウで 1 度引いた失敗を寿命の間ずっと覚えると、資産が
    /// 付いた後も 404 のままになる。かといって短すぎると、`symbol` のたびに最大 ``fetchLimit`` 秒の取り直しが
    /// 戻る。一過性の失敗 (時間切れ・名前解決) も同じ長さで済む。
    nonisolated static let failureMemory: TimeInterval = 300

    /// MCP サーバ (プロセス) が、少しの間だけ覚えておくこと。**値型の `APIListLocator` を複製しても同じものを見る。**
    /// 覚えるのは ``APIListLocator/failureMemory`` 秒で、過ぎたら忘れて取りに行く。
    ///
    /// - 詳細の取得の失敗 (1.8 MB を取りに行く回の失敗) — 同じ宛先を `symbol` のたびに取り直すと、
    ///   そのたびに最大 ``APIListLocator/fetchLimit`` 秒、応答ごと止まる。取り置きが後から置かれたときは、
    ///   取りに行く前に取り置きを見るので、覚えていても読める。
    /// - 索引を取れなかったこと — 詳細の失敗に「索引は引ける」と添えるか決めるための手掛かり。
    ///   **確かめのために取りに行くことはしない** (応答がさらに最大 ``APIListLocator/fetchLimit`` 秒止まる)。
    final class Memory: @unchecked Sendable {
        private let lock = NSLock()
        private let now: @Sendable () -> Date
        private var failures: [URL: (missing: Missing, at: Date)] = [:]
        private var indexFailures: [String: Date] = [:]

        /// - Parameter now: 時計。検査が期限の前後を作るために差し替える。
        init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

        private func fresh(_ at: Date) -> Bool { now().timeIntervalSince(at) < APIListLocator.failureMemory }

        func failure(of remote: URL) -> Missing? {
            lock.lock()
            defer { lock.unlock() }
            guard let found = failures[remote] else { return nil }
            if fresh(found.at) { return found.missing }
            failures[remote] = nil
            return nil
        }

        func remember(_ missing: Missing, of remote: URL) {
            lock.lock()
            defer { lock.unlock() }
            failures[remote] = (missing, now())
        }

        func indexFailed(at cache: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard let at = indexFailures[cache] else { return false }
            if fresh(at) { return true }
            indexFailures[cache] = nil
            return false
        }

        func rememberIndexFailure(at cache: String) {
            lock.lock()
            defer { lock.unlock() }
            indexFailures[cache] = now()
        }
    }

    /// 覚えておくこと。検査が時計を差し替えられるよう、組み立てで渡せる。
    var memory = Memory()

    /// 一覧を読む。
    func read() throws -> (text: String, source: Source) {
        let found = try obtain(.index) { data, _ in
            if let text = String(data: data, encoding: .utf8), !text.isEmpty { .accepted(text) }
            else { .rejected(detail: "it is empty or not UTF-8 text") }
        }
        return (found.value, found.source)
    }

    /// 索引が引けるかの見込み。
    enum IndexOutlook: Equatable {
        /// 取り置きがあり、取りに行かずに読める
        case readable
        /// 取り置きは無く、最近取れなかった
        case unreadable
        /// 取り置きは無く、取れるかは分からない
        case unknown
    }

    /// 索引が引けるかの見込み。**詳細の失敗に「索引は引ける」と添えるか決めるための、取りに行かない確かめ。**
    /// `obtain` と同じ順 — 取り置きを先に見て、無ければ覚えている失敗を見る (後から取り置かれた索引は、覚えていても読める)。
    func indexOutlook() -> IndexOutlook {
        let state = versionState()
        let cache = cacheURL(for: state)
        if let data = try? Data(contentsOf: cache), let text = String(data: data, encoding: .utf8), !text.isEmpty {
            return .readable
        }
        return memory.indexFailed(at: cache.path) ? .unreadable : .unknown
    }

    /// 口ごとの詳細を読む。**取り置きの名前・取りに行く期限・版が引けない案内は一覧と同じ計算を通り**、
    /// 依存の版の資産が得られなければ失敗する — **別の版の詳細で穴埋めしない** (#3420)。
    ///
    /// 版・改訂の鍵で読んだ資産は、`version` が案内の渡す綴り (`v0.2.0`・`rev-…`) と一致するものだけ受け入れる
    /// (ファイル名が合っていても、中身が別の版・改訂のものなら返さない)。鍵の無い共通名は突き合わせる相手が無い。
    func readDetails() throws -> (details: APIDetails, source: Source) {
        let found = try obtain(.details) { (data: Data, state: DependencyVersion.State) -> Reading<APIDetails> in
            switch APIDetails.parse(data) {
            case .failure(let failure): return .rejected(detail: failure.reason)
            case .success(let details):
                if let label = Self.versionLabel(state), details.version != label {
                    return .rejected(
                        detail: "it was built for \(details.version), not for the dependency (\(label))")
                }
                return .accepted(details)
            }
        }
        return (found.value, found.source)
    }

    /// 資産を得る。取り置きを先に見て、無ければ**依存として解決された版**のものを取ってきて取り置く。
    private func obtain<Value>(
        _ asset: Asset, reading: (Data, DependencyVersion.State) -> Reading<Value>
    ) throws -> (value: Value, source: Source) {
        let state = versionState()
        let version: String? = if case .version(let found) = state { found } else { nil }
        let cache = cacheURL(for: state, asset: asset)
        // 置いてあるのに受け入れられなかったもの。**取れなかった回の案内に、どのファイルがなぜ使えなかったかを名乗る**
        var unusable = ""
        if let data = try? Data(contentsOf: cache), !data.isEmpty {
            switch reading(data, state) {
            case .accepted(let value): return (value, .cached(cache, keyed: Self.isKeyed(state), asset: asset))
            case .rejected(let detail):
                unusable =
                    "\n\nA \(asset.noun) is kept at \(cache.path), but it could not be used"
                    + (detail.map { ": \($0)" } ?? "") + "."
            }
        }
        // **版の形でなければ取りに行かない** (``DependencyVersion/isVersion(_:)``)。URL を作れない版も同じ
        guard let version, let remote = Self.assetURL(version: version, asset: asset) else {
            throw Missing(advice: unknownVersionAdvice(state, asset: asset) + unusable, cause: .versionUnknown)
        }
        // 詳細は、前に取れなかった宛先を打ち直さない (打ち直すたびに応答ごと止まる)
        let remembered =
            "\n\nThis failure is remembered for \(Int(Self.failureMemory / 60)) minutes, so asking again before then does not retry the download."
        if asset == .details, let before = memory.failure(of: remote) {
            throw Missing(advice: before.advice + unusable + remembered, cause: before.cause)
        }
        func fail(_ missing: Missing) -> Missing {
            if asset == .details {
                memory.remember(missing, of: remote)
                return Missing(advice: missing.advice + unusable + remembered, cause: missing.cause)
            }
            memory.rememberIndexFailure(at: cache.path)
            return Missing(advice: missing.advice + unusable, cause: missing.cause)
        }
        let data: Data
        do {
            data = try fetch(remote)
        } catch {
            throw fail(
                Missing(
                    advice: advice(
                        reason: """
                            Could not fetch the asset for this version (\(remote)): \(error)
                            Besides having no network, this also happens when **that version has no
                            such asset attached** (\(asset.absenceNote)).
                            """, asset: asset, state: state),
                    cause: .fetchFailed))
        }
        let value: Value
        switch reading(data, state) {
        case .accepted(let accepted): value = accepted
        case .rejected(let detail):
            throw fail(
                Missing(
                    advice: advice(
                        reason: "what came back could not be read (\(remote))" + (detail.map { ": \($0)" } ?? ""),
                        asset: asset, state: state),
                    cause: .unreadable))
        }
        // 取り置けなくても、いま得たものは返す。**答えを返すほうが先** (ADR-0018 決定 3)
        try? AtomicFile.write(data, to: cache)
        return (value, .downloaded(cache, from: remote))
    }

    /// 依存として解決された版。パスで指しているときは pin が無いので `nil`。
    ///
    /// **読み方は [DependencyVersion] が持つ。** 切り分けの口も同じものを読むので、
    /// 実装は 1 つにする。
    func resolvedVersion() -> String? { DependencyVersion.resolved(forPackageAt: directory) }

    /// 取り置きの置き場。**名前は依存の同一性から作る** — 版は `mokume-api-v<版>.md`、ブランチ・改訂は
    /// `mokume-api-rev-<先頭 12 字>.md` (12 字の計算は ``BuildDirectory/revisionSegment(_:)`` のもの)。
    /// 鍵にできるものが無い状態 (パスで指す・未解決・読めない・`Package.swift` が無い) は、
    /// **手で置くための枠**の共通名 `mokume-api.md` を指す。
    ///
    /// **読む側 (``read()``) も案内の `OUT=` も、この 1 つの計算を通る。** 改訂の名前が無いときに共通名へ
    /// 落ちて読むと、前の改訂の一覧を今のものとして返す (#3478)。
    ///
    /// 口ごとの詳細 (`asset: .details`) も同じ鍵で名前を分ける (`mokume-api-details-v<版>.json`・
    /// `mokume-api-details-rev-<先頭 12 字>.json`・共通名 `mokume-api-details.json`)。
    func cacheURL(for state: DependencyVersion.State, asset: Asset = .index) -> URL {
        facet.appendingPathComponent(Self.keyedName(for: state, asset: asset) ?? Self.sharedName(of: asset))
    }

    /// 鍵の無い取り置きの共通名 (手で置くための枠)。
    static let sharedName = sharedName(of: .index)

    /// 資産の種類ごとの共通名。
    static func sharedName(of asset: Asset) -> String { "\(asset.stem).\(asset.fileExtension)" }

    /// 取り置きの名前に、依存の版・改訂が入るか。
    static func isKeyed(_ state: DependencyVersion.State) -> Bool { keyedName(for: state) != nil }

    /// 版・改訂が入る取り置きの名前。**名前の 1 段にしてよい形でなければ `nil`** (``DependencyVersion/isVersion(_:)``・
    /// ``DependencyVersion/isRevision(_:)``) — 状態を作る側が検めているが、名前を作るここでも同じ判定を通す (#3535)。
    /// ``cacheURL(for:)`` と ``isKeyed(_:)`` はこれ 1 つから決まるので、名前と「鍵が入るか」は食い違わない。
    private static func keyedName(for state: DependencyVersion.State, asset: Asset = .index) -> String? {
        switch state {
        case .version(let version) where DependencyVersion.isVersion(version):
            "\(asset.stem)-v\(version).\(asset.fileExtension)"
        case .revision(let revision) where DependencyVersion.isRevision(revision):
            "\(asset.stem)-\(BuildDirectory.revisionSegment(revision)).\(asset.fileExtension)"
        case .version, .revision, .unresolved, .notPinned, .unreadable, .malformed, .noPackage: nil
        }
    }

    /// 資産の在処。タグは版に `v` を付けたもの。**版の形でなければ (URL を作れなければ) `nil`** — 取りに行かない。
    static func assetURL(version: String, asset: Asset = .index) -> URL? {
        guard DependencyVersion.isVersion(version) else { return nil }
        return URL(string: "\(releases)/v\(version)/\(asset.stem)-v\(version).\(asset.fileExtension)")
    }

    /// 版が引けなかった理由ごとの答え (#3419)。**`Cannot tell which version is depended on` の
    /// 段落は理由が違っても同じ文**で、続きがその理由に合う一手になる (その前の 1 行目は、
    /// 解決するだけで直る `.unresolved` だけ `not available yet.`)。本体の開発の手順
    /// (`make api-list`) を先に出すのは、本体の開発を示す事実がある回だけ。確かめられない回は、
    /// 条件をつけて両方を示す。
    ///
    /// **依存を解決する手は、道具の既定と同じ置き場を使うものだけを勧める。** 裸の
    /// `swift package resolve` は `--scratch-path` を渡さないので、スケッチ直下に約 200MB の
    /// `.build/` を作る。`run` / `watch` は解決を共有の置き場 (`BuildDirectory.resolveSegment`) へ
    /// 固定しているので、`Package.resolved` だけがスケッチ直下にでき、`.build/` は作られない。
    func unknownVersionAdvice(_ state: DependencyVersion.State, asset: Asset) -> String {
        let body = unknownVersionBody(state, asset: asset)
        // 詳細を組む手は、鍵の無い状態では中身が作業ツリーのものになる。名乗る (手を示す回だけ)
        guard asset == .details, body.contains("make api-list") else { return body }
        return "\(body)\n\n\(checkoutNote(for: state))"
    }

    private func unknownVersionBody(_ state: DependencyVersion.State, asset: Asset) -> String {
        let (subject, noun) = (asset.subject, asset.noun)
        let head = "Cannot tell which version is depended on"
        // 案内のコマンドは `GivenPath.shellWord` で包む。二重引用は `$` と `` ` `` を解く
        let run = "\(Command.name) run \(GivenPath.shellWord(directory))"
        let makeList = buildCommand(for: asset, state: state)
        switch state {
        case .unresolved:
            return """
                \(subject) is not available yet.

                \(head): this sketch has not resolved its dependencies yet
                (there is no `Package.resolved`), which is normal right after
                `\(Command.name) new`. Build it once — `\(Command.name) run` and `\(Command.name) watch`
                resolve the dependencies as part of building, in the shared build directory
                (not under the sketch) — then ask again; the \(noun) for the resolved version
                is fetched and kept:

                  \(run)

                If the sketch points at mokume by path (while developing mokume), there is no version
                to resolve. Build the \(noun) in the mokume repository and put it here instead:

                  \(makeList)
                """
        // 理由の文は `doctor` と同じ 1 か所が作る。依存の名前 (宣言から来る) は MCP の答えには出さない。
        // パスで指していると言えるのは、宣言でそう読めたときと、何も読む物が無いときだけ (#4199)
        case .notPinned(let reason):
            let path: String
            switch reason {
            case .noPin, .providerNotPinned(_, path: true):
                path = "That is how it looks when the sketch points at mokume by path (while developing\nmokume): build"
            default:
                path = "If the sketch points at mokume by path (while developing mokume), build"
            }
            return """
                \(subject) is not available here.

                \(head): \(DependencyVersion.explanation(of: reason, naming: false)).
                \(path) the \(noun) in the mokume repository and put it here, and it is
                returned from then on:

                  \(makeList)

                If the dependency on mokume was added or changed recently, build the sketch
                again (it resolves the dependencies) and ask again:

                  \(run)
                """
        case .unreadable:
            return """
                \(subject) is not available here.

                \(head): `Package.resolved` is there but could not be read
                (damaged, or in a form this tool does not know), so whether it pins
                `\(Self.identity)` is unknown. If it is damaged, remove it, build the sketch
                (it writes the file again) and ask again:

                  \(run)

                If the sketch points at mokume by path (while developing mokume), build the \(noun)
                in the mokume repository and put it here instead:

                  \(makeList)
                """
        case .revision(let revision):
            let segment = BuildDirectory.revisionSegment(revision)
            // 共通名に一覧が在っても、改訂の鍵を持たないので読まない。**読まないことを、答えが名乗る** (#3478)
            let shared = facet.appendingPathComponent(Self.sharedName(of: asset))
            let sharedNote =
                if let text = try? String(contentsOf: shared, encoding: .utf8), !text.isEmpty {
                    """


                    A \(noun) is kept under the shared name (\(shared.path)), but that name carries no
                    revision, so it is not read for a pinned revision. Put the \(noun) for this revision
                    under the name above instead.
                    """
                } else { "" }
            return """
                \(subject) is not available here.

                \(head): `\(Self.identity)` is pinned to a branch or revision
                (\(segment)), not to a release, and the \(noun) is published per release.
                Depend on a release version and build the sketch again, or build the \(noun) from the
                revision in use in the mokume repository and put it here (the file name carries the
                revision, so a \(noun) kept for another revision is never returned for this one):

                  \(buildCommand(for: asset, state: state, version: segment))\(sharedNote)
                """
        case .malformed(let pin):
            // **どんな形なら受けるかだけを名乗り、弾いた値は出さない。** この答えは LLM のクライアントが読み、
            // `Package.resolved` は第三者のリポジトリから来うる。値は人が端末で読む `doctor` が見せる。
            // 壊れているとも、パスで指しているとも決めつけない
            return """
                \(subject) is not available here.

                \(head): the pin for `\(Self.identity)` in `Package.resolved` is not in a form this tool can use
                as a name (\(DependencyVersion.rule(for: pin))). The value is shown by
                `\(Command.name) doctor \(GivenPath.shellWord(directory))`. SwiftPM's own commands (`resolve`, `update`) stop on
                such a file and do not rewrite it, so fix the pin by hand: set the `version` (or `revision`) of the
                `\(Self.identity)` pin in `Package.resolved` to a correct value, then ask again. If that is not
                possible, remove `Package.resolved` and build the sketch (it writes the file again); that also
                drops the pins of the other dependencies, so they may move to other versions:

                  \(run)

                If the sketch points at mokume by path (while developing mokume), build the \(noun)
                in the mokume repository and put it here instead:

                  \(makeList)
                """
        case .noPackage:
            return """
                \(subject) is not available here.

                \(head): there is no `Package.swift` in \(directory.path) to read it from.
                """
        case .version:
            // 版があるときはここへ来ない
            return advice(reason: head, asset: asset)
        }
    }

    /// 本体のリポジトリで一覧を組み立てて、取り置きの場所へ置く手。
    ///
    /// `version` を渡すと、組み上がる一覧の見出し (`# mokume <version> の公開 API`) にそれが出る。改訂のときは
    /// 改訂の名前を渡す — 名前だけでなく、中身も、どの改訂のものかを名乗る (#3478)。
    static func buildCommand(cache: URL, version: String? = nil) -> String {
        let pin = version.map { " VERSION=\(GivenPath.shellWord(quoting: $0))" } ?? ""
        return "make api-list OUT=\(GivenPath.shellWord(cache))\(pin)"
    }

    /// `asset` を取り置きの場所へ置く手。
    ///
    /// **詳細の手は、索引の取り置きを書き換えない** — 索引は `OUT=/dev/null` へ捨てる (組み立てが開発版の中身で、
    /// 取得済みの正しい索引を上書きすると、版が合わなくなる)。詳細には版の名乗りを渡し、中身が依存の版のものに見える
    /// ようにする。鍵の無い状態は名乗れる版が無く、中身は組んだ作業ツリーのものになる (``checkoutNote(for:)``)。
    private func buildCommand(for asset: Asset, state: DependencyVersion.State, version: String? = nil) -> String {
        switch asset {
        case .index:
            return Self.buildCommand(cache: cacheURL(for: state), version: version)
        case .details:
            let label = version ?? Self.versionLabel(state)
            let pin = label.map { " VERSION=\(GivenPath.shellWord(quoting: $0))" } ?? ""
            return "make api-list OUT=/dev/null DETAILS=\(GivenPath.shellWord(cacheURL(for: state, asset: .details)))\(pin)"
        }
    }

    /// 組み立てに名乗らせる版の綴り。鍵にできない状態は `nil`。
    private static func versionLabel(_ state: DependencyVersion.State) -> String? {
        switch state {
        case .version(let version) where DependencyVersion.isVersion(version): "v\(version)"
        case .revision(let revision) where DependencyVersion.isRevision(revision):
            BuildDirectory.revisionSegment(revision)
        default: nil
        }
    }

    /// 詳細を組む手の注意。**組んだ作業ツリーの中身になる**ので、版・改訂で鍵が付く回はその版・改訂の
    /// 作業ツリーで走らせ、鍵の無い回は中身がその作業ツリーのものだと名乗る。索引の取り置きには触れない。
    private func checkoutNote(for state: DependencyVersion.State) -> String {
        switch state {
        case .version(let version) where DependencyVersion.isVersion(version):
            "Run it in a mokume checkout of the tag v\(version): the file describes the checkout it is built from. The list kept here is left as it is."
        case .revision(let revision) where DependencyVersion.isRevision(revision):
            "Run it in a mokume checkout of that revision: the file describes the checkout it is built from. The list kept here is left as it is."
        default:
            "The file describes the checkout it is built from, so it may differ from the dependency in use. The list kept here is left as it is."
        }
    }

    /// 得られなかった理由と、そこからの一手。
    private func advice(reason: String, asset: Asset, state: DependencyVersion.State? = nil) -> String {
        let state = state ?? versionState()
        let note = asset == .details ? "\n\n\(checkoutNote(for: state))" : ""
        return """
            \(asset.subject) is not available here.

            \(reason)

            Build it in the mokume repository and put it here, and it is returned from then on:

              \(buildCommand(for: asset, state: state))\(note)
            """
    }

    /// 既定の取り方。
    ///
    /// **状態を見る。** 見ないと、資産の無い版で返る 404 の本文をそのまま一覧として
    /// 取り置いてしまう。
    ///
    /// **期限は呼んでから返るまでの総時間で数える** (#2407)。MCP サーバは同期で答えるので、取ってくる
    /// 間は MCP の応答ごと固まる。`URLRequest.timeoutInterval` は音沙汰の無い間の期限で、データが
    /// 届くたびに数え直すので、少しずつ返し続ける応答には切れない。だから待つ側も `limit` で
    /// 諦め、取り消して失敗を投げる。要求の期限も同じ値にする — 何も返さない応答でどちらが先に
    /// 切れても、同じ失敗 (``failure(of:limit:)``) になる。
    ///
    /// - Parameter limit: 取ってくるのを諦めるまで。製品の経路では ``fetchLimit`` のまま。
    ///   **検査だけが縮める** — 期限を越える応答を作る検査が、毎回 10 秒待たずに済むように。
    nonisolated static func download(_ url: URL, limit: TimeInterval = fetchLimit) throws -> Data {
        // 受け取りの仕事と待つ側の間で結果を渡す箱。**書くのは受け取りの仕事が 1 度だけで、
        // 読むのは合図を待った後だけ** — 合図が前後を決めるので、錠は要らない。期限で諦めた
        // ときは読まない (取り消した受け取りも後から書くが、もう誰も見ない)
        final class Box: @unchecked Sendable {
            var outcome: Result<Data, Error> = .failure(FetchFailure("no response came back"))
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = limit
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }
            if let error {
                box.outcome = .failure(failure(of: error, limit: limit))
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                box.outcome = .failure(FetchFailure("the response was \(status)"))
                return
            }
            box.outcome = .success(data ?? Data())
        }
        let deadline = DispatchTime.now() + limit
        task.resume()
        guard semaphore.wait(timeout: deadline) == .success else {
            task.cancel()
            throw overdue(limit: limit)
        }
        return try box.outcome.get()
    }

    /// 期限 `limit` の間に答えが完結しなかったときの失敗。
    ///
    /// 待つ側が期限で諦めたときと、受け口の時計が切れたとき (``failure(of:limit:)``) の両方が
    /// これを投げる。文面は「`limit` の間に答えが完結しなかった」とだけ名乗り、どちらの時計が
    /// 切れたか (呼んでからの総時間か、音沙汰の無い間か) は言わない — どちらが切れても
    /// 偽りにならない言い方である。
    nonisolated static func overdue(limit: TimeInterval) -> FetchFailure {
        // 整数の秒は小数点なしで書く。`Int(limit)` は無限大・非数・Int に収まらない値で落ちるので、
        // 収まる範囲の有限の値だけ変換する (今の呼び元は有限の 10 秒だが、落ちる口を残さない)
        let seconds = limit.isFinite && abs(limit) < 1e15 && limit == limit.rounded() ? "\(Int(limit))" : "\(limit)"
        return FetchFailure("no complete answer came back within \(seconds) seconds")
    }

    /// 受け口が投げた誤りを、失敗にする。**受け口の時間切れ (`URLError.timedOut`) は
    /// ``overdue(limit:)`` に畳む。** 他の誤りは、受け口が名乗った事情をそのまま渡す。
    ///
    /// 受け口の時計 (`URLRequest.timeoutInterval`、音沙汰の無い間) は `limit` に揃えてある。
    /// 切れたのなら、呼んでから `limit` 以上経って、答えはまだ完結していない。
    nonisolated static func failure(of error: any Error, limit: TimeInterval) -> any Error {
        guard (error as? URLError)?.code == .timedOut else { return error }
        return overdue(limit: limit)
    }

    nonisolated struct FetchFailure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
