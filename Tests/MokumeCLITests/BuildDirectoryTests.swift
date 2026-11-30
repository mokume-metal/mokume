// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing
import mokume

@testable import MokumeCLI

@Suite("ビルドの置き場")
struct BuildDirectoryTests {
    // MARK: - 根

    @Test("根は、環境が与えなければホームの下のキャッシュ")
    func theRootDefaultsToTheCacheUnderHome() throws {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let root = try BuildDirectory.root(environment: [:], home: home)
        #expect(root.path == "/Users/example/Library/Caches/mokume/build")
    }

    @Test("環境が与えた根は、~ も相対も絶対にして使う")
    func theGivenRootIsExpanded() throws {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let given = try BuildDirectory.root(
            environment: [BuildDirectory.environmentKey: "/tmp/store"], home: home)
        #expect(given.path == "/tmp/store")
        // **空白だけは「書かれていない」として扱う。** 空の環境変数で共有が黙って
        // ルートへ落ちるのを避ける
        let blank = try BuildDirectory.root(
            environment: [BuildDirectory.environmentKey: "  "], home: home)
        #expect(blank.path == "/Users/example/Library/Caches/mokume/build")
    }

    // MARK: - 鍵

    /// `swift --version` の 1 行目の形。
    static let toolchain =
        "swift-driver version: 1.148.6 Apple Swift version 6.3.3 "
        + "(swiftlang-6.3.3.1.3 clang-2100.1.1.101)"

