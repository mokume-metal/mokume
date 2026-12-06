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
        // 解決済みだが mokume の pin が無い (パス依存。swift-syntax だけが載る)。宣言は読んだものを渡す
        #expect(
            DependencyVersion.state(
                forPackageAt: try makeSketch(
                    resolved:
                        #"{"pins":[{"identity":"swift-syntax","state":{"version":"603.0.2"}}],"version":3}"#),
                declaration: .read(try ForkedDependencyVersionTests.Dump.package(ForkedDependencyVersionTests.Dump.path)))
                == .notPinned(.providerNotPinned(identity: "mokume", path: true)))
        // pin が 1 つも無い (宣言は読まない)
        #expect(
            DependencyVersion.state(forPackageAt: try makeSketch(resolved: #"{"pins":[],"version":3}"#))
                == .notPinned(.noPin))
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
        #expect(DoctorCommand.dependencyLine(nil, state: .notPinned(.noPin)).contains("pointing at a path does this"))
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
        // 宣言はパスの依存の形を渡す (`mokume` の pin が無い行で、実物の `swift` を起こさない)
        let reading = DoctorCommand.mismatchReading(
            forPackageAt: sketch, tool: tool,
            declaration: .read(try ForkedDependencyVersionTests.Dump.package(ForkedDependencyVersionTests.Dump.path)))
        // 読めない回 (`.unreadable`) も、起動の行では言わない (``DoctorCommand/mismatchLine(forPackageAt:tool:)``)
        #expect(reading == .read(nil) || reading == .unreadable, "\(resolved ?? "nil") / \(tool ?? "nil")")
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
/// 部品から作られるので、`mokume-fork.git` から引いた依存の pin は `mokume-fork` になる。
///
/// **実物の `swift` を起こさない** — 読んだ宣言を渡すか (`.read`)、決まった答えを返す替え玉の子を渡す
/// (``Readers``)。替え玉が返すのは、Swift 6.4.2 と下限の 6.3.3 で採った `dump-package` の出力 (``Dump``)。
@Suite("別の名前のリポジトリから引いた mokume の固定")
struct ForkedDependencyVersionTests {
    /// `swift package dump-package` の出力 (鍵の順に詰めたもの)。Swift 6.4.2 と下限の 6.3.3 で同じ出力になる。
    /// 根とパスの依存の場所だけを `/tmp/…` に置き換えてある。
    nonisolated enum Dump {
        /// `.package(url: ".../Mokume-Fork.git")` を、条件つき・大文字の混じった `package: "Mokume-Fork"` で引く。
        /// ほかに `other-lib` の product `Other` を引く。
        static let fork = #"{"cLanguageStandard":null,"cxxLanguageStandard":null,"defaultLocalization":null,"dependencies":[{"sourceControl":[{"identity":"mokume-fork","location":{"remote":[{"urlString":"https://github.com/alice/Mokume-Fork.git"}]},"productFilter":null,"requirement":{"range":[{"lowerBound":"0.1.0","upperBound":"1.0.0"}]},"traits":[{"name":"default"}]}]},{"sourceControl":[{"identity":"other-lib","location":{"remote":[{"urlString":"https://github.com/bob/other-lib.git"}]},"productFilter":null,"requirement":{"range":[{"lowerBound":"1.0.0","upperBound":"2.0.0"}]},"traits":[{"name":"default"}]}]}],"name":"app","packageKind":{"root":["/tmp/sketch"]},"pkgConfig":null,"platforms":[],"products":[],"providers":null,"swiftLanguageVersions":null,"targets":[{"dependencies":[{"product":["mokume","Mokume-Fork",null,{"platformNames":["macos"]}]},{"product":["Other","other-lib",null,null]}],"exclude":[],"name":"app","packageAccess":true,"resources":[],"settings":[],"type":"executable"},{"dependencies":[{"byName":["app",null]}],"exclude":[],"name":"appTests","packageAccess":true,"resources":[],"settings":[],"type":"test"}],"toolsVersion":{"_version":"6.2.0"},"traits":[]}"#
        /// tools 5.9 の `.package(name: "MokumeMirror", url: ".../mokume-mirror.git")`。参照は宣言の名前を指す。
        static let mirror = #"{"cLanguageStandard":null,"cxxLanguageStandard":null,"defaultLocalization":null,"dependencies":[{"sourceControl":[{"identity":"mokume-mirror","location":{"remote":[{"urlString":"https://git.example.com/mirrors/mokume-mirror.git"}]},"nameForTargetDependencyResolutionOnly":"MokumeMirror","productFilter":null,"requirement":{"range":[{"lowerBound":"0.1.0","upperBound":"1.0.0"}]},"traits":[{"name":"default"}]}]}],"name":"app","packageKind":{"root":["/tmp/sketch"]},"pkgConfig":null,"platforms":[],"products":[],"providers":null,"swiftLanguageVersions":null,"targets":[{"dependencies":[{"product":["mokume","MokumeMirror",null,null]}],"exclude":[],"name":"app","packageAccess":true,"resources":[],"settings":[],"type":"executable"}],"toolsVersion":{"_version":"5.9.0"},"traits":[]}"#
        /// app が `mokume-fork` から、テストの target が `mokume-other` から product `mokume` を引く。
        static let two = #"{"cLanguageStandard":null,"cxxLanguageStandard":null,"defaultLocalization":null,"dependencies":[{"sourceControl":[{"identity":"mokume-fork","location":{"remote":[{"urlString":"https://github.com/alice/mokume-fork.git"}]},"productFilter":null,"requirement":{"range":[{"lowerBound":"0.1.0","upperBound":"1.0.0"}]},"traits":[{"name":"default"}]}]},{"sourceControl":[{"identity":"mokume-other","location":{"remote":[{"urlString":"https://github.com/carol/mokume-other.git"}]},"productFilter":null,"requirement":{"range":[{"lowerBound":"0.1.0","upperBound":"1.0.0"}]},"traits":[{"name":"default"}]}]}],"name":"app","packageKind":{"root":["/tmp/sketch"]},"pkgConfig":null,"platforms":[],"products":[],"providers":null,"swiftLanguageVersions":null,"targets":[{"dependencies":[{"product":["mokume","mokume-fork",null,null]}],"exclude":[],"name":"app","packageAccess":true,"resources":[],"settings":[],"type":"executable"},{"dependencies":[{"byName":["app",null]},{"product":["mokume","mokume-other",null,null]}],"exclude":[],"name":"appTests","packageAccess":true,"resources":[],"settings":[],"type":"test"}],"toolsVersion":{"_version":"6.2.0"},"traits":[]}"#
        /// app は `helper-lib` の product `Helper` だけを引き、テストの target だけが `mokume-fork` から product `mokume` を引く。
        static let testOnly = #"{"cLanguageStandard":null,"cxxLanguageStandard":null,"defaultLocalization":null,"dependencies":[{"sourceControl":[{"identity":"mokume-fork","location":{"remote":[{"urlString":"https://github.com/alice/mokume-fork.git"}]},"productFilter":null,"requirement":{"range":[{"lowerBound":"0.1.0","upperBound":"1.0.0"}]},"traits":[{"name":"default"}]}]},{"sourceControl":[{"identity":"helper-lib","location":{"remote":[{"urlString":"https://github.com/dave/helper-lib.git"}]},"productFilter":null,"requirement":{"range":[{"lowerBound":"1.0.0","upperBound":"2.0.0"}]},"traits":[{"name":"default"}]}]}],"name":"app","packageKind":{"root":["/tmp/sketch"]},"pkgConfig":null,"platforms":[],"products":[],"providers":null,"swiftLanguageVersions":null,"targets":[{"dependencies":[{"product":["Helper","helper-lib",null,null]}],"exclude":[],"name":"app","packageAccess":true,"resources":[],"settings":[],"type":"executable"},{"dependencies":[{"byName":["app",null]},{"product":["mokume","mokume-fork",null,null]}],"exclude":[],"name":"appTests","packageAccess":true,"resources":[],"settings":[],"type":"test"}],"toolsVersion":{"_version":"6.2.0"},"traits":[]}"#
        /// app は `helper-lib` の product `Helper` だけを引く (mokume は、引くとしても依存の依存)。
        static let transitive = #"{"cLanguageStandard":null,"cxxLanguageStandard":null,"defaultLocalization":null,"dependencies":[{"sourceControl":[{"identity":"helper-lib","location":{"remote":[{"urlString":"https://github.com/dave/helper-lib.git"}]},"productFilter":null,"requirement":{"range":[{"lowerBound":"1.0.0","upperBound":"2.0.0"}]},"traits":[{"name":"default"}]}]}],"name":"app","packageKind":{"root":["/tmp/sketch"]},"pkgConfig":null,"platforms":[],"products":[],"providers":null,"swiftLanguageVersions":null,"targets":[{"dependencies":[{"product":["Helper","helper-lib",null,null]}],"exclude":[],"name":"app","packageAccess":true,"resources":[],"settings":[],"type":"executable"}],"toolsVersion":{"_version":"6.2.0"},"traits":[]}"#
        /// `.package(path: "../mokume")` から product `mokume` を引く (本体の開発の形)。
        static let path = #"{"cLanguageStandard":null,"cxxLanguageStandard":null,"defaultLocalization":null,"dependencies":[{"fileSystem":[{"identity":"mokume","path":"/tmp/mokume","productFilter":null,"traits":[{"name":"default"}]}]}],"name":"app","packageKind":{"root":["/tmp/sketch"]},"pkgConfig":null,"platforms":[],"products":[],"providers":null,"swiftLanguageVersions":null,"targets":[{"dependencies":[{"product":["mokume","mokume",null,null]}],"exclude":[],"name":"app","packageAccess":true,"resources":[],"settings":[],"type":"executable"}],"toolsVersion":{"_version":"6.2.0"},"traits":[]}"#

        /// `dependencies: ["mokume"]` (`byName`) で引く。どのパッケージの product かを名指さない。
        static let byName = #"{"cLanguageStandard":null,"cxxLanguageStandard":null,"defaultLocalization":null,"dependencies":[{"sourceControl":[{"identity":"mokume-fork","location":{"remote":[{"urlString":"https://github.com/alice/mokume-fork.git"}]},"productFilter":null,"requirement":{"range":[{"lowerBound":"0.1.0","upperBound":"1.0.0"}]},"traits":[{"name":"default"}]}]}],"name":"app","packageKind":{"root":["/tmp/sketch"]},"pkgConfig":null,"platforms":[],"products":[],"providers":null,"swiftLanguageVersions":null,"targets":[{"dependencies":[{"byName":["mokume",null]}],"exclude":[],"name":"app","packageAccess":true,"resources":[],"settings":[],"type":"executable"}],"toolsVersion":{"_version":"6.2.0"},"traits":[]}"#
        /// tools 5.1 の `.product(name: "mokume")` (`package:` 無し)。
        static let unpackaged = #"{"cLanguageStandard":null,"cxxLanguageStandard":null,"defaultLocalization":null,"dependencies":[{"sourceControl":[{"identity":"mokume-fork","location":{"remote":[{"urlString":"https://github.com/alice/mokume-fork.git"}]},"productFilter":null,"requirement":{"range":[{"lowerBound":"0.1.0","upperBound":"1.0.0"}]},"traits":[{"name":"default"}]}]}],"name":"app","packageKind":{"root":["/tmp/sketch"]},"pkgConfig":null,"platforms":[],"products":[],"providers":null,"swiftLanguageVersions":null,"targets":[{"dependencies":[{"product":["mokume",null,null,null]}],"exclude":[],"name":"app","packageAccess":false,"resources":[],"settings":[],"type":"regular"}],"toolsVersion":{"_version":"5.1.0"},"traits":[]}"#

        static func package(_ dump: String) throws -> SwiftPM.Package {
            try #require(SwiftPM.package(inDumpOf: dump))
        }
    }

    /// `Package.swift` と、`pins` (identity と版) を書いた `Package.resolved` を持つ置き場。宣言の中身は読まない
    /// (宣言は替え玉の子が返すか、読んだものを渡す)。
    private func makeSketch(pins: [(String, String)]) throws -> URL {
        let root = try TestScratch.directory("mokume-fork-pin")
        try "// swift-tools-version: 6.2\n".write(
            to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let entries = pins.map { identity, version in
            #"{"identity":"\#(identity)","kind":"remoteSourceControl","location":"https://example.com/\#(identity).git","state":{"revision":"0123456789abcdef0123456789abcdef01234567","version":"\#(version)"}}"#
        }
        try Data(#"{"pins":[\#(entries.joined(separator: ","))],"version":3}"#.utf8)
            .write(to: root.appendingPathComponent("Package.resolved"))
        return root
    }

    /// 宣言を読む替え玉の子を作り、作った数を数える口。読む子は 1 本ずつだが、検査が並べて呼ぶので鍵で守る。
    nonisolated final class Readers: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [Process] = []
        private let make: (URL) -> Process

        /// 決まった `dump` を返す子。
        convenience init(answering dump: String) throws {
            let file = try TestScratch.directory("mokume-fork-dump").appendingPathComponent("dump.json")
            try Data(dump.utf8).write(to: file)
            self.init(executable: "/bin/cat", arguments: [file.path])
        }

        init(executable: String, arguments: [String] = []) {
            make = { _ in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                return process
            }
        }

        /// 0 以外で終える子 (壊れた宣言・`swift` が見つからない回の形)。
        static var failing: Readers { Readers(executable: "/usr/bin/false") }
        /// 答えない子。
        static var silent: Readers { Readers(executable: "/bin/sleep", arguments: ["600"]) }

        func callAsFunction(_ scratch: URL) -> Process {
            let process = make(scratch)
            lock.withLock { made.append(process) }
            return process
        }

        var count: Int { lock.withLock { made.count } }
        var processes: [Process] { lock.withLock { made } }
        var declaration: DependencyVersion.Declaration { .notRead(makeProcess: { self($0) }) }
    }

    /// 進められる時計。
    nonisolated final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var current = DispatchTime.now()
        func now() -> DispatchTime { lock.withLock { current } }
        func advance(_ interval: DispatchTimeInterval) { lock.withLock { current = current + interval } }
    }

    // MARK: - どの pin を mokume と見るか

    /// 完了条件 1 (本文の再現の形)。宣言を読んで決めた依存の pin を読む。条件つきの参照・大文字の混じった
    /// `package:` も、その依存を指す。
    @Test("fork の URL から product mokume を引くスケッチは、その pin の版を読む")
    func readsThePinOfAFork() throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0"), ("other-lib", "1.2.0")])
        let readers = try Readers(answering: Dump.fork)
        #expect(DependencyVersion.resolved(forPackageAt: sketch, declaration: readers.declaration) == "0.47.0")
        #expect(DependencyVersion.state(forPackageAt: sketch, declaration: readers.declaration) == .version("0.47.0"))
        #expect(readers.count == 1, "読んだ宣言を持ち回らなかった")
    }

    /// 完了条件 2。**「パスで指している」とは言わない。** `doctor` は宣言を自分で読むので、先に替え玉で同じ宣言を
    /// 読ませて持ち回りに置き、`doctor` の経路では子を起こさせない (読み直せば、中身の無い宣言で読めない側になる)。
    @Test("fork から引いたスケッチの doctor の依存の行は、版を名乗る")
    func theDoctorNamesTheVersionOfAFork() throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0")])
        let readers = try Readers(answering: Dump.fork)
        _ = DependencyVersion.declaredProvider(forPackageAt: sketch, makeProcess: { readers($0) })
        let home = try TestScratch.directory("mokume-fork-home")
        let state = DoctorCommand.probeState(
            in: sketch, facetBase: sketch, environment: [:], home: home, currentDirectory: sketch)
        let line = DoctorCommand.stateLines(state).first { $0.hasPrefix("mokume dependency:") }
        #expect(line?.hasPrefix("mokume dependency: 0.47.0") == true, "\(line ?? "nil")")
        #expect(line?.contains("pointing at a path") == false)
        #expect(readers.count == 1)
    }

    /// 古い形 `.package(name:url:)` では、product の参照が宣言の名前 (`MokumeMirror`) を指す。
    @Test("name: で名付けたミラーの依存も、その pin の版を読む")
    func readsThePinOfANamedMirror() throws {
        let sketch = try makeSketch(pins: [("mokume-mirror", "0.46.1")])
        #expect(
            DependencyVersion.resolved(forPackageAt: sketch, declaration: .read(try Dump.package(Dump.mirror)))
                == "0.46.1")
    }

    /// **どの target が引いていても数える。** 道具立ては同じ product を持つ 2 つのパッケージを 1 つのグラフに
    /// 入れないので、テストの target だけが引く fork も、グラフの中の mokume である。
    @Test("テストの target だけが product mokume を引いていても、その依存の pin を読む")
    func readsThePinWhenOnlyATestTargetUsesIt() throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0"), ("helper-lib", "1.0.0")])
        #expect(
            DependencyVersion.state(forPackageAt: sketch, declaration: .read(try Dump.package(Dump.testOnly)))
                == .version("0.47.0"))
    }

    /// 完了条件 3。**誤って別の依存の版を mokume の版と言わない** — スケッチの宣言が product `mokume` を引いて
    /// いなければ読まない。依存の依存として載った fork は、スケッチの宣言からはどれが mokume か決められない
    /// (決めるには依存の宣言まで読むことになる) ので読まない。
    @Test("スケッチの宣言が product mokume を引いていなければ、依存の依存の pin も mokume の版と読まない")
    func doesNotReadATransitivePin() throws {
        let sketch = try makeSketch(pins: [("helper-lib", "1.0.0"), ("mokume-fork", "0.47.0")])
        let declaration = DependencyVersion.Declaration.read(try Dump.package(Dump.transitive))
        #expect(DependencyVersion.resolved(forPackageAt: sketch, declaration: declaration) == nil)
        #expect(DependencyVersion.state(forPackageAt: sketch, declaration: declaration) == .notPinned(.notDeclared))
    }

    /// **名指さない参照は、どの依存かを決めない** — `dependencies: ["mokume"]` も `package:` の無い `.product` も
    /// 正当な書き方で、「どの依存も引いていない」とは言えない。
    @Test(
        "パッケージを名指さずに product mokume を引いていれば、どの依存かを決められないと読む",
        arguments: [Dump.byName, Dump.unpackaged])
    func anUnnamedReferenceIsNotDecided(dump: String) throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0")])
        let declaration = DependencyVersion.Declaration.read(try Dump.package(dump))
        #expect(DependencyVersion.resolved(forPackageAt: sketch, declaration: declaration) == nil)
        #expect(DependencyVersion.state(forPackageAt: sketch, declaration: declaration) == .notPinned(.providerUnnamed))
    }

    /// product `mokume` を、名前の違う 2 つの依存が引いている。**どちらとも決めない。**
    @Test("2 つの別の依存が product mokume を引いていれば、どちらの版とも言わない")
    func doesNotPickBetweenTwoProviders() throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0"), ("mokume-other", "0.48.0")])
        let declaration = DependencyVersion.Declaration.read(try Dump.package(Dump.two))
        #expect(DependencyVersion.resolved(forPackageAt: sketch, declaration: declaration) == nil)
        #expect(
            DependencyVersion.state(forPackageAt: sketch, declaration: declaration)
                == .notPinned(.ambiguous(["mokume-fork", "mokume-other"])))
    }

    /// パスで指した依存は pin を持たない。**そう読めたことを状態に持つ** (doctor が「パスで指している」と言える)。
    @Test("パスで指した依存から product mokume を引いていれば、パスの依存なので pin が無いと読む")
    func readsAPathDependencyAsSuch() throws {
        let sketch = try makeSketch(pins: [("swift-syntax", "603.0.2")])
        #expect(
            DependencyVersion.state(forPackageAt: sketch, declaration: .read(try Dump.package(Dump.path)))
                == .notPinned(.providerNotPinned(identity: "mokume", path: true)))
    }

    /// 宣言は fork を引くが、`Package.resolved` がまだその pin を持たない (宣言を書き換えた後・解決の前)。
    @Test("product mokume を引く依存の pin が無ければ、その依存の pin が無いと読む")
    func readsAMissingPinOfTheProvider() throws {
        let sketch = try makeSketch(pins: [("other-lib", "1.2.0")])
        #expect(
            DependencyVersion.state(forPackageAt: sketch, declaration: .read(try Dump.package(Dump.fork)))
                == .notPinned(.providerNotPinned(identity: "mokume-fork", path: false)))
    }

    /// identity `mokume` の pin が在れば、宣言を読まずにそれを読む (雛形の形。費用も変わらない)。
    @Test("identity mokume の pin は、宣言を読まずに今までどおり読む")
    func keepsReadingTheDefaultIdentity() throws {
        let sketch = try makeSketch(pins: [("mokume", "0.46.0"), ("swift-syntax", "603.0.2")])
        let readers = try Readers(answering: Dump.fork)
        #expect(DependencyVersion.resolved(forPackageAt: sketch, declaration: readers.declaration) == "0.46.0")
        #expect(readers.count == 0, "雛形の形で dump-package を起こした")
    }

    /// **宣言を既に持つ呼び手 (`run`・`render`・`watch` の導き) は、子を起こさない** (#3984・#1067)。渡された宣言を
    /// 使ったことは、持ち回りに別の答え (mokume を引かない宣言) を先に置いて見る — 渡された宣言を使わずに持ち回りを
    /// 引けば、版が読めない。
    @Test("読んだ宣言を渡せば、宣言を読み直さずに fork の pin を読む")
    func aGivenDeclarationIsNotReadAgain() throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0")])
        let other = try Readers(answering: Dump.transitive)
        #expect(DependencyVersion.declaredProvider(forPackageAt: sketch, makeProcess: { other($0) }) == .notDeclared)
        let declaration = DependencyVersion.Declaration.read(try Dump.package(Dump.fork))
        #expect(DependencyVersion.pin(forPackageAt: sketch, declaration: declaration) == .version("0.47.0"))
        #expect(DependencyVersion.state(forPackageAt: sketch, declaration: declaration) == .version("0.47.0"))
        #expect(
            DoctorCommand.mismatchReading(forPackageAt: sketch, tool: "0.46.0", declaration: declaration)
                == .read(DoctorCommand.dependencyLine("0.47.0", tool: "0.46.0")))
        // 作り直しが組むたびに読む名乗りの手も、渡された宣言で読む
        let said = SaidLines()
        DoctorCommand.MismatchNotice(tool: "0.46.0", say: { said.append($0) })
            .check(in: sketch, declaration: declaration)
        #expect(said.all == [DoctorCommand.dependencyLine("0.47.0", tool: "0.46.0")])
        #expect(other.count == 1)
    }

    /// **呼び手が読もうとして読めなかった宣言は、もう一度読まない** — `run`・`bundle` の導きは宣言を読めなかった
    /// 回も名乗りの手を呼ぶ。同じ失敗を繰り返す子は起こさず、宣言を読めない理由にする。
    @Test("呼び手が読めなかった宣言は読み直さず、宣言を読めないと読む")
    func anUnreadableDeclarationIsNotReadAgain() throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0")])
        // 持ち回りに読める答えを先に置く。読めなかった宣言を読み直す (持ち回りを引く) と、版が読めてしまう
        let fork = try Readers(answering: Dump.fork)
        _ = DependencyVersion.declaredProvider(forPackageAt: sketch, makeProcess: { fork($0) })
        #expect(DependencyVersion.state(forPackageAt: sketch, declaration: .unreadable) == .notPinned(.declarationUnread(toolchain: nil)))
        #expect(DependencyVersion.Declaration(nil).isUnreadable)
    }

    // MARK: - 宣言の読み方 (子・期限・持ち回り)

    /// **確定として持ち回るのは、読めて答えが決まった回だけ。** 読めなかった回 (0 以外で終えた・答えなかった) は、
    /// 間の内は同じ鍵で読み直さず (1 回の `doctor` で子は 1 回)、間が過ぎた後の呼びで 1 回だけ読み直す。
    @Test(
        "読めなかった宣言は、間の内は読み直さず、間が過ぎたら 1 回だけ読み直す",
        arguments: ["failing", "silent"])
    func aFailedReadIsRetriedAfterAnInterval(kind: String) throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0")])
        let readers = kind == "failing" ? Readers.failing : Readers.silent
        let clock = Clock()
        func read() -> DependencyVersion.Provider {
            DependencyVersion.declaredProvider(
                forPackageAt: sketch, timeout: 0.2, makeProcess: { readers($0) }, now: { clock.now() })
        }
        for _ in 0..<3 { #expect(read() == .unread(toolchain: nil)) }
        #expect(readers.count == 1, "間の内に読み直した")
        #expect(readers.processes.allSatisfy { !$0.isRunning }, "期限を越えた子が残った")

        clock.advance(.seconds(29))
        _ = read()
        #expect(readers.count == 1, "間の内に読み直した")
        clock.advance(.seconds(2))
        _ = read()
        _ = read()
        #expect(readers.count == 2, "間が過ぎても読み直さなかった")
    }

    /// 読めなかった後、間を置いて読めれば、それを確定として持ち回る (時計が進んでも読み直さない)。
    @Test("読めなかった後に間を置いて読めれば、その結果を持ち回る")
    func aReadAfterAFailureIsKept() throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0")])
        let clock = Clock()
        let silent = Readers.silent
        #expect(
            DependencyVersion.declaredProvider(
                forPackageAt: sketch, timeout: 0.2, makeProcess: { silent($0) }, now: { clock.now() }) == .unread(toolchain: nil))
        clock.advance(.seconds(31))
        let fork = try Readers(answering: Dump.fork)
        for _ in 0..<2 {
            #expect(
                DependencyVersion.declaredProvider(forPackageAt: sketch, makeProcess: { fork($0) }, now: { clock.now() })
                    == .one(identity: "mokume-fork", path: false))
            clock.advance(.seconds(120))
        }
        #expect(fork.count == 1)
        #expect(DependencyVersion.resolved(forPackageAt: sketch, declaration: fork.declaration) == "0.47.0")
        #expect(fork.count == 1)
    }

    /// **同時に呼ばれても、読むのは 1 本ずつ。** 後から来た呼びは先の読みの答えを受け、子を重ねて起こさない。
    @Test("同じ宣言を同時に読みに来ても、子は 1 本しか起こさない")
    func concurrentReadsStartOneReader() throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0")])
        let file = try TestScratch.directory("mokume-fork-dump").appendingPathComponent("dump.json")
        try Data(Dump.fork.utf8).write(to: file)
        // 答えるまで少し掛かる子 (並べた呼びが、読んでいる間に来るように)
        let slow = Readers(executable: "/bin/sh", arguments: ["-c", "sleep 0.3; cat '\(file.path)'"])
        let answers = SaidLines()
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            let answer = DependencyVersion.declaredProvider(forPackageAt: sketch, makeProcess: { slow($0) })
            answers.append("\(answer)")
        }
        #expect(slow.count == 1)
        #expect(answers.all == Array(repeating: "\(DependencyVersion.Provider.one(identity: "mokume-fork", path: false))", count: 4))
    }

    /// **宣言は書き換えるまで読み直さない** — 版は作り直しのたびと `doctor` の中で何度も読まれる。書き換えたら読み直す。
    @Test("宣言は Package.swift を書き換えるまで 1 度しか読まず、書き換えたら読み直す")
    func readsTheDeclarationOncePerManifest() throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0")])
        let fork = try Readers(answering: Dump.fork)
        for _ in 0..<3 { _ = DependencyVersion.declaredProvider(forPackageAt: sketch, makeProcess: { fork($0) }) }
        #expect(fork.count == 1)

        try "// swift-tools-version: 6.2\n// changed\n".write(
            to: sketch.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let transitive = try Readers(answering: Dump.transitive)
        #expect(
            DependencyVersion.declaredProvider(forPackageAt: sketch, makeProcess: { transitive($0) }) == .notDeclared)
        #expect(transitive.count == 1)
    }

    /// **版ごとの宣言 (`Package@swift-*.swift`) も鍵に入る。** 道具立ては在ればそちらを読むので、足す・書き換える・
    /// 消すたびに読み直す。`watch` や MCP のような長く生きるプロセスが古い依存を持ち続けない。
    @Test("版ごとの宣言を足す・書き換える・消すと、宣言を読み直す")
    func aVersionSpecificManifestIsPartOfTheKey() throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0")])
        let fork = try Readers(answering: Dump.fork)
        func read() { _ = DependencyVersion.declaredProvider(forPackageAt: sketch, makeProcess: { fork($0) }) }
        read()
        #expect(fork.count == 1)

        let versioned = sketch.appendingPathComponent("Package@swift-6.2.swift")
        try "// swift-tools-version: 6.2\n".write(to: versioned, atomically: true, encoding: .utf8)
        read()
        #expect(fork.count == 2, "版ごとの宣言を足しても読み直さなかった")

        try "// swift-tools-version: 6.2\n// changed\n".write(to: versioned, atomically: true, encoding: .utf8)
        read()
        read()
        #expect(fork.count == 3, "版ごとの宣言を書き換えても読み直さなかった")

        try FileManager.default.removeItem(at: versioned)
        read()
        #expect(fork.count == 4, "版ごとの宣言を消しても読み直さなかった")
    }

    /// **宣言を読む子は標準入力を継がない** — `mokume mcp` では標準入力が JSON-RPC の経路で、子が読めば要求を奪う。
    @Test("宣言を読む子には、空のデバイスを標準入力として渡す")
    func theReaderDoesNotInheritStandardInput() throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0")])
        let fork = try Readers(answering: Dump.fork)
        _ = DependencyVersion.declaredProvider(forPackageAt: sketch, makeProcess: { fork($0) })
        let process = try #require(fork.processes.first)
        #expect(
            (process.standardInput as? FileHandle) === FileHandle.nullDevice,
            "\(String(describing: process.standardInput))")
    }

    /// **SwiftPM のサンドボックスの中で評価させ、置き場の錠を分ける** (#4199)。`doctor`・MCP は信頼していない場所の
    /// 宣言も読む。使い捨ての置き場を渡すので、同じ場所で `swift build` / `swift test` が握る錠を待たない。
    @Test("宣言を読む子は、使い捨ての置き場だけを渡し、サンドボックスを外す旗を渡さない")
    func theReaderKeepsTheSandbox() {
        let scratch = URL(fileURLWithPath: "/tmp/scratch", isDirectory: true)
        let process = DependencyVersion.dumpProcess(scratch: scratch)
        #expect(process.executableURL == RunCommand.envURL)
        #expect(process.arguments == ["swift", "package", "--scratch-path", scratch.path, "dump-package"])
        #expect(process.arguments?.contains("--disable-sandbox") == false)
    }

    // MARK: - 理由の文 (#3419)

    /// **パスで指していると言うのは、宣言でそう読めたときと、何も読む物が無いときだけ。** 依存の名前は宣言から
    /// 来るので、`doctor` は逃がして出し、MCP の案内には出さない。
    @Test("pin が引けない理由ごとに、doctor は読めた事実だけを言う")
    func theDoctorSaysWhyTheForkIsNotPinned() {
        let unread = DoctorCommand.dependencyLine(nil, state: .notPinned(.declarationUnread(toolchain: nil)))
        #expect(unread.contains("Package.swift could not be read"), "\(unread)")
        #expect(!unread.contains("pointing at a path"))

        let notDeclared = DoctorCommand.dependencyLine(nil, state: .notPinned(.notDeclared))
        #expect(notDeclared.contains("no dependency in Package.swift provides the `mokume` library"), "\(notDeclared)")
        #expect(!notDeclared.contains("pointing at a path"))

        let unnamed = DoctorCommand.dependencyLine(nil, state: .notPinned(.providerUnnamed))
        #expect(unnamed.contains("without naming its package"), "\(unnamed)")
        #expect(!unnamed.contains("no dependency"))
        #expect(!unnamed.contains("pointing at a path"))

        let path = DoctorCommand.dependencyLine(
            nil, state: .notPinned(.providerNotPinned(identity: "mokume", path: true)))
        #expect(path.contains("pointed at by path (`mokume`)"), "\(path)")

        let unpinned = DoctorCommand.dependencyLine(
            nil, state: .notPinned(.providerNotPinned(identity: "mokume-fork", path: false)))
        #expect(unpinned.contains("no pin for `mokume-fork`"), "\(unpinned)")
        #expect(unpinned.contains("once the dependencies can be fetched"), "解決できると断定した: \(unpinned)")
        #expect(!unpinned.contains("path"))

        let ambiguous = DoctorCommand.dependencyLine(
            nil, state: .notPinned(.ambiguous(["mokume-fork", "mokume-\u{1b}[31mx"])))
        #expect(ambiguous.contains("(`mokume-fork`, `mokume-\\u{1b}[31mx`)"), "\(ambiguous)")
        #expect(!ambiguous.contains("\u{1b}"))
        #expect(!ambiguous.contains("pointing at a path"))

        // 何も読む物が無い回 (ほかの pin も無い) は、今までの文言のまま
        #expect(DoctorCommand.dependencyLine(nil, state: .notPinned(.noPin)).contains("pointing at a path does this"))
    }

    /// **MCP の案内も同じ理由の文を使い、依存の名前は出さない。** パスで指しているときの手は、そう読めたときだけ
    /// 「そう見える」と言い、ほかは条件つきで添える。
    @Test("MCP の案内は、pin が引けない理由を doctor と同じ文で言い、依存の名前を出さない")
    func theAPIListSaysWhyTheForkIsNotPinned() throws {
        let sketch = try makeSketch(pins: [("mokume-fork", "0.47.0"), ("mokume-other", "0.48.0")])
        let locator = APIListLocator(directory: sketch, fetch: { _ in Data() })
        let ambiguous = DependencyVersion.State.notPinned(.ambiguous(["mokume-fork", "mokume-other"]))
        let text = locator.unknownVersionAdvice(ambiguous, asset: .index)
        #expect(text.contains(DependencyVersion.explanation(of: .ambiguous(["mokume-fork", "mokume-other"]), naming: false)), "\(text)")
        #expect(!text.contains("`mokume-fork`") && !text.contains("mokume-other"), "依存の名前を出した: \(text)")
        #expect(text.contains("If the sketch points at mokume by path"), "\(text)")
        #expect(!text.contains("That is how it looks"), "\(text)")

        let path = locator.unknownVersionAdvice(.notPinned(.providerNotPinned(identity: "mokume", path: true)), asset: .index)
        #expect(path.contains("That is how it looks when the sketch points at mokume by path"), "\(path)")
    }
}

extension DependencyVersion.Declaration {
    /// 読めなかったことを表すか (検査が見る)。
    var isUnreadable: Bool {
        if case .unreadable = self { return true }
        return false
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
        .init(tool: "0.46.0", say: { said.append($0) }, reading: { _, _, _ in .read(line) })
    }
}
