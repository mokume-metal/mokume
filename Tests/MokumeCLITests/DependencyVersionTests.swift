// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing

@testable import MokumeCLI

/// 依存として解決されている版 (#684)。
///
/// **持たないと言うなら、いくつなのかも言う。** 面を持たない理由に当たった人が、
/// どこまで上げればよいかを知るために要る。
@Suite("依存している版")
struct DependencyVersionTests {
    private func makePackage(_ resolved: String?) throws -> URL {
        let root = try TestScratch.directory("mokume-version")
        if let resolved {
            try Data(resolved.utf8).write(to: root.appendingPathComponent("Package.resolved"))
        }
        return root
    }

    @Test("pin から版を読む")
    func readsTheVersionFromThePin() throws {
        let root = try makePackage(
            #"{"pins":[{"identity":"mokume","state":{"version":"0.5.0"}}],"version":3}"#)
        #expect(DependencyVersion.resolved(forPackageAt: root) == "0.5.0")
    }

    /// **完全一致で選ぶ。** 前方一致にすると、別の依存を取り違える。
    @Test("名前の似た別の依存を取り違えない")
    func doesNotConfuseANeighbouringDependency() throws {
        let root = try makePackage(
            #"{"pins":[{"identity":"mokume-syphon","state":{"version":"0.2.0"}}],"version":3}"#)
        #expect(DependencyVersion.resolved(forPackageAt: root) == nil)
    }

    /// **断定できないときは断定しない。** パスで指した依存には pin が無い (開発中の形)。
    @Test("読めなければ、版を名乗らない")
    func staysSilentWhenItCannotTell() throws {
        #expect(DependencyVersion.resolved(forPackageAt: try makePackage(nil)) == nil)
        #expect(DependencyVersion.resolved(forPackageAt: try makePackage("こわれている")) == nil)
    }

    /// **持たないと言うなら、いくつなのかも言う。**
    @Test("面を持たないと名乗る行に、いまの版が出る")
    func namesTheVersionBesideTheMissingFacet() throws {
        let consumer = try ConsumerFixture.make(facets: ["observe"])
        try Data(#"{"pins":[{"identity":"mokume","state":{"version":"0.1.0"}}],"version":3}"#.utf8)
            .write(to: consumer.work.appendingPathComponent("Package.resolved"))

        let document = StartupReadsReport.document(
            base: consumer.work, given: false, package: consumer.work)
        #expect(document.contains("mokume 0.1.0 does not have this facet"))
    }

    /// **版が読めなくても、持たないことは言える。** 断定できないのは版のほうだけである。
    @Test("版が読めなければ、版を名乗らずに持たないとだけ言う")
    func stillNamesTheMissingFacetWithoutAVersion() throws {
        let consumer = try ConsumerFixture.make(facets: ["observe"])
        let document = StartupReadsReport.document(
            base: consumer.work, given: false, package: consumer.work)
        #expect(document.contains("the mokume you depend on does not have this facet"))
    }

    /// 切り分けの口は、読めた版をそのまま出し、読めなければ「判定できず」と言う。
    @Test("切り分けの口が、依存している版を並べる")
    func theDoctorListsTheDependencyVersion() {
        let place = URL(fileURLWithPath: "/tmp/sketch", isDirectory: true)
        let known = DoctorCommand.stateLines(
            .init(place: place, hasPackage: true, buildDirectory: place.appendingPathComponent(".build"), dependency: "0.5.0"))
        #expect(known.contains { $0.contains("mokume dependency: 0.5.0") })

        let unknown = DoctorCommand.stateLines(
            .init(place: place, hasPackage: true, buildDirectory: place.appendingPathComponent(".build"), dependency: nil))
        #expect(
            unknown.contains {
                $0.contains("mokume dependency") && $0.contains(DoctorCommand.unknown)
            })
    }

    // MARK: - 道具の版との突き合わせ (#1230)

    private static let place = URL(fileURLWithPath: "/tmp/sketch", isDirectory: true)

    private func lines(dependency: String?, tool: String?) -> [String] {
        DoctorCommand.stateLines(
            .init(
                place: Self.place, hasPackage: true, buildDirectory: nil,
                dependency: dependency, tool: tool))
    }

    /// Homebrew の 0.5.0 で作ったスケッチが 0.6.0 を解決し、観測面が黙った (#969)。
    /// **エラー文が「doctor が名乗る」と案内している以上、機械が名指しする。**
    @Test("道具の版と食い違うと、依存の行がそれを名指しする")
    func namesAMismatchBetweenToolAndDependency() {
        let mismatched = lines(dependency: "0.6.0", tool: "0.5.0")
        let line = mismatched.first { $0.hasPrefix("mokume dependency:") }
        #expect(
            line
                == "mokume dependency: 0.6.0 — does not match this tool (0.5.0); "
                + "a sketch and a tool from different versions can leave facets silent")
        // **行を増やさずに言う。** 別の行にすると、揃っているときとの差が行数に出る
        #expect(mismatched.count == lines(dependency: "0.6.0", tool: "0.6.0").count)
    }

    @Test("揃っているときは、食い違いを言わない")
    func staysSilentWhenTheyMatch() {
        #expect(lines(dependency: "0.6.0", tool: "0.6.0").contains("mokume dependency: 0.6.0"))
    }

    /// formula を作り直しただけの revision (`_1`) は、中身の版を変えない。
    @Test("Homebrew の revision が付いていても、同じ版なら食い違いを言わない")
    func ignoresTheHomebrewRevision() {
        #expect(lines(dependency: "0.7.1", tool: "0.7.1_1").contains("mokume dependency: 0.7.1"))
        #expect(!DoctorCommand.sameRelease("0.7.1", "0.7.2_1"))
    }

    /// **断定できないときは断定しない。** 手元ビルドの道具は版を持たない。
    @Test("道具の版が読めなければ、食い違いを言わない")
    func staysSilentWhenTheToolVersionIsUnknown() {
        #expect(lines(dependency: "0.6.0", tool: nil).contains("mokume dependency: 0.6.0"))
    }

    @Test("pin が無ければ、道具の版が読めても今までの文言のまま")
    func keepsTheNoPinWordingWhenTheDependencyIsUnknown() {
        #expect(
            lines(dependency: nil, tool: "0.5.0").contains(
                "mokume dependency: \(DoctorCommand.unknown) — no pin in Package.resolved "
                    + "(pointing at a path does this)"))
    }