    static func manifest(local: Bool) -> SwiftPM.Package {
        let dependency = local ? #"{"fileSystem":[{"identity":"mokume"}]}"# : #"{"sourceControl":[{"identity":"mokume"}]}"#
        return try! #require(
            SwiftPM.package(
                inDumpOf: """
                    {"name":"hello",
                     "products":[{"name":"hello","type":{"executable":null}}],
                     "targets":[{"name":"hello"}],
                     "platforms":[],
                     "dependencies":[\(dependency)]}
                    """))
    }

    @Test("版で固定されていれば、道具立てと版で置き場を分ける")
    func aVersionPinKeysTheStore() throws {
        let shareability = BuildDirectory.shareability(
            package: Self.manifest(local: false), pin: .version("0.7.1"),
            toolchain: Self.toolchain)
        #expect(shareability == .shareable("swiftlang-6.3.3.1.3/0.7.1"))
    }

    /// **ブランチや改訂で固定したものを、版と混ぜない。** 混ぜると互いを作り直させ続け、
    /// 増分ビルドが 1.6 秒から 8 秒へ落ちる (#1055 の実測)。
    @Test("改訂で固定されていれば、版とは別の名前になる")
    func aRevisionPinIsKeptApartFromVersions() throws {
        let shareability = BuildDirectory.shareability(
            package: Self.manifest(local: false),
            pin: .revision("b8f9c7652cd8e23a7b45f97bc90f37739e072884"),
            toolchain: Self.toolchain)
        #expect(shareability == .shareable("swiftlang-6.3.3.1.3/rev-b8f9c7652cd8"))
    }

    /// **置き場の名前の 1 段に `/` や `..` を入れない** (#3535)。型を作って渡す口でも、版・改訂の形でなければ鍵にしない。
    @Test(
        "版・改訂の形でない固定は、置き場の鍵にせず、共有しない",
        arguments: [
            DependencyVersion.Pin.version("../../x"), .version("1/../../x"), .version(""), .version("1/2"),
            .revision("../../x"), .revision("/"), .revision(""), .revision("zzzz"),
        ])
    func aMalformedPinIsNotAKey(pin: DependencyVersion.Pin) {
        #expect(BuildDirectory.keySegment(pin: pin) == nil)
        #expect(BuildDirectory.storeName(pin: pin, toolchain: Self.toolchain) == nil)
        #expect(
            BuildDirectory.shareability(
                package: Self.manifest(local: false), pin: pin, toolchain: Self.toolchain)
                == .unshared(.unresolved))
        // 見る場所の候補にも、その鍵を入れない (パッケージ直下の `.build` だけ)
        let candidates = BuildDirectory.plausibleDirectories(
            for: URL(fileURLWithPath: "/work/hello"), root: URL(fileURLWithPath: "/root"), pin: pin,
            listing: { _ in ["swiftlang-6.3.3.1.3"] })
        #expect(candidates.map(\.path) == ["/work/hello/.build"])
    }

    /// 固定が引けない理由を分ける (#3535)。**読めているのに弾いた回を、読めない回と同じ名乗りにしない**
    /// — 読めない回は解決を待てば直り、弾いた回は pin の行を直す。
    @Test("固定が引けない理由は、弾いた回だけ別にし、あとは読めない回のまま")
    func theFallbackWithoutAPinTellsMalformedApart() {
        #expect(BuildDirectory.fallbackWithoutPin(state: .malformed(.version("../../x"))) == .malformedPin)
        #expect(BuildDirectory.fallbackWithoutPin(state: .malformed(.revision("zz"))) == .malformedPin)
        for state: DependencyVersion.State in [.unresolved, .notPinned(.noPin), .unreadable, .noPackage] {
            #expect(BuildDirectory.fallbackWithoutPin(state: state) == .unresolved, "\(state)")
        }
        // 弾いた回の名乗りは、値を含まず、`doctor` を指す
        let notice = BuildDirectory.Fallback.malformedPin.notice
        #expect(notice?.contains("not in the form of a version or revision") == true, "\(notice ?? "")")
        #expect(notice?.contains("doctor") == true, "\(notice ?? "")")
        #expect(notice?.contains("Cannot read") == false, "\(notice ?? "")")
    }

    @Test("まだ固定が読めなければ、共有しない")
    func anUnresolvedPackageIsNotShared() throws {
        let shareability = BuildDirectory.shareability(
            package: Self.manifest(local: false), pin: nil, toolchain: Self.toolchain)
        #expect(shareability == .unshared(.unresolved))
    }

    /// **mokume 自身の開発は、ソースからビルドする。** パスで指した先は版を名乗らない
    /// まま中身が動くので、同じ鍵で別物になる。
    @Test("パスで指した依存があれば、共有しない")
    func aPathDependencyIsNotShared() throws {
        let shareability = BuildDirectory.shareability(
            package: Self.manifest(local: true), pin: .version("0.7.1"),
            toolchain: Self.toolchain)
        #expect(shareability == .unshared(.localDependency))
    }

    /// **でっち上げて共有しない。** 置き場の 55% は道具立ての産物で、食い違うと
    /// 作り直しではなく硬い失敗 (`missing required module`) になる。
    @Test("道具立ての版が読めなければ、共有しない")
    func anUnknownToolchainIsNotShared() throws {
        #expect(
            BuildDirectory.shareability(
                package: Self.manifest(local: false), pin: .version("0.7.1"), toolchain: nil)
                == .unshared(.unknownToolchain))
        #expect(
            BuildDirectory.shareability(
                package: Self.manifest(local: false), pin: .version("0.7.1"),
                toolchain: "何かよく分からない出力") == .unshared(.unknownToolchain))
    }

    @Test("道具立ての語は、版と突き合わせられる形で取り出す")
    func theToolchainSegmentIsReadable() {
        #expect(BuildDirectory.toolchainSegment(from: Self.toolchain) == "swiftlang-6.3.3.1.3")
        #expect(BuildDirectory.toolchainSegment(from: nil) == nil)
        #expect(BuildDirectory.toolchainSegment(from: "swiftlang-") == nil, "語が空なら諦める")
    }

    // MARK: - 先客

    /// **ひな形は package = product = target を同じ名前にする**ので、この集合を
    /// 押さえれば実行ファイル・中間物・資材の包みのすべてを覆える。
    @Test("押さえる名前は、置き場で席が 1 つしか無いもの")
    func contestedNamesCoverEverySharedSlot() throws {
        let names = BuildDirectory.contestedNames(of: Self.manifest(local: false))
        #expect(names == ["hello"], "product 名と target 名が同じなら 1 つに畳む")
    }

    /// **置き場の名前にできないものは押さえない。** `.`・`..` は押さえる記録の置き場 `owners/<name>` が
    /// `owners` 自身か置き場の根を指す ([#2502](https://github.com/mokume-metal/mokume/issues/2502))。
    @Test("押さえる名前から、置き場の名前にできない綴り (/ を含む・空・.・..) は落とす")
    func contestedNamesDropSpellingsThatCannotBeNames() throws {
        let package = try #require(
            SwiftPM.package(
                inDumpOf: """
                    {"name":"x",
                     "products":[{"name":"..","type":{"executable":null}}],
                     "targets":[{"name":"."},{"name":"a/b"},{"name":""},{"name":"ok"},{"name":"..."}],
                     "platforms":[],
                     "dependencies":[]}
                    """))
        #expect(BuildDirectory.contestedNames(of: package) == ["ok", "..."])
    }

    @Test("誰も使っていない名前は取れる")
    func afreeNameIsClaimed() throws {
        let store = try Self.directory()
        let package = try Self.directory()
        #expect(BuildDirectory.claim(["hello"], for: package, in: store) == .free)
        // 2 度目も自分のものとして取れる
        #expect(BuildDirectory.claim(["hello"], for: package, in: store) == .free)
    }

    @Test("別のパッケージが先に使っている名前は取れない")
    func aTakenNameIsRefused() throws {
        let store = try Self.directory()
        let first = try Self.directory()
        let second = try Self.directory()
        #expect(BuildDirectory.claim(["hello"], for: first, in: store) == .free)
        #expect(
            BuildDirectory.claim(["hello"], for: second, in: store)
                == .taken(by: BuildDirectory.ownerPath(of: first)))
    }

    /// **読めなかったことと、書かれていないことを同じ顔にしない。** 空の記録を
    /// 「未使用」と読むと、書きかけを掴んだ側が先客を追い出す。
    @Test("読めない記録は、別人のものとして扱う")
    func anUnreadableClaimIsTreatedAsTaken() throws {
        let store = try Self.directory()
        let package = try Self.directory()
        let owners = BuildDirectory.ownersDirectory(in: store)
        try FileManager.default.createDirectory(at: owners, withIntermediateDirectories: true)
        try Data().write(to: owners.appendingPathComponent("hello"))
        #expect(
            BuildDirectory.claim(["hello"], for: package, in: store)
                == .taken(by: BuildDirectory.unreadableOwner))
    }

    /// 上と同じ倒し方を、**読み取り自体が失敗する**形でも見る (空の記録とは別の分岐)。
    @Test("記録が読み取れない形でも、別人のものとして扱う")
    func aClaimThatCannotBeReadAtAllIsTreatedAsTaken() throws {
        let store = try Self.directory()
        let package = try Self.directory()
        // ファイルの位置にディレクトリを置くと、作るのも読むのも失敗する
        try FileManager.default.createDirectory(
            at: BuildDirectory.ownersDirectory(in: store).appendingPathComponent("hello"),
            withIntermediateDirectories: true)
        #expect(
            BuildDirectory.claim(["hello"], for: package, in: store)
                == .taken(by: BuildDirectory.unreadableOwner))
    }

    /// 作って消したスケッチの名前が、共有を永久に塞がないようにする。
    @Test("先客のパッケージが消えていれば、名前を取り直せる")
    func aStaleClaimIsReleased() throws {
        let store = try Self.directory()
        let gone = try Self.directory()
        let package = try Self.directory()
        #expect(BuildDirectory.claim(["hello"], for: gone, in: store) == .free)
        try FileManager.default.removeItem(at: gone)
        #expect(BuildDirectory.claim(["hello"], for: package, in: store) == .free)
        // 取り直した後は、こちらが持ち主として記録されている
        let owner = try String(
            contentsOf: BuildDirectory.ownersDirectory(in: store)
                .appendingPathComponent("hello"), encoding: .utf8)
        #expect(
            owner.trimmingCharacters(in: .whitespacesAndNewlines)
                == BuildDirectory.ownerPath(of: package))
    }

    @Test("押さえる名前が 1 つでも取れなければ、共有しない")
    func oneTakenNameIsEnoughToRefuse() throws {
        let store = try Self.directory()
        let first = try Self.directory()
        let second = try Self.directory()
        #expect(BuildDirectory.claim(["b"], for: first, in: store) == .free)
        #expect(BuildDirectory.claim(["a", "b"], for: second, in: store) != .free)
    }

    // MARK: - 並べるだけの経路

    /// **読むだけの経路にプロセスを払わせない。** 道具立ての版を推さず、根を 1 段
    /// 列挙するので、道具立てを入れ替えた後でも前の置き場を見つけられる。
    @Test("置き場の候補は、根に在る道具立ての分だけ並ぶ")
    func plausibleDirectoriesEnumerateTheRoot() {
        let root = URL(fileURLWithPath: "/store", isDirectory: true)
        let package = URL(fileURLWithPath: "/sketch", isDirectory: true)
        let listed = BuildDirectory.plausibleDirectories(
            for: package, root: root, pin: .version("0.7.1"),
            listing: { _ in ["swiftlang-6.3.3.1.3", "swiftlang-6.2.0", "resolve", "owners"] })
        #expect(
            listed.map(\.path) == [
                "/store/swiftlang-6.2.0/0.7.1",
                "/store/swiftlang-6.3.3.1.3/0.7.1",
                "/sketch/.build",
            ], "道具立ての語だけを拾い、最後はいつでもパッケージ直下へ落ちる")
    }

    @Test("固定が読めなければ、候補はパッケージ直下だけ")
    func withoutAPinOnlyThePackageIsPlausible() {
        let listed = BuildDirectory.plausibleDirectories(
            for: URL(fileURLWithPath: "/sketch", isDirectory: true),
            root: URL(fileURLWithPath: "/store", isDirectory: true), pin: nil,
            listing: { _ in ["swiftlang-6.3.3.1.3"] })
        #expect(listed.map(\.path) == ["/sketch/.build"])
    }

    /// **共有の置き場が在ることは、このスケッチがそこを使っている証拠ではない。**
    /// 同じ版に依存する別のスケッチが作ったのかもしれず、先客に譲ってパッケージ直下へ
    /// 落ちた側にそれを名乗ると、切り分けの口が嘘をつく (実際に嘘をついた)。
    @Test("実際に建てている置き場は、記録から決める")
    func theSettledDirectoryComesFromTheRecord() throws {
        let root = try Self.directory()
        let store = root.appendingPathComponent("swiftlang-1/0.7.1", isDirectory: true)
        let mine = try Self.directory()
        let other = try Self.directory()
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: mine.appendingPathComponent(".build"), withIntermediateDirectories: true)

        // 先客が名前を押さえている = 共有の置き場は在るが、こちらのものではない
        #expect(BuildDirectory.claim(["hello"], for: other, in: store) == .free)
        #expect(
            BuildDirectory.settled(
                for: mine, root: root, pin: .version("0.7.1"),
                listing: { _ in ["swiftlang-1"] })
                == mine.appendingPathComponent(".build", isDirectory: true),
            "他人が使っている共有の置き場を、自分の跡として名乗っている")

        // 自分が押さえていれば、共有の置き場を名乗る
        #expect(BuildDirectory.claim(["kumo"], for: mine, in: store) == .free)
        #expect(
            BuildDirectory.settled(
                for: mine, root: root, pin: .version("0.7.1"),
                listing: { _ in ["swiftlang-1"] }) == store)
    }

    @Test("まだ 1 度も建てていなければ、跡は無い")
    func nothingBuiltMeansNoDirectory() throws {
        let root = try Self.directory()
        let package = try Self.directory()
        #expect(
            BuildDirectory.settled(
                for: package, root: root, pin: .version("0.7.1"), listing: { _ in [] }) == nil)
    }

    // MARK: - 道具立てへ渡す形

    @Test("パッケージ直下へ落ちたときは、置き場の指定を渡さない")
    func theInPackagePlacePassesNoArgument() {
        #expect(BuildDirectory.Place.inPackage(.localDependency).arguments.isEmpty)
    }

    @Test("外の置き場は、道具立ての綴りで渡す")
    func anOutsidePlaceIsPassedToTheToolchain() {
        let place = BuildDirectory.Place.outside(
            URL(fileURLWithPath: "/store/swiftlang-1/0.7.1", isDirectory: true), given: false)
        #expect(place.arguments == ["--scratch-path", "/store/swiftlang-1/0.7.1"])
    }

    /// **`build` と `--show-bin-path` に、同じ置き場と構成が渡る。** 片方だけに渡すと
    /// 名乗ったものと実際に起動するものが食い違う (#680 が構成で踏んだ形)。
    @Test("作るときの引数は、構成と置き場を必ず両方持つ")
    func theArgumentsCarryBothTheConfigurationAndThePlace() {
        let context = BuildContext(
            configuration: "release",
            place: .outside(URL(fileURLWithPath: "/store", isDirectory: true), given: false),
            product: "hello")
        #expect(
            context.arguments == ["-c", "release", "--scratch-path", "/store"]
                + BuildContext.indexStoreArguments)
    }

    /// **編集器のための索引は、どの経路でも建てさせない。** 誰も読まないものに
    /// 部屋ごと 32MB と、冷えた部屋の 1 秒を払っていた
    /// ([#1070](https://github.com/mokume-metal/mokume/issues/1070))。
    ///
    /// 構成も置き場も渡さない — **他に何も言うことが無くても、この綴りだけは残る**
    /// ことを見る。
    @Test("作るときの引数は、構成も置き場も無くても索引を切る")
    func theArgumentsAlwaysDisableTheIndexStore() {
        let context = BuildContext(
            configuration: nil, place: .inPackage(.localDependency), product: "hello")
        #expect(context.arguments == ["--disable-index-store"])
    }

    // MARK: - 名乗り

    /// **共有の常道では黙る。** 言うのは「そうしなかったとき」だけである。
    @Test("共有できたときは何も言わず、落ちたときだけ言う")
    func onlyTheFallbacksAreAnnounced() {
        #expect(
            BuildDirectory.Place.outside(
                URL(fileURLWithPath: "/store", isDirectory: true), given: false).notice == nil)
        // 開発の常道 (パスで指した依存) と、束ねるときも黙る
        #expect(BuildDirectory.Place.inPackage(.localDependency).notice == nil)
        #expect(BuildDirectory.Place.inPackage(.packaging).notice == nil)
        // 先客に譲ったことは必ず名乗る — 黙って別の置き場へ落ちない
        #expect(
            BuildDirectory.Place.inPackage(.nameTaken(by: "/other")).notice?.contains("/other")
                == true)
    }

    // MARK: -

    static func directory() throws -> URL {
        let url = try TestScratch.directory("mokume-store")
        return url
    }
}