    // MARK: - 版が引けない理由 (#3419)

    private func makeSketch(resolved: String?, manifest: Bool = true) throws -> URL {
        let root = try makePackage(resolved)
        if manifest {
            try "// swift-tools-version: 6.2\n".write(
                to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        }
        return root
    }

    @Test("版が引けない理由を、置かれているファイルから分ける")
    func tellsWhyTheVersionIsUnknown() throws {
        // 作ったばかり: Package.swift があって Package.resolved が無い
        #expect(DependencyVersion.state(forPackageAt: try makeSketch(resolved: nil)) == .unresolved)
        // 解決済みだが mokume の pin が無い (パス依存。swift-syntax だけが載る)
        #expect(
            DependencyVersion.state(
                forPackageAt: try makeSketch(
                    resolved:
                        #"{"pins":[{"identity":"swift-syntax","state":{"version":"603.0.2"}}],"version":3}"#))
                == .notPinned)
        // 版で固定 / 改訂で固定
        #expect(
            DependencyVersion.state(
                forPackageAt: try makeSketch(
                    resolved: #"{"pins":[{"identity":"mokume","state":{"version":"0.5.0"}}],"version":3}"#))
                == .version("0.5.0"))
        #expect(
            DependencyVersion.state(
                forPackageAt: try makeSketch(
                    resolved:
                        #"{"pins":[{"identity":"mokume","state":{"branch":"main","revision":"abcdef0123456789"}}],"version":3}"#))
                == .revision("abcdef0123456789"))
        // スケッチの場所でない
        #expect(
            DependencyVersion.state(forPackageAt: try makeSketch(resolved: nil, manifest: false))
                == .noPackage)
        // 読めない (壊れている): pin が無いのではなく、読めない
        #expect(
            DependencyVersion.state(forPackageAt: try makeSketch(resolved: "{ not json"))
                == .unreadable)
    }

    /// **版・改訂は名前に使う前に検める** (#3535)。先頭が数字で、数字・`.`・`-`・`+`・英字だけを版とみなす。
    @Test(
        "版の形 (先頭が数字で、数字・.・-・+・英字だけ) の判定",
        arguments: [
            ("0.5.0", true), ("1.0.0-beta.1", true), ("0.5.0+build5", true), ("2", true), ("1..2", true),
            ("../../x", false), ("1/../../x", false), ("1/2", false), ("", false), ("..", false),
            ("v1.0.0", false), ("-1", false), ("1.0.0 ", false), ("1.0\n0", false), ("1.0。", false),
            ("１.０", false),
        ])
    func recognisesAVersion(text: String, isVersion: Bool) {
        #expect(DependencyVersion.isVersion(text) == isVersion)
    }

    @Test(
        "改訂の形 (16 進数の字だけ) の判定",
        arguments: [
            ("abcdef0123456789", true), ("0000", true), ("ABCDEF", true), ("", false), ("../../x", false),
            ("abc/def", false), ("xyz", false), ("abc ", false),
        ])
    func recognisesARevision(text: String, isRevision: Bool) {
        #expect(DependencyVersion.isRevision(text) == isRevision)
    }

    /// 形が違う pin は、版へも改訂へも寄せず、**弾いた値を持つ `.malformed`** にする (壊れているとは言い切らない・
    /// どの値を弾いたかを案内が名乗れる)。名前に使う口 (`pin`・`resolved`) は何も返さない。
    @Test("版・改訂の形でない pin は、弾いた値を持つ状態として読み、鍵にも版にもならない")
    func aMalformedPinIsReadWithItsValue() throws {
        let long = String(repeating: "1", count: DependencyVersion.maximumLength + 1)
        let cases: [(String, DependencyVersion.Pin)] = [
            (#"{"version":"../../x"}"#, .version("../../x")), (#"{"version":"1/../../x"}"#, .version("1/../../x")),
            (#"{"version":""}"#, .version("")), (#"{"version":"\#(long)"}"#, .version(long)),
            // 版で固定した pin は改訂も持つ。版が壊れているなら、改訂へ落とさない
            (#"{"version":"../x","revision":"abcdef0123"}"#, .version("../x")),
            (#"{"revision":"../../x"}"#, .revision("../../x")), (#"{"branch":"main","revision":""}"#, .revision("")),
        ]
        for (state, rejected) in cases {
            let sketch = try makeSketch(
                resolved: #"{"pins":[{"identity":"mokume","state":\#(state)}],"version":3}"#)
            #expect(DependencyVersion.state(forPackageAt: sketch) == .malformed(rejected), "\(state)")
            #expect(DependencyVersion.pin(forPackageAt: sketch) == nil, "\(state)")
            #expect(DependencyVersion.resolved(forPackageAt: sketch) == nil, "\(state)")
        }
    }

    /// **版が正しければ、改訂が不正でも `.version`** — 名前に使うのは版だけ。改訂の検めが版を巻き込まない。
    @Test("版が正しく改訂が不正な pin は、版として読む")
    func aValidVersionWinsOverAMalformedRevision() throws {
        let sketch = try makeSketch(
            resolved: #"{"pins":[{"identity":"mokume","state":{"version":"0.5.0","revision":"../../x"}}],"version":3}"#)
        #expect(DependencyVersion.state(forPackageAt: sketch) == .version("0.5.0"))
        #expect(DependencyVersion.pin(forPackageAt: sketch) == .version("0.5.0"))
    }

    /// 長さの境界: 上限ちょうどは版、1 つ超えれば弾く。改訂も同じ。**数字だけでなく、`+`・`-`・英字・`.` を含む
    /// 長さでも同じ** (バイト数で数えているので、字の種類で境が動かない)。
    @Test("版・改訂は長さの上限ちょうどまで通り、1 つ超えれば弾く")
    func lengthLimitBoundary() {
        let limit = DependencyVersion.maximumLength
        let mixed = String(("1.2.3-rc.4+Build.z-" + String(repeating: "a", count: limit)).prefix(limit))
        #expect(mixed.utf8.count == limit)
        #expect(DependencyVersion.isVersion(mixed))
        #expect(!DependencyVersion.isVersion(mixed + "a"))
        #expect(!DependencyVersion.isVersion(mixed + "+"))
        #expect(DependencyVersion.isVersion(String(repeating: "1", count: limit)))
        #expect(!DependencyVersion.isVersion(String(repeating: "1", count: limit + 1)))
        #expect(DependencyVersion.isRevision(String(repeating: "a", count: limit)))
        #expect(!DependencyVersion.isRevision(String(repeating: "a", count: limit + 1)))
    }

    /// 案内の文面。**人が端末で読む `doctor` だけが、弾いた値と受ける形を名乗り**、読めないとも、パスで指しているとも
    /// 言わない。期待値は文字列のリテラルで書く (`shown` が壊れても通らない)。
    @Test("doctor の行は、弾いた値と受ける形を名乗り、読めないとは言わない")
    func doctorNamesTheRejectedValue() {
        let version = DoctorCommand.dependencyLine(nil, state: .malformed(.version("../../x")))
        #expect(version.contains("has a version `../../x`, which cannot be used"), "\(version)")
        #expect(version.contains("a version must start with a digit"), "\(version)")
        #expect(version.contains("fix the `version` (or `revision`) of that pin"), "\(version)")
        #expect(version.contains("second resort remove Package.resolved"), "\(version)")
        #expect(!version.contains("swift package update"), "\(version)")
        #expect(!version.contains("could not be read"), "\(version)")
        #expect(!version.contains("pointing at a path"), "\(version)")
        let revision = DoctorCommand.dependencyLine(nil, state: .malformed(.revision("zz")))
        #expect(revision.contains("has a revision `zz`, which cannot be used"), "\(revision)")
        #expect(revision.contains("hexadecimal"), "\(revision)")
        // 制御文字・バッククォート・バックスラッシュは逃がし、長い値は逃がした後の長さで切る
        let escaped = DoctorCommand.dependencyLine(nil, state: .malformed(.version("1\u{1b}[31m`\\")))
        #expect(escaped.contains("has a version `1\\u{1b}[31m\\u{60}\\u{5c}`"), "\(escaped)")
        #expect(!escaped.contains("\u{1b}"), "端末を乱す文字が出た")
        let long = DoctorCommand.dependencyLine(
            nil, state: .malformed(.version("\u{1b}[31m" + String(repeating: "\u{1b}", count: 200))))
        #expect(!long.contains("\u{1b}"), "端末を乱す文字が出た")
        // 値の分の伸びは、逃がした後で 80 字 + `…` 以内 (固定の文の長さに左右されない)
        let short = DoctorCommand.dependencyLine(nil, state: .malformed(.version("x")))
        #expect(long.count - short.count <= 81, "逃がした後も短い: \(long.count - short.count)")
    }

    /// 弾いた値の表示 (`doctor` だけが使う)。**ASCII の印字できる文字のうち `` ` `` と `\` 以外はそのまま、
    /// それ以外はすべて `\u{..}`。** 期待値はリテラル。
    @Test("弾いた値の表示は、ASCII の印字できる文字以外とバッククォート・バックスラッシュを逃がす")
    func showsARejectedValueSafely() {
        #expect(DependencyVersion.shown("../../x") == "../../x")
        #expect(DependencyVersion.shown("1.0.0-beta+b 5") == "1.0.0-beta+b 5")
        // 制御文字
        #expect(DependencyVersion.shown("1\u{1b}[31m") == "1\\u{1b}[31m")
        #expect(DependencyVersion.shown("a\nb") == "a\\u{a}b")
        #expect(DependencyVersion.shown("\u{7f}") == "\\u{7f}")
        // 囲みのバッククォートを抜けられず、文字どおりの `\u{1b}` と本物の ESC が見分けられる
        #expect(DependencyVersion.shown("a`b") == "a\\u{60}b")
        #expect(DependencyVersion.shown("a\\b") == "a\\u{5c}b")
        #expect(DependencyVersion.shown("\\u{1b}") == "\\u{5c}u{1b}")
        #expect(DependencyVersion.shown("\u{1b}") == "\\u{1b}")
        // 空白の仲間・右から左の文字・多バイトの字・書式の字
        #expect(DependencyVersion.shown("1\u{a0}2") == "1\\u{a0}2")
        #expect(DependencyVersion.shown("1\u{3000}2") == "1\\u{3000}2")
        #expect(DependencyVersion.shown("1\u{202e}2") == "1\\u{202e}2")
        #expect(DependencyVersion.shown("1。") == "1\\u{3002}")
        #expect(DependencyVersion.shown("é") == "\\u{e9}")
    }

    /// 上限は**逃がした後の**長さ (逃がす前の字数で切ると、`\u{..}` で膨らんで約 10 倍に伸びる)。
    @Test("弾いた値の表示は、逃がした後の長さで切る")
    func shownIsCutAfterEscaping() {
        let limit = 80
        #expect(DependencyVersion.shown(String(repeating: "x", count: limit)) == String(repeating: "x", count: limit))
        #expect(
            DependencyVersion.shown(String(repeating: "x", count: limit + 1))
                == String(repeating: "x", count: limit) + "…")
        // 逃がした 1 字は 6 字 (`\u{1b}`) と数え、途中で割らない: 13 字で 78・14 字目は 84 になるので切る
        let escapes = String(repeating: "\u{1b}", count: 200)
        let shown = DependencyVersion.shown(escapes)
        #expect(shown == String(repeating: "\\u{1b}", count: 13) + "…", "\(shown)")
        #expect(shown.count <= limit + 1)
        #expect(DependencyVersion.shown("abcdef", limit: 3) == "abc…")
    }

    @Test("弾いた pin の種類は値を含まない")
    func kindNamesNoValue() {
        #expect(DependencyVersion.kind(of: .version("../../x")) == "version")
        #expect(DependencyVersion.kind(of: .revision("../../x")) == "revision")
    }

    /// 作ったばかりのスケッチの `doctor` が、パスで指していると決めつけない。
    @Test("まだ解決していないスケッチには、パスで指しているとは言わず、解決の手を言う")
    func doesNotBlameAPathWhenNotResolvedYet() {
        let line = DoctorCommand.dependencyLine(nil, state: .unresolved)
        #expect(line.contains("not resolved yet"))
        #expect(!line.contains("pointing at a path"))
        // 道具の既定と同じ置き場で解決する `run` を勧める。裸の `swift package resolve` は
        // スケッチ直下に `.build/` を作る (#3419)
        #expect(line.contains("\(Command.name) run"))
        #expect(!line.contains("swift package resolve"))
        // 解決してあるのに pin が無い回は、今までの文言のまま
        #expect(DoctorCommand.dependencyLine(nil, state: .notPinned).contains("pointing at a path does this"))
    }

    /// 読めない `Package.resolved` やブランチ・改訂の固定も、「パスで指している」とは言わない (#3419)。
    @Test("読めない Package.resolved や改訂の固定を、パスで指しているとは言わない")
    func doesNotBlameAPathWhenTheVersionIsUnknownForOtherReasons() {
        let unreadable = DoctorCommand.dependencyLine(nil, state: .unreadable)
        #expect(unreadable.contains("could not be read"))
        #expect(!unreadable.contains("pointing at a path"))
        let revision = DoctorCommand.dependencyLine(nil, state: .revision("0123456789abcdef"))
        #expect(revision.contains("0123456789ab"))
        #expect(!revision.contains("pointing at a path"))
        #expect(!DoctorCommand.dependencyLine(nil, state: .noPackage).contains("pointing at a path"))
    }

    /// 状態を読む配線 (`state(for:)` が `dependencyState` を埋める) を、実物の置き場から固定する。
    @Test("doctor の状態は、壊れた Package.resolved を unreadable として読む")
    func doctorReadsAnUnreadablePackageResolved() throws {
        let sketch = try makeSketch(resolved: "{ not json")
        let state = DoctorCommand.probeState(
            in: sketch, facetBase: sketch, environment: [BuildDirectory.environmentKey: sketch.path],
            home: sketch)
        #expect(state.dependencyState == .unreadable)
        #expect(state.dependency == nil)
    }

    // MARK: - 起動の画面での食い違い (#4074)

    private static func pinned(_ version: String) -> String {
        #"{"pins":[{"identity":"mokume","state":{"version":"\#(version)"}}],"version":3}"#
    }

    /// 道具 0.46.0 と固定 0.47.0 の組で、起動の画面は doctor と同じ文で食い違いを名乗る (ADR-0018 決定 6)。
    @Test("道具の版と固定が食い違うと、起動の行は doctor と同じ文を返す")
    func theStartupLineNamesAMismatch() throws {
        let sketch = try makeSketch(resolved: Self.pinned("0.47.0"))
        let line = DoctorCommand.mismatchLine(forPackageAt: sketch, tool: "0.46.0")
        #expect(line == DoctorCommand.dependencyLine("0.47.0", tool: "0.46.0"))
        #expect(
            line
                == "mokume dependency: 0.47.0 — does not match this tool (0.46.0); "
                + "a sketch and a tool from different versions can leave facets silent")
    }

    /// **断定できないときは言わない** (doctor の規律 3)。揃っている・revision だけ違う・手元ビルドの道具・
    /// 固定が版で引けない (未解決・パスの依存・改訂の固定・形の違う版・壊れた `Package.resolved`)。
    @Test(
        "揃うとき・道具が版を持たないとき・固定が版で引けないときは、起動の行で食い違いを言わない",
        arguments: [
            (#"{"pins":[{"identity":"mokume","state":{"version":"0.47.0"}}],"version":3}"# as String?, "0.47.0" as String?),
            (#"{"pins":[{"identity":"mokume","state":{"version":"0.47.0"}}],"version":3}"#, "0.47.0_1"),
            (#"{"pins":[{"identity":"mokume","state":{"version":"0.47.0"}}],"version":3}"#, nil),
            (nil, "0.46.0"),
            (#"{"pins":[{"identity":"swift-syntax","state":{"version":"603.0.2"}}],"version":3}"#, "0.46.0"),
            (#"{"pins":[{"identity":"mokume","state":{"branch":"main","revision":"abcdef0123456789"}}],"version":3}"#,
             "0.46.0"),
            (#"{"pins":[{"identity":"mokume","state":{"version":"../../x"}}],"version":3}"#, "0.46.0"),
            ("{ not json", "0.46.0"),
        ])
    func theStartupLineStaysSilentWhenItCannotTell(resolved: String?, tool: String?) throws {
        let sketch = try makeSketch(resolved: resolved)
        #expect(
            DoctorCommand.mismatchLine(forPackageAt: sketch, tool: tool) == nil,
            "\(resolved ?? "nil") / \(tool ?? "nil")")
    }

    /// プレリリースは配布版と別の版なので、文字列が違えば食い違いとして名乗る (`_N` だけを落とす)。
    @Test("プレリリースの固定は、同じ番号の配布版の道具と食い違うと名乗る")
    func aPrereleasePinIsAMismatch() throws {
        let sketch = try makeSketch(resolved: Self.pinned("0.47.0-beta.1"))
        #expect(
            DoctorCommand.mismatchLine(forPackageAt: sketch, tool: "0.47.0")
                == DoctorCommand.dependencyLine("0.47.0-beta.1", tool: "0.47.0"))
    }

    // MARK: - 名乗りの手 (#4074)

    /// **固定は呼んだ時に読み、変わったときだけ言う** (完了条件 4)。置き場を明示した新しいスケッチは、組む前には
    /// `Package.resolved` が無く、組んだ後に固定が書かれる。同じ食い違いを 2 度言わない。
    @Test("名乗りの手は固定を呼んだ時に読み、食い違いが変わったときだけ 1 度言う")
    func theNoticeSaysEachChangeOnce() throws {
        let sketch = try makeSketch(resolved: nil)
        let said = SaidLines()
        let notice = DoctorCommand.MismatchNotice(tool: "0.46.0", say: { said.append($0) })
        let resolved = sketch.appendingPathComponent("Package.resolved")

        notice.check(in: sketch)  // 組む前: 固定が無い
        #expect(said.all.isEmpty)
        try Data(Self.pinned("0.47.0").utf8).write(to: resolved)
        notice.check(in: sketch)  // 組んだ後: 0.47.0 が固定された
        notice.check(in: sketch)  // 同じまま
        #expect(said.all == [DoctorCommand.dependencyLine("0.47.0", tool: "0.46.0")])
        try Data(Self.pinned("0.46.0").utf8).write(to: resolved)
        notice.check(in: sketch)  // 揃った: 言わない
        #expect(said.all.count == 1, "\(said.all)")
        try Data(Self.pinned("0.48.0").utf8).write(to: resolved)
        notice.check(in: sketch)  // また食い違った
        #expect(said.all == [
            DoctorCommand.dependencyLine("0.47.0", tool: "0.46.0"),
            DoctorCommand.dependencyLine("0.48.0", tool: "0.46.0"),
        ])
    }

    /// 起動の行で言った食い違いは、組んだ後に同じなら言わない (1 回の起動で 2 度出さない)。
    @Test("起動の行で言った食い違いを、組んだ後にもう 1 度は言わない")
    func theStartupLineIsNotRepeatedAfterTheBuild() throws {
        let sketch = try makeSketch(resolved: Self.pinned("0.47.0"))
        let said = SaidLines()
        let notice = DoctorCommand.MismatchNotice(tool: "0.46.0", say: { said.append($0) })
        notice.check(in: sketch)
        notice.check(in: sketch)
        #expect(said.all.count == 1, "\(said.all)")
    }

    /// 手元ビルドの道具 (版を持たない) は、固定がどうであれ何も言わない。
    @Test("道具が版を持たなければ、名乗りの手は何も言わない")
    func theNoticeStaysSilentForALocalBuild() throws {
        let sketch = try makeSketch(resolved: Self.pinned("0.47.0"))
        let said = SaidLines()
        let notice = DoctorCommand.MismatchNotice(tool: nil, say: { said.append($0) })
        notice.check(in: sketch)
        #expect(said.all.isEmpty)
    }

    /// **読めなかった回は、前の読みを変えない** (2 回目の反証・指摘 5)。SwiftPM は `Package.resolved` をその場で
    /// 書き換えるので、見張りの作り直しが書き換えの途中を読むと壊れたファイルに見える。そこで「食い違いが消えた」と
    /// 読むと、次の回に同じ食い違いを変わったものとしてもう 1 度言う。
    @Test("固定が読めない回を挟んでも、同じ食い違いは 1 度しか言わない")
    func anUnreadablePinDoesNotRepeatTheLine() throws {
        let sketch = try makeSketch(resolved: Self.pinned("0.47.0"))
        let resolved = sketch.appendingPathComponent("Package.resolved")
        let said = SaidLines()
        let notice = DoctorCommand.MismatchNotice(tool: "0.46.0", say: { said.append($0) })

        notice.check(in: sketch)
        try Data("{ not json".utf8).write(to: resolved)  // 書き換えの途中
        #expect(DoctorCommand.mismatchReading(forPackageAt: sketch, tool: "0.46.0") == .unreadable)
        notice.check(in: sketch)
        try Data(Self.pinned("0.47.0").utf8).write(to: resolved)  // 書き終えた: 同じ固定
        notice.check(in: sketch)
        #expect(said.all == [DoctorCommand.dependencyLine("0.47.0", tool: "0.46.0")])

        // 読めない回の後に固定が変わっていれば、それは言う
        try Data().write(to: resolved)
        notice.check(in: sketch)
        try Data(Self.pinned("0.48.0").utf8).write(to: resolved)
        notice.check(in: sketch)
        #expect(said.all.last == DoctorCommand.dependencyLine("0.48.0", tool: "0.46.0"))
        #expect(said.all.count == 2, "\(said.all)")
    }

    /// 読めない回は、食い違いが無い回 (揃う・固定が無い) と分けて返す。
    @Test("固定の読みは、在るのに読めない回だけを読めないと返す")
    func theReadingSeparatesAnUnreadablePin() throws {
        #expect(
            DoctorCommand.mismatchReading(forPackageAt: try makeSketch(resolved: "{ not json"), tool: "0.46.0")
                == .unreadable)
        #expect(
            DoctorCommand.mismatchReading(forPackageAt: try makeSketch(resolved: nil), tool: "0.46.0")
                == .read(nil))
        #expect(
            DoctorCommand.mismatchReading(forPackageAt: try makeSketch(resolved: Self.pinned("0.46.0")), tool: "0.46.0")
                == .read(nil))
    }
}

/// 別の名前のリポジトリ (fork・ミラー) から引いた mokume の固定 (#4199)。
///
/// **どの pin を mokume と見るかは、宣言の product の参照で決める。** SwiftPM の identity は URL の最後の
/// 部品から作られるので、`mokume-fork.git` から引いた依存の pin は `mokume-fork` になる。宣言を読むのは
/// 本物の `swift package dump-package` で、解決 (ネットワーク) は要らない。
@Suite("別の名前のリポジトリから引いた mokume の固定")
struct ForkedDependencyVersionTests {
    /// `tools` の版で、`dependencies` と app の target の依存 `uses` を宣言したスケッチ。
    private func makeSketch(
        tools: String = "6.2", dependencies: [String], uses: [String], pins: [(String, String)]
    ) throws -> URL {
        let root = try TestScratch.directory("mokume-fork-pin")
        let manifest = """
            // swift-tools-version: \(tools)
            import PackageDescription

            let package = Package(
                name: "app",
                dependencies: [\(dependencies.joined(separator: ", "))],
                targets: [.executableTarget(name: "app", dependencies: [\(uses.joined(separator: ", "))])]
            )

            """
        try manifest.write(
            to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Sources/app"), withIntermediateDirectories: true)
        try "".write(
            to: root.appendingPathComponent("Sources/app/main.swift"), atomically: true, encoding: .utf8)
        let entries = pins.map { identity, version in
            #"{"identity":"\#(identity)","kind":"remoteSourceControl","location":"https://example.com/\#(identity).git","state":{"revision":"0123456789abcdef0123456789abcdef01234567","version":"\#(version)"}}"#
        }
        try Data(#"{"pins":[\#(entries.joined(separator: ","))],"version":3}"#.utf8)
            .write(to: root.appendingPathComponent("Package.resolved"))
        return root
    }

    private static let fork = #".package(url: "https://github.com/alice/mokume-fork.git", from: "0.1.0")"#
    private static let forkProduct = #".product(name: "mokume", package: "mokume-fork")"#

    /// 本文の再現の形。**いまは `nil`** (identity `mokume` の pin だけを引いていた)。
    @Test("fork の URL から product mokume を引くスケッチは、その pin の版を読む")
    func readsThePinOfAFork() throws {
        let sketch = try makeSketch(
            dependencies: [Self.fork], uses: [Self.forkProduct], pins: [("mokume-fork", "0.47.0")])
        #expect(DependencyVersion.resolved(forPackageAt: sketch) == "0.47.0")
        #expect(DependencyVersion.state(forPackageAt: sketch) == .version("0.47.0"))
    }

    /// 完了条件 2。**「パスで指している」とは言わない。**
    @Test("fork から引いたスケッチの doctor の依存の行は、版を名乗る")
    func theDoctorNamesTheVersionOfAFork() throws {
        let sketch = try makeSketch(
            dependencies: [Self.fork], uses: [Self.forkProduct], pins: [("mokume-fork", "0.47.0")])
        let home = try TestScratch.directory("mokume-fork-home")
        let state = DoctorCommand.probeState(
            in: sketch, facetBase: sketch, environment: [:], home: home, currentDirectory: sketch)
        let line = DoctorCommand.stateLines(state).first { $0.hasPrefix("mokume dependency:") }
        #expect(line?.hasPrefix("mokume dependency: 0.47.0") == true, "\(line ?? "nil")")
        #expect(line?.contains("pointing at a path") == false)
    }

    /// 古い形 `.package(name:url:)` では、product の参照が宣言の名前 (`MokumeMirror`) を指す。
    @Test("name: で名付けたミラーの依存も、その pin の版を読む")
    func readsThePinOfANamedMirror() throws {
        let sketch = try makeSketch(
            tools: "5.9",
            dependencies: [
                #".package(name: "MokumeMirror", url: "https://git.example.com/mirrors/mokume-mirror.git", from: "0.1.0")"#
            ],
            uses: [#".product(name: "mokume", package: "MokumeMirror")"#],
            pins: [("mokume-mirror", "0.46.1")])
        #expect(DependencyVersion.resolved(forPackageAt: sketch) == "0.46.1")
    }

    /// 完了条件 3。**誤って別の依存の版を mokume の版と言わない** — mokume を引いていない (別の product を
    /// 引いている) なら、その依存の pin は読まない。
    @Test("mokume の product を引いていない依存の pin は、mokume の版と読まない")
    func doesNotReadTheVersionOfAnotherDependency() throws {
        let sketch = try makeSketch(
            dependencies: [#".package(url: "https://github.com/bob/other-lib.git", from: "1.0.0")"#],
            uses: [#".product(name: "Other", package: "other-lib")"#], pins: [("other-lib", "1.2.0")])
        #expect(DependencyVersion.resolved(forPackageAt: sketch) == nil)
        #expect(DependencyVersion.state(forPackageAt: sketch) == .notPinned)
    }

    /// product `mokume` を、名前の違う 2 つの依存が引いている。**どちらとも決めない。**
    @Test("2 つの別の依存が product mokume を引いていれば、どちらの版とも言わない")
    func doesNotPickBetweenTwoProviders() throws {
        let sketch = try makeSketch(
            dependencies: [
                Self.fork, #".package(url: "https://github.com/carol/mokume-other.git", from: "0.1.0")"#,
            ],
            uses: [Self.forkProduct, #".product(name: "mokume", package: "mokume-other")"#],
            pins: [("mokume-fork", "0.47.0"), ("mokume-other", "0.48.0")])
        #expect(DependencyVersion.resolved(forPackageAt: sketch) == nil)
    }

    /// 宣言を読めない (壊れた `Package.swift`) ときは、今までどおり identity `mokume` で引く。
    @Test("宣言が読めなければ、今までどおり mokume の pin だけを読む")
    func fallsBackToTheDefaultIdentityWhenTheManifestIsBroken() throws {
        let sketch = try makeSketch(
            dependencies: [Self.fork], uses: [Self.forkProduct], pins: [("mokume-fork", "0.47.0")])
        try "// swift-tools-version: 6.2\nこわれている".write(
            to: sketch.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        #expect(DependencyVersion.resolved(forPackageAt: sketch) == nil)
        #expect(DependencyVersion.state(forPackageAt: sketch) == .notPinned)
    }

    /// **置き場の錠を握られていても読める** — 同じ場所で `swift build` / `swift test` が走っている間に読むと、
    /// 道具立ては置き場の錠を待つ。その `swift test` の中から読むと互いを待って止まった。道具立ては錠を
    /// 一時ディレクトリの `<置き場の実体のパスの / を _ にした名前>.lock` に置くので、検査はそれを握ったまま読む。
    /// 期限を越えて殺されれば `nil` になる (待ち時間ではなく、読めた値で見る)。
    @Test("置き場の錠をほかが握っていても、宣言を読んで fork の版を読む")
    func readsThePinWhileTheBuildDirectoryIsLocked() throws {
        let sketch = try makeSketch(
            dependencies: [Self.fork], uses: [Self.forkProduct], pins: [("mokume-fork", "0.47.0")])
        // 道具立ては実体のパスで名付ける (`/var` → `/private/var`)
        let resolved = try #require(realpath(sketch.path, nil))
        defer { free(resolved) }
        let build = String(cString: resolved) + "/.build"
        let lockName = build.replacingOccurrences(of: "/", with: "_") + ".lock"
        let lock = FileManager.default.temporaryDirectory.appendingPathComponent(lockName)
        let descriptor = open(lock.path, O_CREAT | O_RDWR, 0o644)
        try #require(descriptor >= 0)
        defer {
            flock(descriptor, LOCK_UN)
            close(descriptor)
            try? FileManager.default.removeItem(at: lock)
        }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        #expect(
            DependencyVersion.declaredIdentity(forPackageAt: sketch, timeout: 10) == "mokume-fork")
        #expect(DependencyVersion.resolved(forPackageAt: sketch) == "0.47.0")
    }

    /// **待つ側が期限を持つ。** 宣言を読む子が答えなければ殺し、宣言を読めない側 (`.notPinned`) へ倒れる。
    /// 殺した回も持ち回り、同じ `Package.swift` では待ち直さない。
    @Test("宣言を読む子が期限までに答えなければ殺し、固定が引けないと読んで、待ち直さない")
    func aSilentDeclarationReaderIsKilledAtTheDeadline() throws {
        let sketch = try makeSketch(
            dependencies: [Self.fork], uses: [Self.forkProduct], pins: [("mokume-fork", "0.47.0")])
        let silent = Process()
        silent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        silent.arguments = ["600"]
        let identity = DependencyVersion.declaredIdentity(
            forPackageAt: sketch, timeout: 0.5, makeProcess: { _ in silent })
        #expect(identity == nil)
        #expect(!silent.isRunning, "期限を越えた子が残った")
        #expect(DependencyVersion.state(forPackageAt: sketch) == .notPinned)
        #expect(reads(sketch) == 1, "殺した回を持ち回らず、待ち直した")
    }

    private func reads(_ sketch: URL) -> Int {
        DependencyVersion.declarationReads.withLock { $0[sketch.standardizedFileURL.path] ?? 0 }
    }

    /// identity `mokume` の pin が在れば、宣言を読まずにそれを読む (雛形の形。費用も変わらない)。
    @Test("identity mokume の pin は、宣言を読まずに今までどおり読む")
    func keepsReadingTheDefaultIdentity() throws {
        let sketch = try makeSketch(
            dependencies: [#".package(url: "https://github.com/mokume-metal/mokume.git", from: "0.1.0")"#],
            uses: [#".product(name: "mokume", package: "mokume")"#], pins: [("mokume", "0.46.0")])
        #expect(DependencyVersion.resolved(forPackageAt: sketch) == "0.46.0")
        #expect(reads(sketch) == 0, "雛形の形で dump-package を起こした")
    }

    /// **宣言は `Package.swift` を書き換えるまで読み直さない** — 版は作り直しのたびと `doctor` の中で
    /// 何度も読まれ、`dump-package` は 1 回に数百 ms〜数秒かかる。書き換えたら読み直す。
    @Test("宣言は Package.swift を書き換えるまで 1 度しか読まず、書き換えたら読み直す")
    func readsTheDeclarationOncePerManifest() throws {
        let sketch = try makeSketch(
            dependencies: [Self.fork], uses: [Self.forkProduct], pins: [("mokume-fork", "0.47.0")])
        _ = DependencyVersion.state(forPackageAt: sketch)
        _ = DependencyVersion.pin(forPackageAt: sketch)
        _ = DependencyVersion.resolved(forPackageAt: sketch)
        #expect(reads(sketch) == 1)

        // product を別の依存へ付け替える。読み直して、mokume を引いていないと読む
        let manifest = sketch.appendingPathComponent("Package.swift")
        let text = try String(contentsOf: manifest, encoding: .utf8)
            .replacingOccurrences(of: #"name: "mokume""#, with: #"name: "mokumeExtras""#)
        try text.write(to: manifest, atomically: true, encoding: .utf8)
        #expect(DependencyVersion.resolved(forPackageAt: sketch) == nil)
        #expect(reads(sketch) == 2)
    }
}

/// 名乗りを数える。作り直しの糸からも呼ばれる形なので鍵で守る。
nonisolated final class SaidLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var all: [String] { lock.withLock { lines } }
    func append(_ line: String) { lock.withLock { lines.append(line) } }
}

extension DoctorCommand.MismatchNotice {
    /// 何も言わない名乗りの手 (道具の版を持たない)。版の食い違いを見ない検査が渡す。
    static var silent: DoctorCommand.MismatchNotice { .init(tool: nil, say: { _ in }) }

    /// いつ読んでも `line` を返す名乗りの手。**固定のファイルを書かずに、口が名乗りを届けるかだけを見る検査**が渡す。
    static func alwaysSaying(
        _ line: String, to said: SaidLines
    ) -> DoctorCommand.MismatchNotice {
        .init(tool: "0.46.0", say: { said.append($0) }, reading: { _, _ in .read(line) })
    }
}