/// 置き場を決める経路そのもの (宣言と固定と道具立てを実際に読む)。
///
/// **ビルドはしない。** 見たいのは「同名のスケッチが同じ場所を指さないこと」で、
/// `--show-bin-path` は建てずに答える — [#1055] が再現した壊れ方は、まさに 2 つの
/// パッケージから引いた bin path が同じ場所を返すことだった。
///
/// [#1055]: https://github.com/mokume-metal/mokume/issues/1055
@Suite("置き場を決める")
struct BuildPlacementTests {
    /// 同じ名前のスケッチを 2 つ作る (どちらも product `hello`)。
    ///
    /// 依存は取ってきた形にし、固定は手で書く — **ネットワークにも実際のビルドにも
    /// 依らせない**。決めるのに要るのは宣言と固定と道具立ての 3 つだけである。
    static func sketch(pinning version: String) throws -> URL {
        let root = try BuildDirectoryTests.directory()
        let sources = root.appendingPathComponent("Sources/hello", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try """
            // swift-tools-version: 6.2
            import PackageDescription
            let package = Package(
                name: "hello",
                products: [.executable(name: "hello", targets: ["hello"])],
                dependencies: [
                    .package(url: "https://github.com/mokume-metal/mokume.git", exact: "\(version)")
                ],
                targets: [.executableTarget(name: "hello", dependencies: [])]
            )
            """.write(
            to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "".write(
            to: sources.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
        try """
            {"originHash":"x","pins":[{"identity":"mokume","kind":"remoteSourceControl",
             "location":"https://github.com/mokume-metal/mokume.git",
             "state":{"revision":"abc123","version":"\(version)"}}],"version":3}
            """.write(
            to: root.appendingPathComponent("Package.resolved"), atomically: true, encoding: .utf8)
        return root
    }

    /// **同じ名前でも、指す場所が分かれる。** これが分かれていなかったとき、後から
    /// 建てたスケッチが先のものを上書きし、`--show-bin-path` は同じ場所を返していた。
    @Test("同名のスケッチ 2 本は、同じ出来上がりの場所を指さない")
    func twoSketchesOfTheSameNameDoNotShareTheirProduct() throws {
        let store = try BuildDirectoryTests.directory()
        let environment = [BuildDirectory.environmentKey: store.path]
        let first = try Self.sketch(pinning: "0.7.1")
        let second = try Self.sketch(pinning: "0.7.1")

        let a = try RunCommand.context(
            in: first, invocation: Invocation(place: first.path), environment: environment, afterReading: { _ in })
        let b = try RunCommand.context(
            in: second, invocation: Invocation(place: second.path), environment: environment, afterReading: { _ in })

        // 先に来たほうが共有の置き場を取り、名乗ることは無い (常道なので黙る)
        #expect(a.place.notice == nil)
        #expect(a.place != .inPackage(.nameTaken(by: BuildDirectory.ownerPath(of: second))))
        if case .outside(let url, given: false) = a.place {
            #expect(
                url.path.contains("\(store.lastPathComponent)/"), "共有の置き場は根の下にある")
            #expect(url.lastPathComponent == "0.7.1", "鍵は固定された版")
        } else {
            Issue.record("先に来たスケッチが共有の置き場を使っていない: \(a.place)")
        }

        // 後から来たほうは今までどおりパッケージ直下へ落ち、**そう名乗る**
        #expect(b.place == .inPackage(.nameTaken(by: BuildDirectory.ownerPath(of: first))))
        let notice = try #require(b.place.notice)
        #expect(notice.contains(first.path))

        // **決め手は、出来上がりの場所が違うこと。** 建てずに引ける
        let binA = try RunCommand.binPath(in: first, context: a)
        let binB = try RunCommand.binPath(in: second, context: b)
        #expect(binA != binB, "同名のスケッチが同じ場所へ実行ファイルを置こうとしている")
        // 一時ディレクトリは /var と /private/var のどちらの綴りでも現れるので、
        // 前置きではなく「そのパッケージの直下の .build か」で見る
        #expect(
            binB.path.contains("\(second.lastPathComponent)/.build/"),
            "落ちた先はそのパッケージの直下")
    }

    /// **違う版は同じ部屋に入れない。** 混ぜると互いを作り直させ続ける (1.6 秒 → 8 秒)。
    @Test("固定された版が違えば、別の置き場になる")
    func differentPinsGetDifferentStores() throws {
        let store = try BuildDirectoryTests.directory()
        let environment = [BuildDirectory.environmentKey: store.path]
        let older = try Self.sketch(pinning: "0.6.0")
        let newer = try Self.sketch(pinning: "0.7.1")

        let a = try RunCommand.context(
            in: older, invocation: Invocation(place: older.path), environment: environment, afterReading: { _ in })
        let b = try RunCommand.context(
            in: newer, invocation: Invocation(place: newer.path), environment: environment, afterReading: { _ in })
        // 名前は取り合うが (どちらも product `hello`)、鍵が違うので部屋も違う
        #expect(a.place != b.place)
        let binA = try RunCommand.binPath(in: older, context: a)
        let binB = try RunCommand.binPath(in: newer, context: b)
        #expect(binA != binB)
    }

    /// **fork から引いた mokume の固定でも鍵を作り、宣言を読み直さない** (#4199)。導きは宣言を 1 度読んでいるので、
    /// どの依存が mokume かもそれで決める (`dump-package` を重ねて起こさない — #3984・#1067)。読み直していないことは、
    /// 持ち回りに別の答え (mokume を引かない宣言) を先に置いて見る — 導きの宣言を使わずに持ち回りを引けば、固定が
    /// 引けず共有しない。
    ///
    /// 導きが宣言を読むところ (``RunCommand/dumpPackage(in:running:)``) には差し替えの口が無いので、この検査は実物の
    /// `dump-package` を 1 回起こす (この suite のほかの導きの検査と同じ)。
    @Test("fork から引いたスケッチは、その固定の版の置き場を使い、宣言を読み直さない")
    func aForkedPinKeysTheStoreWithoutReadingTheDeclarationAgain() throws {
        let store = try BuildDirectoryTests.directory()
        let sketch = try Self.sketch(pinning: "0.47.0")
        try """
            // swift-tools-version: 6.2
            import PackageDescription
            let package = Package(
                name: "hello",
                products: [.executable(name: "hello", targets: ["hello"])],
                dependencies: [.package(url: "https://github.com/alice/mokume-fork.git", exact: "0.47.0")],
                targets: [
                    .executableTarget(
                        name: "hello", dependencies: [.product(name: "mokume", package: "mokume-fork")])
                ]
            )
            """.write(
            to: sketch.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try """
            {"originHash":"x","pins":[{"identity":"mokume-fork","kind":"remoteSourceControl",
             "location":"https://github.com/alice/mokume-fork.git",
             "state":{"revision":"abc123","version":"0.47.0"}}],"version":3}
            """.write(
            to: sketch.appendingPathComponent("Package.resolved"), atomically: true, encoding: .utf8)

        let other = try ForkedDependencyVersionTests.Readers(answering: ForkedDependencyVersionTests.Dump.transitive)
        #expect(DependencyVersion.declaredProvider(forPackageAt: sketch, makeProcess: { other($0) }) == .notDeclared)

        let context = try RunCommand.context(
            in: sketch, invocation: Invocation(place: sketch.path),
            environment: [BuildDirectory.environmentKey: store.path], resolver: { _, _ in }, afterReading: { _ in })
        guard case .outside(let url, given: false) = context.place else {
            Issue.record("fork の固定で共有の置き場を使っていない (導きの宣言を使っていない): \(context.place)")
            return
        }
        #expect(url.lastPathComponent == "0.47.0", "鍵は fork の固定の版")
        #expect(other.count == 1)
    }

    /// **明示されたら理由を確かめない。** 既定を変えたので、戻す口が要る。
    ///
    /// **相対パスは走らせた場所から解く** (#2323 の判断・案 A)。スケッチの外 (`work/`) で
    /// `run probe --scratch-path sp` と打てば置き場は `work/sp` — 隣に並ぶ `render --out` と
    /// 同じ基準である。スケッチの中で打てば、いままでどおりスケッチの下になる。
    @Test("置き場を明示すれば、走らせた場所から解いてそこを使う")
    func anExplicitScratchPathWins() throws {
        let store = try BuildDirectoryTests.directory()
        let sketch = try Self.sketch(pinning: "0.7.1")
        let work = try BuildDirectoryTests.directory()
        let environment = [BuildDirectory.environmentKey: store.path]

        // スケッチの外で、場所を渡して打った
        let outside = try RunCommand.context(
            in: sketch,
            invocation: Invocation(place: sketch.path, scratchPath: "sp", currentDirectory: work),
            environment: environment, afterReading: { _ in })
        guard case .outside(let url, given: true) = outside.place else {
            Issue.record("明示した置き場を使っていない: \(outside.place)")
            return
        }
        #expect(url.path == work.appendingPathComponent("sp").standardizedFileURL.path)
        #expect(outside.place.arguments == ["--scratch-path", url.path])
        // 明示した人へ理由を説かない
        #expect(outside.place.notice == nil)

        // スケッチの中で打てば、スケッチの下 (従来の `--scratch-path .build`)
        let inside = try RunCommand.context(
            in: sketch,
            invocation: Invocation(scratchPath: ".build", currentDirectory: sketch),
            environment: environment, afterReading: { _ in })
        #expect(
            inside.place == .outside(
                sketch.appendingPathComponent(".build", isDirectory: true).standardizedFileURL,
                given: true))
    }

    // MARK: - 依存を解決する間の名乗り (#3427)

    /// 名乗りと解決の手を記録する。**呼ばれた順が要る** — 名乗りは `swift` を起こす前でなければ、
    /// 名乗りの意味が無い。
    private final class ResolveRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        var events: [String] { lock.withLock { log } }
        func record(_ event: String) { lock.withLock { log.append(event) } }
    }

    /// 依存を持たない最小のスケッチ。**固定 (`Package.resolved`) は書かない** — 作ったばかりの
    /// スケッチと同じ「解決が要る」状態にするため。
    private static func unresolvedSketch() throws -> URL {
        let root = try BuildDirectoryTests.directory()
        let sources = root.appendingPathComponent("Sources/hello", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try """
            // swift-tools-version: 6.2
            import PackageDescription
            let package = Package(
                name: "hello",
                products: [.executable(name: "hello", targets: ["hello"])],
                targets: [.executableTarget(name: "hello", dependencies: [])]
            )
            """.write(
            to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "".write(
            to: sources.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
        return root
    }

    /// 解決の偽の手。`swift` の引数を記録し、`writesOn` の副コマンドで起こされたら (`nil` ならどの副コマンドでも)、
    /// 本物の解決と同じくスケッチ直下へ mokume の固定を書く。
    private static func resolver(
        recording recorder: ResolveRecorder, writesOn subcommand: String?
    ) -> (_ arguments: [String], _ directory: URL) -> Void {
        { arguments, directory in
            recorder.record("swift \(arguments.joined(separator: " "))")
            if let subcommand, arguments.dropFirst().first != subcommand { return }
            try? """
                {"originHash":"x","pins":[{"identity":"mokume","kind":"remoteSourceControl",
                 "location":"https://github.com/mokume-metal/mokume.git",
                 "state":{"revision":"abc123","version":"0.50.0"}}],"version":3}
                """.write(
                to: directory.appendingPathComponent("Package.resolved"), atomically: true, encoding: .utf8)
        }
    }

    @Test("固定が無くて解決を起こす回は、swift を起こす前に 1 行名乗り、Package.resolved が無ければ update で解決する")
    func announcesBeforeResolving() throws {
        let store = try BuildDirectoryTests.directory()
        let sketch = try Self.unresolvedSketch()
        let recorder = ResolveRecorder()

        _ = try RunCommand.context(
            in: sketch, invocation: Invocation(place: sketch.path),
            environment: [BuildDirectory.environmentKey: store.path],
            announce: { recorder.record("say: \($0)") },
            resolver: Self.resolver(recording: recorder, writesOn: nil),
            afterReading: { _ in })

        // 名乗りが 1 度、解決より先。綴りはこのとおり (#3427)。行は足さない (#4073)
        //
        // **`Package.resolved` の無いスケッチは `update` で解決する** (#4073)。`resolve` は共有の置き場に残る
        // 別のスケッチの版を採るので、作ったばかりのスケッチが最新の 0.x に届かない (`Templates.libraryMinimumVersion`)。
        // `update` が固定を書けば、`resolve` を重ねない。偽の手はどの副コマンドでも固定を書くので、副コマンドを
        // 確かめるのは下の引数の並びの比較だけである (置き場に古い版が残っていても最新を採ることは、SwiftPM の
        // 振る舞いなのでこの検査では見ない)
        let resolving = store.appendingPathComponent(BuildDirectory.resolveSegment, isDirectory: true)
        #expect(
            recorder.events == [
                "say: Resolving the sketch's dependencies… (the first one takes a while)",
                "swift package update --scratch-path \(resolving.path)",
            ])
        #expect(DependencyVersion.pin(forPackageAt: sketch) == .version("0.50.0"))
    }

    /// **`update` が固定を書けなかったら、`resolve` で置き場に在る版を採る** (#4073)。取りに行けない回
    /// (オフライン) に、置き場に在る版で組めていたものを組めなくしない。名乗りは足さない。
    @Test("update が Package.resolved を書けなければ、名乗りを足さずに resolve で解決し直す")
    func fallsBackToResolveWhenUpdateWritesNothing() throws {
        let store = try BuildDirectoryTests.directory()
        let sketch = try Self.unresolvedSketch()
        let recorder = ResolveRecorder()

        _ = try RunCommand.context(
            in: sketch, invocation: Invocation(place: sketch.path),
            environment: [BuildDirectory.environmentKey: store.path],
            announce: { recorder.record("say: \($0)") },
            resolver: Self.resolver(recording: recorder, writesOn: "resolve"),
            afterReading: { _ in })

        let resolving = store.appendingPathComponent(BuildDirectory.resolveSegment, isDirectory: true)
        #expect(
            recorder.events == [
                "say: Resolving the sketch's dependencies… (the first one takes a while)",
                "swift package update --scratch-path \(resolving.path)",
                "swift package resolve --scratch-path \(resolving.path)",
            ])
        #expect(DependencyVersion.pin(forPackageAt: sketch) == .version("0.50.0"))
    }

    /// **`Package.resolved` が在るのに mokume の固定が引けない回は、`resolve` のまま** (#4073)。`update` は
    /// 在るファイルの他の依存の固定まで動かすので、作ったばかりのスケッチ (ファイルが無い) に限る。
    @Test(
        "Package.resolved が在れば、mokume の固定が引けなくても update ではなく resolve で解決する",
        arguments: [
            #"{"pins":[{"identity":"swift-syntax","state":{"version":"603.0.2"}}],"version":3}"#,
            "{ not json",
            "",
        ])
    func keepsResolveWhenAResolvedFileIsThere(resolved: String) throws {
        let store = try BuildDirectoryTests.directory()
        let sketch = try Self.unresolvedSketch()
        try resolved.write(
            to: sketch.appendingPathComponent("Package.resolved"), atomically: true, encoding: .utf8)
        let recorder = ResolveRecorder()

        _ = try RunCommand.context(
            in: sketch, invocation: Invocation(place: sketch.path),
            environment: [BuildDirectory.environmentKey: store.path],
            announce: { recorder.record("say: \($0)") },
            resolver: { arguments, _ in recorder.record("swift \(arguments.prefix(2).joined(separator: " "))") },
            afterReading: { _ in })

        #expect(
            recorder.events == [
                "say: Resolving the sketch's dependencies… (the first one takes a while)",
                "swift package resolve",
            ])
    }

    /// **`run` / `watch` が、版・改訂の形でない pin を「読めない」と言わない** (#3535)。置き場の選び方 (共有しない・
    /// 解決を 1 回走らせる) は読めない回と同じで、名乗りだけが「形でない」と言い、値は出さず `doctor` を指す。
    @Test(
        "pin が版・改訂の形でなければ、共有せず、そう名乗る (値は出さない)",
        arguments: [
            #"{"version":"../../x","revision":"abc123"}"#, #"{"version":""}"#,
            #"{"branch":"main","revision":"../../x"}"#, #"{"version":"1.0\u001b[31mx"}"#,
        ])
    func aMalformedPinIsNotSharedAndSaidSo(state: String) throws {
        let store = try BuildDirectoryTests.directory()
        // 宣言は正しい版のまま、`Package.resolved` だけを書き換える
        let sketch = try Self.sketch(pinning: "0.7.1")
        try #"{"pins":[{"identity":"mokume","state":\#(state)}],"version":3}"#.write(
            to: sketch.appendingPathComponent("Package.resolved"), atomically: true, encoding: .utf8)
        let recorder = ResolveRecorder()

        let context = try RunCommand.context(
            in: sketch, invocation: Invocation(place: sketch.path),
            environment: [BuildDirectory.environmentKey: store.path],
            announce: { recorder.record("say: \($0)") },
            resolver: { arguments, _ in recorder.record("swift \(arguments.prefix(2).joined(separator: " "))") },
            afterReading: { _ in })

        #expect(context.place == .inPackage(.malformedPin), "共有の置き場へ落とした: \(context.place)")
        #expect(context.place.arguments.isEmpty)
        let notice = try #require(context.place.notice)
        #expect(notice.contains("not in the form of a version or revision"), "\(notice)")
        #expect(notice.contains("doctor"), "\(notice)")
        #expect(!notice.contains("Cannot read the dependency version"), "\(notice)")
        #expect(!notice.contains("../../x") && !notice.contains("\u{1b}"), "弾いた値が出た: \(notice)")
        // 共有の根へは何も作っていない
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.path).isEmpty)
        // 解決を走らせる手は、読めない回と変えない
        #expect(recorder.events.last == "swift package resolve", "\(recorder.events)")
    }

    @Test("固定がある回は解決を起こさず、何も名乗らない")
    func staysSilentWhenAlreadyPinned() throws {
        let store = try BuildDirectoryTests.directory()
        let sketch = try Self.sketch(pinning: "0.7.1")
        let recorder = ResolveRecorder()

        _ = try RunCommand.context(
            in: sketch, invocation: Invocation(place: sketch.path),
            environment: [BuildDirectory.environmentKey: store.path],
            announce: { recorder.record("say: \($0)") },
            resolver: { _, _ in recorder.record("swift") }, afterReading: { _ in })

        #expect(recorder.events.isEmpty)
    }

    @Test("置き場を明示した回は、解決を起こさず何も名乗らない")
    func staysSilentWithExplicitScratchPath() throws {
        let sketch = try Self.unresolvedSketch()
        let work = try BuildDirectoryTests.directory()
        let recorder = ResolveRecorder()

        _ = try RunCommand.context(
            in: sketch,
            invocation: Invocation(place: sketch.path, scratchPath: "sp", currentDirectory: work),
            announce: { recorder.record("say: \($0)") },
            resolver: { _, _ in recorder.record("swift") }, afterReading: { _ in })

        #expect(recorder.events.isEmpty)
    }

    /// 見張りの書き方は、端末で速さの行を消してから書く (#685)。名乗りが同じ書き方を通る。
    @Test("見張りでは、名乗りの行も速さの行を消してから書く形になる")
    func watchSaysThroughItsOwnWriter() {
        #expect(
            WatchCommand.line(RunCommand.resolvingLine, isTerminal: true)
                == "\r\u{1B}[2K" + RunCommand.resolvingLine)
        #expect(WatchCommand.line(RunCommand.resolvingLine, isTerminal: false) == RunCommand.resolvingLine)
    }

    // MARK: - 作り直しの結果の読み方

    /// **3 つの失敗を混ぜない。** 次の一手が違う。
    @Test("作り直しが通らなければ、作り直しの失敗として投げる")
    func aFailedBuildIsThrownAsSuch() {
        let result = RunCommand.Rebuilt(
            status: 2, output: "", executable: nil,
            binPath: URL(fileURLWithPath: "/bin", isDirectory: true), product: "hello")
        #expect(throws: CommandFailure.buildFailed(status: 2)) {
            try RunCommand.executable(from: result, in: URL(fileURLWithPath: "/sketch"))
        }
    }

    /// 置き場の計画が古いと、道具立ては「Build complete!」と言って何も作らない。
    /// **終了コードだけを見ていると、そこを成功として通してしまう。**
    @Test("通ったのに建っていなければ、建っていないと投げる")
    func aBuildThatProducedNothingIsThrown() {
        let result = RunCommand.Rebuilt(
            status: 0, output: "Build complete!", executable: nil,
            binPath: URL(fileURLWithPath: "/store/debug", isDirectory: true), product: "hello")
        #expect(throws: CommandFailure.productNotBuilt(product: "hello", path: "/store/debug")) {
            try RunCommand.executable(from: result, in: URL(fileURLWithPath: "/sketch"))
        }
    }

    @Test("走らせるものを決められなければ、宣言の失敗として投げる")
    func anUndeclaredProductIsThrownAsSuch() {
        let result = RunCommand.Rebuilt(
            status: 0, output: "", executable: nil,
            binPath: URL(fileURLWithPath: "/store/debug", isDirectory: true), product: nil)
        #expect(throws: CommandFailure.noExecutable(path: "/sketch")) {
            try RunCommand.executable(from: result, in: URL(fileURLWithPath: "/sketch"))
        }
    }
}
