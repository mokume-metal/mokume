// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing
import mokume

@testable import MokumeCLI

/// 束ねるときの組み立てと、配る前の検査。
///
/// 組み上げ自体は道具立てを呼ぶので重い。ここで見るのは**組み上がった後の並びと判定**で、
/// 実際に走るところまでの通しは ``TemplateBuildTests`` が受け持つ。
@Suite("束ねる")
struct BundleCommandTests {
    private func makeWorkspace() throws -> URL {
        let root = try TestScratch.directory("mokume-bundle")
        return root
    }

    /// 組み上がったつもりの並び (実行ファイルと、隣に並んだ包み) を作る。
    private func makeBuildOutput(in root: URL) throws -> URL {
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        let bundle = bin.appendingPathComponent("demo_demo.bundle/assets", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try "木目".write(
            to: bundle.appendingPathComponent("mark.txt"), atomically: true, encoding: .utf8)
        let executable = bin.appendingPathComponent("demo")
        try "#!/bin/sh\n".write(to: executable, atomically: true, encoding: .utf8)
        return executable
    }

    private let identity = AppIdentity(
        name: "Demo", identifier: "org.example.demo", version: "1.2.3")

    @Test("組み上がりが、包みの並びになる")
    func theLayoutIsAnApplicationBundle() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)

        let app = try BundleCommand.assemble(
            executable: executable, identity: identity, minimumSystemVersion: "26.0",
            into: root.appendingPathComponent("out", isDirectory: true), excluding: [])

        #expect(app.lastPathComponent == "Demo.app")
        for path in ["Contents/Info.plist", "Contents/MacOS/demo", "Contents/Resources/demo_demo.bundle"] {
            #expect(
                FileManager.default.fileExists(atPath: app.appendingPathComponent(path).path),
                "包みに \(path) が無い")
        }
    }

    @Test("名乗りが、包みの一覧として書き出される")
    func theIdentityIsWrittenIntoTheBundle() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)

        let app = try BundleCommand.assemble(
            executable: executable, identity: identity, minimumSystemVersion: "26.0",
            into: root.appendingPathComponent("out", isDirectory: true), excluding: [])

        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let plist =
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        #expect(plist?["CFBundleIdentifier"] as? String == "org.example.demo")
        #expect(plist?["CFBundleName"] as? String == "Demo")
        #expect(plist?["CFBundleExecutable"] as? String == "demo")
    }

    /// 文言が包みの一覧に入るのは、`assemble` を通った後の Info.plist で見る。
    @Test("書いた許可の文言が、組み上がった包みの Info.plist に入る")
    func theUsageTextsAreWrittenIntoTheBundle() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        var written = identity
        written.cameraUsage = "木目のカメラ映像を絵にするため"
        written.microphoneUsage = "Grain listens to the room"
        written.localNetworkUsage = "Grain は、同じネットワークの照明卓に合図を送ります"

        let app = try BundleCommand.assemble(
            executable: executable, identity: written, minimumSystemVersion: "26.0",
            into: root.appendingPathComponent("out", isDirectory: true), excluding: [])

        let plist = try readInfoPlist(of: app)
        #expect(plist["NSCameraUsageDescription"] as? String == "木目のカメラ映像を絵にするため")
        #expect(plist["NSMicrophoneUsageDescription"] as? String == "Grain listens to the room")
        #expect(
            plist["NSLocalNetworkUsageDescription"] as? String
                == "Grain は、同じネットワークの照明卓に合図を送ります")
    }

    @Test("文言を書かなければ、許可の鍵は包みに入らない")
    func noUsageKeysWithoutTexts() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)

        let app = try BundleCommand.assemble(
            executable: executable, identity: identity, minimumSystemVersion: "26.0",
            into: root.appendingPathComponent("out", isDirectory: true), excluding: [])

        let plist = try readInfoPlist(of: app)
        #expect(plist["NSCameraUsageDescription"] == nil)
        #expect(plist["NSMicrophoneUsageDescription"] == nil)
        #expect(plist["NSLocalNetworkUsageDescription"] == nil)
    }

    private func readInfoPlist(of app: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try #require(plist as? [String: Any])
    }

    /// 前の版の資材が残ると、消したはずのものが配られる — しかも手元では動く。
    @Test("組み直しは、前の中身を残さない")
    func rebuildingDoesNotKeepTheOldContents() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)

        let app = try BundleCommand.assemble(
            executable: executable, identity: identity, minimumSystemVersion: "26.0", into: out, excluding: [])
        let stale = app.appendingPathComponent("Contents/Resources/old.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)

        _ = try BundleCommand.assemble(
            executable: executable, identity: identity, minimumSystemVersion: "26.0", into: out, excluding: [])
        #expect(!FileManager.default.fileExists(atPath: stale.path))
    }

    // MARK: - 消すのは --out の直下の自分の .app だけ (#2309)

    /// **名前の検めとは別の守り。** 消してよいのは `--out` の直下にある、前の版の自分の
    /// `.app` だけである。名乗りを通らずに組んだ `AppIdentity` (`/` を含む名前) を渡しても、
    /// `--out` の外も中も消さずに投げる ([#2309](https://github.com/mokume-metal/mokume/issues/2309))。
    ///
    /// `..` は在るディレクトリを経てしか解けないので、`--out` を先に作っておく (本文の再現の
    /// 「2 回目は bundle/ が在るので .. が解ける」と同じ状況)。
    @Test(
        "作る .app が --out の直下でなければ、何も消さずに投げる",
        arguments: ["../victim", "AC/DC", "sub/../victim"])
    func anAppOutsideTheOutputIsNeverRemoved(name: String) throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        // `sub/../victim` が `--out` の直下の victim.app を指すように、sub も置く
        try FileManager.default.createDirectory(
            at: out.appendingPathComponent("sub", isDirectory: true),
            withIntermediateDirectories: true)
        // 消されてはならないもの: --out の外 (隣) と、--out の直下の別の .app
        var kept: [URL] = []
        for victim in [root.appendingPathComponent("victim.app"), out.appendingPathComponent("victim.app")] {
            try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
            let keep = victim.appendingPathComponent("keep.txt")
            try "keep".write(to: keep, atomically: true, encoding: .utf8)
            kept.append(keep)
        }
        let before = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()

        let unchecked = AppIdentity(name: name, identifier: "org.example.bund", version: "0.1.0")
        // 2 回打っても同じ (本文の再現は 2 回目で消えた)
        for _ in 0..<2 {
            #expect(throws: CommandFailure.self, "\(name) で投げなかった") {
                try BundleCommand.assemble(
                    executable: executable, identity: unchecked, minimumSystemVersion: "26.0",
                    into: out, excluding: [])
            }
        }
        for keep in kept {
            #expect(FileManager.default.fileExists(atPath: keep.path), "\(name) で \(keep.path) が消えた")
        }
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: out.path).sorted() == before,
            "\(name) で --out の下に何かを作った")
        #expect(!FileManager.default.fileExists(atPath: out.appendingPathComponent("AC").path))
    }

    // MARK: - 消すのは前の版の自分の .app だけ (#2500)

    /// `--out` の直下に、mokume が作ったのではない `Grain.app` (中に `keep.txt`) を置く。
    private func placeForeignApp(
        named name: String = "Grain", in out: URL, asFile: Bool = false
    ) throws -> URL {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let app = out.appendingPathComponent("\(name).app", isDirectory: !asFile)
        if asFile {
            try "keep".write(to: app, atomically: true, encoding: .utf8)
            return app
        }
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let keep = app.appendingPathComponent("keep.txt")
        try "keep".write(to: keep, atomically: true, encoding: .utf8)
        return keep
    }

    /// 印の鍵を持たない `Info.plist` を `<app>/Contents/` へ書く (この変更より前の出力の形)。
    private func writeUnmarkedInfoPlist(identifier: String, into app: URL) throws {
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }

    private let grain = AppIdentity(name: "Grain", identifier: "org.example.grain", version: "0.1.0")

    /// 消さずに投げた失敗が `cannotCreate` で、場所を名指しし、手で消すことを言っていること。
    private func expectRefusal(
        at app: URL, _ body: () throws -> Void,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        do {
            try body()
            Issue.record("投げなかった", sourceLocation: sourceLocation)
        } catch {
            guard let failure = error as? CommandFailure, case .cannotCreate(let path, let reason) = failure
            else {
                Issue.record("cannotCreate で投げていない: \(error)", sourceLocation: sourceLocation)
                return
            }
            #expect(path == app.path, sourceLocation: sourceLocation)
            #expect(reason.contains("confirmed"), "\(reason)", sourceLocation: sourceLocation)
            #expect(reason.contains("by hand"), "\(reason)", sourceLocation: sourceLocation)
        }
    }

    @Test("mokume の出力と確かめられない Grain.app は、何も消さずに投げる")
    func aForeignAppIsNotRemoved() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let keep = try placeForeignApp(in: out)
        let app = out.appendingPathComponent("Grain.app")

        expectRefusal(at: app) {
            _ = try BundleCommand.assemble(
                executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        }
        #expect(FileManager.default.fileExists(atPath: keep.path), "keep.txt が消えた")
    }

    @Test("別の誰かの識別子を持つ Grain.app も、印が無ければ消さずに投げる")
    func anAppWithAnotherIdentifierIsNotRemoved() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let keep = try placeForeignApp(in: out)
        let app = out.appendingPathComponent("Grain.app")
        try writeUnmarkedInfoPlist(identifier: "com.someone.grain", into: app)

        expectRefusal(at: app) {
            _ = try BundleCommand.assemble(
                executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        }
        #expect(FileManager.default.fileExists(atPath: keep.path), "keep.txt が消えた")
    }

    @Test("Grain.app がファイルでも、消さずに投げる")
    func aFileNamedLikeTheAppIsNotRemoved() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let file = try placeForeignApp(in: out, asFile: true)

        expectRefusal(at: file) {
            _ = try BundleCommand.assemble(
                executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep")
    }

    /// 止まるのはビルドの前でなければならない。中身の無い `Package.swift` なので、ビルドへ進んで
    /// いれば `dump-package` で別の失敗 (`toolchainFailed`) になる。
    @Test("run は、作り直せない Grain.app をビルドの前に断る")
    func bundlingStopsBeforeBuildingOverAForeignApp() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try "// 中身の無い宣言\n".write(
            to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try #"{"name": "Grain", "identifier": "org.example.grain", "version": "0.1.0"}"#
            .write(
                to: root.appendingPathComponent(AppIdentity.fileName), atomically: true,
                encoding: .utf8)
        let out = root.appendingPathComponent(BundleCommand.defaultOutputDirectory, isDirectory: true)
        let keep = try placeForeignApp(in: out)

        expectRefusal(at: out.appendingPathComponent("Grain.app")) {
            try BundleCommand.run([root.path])
        }
        #expect(FileManager.default.fileExists(atPath: keep.path), "keep.txt が消えた")
    }

    @Test("印のある Grain.app は、足したファイルを消して作り直される")
    func aMarkedAppIsRebuilt() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let app = try BundleCommand.assemble(
            executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        let added = app.appendingPathComponent("added.txt")
        try "x".write(to: added, atomically: true, encoding: .utf8)

        _ = try BundleCommand.assemble(
            executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        #expect(!FileManager.default.fileExists(atPath: added.path))
    }

    /// 印は識別子に依らない (案 P)。識別子だけ変えた作り直しも通る。
    @Test("識別子だけ変えても、印のある Grain.app は作り直される")
    func aMarkedAppIsRebuiltWithAnotherIdentifier() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let app = try BundleCommand.assemble(
            executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        let added = app.appendingPathComponent("added.txt")
        try "x".write(to: added, atomically: true, encoding: .utf8)

        let renamed = AppIdentity(name: "Grain", identifier: "org.example.other", version: "0.2.0")
        _ = try BundleCommand.assemble(
            executable: executable, identity: renamed, minimumSystemVersion: "26.0", into: out, excluding: [])
        #expect(!FileManager.default.fileExists(atPath: added.path))
        #expect(
            try readInfoPlist(of: app)["CFBundleIdentifier"] as? String == "org.example.other")
    }

    /// この変更より前の出力 (印の鍵が無い) は、識別子が今の名乗りと同じなら前の版とみなす (案 R)。
    @Test("印が無くても、識別子が同じ Grain.app は作り直される")
    func anUnmarkedAppWithTheSameIdentifierIsRebuilt() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let keep = try placeForeignApp(in: out)
        let app = out.appendingPathComponent("Grain.app")
        try writeUnmarkedInfoPlist(identifier: grain.identifier, into: app)

        _ = try BundleCommand.assemble(
            executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        #expect(!FileManager.default.fileExists(atPath: keep.path), "前の出力が残った")
        #expect(try readInfoPlist(of: app)[AppIdentity.bundledMarkKey] as? Bool == true)
    }

    // MARK: - 上書きするのは前の版の自分の紙だけ (#3054)

    /// `--out` の直下の `How to open Grain.txt` の場所。
    private func grainNote(in out: URL) -> URL {
        out.appendingPathComponent(BundleCommand.noteFileName(for: grain))
    }

    /// 利用者の覚え書き (先頭の行が `How to open Grain` でない) を紙の場所に置く。
    private func placeForeignNote(in out: URL) throws -> URL {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let note = grainNote(in: out)
        try "my own memo\n".write(to: note, atomically: true, encoding: .utf8)
        return note
    }

    /// 止まるのはビルドの前でなければならない。中身の無い `Package.swift` なので、ビルドへ進んで
    /// いれば `dump-package` で別の失敗 (`toolchainFailed`) になる。紙も `.app` も変わらない。
    @Test("run は、利用者の How to open Grain.txt をビルドの前に断り、何も変えない")
    func bundlingStopsBeforeBuildingOverAForeignNote() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try "// 中身の無い宣言\n".write(
            to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try #"{"name": "Grain", "identifier": "org.example.grain", "version": "0.1.0"}"#
            .write(
                to: root.appendingPathComponent(AppIdentity.fileName), atomically: true,
                encoding: .utf8)
        let out = root.appendingPathComponent(BundleCommand.defaultOutputDirectory, isDirectory: true)
        let note = try placeForeignNote(in: out)

        do {
            try BundleCommand.run([root.path])
            Issue.record("投げなかった")
        } catch {
            guard let failure = error as? CommandFailure, case .cannotCreate(let path, let reason) = failure
            else {
                Issue.record("cannotCreate で投げていない (ビルドへ進んだ): \(error)")
                return
            }
            #expect(path == note.path)
            #expect(reason.contains("confirmed"), "\(reason)")
            #expect(reason.contains("by hand"), "\(reason)")
        }
        #expect(try String(contentsOf: note, encoding: .utf8) == "my own memo\n")
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: out.path) == [note.lastPathComponent])
    }

    /// 書く直前の確かめ (`finish` が呼ぶ口)。ビルドの前の確かめだけでは、その後に置かれたものを守れない。
    @Test("紙を書く口も、利用者のファイルを上書きしない")
    func writingTheNoteDoesNotOverwriteAForeignFile() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appendingPathComponent("out", isDirectory: true)
        let note = try placeForeignNote(in: out)

        expectRefusal(at: note) {
            _ = try BundleCommand.writeOpeningNote(
                for: grain, beside: out.appendingPathComponent("Grain.app"))
        }
        #expect(try String(contentsOf: note, encoding: .utf8) == "my own memo\n")
    }

    @Test("リンク (生きていても壊れていても) と、ディレクトリの紙は、何も変えずに断る")
    func linksAndDirectoriesAreNotReplacedAsNotes() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let note = grainNote(in: out)
        // リンクの先は、先頭の行だけなら mokume の紙と読める (辿って確かめないことを見る)
        let target = root.appendingPathComponent("target.txt")
        try BundleCommand.openingNote(for: grain).write(to: target, atomically: true, encoding: .utf8)

        try FileManager.default.createSymbolicLink(at: note, withDestinationURL: target)
        expectRefusal(at: note) { _ = try BundleCommand.replaceableNote(for: grain, in: out) }
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: note.path) == target.path)
        #expect(
            try String(contentsOf: target, encoding: .utf8) == BundleCommand.openingNote(for: grain))
        try FileManager.default.removeItem(at: note)

        let missing = root.appendingPathComponent("no-such-file.txt")
        try FileManager.default.createSymbolicLink(at: note, withDestinationURL: missing)
        expectRefusal(at: note) {
            _ = try BundleCommand.writeOpeningNote(
                for: grain, beside: out.appendingPathComponent("Grain.app"))
        }
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: note.path) == missing.path)
        #expect(!FileManager.default.fileExists(atPath: missing.path), "リンクの先に書いた")
        try FileManager.default.removeItem(at: note)

        try FileManager.default.createDirectory(at: note, withIntermediateDirectories: false)
        expectRefusal(at: note) { _ = try BundleCommand.replaceableNote(for: grain, in: out) }
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: note.path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
    }

    @Test("前の回に mokume が書いた紙は上書きされ、紙が無ければ書かれる")
    func anOwnNoteIsReplacedAndAnAbsentOneIsWritten() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appendingPathComponent("out", isDirectory: true)
        let app = out.appendingPathComponent("Grain.app")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let note = grainNote(in: out)

        #expect(try BundleCommand.writeOpeningNote(for: grain, beside: app) == note)
        #expect(try String(contentsOf: note, encoding: .utf8) == BundleCommand.openingNote(for: grain))

        try (BundleCommand.openingNote(for: grain) + "\nedited tail\n")
            .write(to: note, atomically: true, encoding: .utf8)
        _ = try BundleCommand.writeOpeningNote(for: grain, beside: app)
        #expect(try String(contentsOf: note, encoding: .utf8) == BundleCommand.openingNote(for: grain))
    }

    /// 印は先頭の行そのもの。名前の前方一致 (`Grain 2`) や、行の途中の一致は通さない。
    @Test("先頭の行が How to open Grain と一致しない紙は断る")
    func onlyTheExactFirstLineMarksANote() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let note = grainNote(in: out)

        for text in [
            "How to open Grain 2\n\nbody", "\nHow to open Grain\n", "my notes\nHow to open Grain\n",
            " How to open Grain\n", "",
        ] {
            try text.write(to: note, atomically: true, encoding: .utf8)
            #expect(!BundleCommand.isOwnNote(note, identity: grain), "\(text.debugDescription) を通した")
        }
        for text in ["How to open Grain", "How to open Grain\n", "How to open Grain\n\nbody"] {
            try text.write(to: note, atomically: true, encoding: .utf8)
            #expect(BundleCommand.isOwnNote(note, identity: grain), "\(text.debugDescription) を断った")
        }
        // 文字として読めないものは確かめられない側に倒す
        try Data([0x48, 0xFF, 0xFE]).write(to: note)
        #expect(!BundleCommand.isOwnNote(note, identity: grain))
    }

    /// 読む前に大きさで断る。先頭の行が合っていても、上限を超える紙は確かめられない側に倒す。
    @Test("上限を超える大きさの紙は、先頭の行が合っていても読まずに断る")
    func anOversizedNoteIsNotRead() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let note = grainNote(in: out)
        let head = BundleCommand.openingNote(for: grain) + "\n"

        let within = head + String(repeating: "x", count: BundleCommand.openingNoteReadLimit - head.utf8.count)
        try within.write(to: note, atomically: true, encoding: .utf8)
        #expect(BundleCommand.isOwnNote(note, identity: grain), "上限ちょうどの紙を断った")

        try (within + "x").write(to: note, atomically: true, encoding: .utf8)
        expectRefusal(at: note) { _ = try BundleCommand.replaceableNote(for: grain, in: out) }
    }

    /// 名前には改行が入りうる (`AppIdentity.make` は途中の `\n` を通す)。印を行として割ると、
    /// 自分の紙を 2 回目から断る。
    @Test("名前に改行があっても、前の回に書いた自分の紙は 2 回目も上書きできる")
    func aNameWithANewlineStillMatchesItsOwnNote() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let multiline = AppIdentity(name: "Gr\nain", identifier: "org.example.grain", version: "0.1.0")
        let app = out.appendingPathComponent("Gr\nain.app")

        let note = try BundleCommand.writeOpeningNote(for: multiline, beside: app)
        _ = try BundleCommand.writeOpeningNote(for: multiline, beside: app)
        #expect(try String(contentsOf: note, encoding: .utf8) == BundleCommand.openingNote(for: multiline))
        // 名前の途中までしか合わない紙は通さない
        try "How to open Gr\n".write(to: note, atomically: true, encoding: .utf8)
        #expect(!BundleCommand.isOwnNote(note, identity: multiline))
    }

    /// APFS の既定は大文字小文字を区別せず、`How to open grain.txt` は `How to open Grain.txt` と
    /// 同じファイルに当たる。**名前の部分だけ**大文字小文字を無視し、`How to open ` は完全一致のまま。
    @Test("名前の大文字小文字だけが違う自分の紙は断らず、How to open の部分は完全一致のまま")
    func theNameInTheMarkIgnoresCaseButTheLeadDoesNot() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let note = grainNote(in: out)
        try BundleCommand.openingNote(for: grain).write(to: note, atomically: true, encoding: .utf8)

        let lower = AppIdentity(name: "grain", identifier: "org.example.grain", version: "0.1.0")
        #expect(BundleCommand.isOwnNote(note, identity: lower), "Grain の紙を grain で断った")

        try "how to open Grain\n".write(to: note, atomically: true, encoding: .utf8)
        #expect(!BundleCommand.isOwnNote(note, identity: grain), "How to open の大文字小文字を無視した")
        try "How to open Grainy\n".write(to: note, atomically: true, encoding: .utf8)
        #expect(!BundleCommand.isOwnNote(note, identity: grain), "名前の前方一致を通した")
    }

    /// 人かエディタが触っただけの形 (CRLF への変換・BOM) は、自分の紙として受ける。
    @Test("CRLF に変換された紙と、UTF-8 の BOM 付きの紙も自分の紙と確かめる")
    func aNoteConvertedToCRLFOrWithABOMIsStillOwn() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let note = grainNote(in: out)
        let own = BundleCommand.openingNote(for: grain)
        let multiline = AppIdentity(name: "Gr\nain", identifier: "org.example.grain", version: "0.1.0")

        try own.replacingOccurrences(of: "\n", with: "\r\n").write(
            to: note, atomically: true, encoding: .utf8)
        #expect(BundleCommand.isOwnNote(note, identity: grain), "CRLF の紙を断った")
        try ("\u{FEFF}" + own).write(to: note, atomically: true, encoding: .utf8)
        #expect(BundleCommand.isOwnNote(note, identity: grain), "BOM 付きの紙を断った")
        try ("\u{FEFF}" + own.replacingOccurrences(of: "\n", with: "\r\n")).write(
            to: note, atomically: true, encoding: .utf8)
        #expect(BundleCommand.isOwnNote(note, identity: grain), "BOM 付きの CRLF の紙を断った")
        try BundleCommand.openingNote(for: multiline).replacingOccurrences(of: "\n", with: "\r\n")
            .write(to: note, atomically: true, encoding: .utf8)
        #expect(BundleCommand.isOwnNote(note, identity: multiline), "改行入りの名前の CRLF の紙を断った")
        // BOM は 1 つだけ読み飛ばす
        try ("\u{FEFF}\u{FEFF}" + own).write(to: note, atomically: true, encoding: .utf8)
        #expect(!BundleCommand.isOwnNote(note, identity: grain), "BOM を 2 つ読み飛ばした")
    }

    // MARK: - 退ける手順と、確かめる形 (#2500 の反証)

    /// 他人の `.app` の形。`Contents/Info.plist` に mokume の印を入れた「自分の出力に見える」実体を、
    /// `directory` の下の `named` に作る。
    @discardableResult
    private func makeMarkedApp(named: String = "Real.app", in directory: URL) throws -> URL {
        let app = directory.appendingPathComponent(named, isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(
            fromPropertyList: [AppIdentity.bundledMarkKey: true, "CFBundleIdentifier": "x.y"],
            format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        try "mine".write(
            to: app.appendingPathComponent("keep.txt"), atomically: true, encoding: .utf8)
        return app
    }

    /// 前の出力を消す途中で止まっても、`<name>.app` の場所に半端なものを残さない。消せないものを
    /// 中に置いて「消す途中で止まる」を作る (`removeItem` が中で失敗する)。
    @Test("前の出力を消し切れなくても、Grain.app は新しい出力だけになり、消し損ねは一時の名前に残る")
    func aFailedRemovalLeavesNoHalfAppAtTheName() throws {
        let root = try makeWorkspace()
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let app = try BundleCommand.assemble(
            executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        let locked = app.appendingPathComponent("Contents/Resources/locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try "old".write(
            to: locked.appendingPathComponent("old.txt"), atomically: true, encoding: .utf8)
        chmod(locked.path, 0o555)  // 中の old.txt を消せない
        defer {
            // 退けた先 (一時の名前) の中も戻してから片付ける
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: out.path) {
                for entry in entries {
                    chmod(
                        out.appendingPathComponent(entry)
                            .appendingPathComponent("Contents/Resources/locked").path, 0o755)
                }
            }
            chmod(locked.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }

        let rebuilt = try BundleCommand.assemble(
            executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])

        #expect(rebuilt.path == app.path)
        #expect(
            !FileManager.default.fileExists(
                atPath: rebuilt.appendingPathComponent("Contents/Resources/locked").path),
            "前の出力の消し残りが Grain.app に残った")
        #expect(try readInfoPlist(of: rebuilt)[AppIdentity.bundledMarkKey] as? Bool == true)
        let names = try FileManager.default.contentsOfDirectory(atPath: out.path)
        let remnants = names.filter {
            BundleCommand.isOwnRemnant(out.appendingPathComponent($0), name: grain)
        }
        #expect(remnants.count == 1, "消し損ねが一時の置き場に残っていない: \(names)")
    }

    @Test("消し損ねた一時の名前は、次の回に、その形のものだけ消える")
    func onlyRemnantsOfTheRetiringShapeAreRemoved() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let uuid = UUID().uuidString
        let mine = ".Grain.app.removing-\(uuid)"
        // 消してはいけないもの: UUID でない・別の作品の名前・ふつうの隠しファイル
        let others = [
            ".Grain.app.removing-notauuid", ".Other.app.removing-\(uuid)", ".Grain.app",
            "Grain.app.removing-\(uuid)",
        ]
        for name in [mine] + others {
            let directory = out.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try "x".write(
                to: directory.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        }

        _ = try BundleCommand.assemble(
            executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])

        #expect(!FileManager.default.fileExists(atPath: out.appendingPathComponent(mine).path))
        for name in others {
            #expect(
                FileManager.default.fileExists(atPath: out.appendingPathComponent(name).path),
                "\(name) が消えた")
        }
    }

    @Test("rename で退けられなければ、黙らずに投げ、Grain.app は元のまま")
    func aFailedRetireIsNotSilent() throws {
        let root = try makeWorkspace()
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let app = try BundleCommand.assemble(
            executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        let added = app.appendingPathComponent("added.txt")
        try "x".write(to: added, atomically: true, encoding: .utf8)
        chmod(out.path, 0o555)  // --out の中で名前を変えられない
        defer {
            chmod(out.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }

        do {
            _ = try BundleCommand.assemble(
                executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
            Issue.record("投げなかった")
        } catch {
            guard case .cannotCreate(let path, _) = error else {
                Issue.record("cannotCreate で投げていない: \(error)")
                return
            }
            #expect(path == app.path, "Grain.app を名指ししていない: \(path)")
        }
        #expect(FileManager.default.fileExists(atPath: added.path), "Grain.app が変わった")
    }

    @Test("生きたシンボリックリンクの Grain.app は、先が mokume の出力でも外さずに断る")
    func aLiveSymlinkIsNotFollowedAndNotRemoved() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let target = try makeMarkedApp(in: root)
        let link = out.appendingPathComponent("Grain.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        expectRefusal(at: link) {
            _ = try BundleCommand.assemble(
                executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        }
        #expect(
            (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == target.path,
            "リンクが外れた")
        #expect(
            FileManager.default.fileExists(atPath: target.appendingPathComponent("keep.txt").path))
    }

    @Test("壊れたシンボリックリンクの Grain.app も、消さずに断る")
    func aDanglingSymlinkIsRefused() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let link = out.appendingPathComponent("Grain.app")
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: root.appendingPathComponent("no-such").path)

        expectRefusal(at: link) {
            _ = try BundleCommand.assemble(
                executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        }
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
    }

    /// 形が外れるもの (`Contents` や `Info.plist` がリンク・大きすぎる・普通のファイルでない) は、読まずに断る。
    @Test(
        "Contents や Info.plist の形が外れる Grain.app は、読まずに消さずに断る",
        arguments: ["contentsLink", "plistLink", "plistHuge", "plistDirectory"])
    func anAppOfTheWrongShapeIsRefused(shape: String) throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let other = try makeMarkedApp(named: "Other.app", in: root)  // 印のある本物の中身
        let app = out.appendingPathComponent("Grain.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let keep = app.appendingPathComponent("keep.txt")
        try "keep".write(to: keep, atomically: true, encoding: .utf8)
        let realContents = other.appendingPathComponent("Contents")
        switch shape {
        case "contentsLink":
            try FileManager.default.createSymbolicLink(at: contents, withDestinationURL: realContents)
        case "plistLink":
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: contents.appendingPathComponent("Info.plist"),
                withDestinationURL: realContents.appendingPathComponent("Info.plist"))
        case "plistHuge":
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            // 印は入っているが、上限を越える大きさ
            var data = try PropertyListSerialization.data(
                fromPropertyList: [AppIdentity.bundledMarkKey: true], format: .xml, options: 0)
            data.append(Data(repeating: 0x20, count: BundleCommand.infoPlistReadLimit + 1))
            try data.write(to: contents.appendingPathComponent("Info.plist"))
        default:
            try FileManager.default.createDirectory(
                at: contents.appendingPathComponent("Info.plist", isDirectory: true),
                withIntermediateDirectories: true)
        }

        expectRefusal(at: app) {
            _ = try BundleCommand.assemble(
                executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        }
        #expect(FileManager.default.fileExists(atPath: keep.path), "\(shape) で keep.txt が消えた")
    }

    @Test("Info.plist が書く一覧に、mokume の印の鍵がある")
    func theInfoPlistCarriesTheMark() {
        let plist = grain.infoPlist(executable: "grain", minimumSystemVersion: "26.0")
        #expect(plist[AppIdentity.bundledMarkKey] as? Bool == true)
    }

    /// 組み立ての途中で止まって残った `.app` が、手で消すまで先へ進めない形にならない。
    @Test("組み立ての途中で止まって残った .app は、次の回に作り直せる")
    func aHalfBuiltAppCanBeRebuilt() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let missing = root.appendingPathComponent("bin/no-such-executable")

        #expect(throws: CommandFailure.self) {
            try BundleCommand.assemble(
                executable: missing, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        }
        #expect(throws: Never.self) {
            try BundleCommand.assemble(
                executable: executable, identity: grain, minimumSystemVersion: "26.0", into: out, excluding: [])
        }
    }

    /// 裏側。**ファイル名にできる名前は、いままでどおり `--out` の直下に包みと紙ができる。**
    @Test("/ の無い名前は、--out の直下に包みと開き方の紙ができる", arguments: ["Bund", "My Sketch", "木目"])
    func aPlainNameLandsDirectlyInTheOutput(name: String) throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let named = AppIdentity(name: name, identifier: "org.example.bund", version: "0.1.0")

        let app = try BundleCommand.assemble(
            executable: executable, identity: named, minimumSystemVersion: "26.0", into: out, excluding: [])
        let note = try BundleCommand.writeOpeningNote(for: named, beside: app)

        #expect(app.standardizedFileURL == out.appendingPathComponent("\(name).app").standardizedFileURL)
        #expect(note.standardizedFileURL == out.appendingPathComponent("How to open \(name).txt").standardizedFileURL)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
                == ["How to open \(name).txt", "\(name).app"].sorted())
    }

    // MARK: - 名前の長さ (#2501)

    /// **239 までの名前は、いままでどおり `--out` の直下に包みと紙ができる** ([#2501](https://github.com/mokume-metal/mokume/issues/2501))。
    /// 紙は `write(to:atomically: true)` で書くので、途中の一時ファイルの名前で上限が下がるなら
    /// ここが赤くなる — 計算ではなく、紙を実際に書いて確かめる。名乗りの段を通して組み、
    /// 線の内側であることも見る。`が` × 119 は、ファイルシステムへ渡る形 (か + 濁点) で 238。
    @Test(
        "239 までの名前は、--out の直下に包みと開き方の紙ができる (紙を実際に書く)",
        arguments: [
            RepeatedName("a", 239), RepeatedName("木", 239), RepeatedName("😀", 119, unitsEach: 2),
            RepeatedName("\u{304C}", 119, unitsEach: 2),
        ])
    func aNameUpToTheLimitLandsDirectlyInTheOutput(given: RepeatedName) throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let named = try AppIdentity.make(
            from: AppIdentity.Wire(
                name: given.name, identifier: "org.example.bund", version: "0.1.0"),
            path: root.appendingPathComponent(AppIdentity.fileName).path)

        let app = try BundleCommand.assemble(
            executable: executable, identity: named, minimumSystemVersion: "26.0", into: out, excluding: [])
        let note = try BundleCommand.writeOpeningNote(for: named, beside: app)

        #expect(FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path))
        #expect(try String(contentsOf: note, encoding: .utf8) == BundleCommand.openingNote(for: named))
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
                == ["How to open \(given.name).txt", "\(given.name).app"].sorted())
    }

    /// 裏側。**線はちょうど「紙が書けなくなる長さ」の始まりにある** — 239 を越える名前は、検めが
    /// 無くても `.app` までは作れて紙で落ちる (直す前に、ビルドと署名の後で起きていたこと)。
    /// だから越える名前を断っても、成功していた名前は 1 つも失わない。名乗りを通らずに組んだ
    /// `AppIdentity` で、実際のファイルシステムに書いて確かめる。
    @Test(
        "239 を越える名前は、検めが無ければ .app はできても紙が書けない",
        arguments: [
            RepeatedName("a", 240), RepeatedName("木", 240), RepeatedName("😀", 120, unitsEach: 2),
            RepeatedName("\u{304C}", 120, unitsEach: 2),
        ])
    func aNameBeyondTheLimitCannotHaveItsNote(given: RepeatedName) throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let out = root.appendingPathComponent("out", isDirectory: true)
        let unchecked = AppIdentity(
            name: given.name, identifier: "org.example.bund", version: "0.1.0")

        let app = try BundleCommand.assemble(
            executable: executable, identity: unchecked, minimumSystemVersion: "26.0", into: out, excluding: [])
        #expect(throws: CommandFailure.self, "\(given.testDescription) の紙が書けた") {
            try BundleCommand.writeOpeningNote(for: unchecked, beside: app)
        }
    }

    /// 上限 (239) は紙の名前から決まる。**紙の名前を変えたら、上限も合わせて動かす** — 動かさないと
    /// 紙が書けない名前を通すか、書ける名前を断る。ここがその食い違いで赤くなる。
    @Test("上限ちょうどの名前で、開き方の紙の名前がちょうどファイル名の上限になる")
    func theLimitIsWhereTheNoteFillsAFileName() {
        let identity = AppIdentity(
            name: String(repeating: "a", count: AppIdentity.maximumNameLength),
            identifier: "org.example.bund", version: "0.1.0")
        #expect(
            FileNameLength.of(BundleCommand.noteFileName(for: identity))
                == AppIdentity.fileNameLimit)
    }

    @Test("宣言された包みが入っていなければ止まる")
    func aMissingDeclaredBundleStops() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let app = try BundleCommand.assemble(
            executable: executable, identity: identity, minimumSystemVersion: "26.0",
            into: root.appendingPathComponent("out", isDirectory: true), excluding: [])

        #expect(throws: Never.self) { try BundleCommand.check(app, contains: ["demo_demo.bundle"]) }
        #expect(throws: (any Error).self) {
            try BundleCommand.check(app, contains: ["demo_other.bundle"])
        }
    }

    /// **実行 product が使わない target の包みは入れず、必須の検査も同じ範囲を見る** (#3982)。
    /// テストの target の fixture (`<pkg>_DemoTests.bundle`) が配る `.app` に入っていた。除く範囲は
    /// 宣言の依存の閉包で決める (``SwiftPM/Package/ResourceScope/excluded``)。
    /// 依存のパッケージの包み (`mokume_MokumeCore.bundle`) は宣言を辿らずに入れる。コピーから
    /// 除いた包みを「欠けている」と読まないことと、要る包みが欠ければ従来どおり止まることも見る。
    ///
    /// 期待する一覧は完了条件から: テストの target だけの包み (`Sketch_DemoTests`) は入らない。作品の
    /// 実行 target (`Sketch_Demo`)・作品のライブラリ (`Sketch_Lib`、組めた回)・依存のパッケージ
    /// (`mokume_MokumeCore`、`makeBuildOutput` の `demo_demo`) は入る。パッケージ名を `Sketch` に
    /// するのは、`demo_demo.bundle` と大文字小文字だけ違う名前がファイルシステムで同じ場所になるのを避けるため。
    @Test(
        "テストの target の包みは入らず、作品と依存の包みは入り、検査も同じ範囲を見る",
        arguments: [true, false])
    func bundlesOutsideTheProductStayOut(libraryBuilt: Bool) throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let bin = executable.deletingLastPathComponent()
        var beside = ["Sketch_Demo.bundle", "Sketch_DemoTests.bundle", "mokume_MokumeCore.bundle"]
        if libraryBuilt { beside.append("Sketch_Lib.bundle") }
        for name in beside {
            let inside = bin.appendingPathComponent("\(name)/Contents/Resources", isDirectory: true)
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
            try name.write(
                to: inside.appendingPathComponent("sample.txt"), atomically: true, encoding: .utf8)
        }
        let dump = """
            {"name":"Sketch",
             "products":[{"name":"Demo","type":{"executable":null},"targets":["Demo"]}],
             "targets":[
               {"name":"Demo","type":"executable","resources":[{"rule":{"copy":{}},"path":"assets"}],
                "dependencies":[{"byName":["Lib",null]},{"product":["Mokume","mokume",null,null]}]},
               {"name":"Lib","type":"regular","resources":[{"rule":{"copy":{}},"path":"res"}]},
               {"name":"DemoTests","type":"test","resources":[{"rule":{"copy":{}},"path":"fixtures"}],
                "dependencies":[{"byName":["Demo",null]}]}]}
            """
        let package = try #require(SwiftPM.package(inDumpOf: dump))

        let app = try BundleCommand.assemble(
            executable: executable, identity: identity, minimumSystemVersion: "26.0",
            into: root.appendingPathComponent("out", isDirectory: true),
            excluding: package.resourceScope(forProduct: "Demo").excluded)
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        let shipped = try FileManager.default.contentsOfDirectory(atPath: resources.path).sorted()
        #expect(
            shipped
                == (["Sketch_Demo.bundle", "demo_demo.bundle", "mokume_MokumeCore.bundle"]
                    + (libraryBuilt ? ["Sketch_Lib.bundle"] : [])).sorted())

        let required = package.resourceScope(forProduct: "Demo").required
        #expect(required == ["Sketch_Demo.bundle", "Sketch_Lib.bundle"])
        if libraryBuilt {
            #expect(throws: Never.self) { try BundleCommand.check(app, contains: required) }
        } else {
            #expect(throws: CommandFailure.self) { try BundleCommand.check(app, contains: required) }
        }
    }

    /// 道具立てが返す依存の木 (`show-dependencies --format json`) の 3 つの形。
    enum DependencyAnswer: String, CaseIterable, CustomTestStringConvertible {
        /// 宣言の名前が揃っている。自分の名前で始まる依存 `Sketch_Extras` は、`mokume` の下 (推移) に在る。
        case declaredNames
        /// 依存の宣言の名前が包みの名前と食い違う (`name` も identity も `Sketch_Extras` でない)。
        case mismatchedNames
        /// 道具立てが答えない (0 以外で終わる)。
        case unanswered

        var testDescription: String { rawValue }

        var answer: (status: Int32, output: String) {
            switch self {
            case .declaredNames:
                (0, Self.tree(extras: #""identity":"extras","name":"Sketch_Extras""#))
            case .mismatchedNames:
                (0, Self.tree(extras: #""identity":"extras","name":"extras-pkg""#))
            case .unanswered: (1, "")
            }
        }

        /// Swift 6.3.3 が書いた形を写した。根はこのパッケージ自身。
        private static func tree(extras: String) -> String {
            """
            {"identity":"sketch","name":"Sketch","url":"/work/sketch","version":"unspecified",
             "path":"/work/sketch","traits":["default"],"dependencies":[
              {"identity":"mokume","name":"mokume","url":"https://example.com/mokume.git",
               "version":"1.0.0","path":"/work/sketch/.build/checkouts/mokume","traits":["default"],
               "dependencies":[
                {\(extras),"url":"/work/extras","version":"unspecified","path":"/work/extras",
                 "traits":["default"],"dependencies":[]}]}]}
            """
        }

        /// 入れなかった古い包み (束ねた報せで `Left out:` と名乗るもの)。
        var leftOut: Set<String> {
            switch self {
            // `demo_demo.bundle` (``makeBuildOutput(in:)`` が置く) はこのパッケージ (`Sketch`) のどの target のものでも、
            // どの依存のものでもない (#4038)
            case .declaredNames: ["Sketch_DemoTests.bundle", "demo_demo.bundle"]
            case .mismatchedNames: ["Sketch_DemoTests.bundle", "Sketch_Extras_Foo.bundle", "demo_demo.bundle"]
            case .unanswered: []
            }
        }

        /// 問えずに入れた候補 (束ねた報せで `Kept:` と名乗るもの)。
        var kept: Set<String> {
            switch self {
            case .declaredNames, .mismatchedNames: []
            // 依存の名前が読めなければ、どの target のものでもない包みは依存のものも含めて全部入れ、名乗る (#4038)
            case .unanswered:
                // 直接の依存 `mokume` の包みは identity で説明できるので並べない (#4038 の反証・指摘 5)
                ["Sketch_DemoTests.bundle", "Sketch_Extras_Foo.bundle", "demo_demo.bundle"]
            }
        }
    }

    /// **`Package.swift` から消した target の古い包みは入れず、入れなかったものは報せで名乗る** (#4005)。
    /// 束ねる置き場は利用者の `swift build` / `swift test` と共有なので、消す前に組んだ
    /// `Sketch_DemoTests.bundle` が隣に残る。宣言の閉包からは出てこないので、隣の並びと依存の木の宣言の
    /// 名前から決める。依存の木は束ねる置き場で、パッケージの場所に問う。
    ///
    /// - 宣言の名前が揃っていれば、自分の名前で始まる依存 (`Sketch_Extras`) の包みは入れる
    /// - 依存の名前が包みの名前と食い違えば、その依存の包みも古い包みと読んで除く。**黙っては除かず、
    ///   報せに 1 行ずつ名乗る** (反証の指摘: 名前の出どころを信じ切らない)
    /// - 道具立てが答えなければ、何も足さずに除かず、入れた候補を `Kept:` と名乗る
    @Test(
        "宣言から消えた target の古い包みは入らず、入れなかったものを名乗る",
        arguments: DependencyAnswer.allCases)
    func leftoverBundlesOfRemovedTargetsStayOut(answer: DependencyAnswer) throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let bin = executable.deletingLastPathComponent()
        let beside = [
            "Sketch_Demo.bundle", "Sketch_DemoTests.bundle", "Sketch_Extras_Foo.bundle",
            "mokume_MokumeCore.bundle",
        ]
        for name in beside {
            let inside = bin.appendingPathComponent("\(name)/Contents/Resources", isDirectory: true)
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        }
        let dump = """
            {"name":"Sketch",
             "products":[{"name":"Demo","type":{"executable":null},"targets":["Demo"]}],
             "targets":[
               {"name":"Demo","type":"executable","resources":[{"rule":{"copy":{}},"path":"assets"}],
                "dependencies":[{"product":["Foo","extras",null,null]}]}],
             "dependencies":[{"sourceControl":[{"identity":"mokume","productFilter":null}]}]}
            """
        let package = try #require(SwiftPM.package(inDumpOf: dump))
        var asked: [(arguments: [String], directory: URL)] = []
        let scope = BundleCommand.resourceScope(
            of: package, product: "Demo", executable: executable, package: root
        ) { arguments, directory in
            asked.append((arguments, directory))
            return answer.answer
        }
        // 束ねる置き場 (パッケージ直下の `.build`) で、パッケージの場所に問う
        #expect(asked.map(\.arguments) == [["package", "show-dependencies", "--format", "json"]])
        #expect(asked.map(\.directory.path) == [root.path])

        let app = try BundleCommand.assemble(
            executable: executable, identity: identity, minimumSystemVersion: "26.0",
            into: root.appendingPathComponent("out", isDirectory: true), excluding: scope.excluded)
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        let shipped = try FileManager.default.contentsOfDirectory(atPath: resources.path).sorted()
        #expect(shipped == Set(beside + ["demo_demo.bundle"]).subtracting(answer.leftOut).sorted())
        #expect(scope.leftovers == answer.leftOut)
        #expect(scope.kept == answer.kept)
        #expect(scope.required == ["Sketch_Demo.bundle"])
        #expect(throws: Never.self) { try BundleCommand.check(app, contains: scope.required) }

        // 入れなかったもの・問えずに入れたものは、束ねた報せに 1 行ずつ名乗る (見本の名乗りの警告より前)
        let report = BundleCommand.report(
            for: app, package: root, note: root.appendingPathComponent("How to open Demo.txt"),
            signedAs: nil, identity: identity, leftOut: scope.leftovers, kept: scope.kept)
        let lines = report.split(separator: "\n").map(String.init)
        #expect(lines.filter { $0.hasPrefix("Left out: ") }.count == answer.leftOut.count)
        #expect(lines.filter { $0.hasPrefix("Kept: ") }.count == answer.kept.count)
        for name in answer.leftOut {
            #expect(
                lines.contains(
                    "Left out: \(name) — in .build, but no target in Package.swift and no dependency builds it now"))
        }
        for name in answer.kept {
            #expect(lines.contains("Kept: \(name) — could not ask SwiftPM whether a dependency builds it"))
        }
    }

    /// **古い包みの候補が無ければ、道具立てに問わない** (#4005 の 2 回目の反証)。隣に並ぶのがいまの宣言の
    /// target の包みと、直接の依存の identity で説明できる包み (実物と同じく `mokume_MokumeCore.bundle`) だけなら、
    /// `show-dependencies` を起こさない (#4038 の反証・指摘 3)。
    @Test("古い包みの候補が無ければ、依存の木を問わない")
    func noCandidatesAskNothing() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = try makeBuildOutput(in: root)
        let bin = executable.deletingLastPathComponent()
        try FileManager.default.removeItem(at: bin.appendingPathComponent("demo_demo.bundle"))
        for name in ["Sketch_Demo.bundle", "mokume_MokumeCore.bundle"] {
            try FileManager.default.createDirectory(
                at: bin.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
        }
        let package = try #require(
            SwiftPM.package(
                inDumpOf: """
                    {"name":"Sketch",
                     "products":[{"name":"Demo","type":{"executable":null},"targets":["Demo"]}],
                     "targets":[{"name":"Demo","type":"executable"}],
                     "dependencies":[{"sourceControl":[{"identity":"mokume","productFilter":null}]}]}
                    """))
        var asked = 0
        let scope = BundleCommand.resourceScope(
            of: package, product: "Demo", executable: executable, package: root
        ) { _, _ in
            asked += 1
            return (1, "")
        }
        #expect(asked == 0)
        #expect(scope.excluded.isEmpty)
        #expect(scope.kept.isEmpty)
    }

    /// 入れなかったものが無ければ、報せは何も足さない。
    @Test("入れなかった古い包みが無ければ、報せに名乗りの行は無い")
    func nothingLeftOutAddsNothing() {
        #expect(BundleCommand.leftOutNotice([], kept: []) == nil)
        let report = BundleCommand.report(
            for: URL(fileURLWithPath: "/tmp/Demo.app"),
            package: URL(fileURLWithPath: "/tmp/demo", isDirectory: true),
            note: URL(fileURLWithPath: "/tmp/How to open Demo.txt"), signedAs: nil, identity: identity,
            leftOut: [], kept: [])
        #expect(!report.contains("Left out"))
        #expect(report.hasSuffix("the bundle carries all it needs."))
    }

    /// 確かめ方まで言わないと、束ねた側の手元では成功したようにしか見えない。
    @Test("束ねた後の報せが、退避して起動する手順を含む")
    func theReportTellsHowToCheck() {
        let report = BundleCommand.report(
            for: URL(fileURLWithPath: "/tmp/Demo.app"),
            package: URL(fileURLWithPath: "/tmp/demo", isDirectory: true),
            note: URL(fileURLWithPath: "/tmp/How to open Demo.txt"), signedAs: nil, identity: identity, leftOut: [], kept: [])
        #expect(report.contains("/tmp/Demo.app"))
        #expect(report.contains(".build"))
    }

    /// **確かめ方の行は、走らせた場所からそのまま貼って動く** (#2320)。`mv .build …` と
    /// 書いていたので、スケッチの親で `bundle <dir>` を打った人が貼ると、親に `.build` は
    /// 無く、何も確かめずに失敗していた。動かすのはスケッチの `.build` である (束ねるときの
    /// 置き場はパッケージ直下に固定 — `BuildDirectory.Fallback.packaging`)。
    ///
    /// `open` は偽物を `PATH` の先に置く。本物と同じに、`-W` が無ければ起動を頼んですぐ戻り
    /// (アプリは遅れて資材を読む)、`-W` があればアプリが終わるまで待つ。アプリが資材を読む
    /// 時点で `.build` が退避されているかを書き残させる — 本物の `.app` を開かずに、
    /// 手順の順序と、`-W` で `.build` を戻すのを遅らせていることまで見る (#2833)。
    /// 確かめ方の行を貼られうる殻。**症状は zsh で出て**、利用ガイドの行は zsh / bash に
    /// 貼られる (#3985 の反証)。`/bin/sh` だけで見ると、殻ごとの違い (trap の掛かり方・最後の
    /// コマンドを exec するか) を取り逃す。手元に在る殻だけで回す。
    nonisolated static let shells = ["/bin/sh", "/bin/zsh", "/bin/bash"].filter {
        FileManager.default.isExecutableFile(atPath: $0)
    }

    @Test(
        "確かめ方の行は、スケッチの親から貼っても、スケッチの .build を退避して戻す",
        arguments: ["bund", "bund with space", "it's bund"], shells)
    func theCheckCanBePastedFromTheParent(name: String, shell: String) throws {
        let run = try runTheCheck(
            name: name, alreadyRunning: false, interrupted: false, shell: shell)
        #expect(run.status == 0, "確かめ方の行が通らない: \(run.line)")
        // アプリが資材を読む時点でスケッチの .build は退避されていて、開いたのは束ねた .app
        #expect(run.record == "\(run.app.path)\nheld\n", "打った行: \(run.line)")
        // 終わった後は戻っている
        #expect(run.restored, "打った行: \(run.line)")
    }

    /// **既に動いているアプリがあっても、新しく起こしたものが資材を読む** (#2833 の反証)。
    /// `open -W` だけでは、動いているアプリを前に出してその終了を待つだけで、新しく起動
    /// しない — 資材を読み終えているアプリが描いているのを見て、確かめ方が素通りする。
    /// 偽の `open` は、`-n` が無ければ動いているアプリを使い回す (本物の `open` と同じ)。
    @Test(
        "確かめ方の行は、同じアプリが既に動いていても、新しく起こして .build 無しで読ませる",
        arguments: shells)
    func theCheckStartsANewInstanceEvenIfOneIsRunning(shell: String) throws {
        let run = try runTheCheck(
            name: "bund", alreadyRunning: true, interrupted: false, shell: shell)
        #expect(run.status == 0, "確かめ方の行が通らない: \(run.line)")
        #expect(run.record == "\(run.app.path)\nheld\n", "打った行: \(run.line)")
        #expect(run.restored, "打った行: \(run.line)")
    }

    /// **途中で止められても `.build` は戻る** (#2833 の反証)。アプリを閉じるまで長く待つので、
    /// 待つ間に Ctrl-C や端末を閉じる (SIGINT・SIGHUP・SIGTERM) が起きうる。戻す手が行の
    /// 最後にあるだけだと、`.build` が退避先に残り、次のビルドが全部やり直しになる。
    @Test("確かめ方の行は、待つ間に止められても .build を戻す", arguments: ["TERM", "INT", "HUP", "QUIT"], shells)
    func theCheckPutsBuildBackWhenInterrupted(signal: String, shell: String) throws {
        let run = try runTheCheck(
            name: "bund", alreadyRunning: false, interrupted: true, signal: signal, shell: shell)
        #expect(run.restored, "止められたあとに .build が戻っていない: \(run.line)")
    }

    /// **退避先と同じ名前の物が既にあっても、巻き込まない** (#3985)。退避先を `.build-held` に
    /// 決め打ちしていたので、それが既にあるディレクトリだと `mv` は `.build` をその**中へ**
    /// 入れ、戻す手は `.build-held` ごと `.build` の中へ入れていた — 終了 0 のまま
    /// `.build/.build` ができ、作者が置いていた `.build-held` も消えた。退避先はその回が
    /// 作る一意な場所にし、事前にある `.build-held` には触れない。通常の起動・閉じた場合・
    /// 止められた場合のどれでも同じに保つ。
    @Test(
        "確かめ方の行は、既にある .build-held を巻き込まず、.build を入れ子にせず戻す",
        arguments: [nil, "TERM", "INT", "HUP", "QUIT"], shells)
    func theCheckLeavesAnExistingHeldDirectoryAlone(signal: String?, shell: String) throws {
        let run = try runTheCheck(
            name: "bund with space", alreadyRunning: false, interrupted: signal != nil,
            signal: signal ?? "TERM", existingHeld: true, shell: shell)
        if signal == nil {
            #expect(run.status == 0, "確かめ方の行が通らない: \(run.line)")
            #expect(run.record == "\(run.app.path)\nheld\n", "打った行: \(run.line)")
        }
        #expect(run.restored, "元の .build・.build-held の配置が保たれていない: \(run.line)")
    }

    /// **退避できなければ、0 以外で終わり、作った退避先を残さない** (#3985 の反証)。`.build` が
    /// 無い (まだビルドしていない・別の場所で打った) と `mv` は失敗する。そのとき作った
    /// `.build-held.XXXXXX` を消し忘れると、打つたびにスケッチの下へ空のディレクトリが溜まる。
    @Test("確かめ方の行は、.build が無ければ 0 以外で終わり、退避先を残さない", arguments: shells)
    func theCheckFailsWithoutLeavingAPlaceWhenThereIsNoBuild(shell: String) throws {
        let run = try runTheCheck(
            name: "bund with space", alreadyRunning: false, interrupted: false, shell: shell,
            buildPresent: false)
        #expect(run.status != 0, "退避できないのに成功で終わった: \(run.line)")
        #expect(run.leftEntries == ["bundle"], "スケッチに残った物: \(run.leftEntries)")
    }

    /// **確かめている間に `.build` が作り直されていたら、戻さずに在処を名乗る** (#3985 の反証)。
    /// 戻す `mv` の先が既に在るディレクトリだと、退避側と同じく中へ入れて `.build/.build` を作る。
    /// どちらも消さず、入れ子にもせず、退避した物の在処を標準エラーで言って 0 以外で終わる。
    @Test(
        "確かめ方の行は、確かめている間に .build が作り直されたら、入れ子にせず在処を名乗る",
        arguments: shells)
    func theCheckKeepsBothWhenBuildIsRecreated(shell: String) throws {
        let run = try runTheCheck(
            name: "bund with space", alreadyRunning: false, interrupted: false, shell: shell,
            recreateBuild: true)
        #expect(run.status != 0, "戻せないのに成功で終わった: \(run.line)")
        #expect(run.buildMarker == "new", "作り直された .build が残っていない: \(run.line)")
        #expect(!run.nested, ".build が入れ子になった: \(run.line)")
        let held = try #require(
            run.leftEntries.first { $0.hasPrefix(".build-held.") },
            "退避した物が残っていない: \(run.leftEntries)")
        #expect(run.heldMarkers == ["current"], "退避した中身が残っていない: \(run.line)")
        #expect(
            run.output.contains("\(run.sketch.path)/\(held)/.build"),
            "退避した在処を名乗っていない: \(run.output)")
    }

    /// **`.build` が切れたシンボリックリンクでも、元の場所へ戻す** (#3985 の 2 回目の反証)。
    /// 外付けのディスクへ張って外した形。退避した物の有無を `-e` だけで見ると、切れたリンクは
    /// 無いことになり、戻さずに退避先に取り残される。
    @Test("確かめ方の行は、.build が切れたシンボリックリンクでも元の場所へ戻す", arguments: shells)
    func theCheckPutsBackADanglingBuildLink(shell: String) throws {
        let run = try runTheCheck(
            name: "bund with space", alreadyRunning: false, interrupted: false, shell: shell,
            danglingBuildLink: true)
        #expect(run.status == 0, "確かめ方の行が通らない: \(run.line)\n\(run.output)")
        #expect(run.buildLink?.hasSuffix("/gone") == true, "リンクが戻っていない: \(run.leftEntries)")
        #expect(run.leftEntries == [".build", "bundle"], "スケッチに残った物: \(run.leftEntries)")
    }

    /// **退避先に物が残って消せなければ、0 以外で終わる** (#3985 の 2 回目の反証)。`.build` は
    /// 戻っても、退避先が残ったまま成功で終わると、溜まっていくのに気付けない。`open` が先に
    /// 失敗していたら、その終了コードを潰さない。
    @Test(
        "確かめ方の行は、退避先を消せなければ、.build を戻したうえで 0 以外で終わる",
        arguments: shells, [0, 3])
    func theCheckFailsWhenThePlaceCannotBeRemoved(shell: String, openStatus: Int) throws {
        let run = try runTheCheck(
            name: "bund with space", alreadyRunning: false, interrupted: false, shell: shell,
            strayInHeld: true, openStatus: openStatus)
        if openStatus == 0 {
            #expect(run.status != 0, "退避先が残ったのに成功で終わった: \(run.line)")
        } else {
            #expect(run.status == Int32(openStatus), "open の終了コードを潰した: \(run.line)")
        }
        #expect(run.buildMarker == "current", "打った行: \(run.line)")
        #expect(!run.nested, "打った行: \(run.line)")
    }

    /// **`open` が失敗したら、その終了コードを潰さない** (#3985 の 2 回目の反証)。戻す手は
    /// 後始末で、うまくいっても `open` の失敗を成功に変えない。
    @Test("確かめ方の行は、open の終了コードをそのまま返し、.build も戻す", arguments: shells)
    func theCheckKeepsTheStatusOfOpen(shell: String) throws {
        let run = try runTheCheck(
            name: "bund with space", alreadyRunning: false, interrupted: false, shell: shell,
            openStatus: 3)
        #expect(run.status == 3, "打った行: \(run.line)")
        #expect(run.restored, "打った行: \(run.line)")
    }

    private struct CheckRun {
        var line: String
        var app: URL
        var sketch: URL
        var status: Int32
        /// 行の標準出力と標準エラー。
        var output: String
        /// 偽の `open` が書き残したもの。アプリが資材を読んだ時点の `.build` の有無。
        var record: String?
        /// 終わった後に `.build` が元の中身ごと (入れ子にならずに) 戻っていて、その回の退避の
        /// 跡が無く、前からあった `.build-held` があればその中身がそのままか。
        var restored: Bool
        /// 終わった後にスケッチの直下に在る名前 (並べ替え済み)。
        var leftEntries: [String]
        /// 終わった後の `.build/marker` の中身。
        var buildMarker: String?
        /// `.build/.build` が在るか。
        var nested: Bool
        /// 残った `.build-held.*/.build/marker` の中身。
        var heldMarkers: [String]
        /// 終わった後の `.build` がシンボリックリンクなら、その指す先。
        var buildLink: String?
    }

    /// 確かめ方の行を、偽の `open` を `PATH` の先に置いて走らせる。
    ///
    /// 偽物は本物と同じに、`-W` が無ければ起動を頼んですぐ戻り (アプリは遅れて資材を読む)、
    /// `-W` があればアプリが終わるまで待つ。`-n` が無く、既に動いているアプリがあれば
    /// 新しくは起動しない (`reused` と書き残す)。アプリが資材を読む時点で `.build` が退避
    /// されているかを書き残させる — 本物の `.app` を開かずに、手順の順序まで見る。
    ///
    /// - Parameter interrupted: 偽の `open` が待つ間に、行を包む殻へ `signal` を送る。
    /// - Parameter existingHeld: 作者が前から置いていた `.build-held` (中身つき) を用意する。
    /// - Parameter shell: 行を走らせる殻。
    /// - Parameter buildPresent: スケッチに `.build` を置くか。
    /// - Parameter recreateBuild: 偽のアプリが資材を読んだ後、待つ間に `.build` を作り直す。
    /// - Parameter danglingBuildLink: `.build` を切れたシンボリックリンク (外付けへ張って外した形) にする。
    /// - Parameter strayInHeld: 偽のアプリが待つ間に、退避先へ別のファイルを置く (`rmdir` が失敗する形)。
    /// - Parameter openStatus: 偽の `open` の終了コード。
    private func runTheCheck(
        name: String, alreadyRunning: Bool, interrupted: Bool, signal: String = "TERM",
        existingHeld: Bool = false, shell: String = "/bin/sh", buildPresent: Bool = true,
        recreateBuild: Bool = false, danglingBuildLink: Bool = false, strayInHeld: Bool = false,
        openStatus: Int = 0
    ) throws -> CheckRun {
        let parent = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: parent) }
        let sketch = parent.appendingPathComponent(name, isDirectory: true)
        let build = sketch.appendingPathComponent(".build", isDirectory: true)
        try FileManager.default.createDirectory(at: sketch, withIntermediateDirectories: true)
        if danglingBuildLink {
            try FileManager.default.createSymbolicLink(
                atPath: build.path, withDestinationPath: parent.appendingPathComponent("gone").path)
        } else if buildPresent {
            try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
            try "current".write(
                to: build.appendingPathComponent("marker"), atomically: true, encoding: .utf8)
        }
        let held = sketch.appendingPathComponent(".build-held", isDirectory: true)
        if existingHeld {
            try FileManager.default.createDirectory(at: held, withIntermediateDirectories: true)
            try "existing".write(
                to: held.appendingPathComponent("existing-content"), atomically: true,
                encoding: .utf8)
        }
        let app = sketch.appendingPathComponent("bundle/Bund.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)

        let tools = parent.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let record = parent.appendingPathComponent("opened")
        let running = parent.appendingPathComponent("running")
        if alreadyRunning { try "".write(to: running, atomically: true, encoding: .utf8) }
        let open = tools.appendingPathComponent("open")
        let quotedBuild = sketch.path.replacingOccurrences(of: "'", with: #"'\''"#) + "/.build"
        // 待つ間に止められる回は、`$PPID` (行を包む殻) へ信号を送ってから、少し待って終わる
        let interrupt = interrupted ? "kill -\(signal) \"$PPID\"; sleep 0.3; exit 1" : ""
        // 確かめている間に、別の手が .build を作り直す
        let recreate =
            recreateBuild
            ? "mkdir '\(quotedBuild)'; printf new > '\(quotedBuild)/marker'" : ""
        // 確かめている間に、別の手が退避先へファイルを置く
        let quotedSketch = sketch.path.replacingOccurrences(of: "'", with: #"'\''"#)
        let stray =
            strayInHeld
            ? "for place in '\(quotedSketch)'/.build-held.*; do printf x > \"$place/stray\"; done"
            : ""
        try """
            #!/bin/sh
            waits=no
            new=no
            for argument in "$@"; do
              case "$argument" in
                -W) waits=yes ;;
                -n) new=yes ;;
                *) app="$argument" ;;
              esac
            done
            \(interrupt)
            # アプリは起動してから少し遅れて資材を読む。そのとき .build があるかを書き残す
            ( sleep 0.5
              { printf '%s\\n' "$app"
                if [ -e '\(running.path)' ] && [ "$new" = no ]; then echo reused
                elif [ -e '\(quotedBuild)' ]; then echo present; else echo held; fi
              } > '\(record.path).part'
              \(recreate)
              \(stray)
              mv '\(record.path).part' '\(record.path)' ) >/dev/null 2>&1 &
            if [ "$waits" = yes ]; then wait; fi
            exit \(openStatus)
            """.write(to: open, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: open.path)

        let report = BundleCommand.report(
            for: app, package: sketch, note: parent.appendingPathComponent("How to open Bund.txt"),
            signedAs: nil, identity: identity, leftOut: [], kept: [])
        let line = try #require(
            report.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .first { $0.hasPrefix("(") })
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        // 利用者の設定 (`.zshrc` など) を読ませない — 貼った行そのものの振る舞いを見る
        process.arguments = (shell.hasSuffix("zsh") ? ["-f"] : []) + ["-c", line]
        process.currentDirectoryURL = parent
        process.environment = ["PATH": "\(tools.path):/usr/bin:/bin"]
        let result = try RunCommand.capture(process, capturing: true, errors: .merge)

        // `-W` が無いと、行は偽物のアプリが書き残すより先に戻る。遅れて書くのを、期限つきで待つ
        // (止められた回・退避できなかった回は書き残さないので待たない)
        if !interrupted, buildPresent {
            let deadline = Date().addingTimeInterval(10)
            while !FileManager.default.fileExists(atPath: record.path), Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        let files = FileManager.default
        let left = ((try? files.contentsOfDirectory(atPath: sketch.path)) ?? []).sorted()
        let buildMarker = try? String(
            contentsOf: build.appendingPathComponent("marker"), encoding: .utf8)
        let nested = files.fileExists(atPath: build.appendingPathComponent(".build").path)
        let heldMarkers = left.filter { $0.hasPrefix(".build-held.") }.compactMap {
            try? String(
                contentsOf: sketch.appendingPathComponent("\($0)/.build/marker"), encoding: .utf8)
        }
        let restored =
            buildMarker == "current" && !nested
            && Set(left) == Set([".build", "bundle"] + (existingHeld ? [".build-held"] : []))
            && (!existingHeld
                || (try? String(
                    contentsOf: held.appendingPathComponent("existing-content"), encoding: .utf8))
                    == "existing")
        return CheckRun(
            line: line, app: app, sketch: sketch, status: result.status, output: result.output,
            record: try? String(contentsOf: record, encoding: .utf8), restored: restored,
            leftEntries: left, buildMarker: buildMarker, nested: nested, heldMarkers: heldMarkers,
            buildLink: try? files.destinationOfSymbolicLink(atPath: build.path))
    }

    /// 文面の固定。スケッチの `.build` と `.app` を、引用した絶対パスで名指しする。
    @Test("確かめ方の行は、スケッチの .build と .app を引用した絶対パスで名指しする")
    func theCheckNamesTheQuotedPlaces() {
        let report = BundleCommand.report(
            for: URL(fileURLWithPath: "/work/bund with space/bundle/Bund.app"),
            package: URL(fileURLWithPath: "/work/bund with space", isDirectory: true),
            note: URL(fileURLWithPath: "/work/bund with space/bundle/How to open Bund.txt"),
            signedAs: nil, identity: identity, leftOut: [], kept: [])
        let line: String = [
            "  ( build='/work/bund with space/.build';",
            " held=$(mktemp -d '/work/bund with space/.build-held.XXXXXX') || exit;",
            " trap 's=$?; if [ -e \"$held/.build\" ] || [ -L \"$held/.build\" ]; then",
            " if [ -e \"$build\" ] || [ -L \"$build\" ]; then",
            " printf \"%s\\n\" \"A new .build appeared while checking;",
            " the one moved aside was left at $held/.build\" >&2; exit 1; fi;",
            " mv \"$held/.build\" \"$build\" || exit; fi;",
            " rmdir \"$held\" || exit $((s ? s : 1))' EXIT;",
            " trap exit HUP INT QUIT TERM;",
            " mv \"$build\" \"$held/.build\" || exit;",
            " open -n -W '/work/bund with space/bundle/Bund.app' )\n",
        ].joined()
        #expect(report.contains(line))
    }

    /// 確かめ方の行は、アプリを閉じるまで端末に戻らない (`open -n -W`)。戻らないことを
    /// 読んだ人が知らないと、描けているのに手が止まっているように見える (#2833)。
    @Test("確かめ方の説明が、描けたらアプリを閉じること、閉じると .build が戻ることを言う")
    func theReportSaysToQuitTheApp() {
        let report = BundleCommand.report(
            for: URL(fileURLWithPath: "/tmp/Demo.app"),
            package: URL(fileURLWithPath: "/tmp/demo", isDirectory: true),
            note: URL(fileURLWithPath: "/tmp/How to open Demo.txt"), signedAs: nil, identity: identity, leftOut: [], kept: [])
        #expect(
            report.contains(
                "Once it draws, quit the app: .build is put back as soon as it closes,"
                    + "\nor if you stop this with Ctrl-C."))
        #expect(report.contains("If it draws with .build moved aside, the bundle carries all it needs."))
    }

    /// 受け取った側の往復は消せない。消せない代わりに、説明を**送り手の記憶から外す** —
    /// 紙が作品と一緒に運べる形になっていることを見る。
    @Test("開き方の紙が、作品名と踏む手順を持つ")
    func theOpeningNoteCarriesTheSteps() {
        let identity = AppIdentity(
            name: "Grain", identifier: "org.example.grain", version: "0.1.0")
        #expect(BundleCommand.noteFileName(for: identity) == "How to open Grain.txt")

        let note = BundleCommand.openingNote(for: identity)
        #expect(note.contains("Grain.app"))
        #expect(note.contains("Privacy & Security"))
        #expect(note.contains("Open Anyway"))
    }

    /// 利用ガイドは紙の名前を利用者に約束している。**名前は実関数から引く** — 検査の側に
    /// 写しを持つと、実装と利用ガイドと検査の 3 か所が別々に古くなる ([#2488])。`<name>` は
    /// 利用ガイドが作品名の場所に書く綴りで、`name` に入れて求めた名前がそのまま載る。
    ///
    /// [#2488]: https://github.com/mokume-metal/mokume/issues/2488
    @Test("利用ガイドが書く開き方の紙の名前は、実際に作る名前と同じ")
    func theGuideNamesTheOpeningNoteTheWayItIsWritten() throws {
        let guide = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()  // MokumeCLITests
                .deletingLastPathComponent()  // Tests
                .deletingLastPathComponent()  // リポジトリ直下
                .appendingPathComponent("docs/guide.md"),
            encoding: .utf8)
        let placeholder = AppIdentity(
            name: "<name>", identifier: "org.example.grain", version: "0.1.0")
        let fileName = BundleCommand.noteFileName(for: placeholder)
        #expect(
            guide.contains("`\(fileName)`"),
            "利用ガイドが開き方の紙を `\(fileName)` と書いていない (実際に作る名前と食い違っている)")
    }

    /// 利用ガイドは `name` の長さの上限も利用者に約束している (#2501)。**数は実装の上限から引く** —
    /// 紙の名前と同じく、写しを持つと上限を動かした日に利用ガイドだけが古くなる。
    @Test("利用ガイドが書く name の長さの上限は、実際の上限と同じ")
    func theGuideStatesTheNameLimitTheWayItIsChecked() throws {
        let guide = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()  // MokumeCLITests
                .deletingLastPathComponent()  // Tests
                .deletingLastPathComponent()  // リポジトリ直下
                .appendingPathComponent("docs/guide.md"),
            encoding: .utf8)
        let phrase = "長さは \(AppIdentity.maximumNameLength) まで"
        #expect(
            guide.contains(phrase),
            "利用ガイドが name の長さの上限を「\(phrase)」と書いていない (実際の上限と食い違っている)")
    }

    /// 手順を報せに書くと、読んだ送り手が伝え直すことになる。名指しなら物が動く。
    @Test("束ねた後の報せが、開き方の紙を名指しして一緒に送るよう言う")
    func theReportPointsAtTheOpeningNote() {
        let report = BundleCommand.report(
            for: URL(fileURLWithPath: "/tmp/Demo.app"),
            package: URL(fileURLWithPath: "/tmp/demo", isDirectory: true),
            note: URL(fileURLWithPath: "/tmp/How to open Demo.txt"), signedAs: nil, identity: identity, leftOut: [], kept: [])
        #expect(report.contains("/tmp/How to open Demo.txt"))
        #expect(report.contains("Send it along with the work"))
    }

    /// 名前は**持っている人の環境の性質**なので、環境から受け取る。
    @Test("署名の名前は環境から取り、空白だけなら無いものとして扱う")
    func theSigningIdentityComesFromTheEnvironment() {
        #expect(BundleCommand.signIdentity(environment: [:]) == nil)
        #expect(BundleCommand.signIdentity(environment: [BundleCommand.signIdentityKey: "  "]) == nil)
        #expect(
            BundleCommand.signIdentity(
                environment: [BundleCommand.signIdentityKey: " Developer ID Application: X "])
                == "Developer ID Application: X")
    }

    /// 名前を与えたときだけ、公証の前提 (強化されたランタイム・タイムスタンプ) を当てる。
    /// **後から足せない** — 足すには署名し直しになる。
    @Test("名前が無ければ ad-hoc、あれば公証に出せる形で署名する")
    func theSignatureFollowsTheGivenName() {
        let app = URL(fileURLWithPath: "/tmp/Demo.app")
        #expect(
            BundleCommand.signArguments(for: app, as: nil)
                == ["codesign", "--force", "--sign", "-", "/tmp/Demo.app"])

        let named = BundleCommand.signArguments(for: app, as: "Developer ID Application: X")
        #expect(named.contains("Developer ID Application: X"))
        #expect(named.contains("--options") && named.contains("runtime"))
        #expect(named.contains("--timestamp"))
    }

    /// 強化されたランタイムの下では、entitlement が無いとダイアログも出ずに拒否される。
    @Test("名前のある署名には、entitlement の plist を添える")
    func theNamedSignatureCarriesTheEntitlements() {
        let app = URL(fileURLWithPath: "/tmp/Demo.app")
        let file = URL(fileURLWithPath: "/tmp/entitlements.plist")

        let named = BundleCommand.signArguments(
            for: app, as: "Developer ID Application: X", entitlements: file)
        let index = named.firstIndex(of: "--entitlements")
        #expect(index != nil)
        #expect(index.map { named[named.index(after: $0)] } == "/tmp/entitlements.plist")
        #expect(named.contains("runtime"))

        // 渡さなければ、これまでと同じ引数のまま
        #expect(
            BundleCommand.signArguments(for: app, as: "Developer ID Application: X")
                == BundleCommand.signArguments(
                    for: app, as: "Developer ID Application: X", entitlements: nil))
        #expect(
            !BundleCommand.signArguments(for: app, as: "Developer ID Application: X")
                .contains("--entitlements"))
    }

    /// 名前が無い署名は強化されたランタイムを当てないので、要らない。
    @Test("名前の無い署名には、entitlement を添えない")
    func theAdHocSignatureCarriesNoEntitlements() {
        let app = URL(fileURLWithPath: "/tmp/Demo.app")
        let file = URL(fileURLWithPath: "/tmp/entitlements.plist")
        #expect(
            BundleCommand.signArguments(for: app, as: nil, entitlements: file)
                == ["codesign", "--force", "--sign", "-", "/tmp/Demo.app"])
    }

    @Test("entitlement は、codesign が読める plist として書き出される")
    func entitlementsAreWrittenAsAPropertyList() throws {
        let file = try BundleCommand.writeEntitlements([
            "com.apple.security.device.camera": true,
            "com.apple.security.device.audio-input": true,
        ])
        defer { try? FileManager.default.removeItem(at: file) }

        let plist = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: file), format: nil)
        #expect(
            plist as? [String: Bool] == [
                "com.apple.security.device.camera": true,
                "com.apple.security.device.audio-input": true,
            ])
    }

    // MARK: - 署名 (本物の codesign)

    /// 本物の `codesign` に通して、埋め込みを読み戻す。
    ///
    /// **本物の証明書はこの環境に無い**ので、名前の代わりに `-` (ad-hoc) を与える。
    /// `sign` は名前の有無だけで強化されたランタイムと entitlement を足すので、通る経路は
    /// 同じになる (`--timestamp` は ad-hoc では使われず、網が無くても通る)。
    /// **主実行ファイルは本物の Mach-O にする** — スクリプトには entitlement が埋まらない。
    @Test("名前のある署名で、entitlement が署名に埋まり、強化されたランタイムが当たる")
    func entitlementsLandInTheSignature() throws {
        let app = try makeSignedApplication(
            identity: "-", entitlements: [
                "com.apple.security.device.camera": true,
                "com.apple.security.device.audio-input": true,
            ])
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }

        let embedded = try readEntitlements(of: app)
        #expect(
            embedded == [
                "com.apple.security.device.camera": true,
                "com.apple.security.device.audio-input": true,
            ])
        let description = try codesignDescription(of: app)
        #expect(description.contains("runtime"))
    }

    @Test("名前の無い署名には、entitlement が埋まらない")
    func noEntitlementsInTheAdHocSignature() throws {
        let app = try makeSignedApplication(
            identity: nil, entitlements: ["com.apple.security.device.camera": true])
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }

        #expect(try readEntitlements(of: app).isEmpty)
        let description = try codesignDescription(of: app)
        #expect(!description.contains("runtime"))
    }

    @Test("名前のある署名でも、文言が無ければ entitlement は無い")
    func noEntitlementsWithoutTexts() throws {
        let app = try makeSignedApplication(identity: "-", entitlements: [:])
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }

        #expect(try readEntitlements(of: app).isEmpty)
    }

    @Test("署名のために書いた一時の plist は、署名の後に残らない")
    func theEntitlementsFileIsRemoved() throws {
        let scratch = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let app = try makeSignedApplication(
            identity: "-", entitlements: ["com.apple.security.device.camera": true],
            scratch: scratch)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }

        #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.path).isEmpty)
    }

    /// **`codesign` が無いことを、署名の失敗と取り違えない** (#2483・#2575)。`env` 越しに起こす
    /// ので、`PATH` に無い回は `env` が 127 で終わる。それを「Signing failed (exit code 127)」と
    /// 名乗ると、Xcode の道具を入れ直す方へ向かわず、署名の中身を疑わせる (#1157・#2314 の逆向き)。
    @Test("codesign が PATH に無ければ、署名の失敗ではなく codesign が無いと名乗る")
    func aMissingCodesignIsAMissingTool() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeApplicationToSign(in: root)

        #expect(throws: CommandFailure.toolchainMissing("codesign")) {
            try BundleCommand.sign(app, as: nil, environment: ["PATH": "/nonexistent"])
        }
    }

    /// 裏側。`codesign` が起きて 0 以外で終わった回は、いままでどおり署名の失敗である。
    @Test("codesign が起きて失敗したときは、いままでどおり署名の失敗と名乗る")
    func aFailingCodesignIsStillASigningFailure() {
        let nowhere = URL(
            fileURLWithPath: "/nonexistent-\(UUID().uuidString)/Demo.app", isDirectory: true)
        let failure = #expect(throws: CommandFailure.self) {
            try BundleCommand.sign(nowhere, as: nil)
        }
        guard case .codesignFailed(let status) = failure else {
            Issue.record("署名の失敗と名乗らなかった: \(String(describing: failure))")
            return
        }
        #expect(status != 0 && status != 127)
    }

    /// **合図で落ちた `codesign` を、終了コードの形で名乗らない** ([#2315](https://github.com/mokume-metal/mokume/issues/2315))。
    /// `terminationStatus` を直に読むと SIGKILL の 9 が「Signing failed (exit code 9)」になり、
    /// `exit(9)` で終わった回と見分けがつかない。`PATH` の先に置いた偽の `codesign` で、自分で
    /// 終わる回と合図で落ちる回を作り、`sign` が名乗る数を見る。
    @Test("codesign が合図で落ちたら、128 + 番号で名乗る。自分で終わったら、終了コードのまま")
    func aSignalledCodesignIsNamedByShellStatus() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeApplicationToSign(in: root)
        let tools = root.appendingPathComponent("tools", isDirectory: true)
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let fake = tools.appendingPathComponent("codesign")
        try "#!/bin/sh\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let environment = ["PATH": "\(tools.path):/usr/bin:/bin"]

        for (script, status) in [
            ("exit 9", Int32(9)), ("kill -s KILL $$", 128 + SIGKILL), ("kill -s TRAP $$", 128 + SIGTRAP),
        ] {
            // 実行ビットを保つため、同じファイルへ書き足す (置き換えない)
            try "#!/bin/sh\n\(script)\n".write(to: fake, atomically: false, encoding: .utf8)
            #expect(throws: CommandFailure.codesignFailed(status: status), "\(script)") {
                try BundleCommand.sign(app, as: nil, environment: environment)
            }
        }
    }

    /// **道具立てが答えなかった回を、宣言の不備と名乗らない** (#2483)。`dump-package` は
    /// 宣言を道具立てが読めない (`Package.swift` が壊れている) と 0 以外で終わり、`bundle` は
    /// それを「Package.swift が実行ファイルを宣言していない」と名乗っていた。打ったコマンドと
    /// 終了コードを名乗る形 (`binPath` の #2316 と同じ) にする。
    @Test("宣言を道具立てが読めなかった回は、宣言に実行ファイルが無いとは名乗らない")
    func anUnreadableManifestIsTheToolchainsFailureNotAMissingProduct() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try "this is not a manifest\n".write(
            to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try #"{"name": "Demo", "identifier": "org.example.demo", "version": "0.1.0"}"#.write(
            to: root.appendingPathComponent(AppIdentity.fileName), atomically: true, encoding: .utf8)

        let thrown = #expect(throws: CommandFailure.self) {
            try BundleCommand.run([root.path])
        }
        guard let failure = thrown, case .toolchainFailed(let command, let status) = failure else {
            Issue.record("道具立ての失敗と名乗らなかった: \(String(describing: thrown))")
            return
        }
        #expect(command == "swift package dump-package")
        #expect(status != 0)
        #expect(!failure.message.contains("declares an executable"))
    }

    /// **資材の宣言は、読んだ宣言で見る** (#3984 の反証)。宣言が読めない回は資材の抜けとは名乗らず、
    /// 宣言を読む段が道具立ての失敗として止める。読めて抜けがあれば、ビルドの前に資材の抜けで止める。
    @Test("bundle は、宣言が読めない回は道具立ての失敗で、読めて抜けがあれば資材の抜けで止まる")
    func bundleChecksResourcesWithTheDeclarationItRead() throws {
        for (manifest, expectsResources) in [
            ("this is not a manifest\n", false), (ResourceDeclarationTests.manifest(), true),
        ] {
            let root = try makeWorkspace()
            defer { try? FileManager.default.removeItem(at: root) }
            try manifest.write(
                to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
            try #"{"name": "Demo", "identifier": "org.example.demo", "version": "0.1.0"}"#.write(
                to: root.appendingPathComponent(AppIdentity.fileName), atomically: true,
                encoding: .utf8)
            let assets = root.appendingPathComponent("Sources/demo/assets", isDirectory: true)
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
            try "x".write(
                to: assets.appendingPathComponent("grain.png"), atomically: true, encoding: .utf8)

            let thrown = #expect(throws: CommandFailure.self) {
                try BundleCommand.run([root.path])
            }
            if expectsResources {
                #expect(thrown == .resourcesNotDeclared(directory: "Sources/demo/assets"))
            } else if let thrown, case .toolchainFailed(let command, _) = thrown {
                #expect(command == RunCommand.dumpCommand)
            } else {
                Issue.record("宣言が読めない回を道具立ての失敗と名乗らなかった: \(String(describing: thrown))")
            }
        }
    }

    /// 署名の前まで組んだ包み (本物の Mach-O を主実行ファイルにする)。
    private func makeApplicationToSign(in root: URL) throws -> URL {
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let executable = bin.appendingPathComponent("demo")
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)
        return try BundleCommand.assemble(
            executable: executable, identity: identity, minimumSystemVersion: "26.0",
            into: root.appendingPathComponent("out", isDirectory: true), excluding: [])
    }

    /// 本物の Mach-O を主実行ファイルにした包みを組んで、`sign` を通す。
    private func makeSignedApplication(
        identity signature: String?, entitlements: [String: Bool],
        scratch: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        let root = try makeWorkspace()
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let executable = bin.appendingPathComponent("demo")
        try FileManager.default.copyItem(
            at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)

        let app = try BundleCommand.assemble(
            executable: executable, identity: identity, minimumSystemVersion: "26.0",
            into: root.appendingPathComponent("out", isDirectory: true), excluding: [])
        try BundleCommand.sign(app, as: signature, entitlements: entitlements, scratch: scratch)
        return app
    }

    /// 署名に埋まっている entitlement。無ければ空。
    private func readEntitlements(of app: URL) throws -> [String: Bool] {
        let output = try run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", app.path])
        guard !output.stdout.isEmpty else { return [:] }
        let plist = try PropertyListSerialization.propertyList(from: output.stdout, format: nil)
        return try #require(plist as? [String: Bool])
    }

    /// 署名の説明 (印の並びに `runtime` が入っているかを見るのに使う)。
    private func codesignDescription(of app: URL) throws -> String {
        let output = try run("/usr/bin/codesign", ["-d", "--verbose=2", app.path])
        return String(decoding: output.stderr, as: UTF8.self)
    }

    private func run(_ tool: String, _ arguments: [String]) throws -> (stdout: Data, stderr: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        // 出力を先に読み切ってから待つ (溢れて止まらないように)
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (stdout, stderr)
    }

    // MARK: - 許可の文言が無いまま束ねない

    /// 止まるのは**ビルドの前**でなければならない — 後だと、待たされた末に言われる。
    /// 中身の無い `Package.swift` なので、ビルドへ進んでいればこの失敗にはならない。
    @Test("カメラを使うのに文言が無ければ、ビルドへ進まずに止まる")
    func bundlingStopsBeforeBuildingWithoutTheText() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try "// 中身の無い宣言\n".write(
            to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try AppIdentity.example.write(
            to: root.appendingPathComponent(AppIdentity.fileName), atomically: true,
            encoding: .utf8)
        let sources = root.appendingPathComponent("Sources/mirror", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try "let camera = try? createCapture()\n".write(
            to: sources.appendingPathComponent("Mirror.swift"), atomically: true, encoding: .utf8)

        #expect(
            throws: CommandFailure.cameraUsageMissing(
                path: root.appendingPathComponent(AppIdentity.fileName).path,
                files: ["Sources/mirror/Mirror.swift"])
        ) {
            try BundleCommand.run([root.path])
        }
    }

    // MARK: - 見本の識別子の警告 (#3442)

    /// プロセスの標準エラーを一時ファイルへ差し替えて本体を走らせ、書かれたものを返す。
    /// (標準入力を差し替える `LaunchedByToolTests` と同じ手。製品の側に差し替えの口は足さない)
    private func capturingStandardError(_ body: () throws -> Void) throws -> String {
        let file = try makeWorkspace().appendingPathComponent("stderr.txt")
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        try #require(descriptor >= 0, "一時ファイルを開けない")
        let saved = dup(STDERR_FILENO)
        try #require(saved >= 0, "標準エラーを控えられない")
        try #require(dup2(descriptor, STDERR_FILENO) >= 0, "標準エラーを差し替えられない")
        close(descriptor)
        do {
            try body()
        } catch {
            dup2(saved, STDERR_FILENO)
            close(saved)
            throw error
        }
        dup2(saved, STDERR_FILENO)
        close(saved)
        return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    /// カメラを使うのに文言が無いスケッチ。`run` は**ビルドの前**の検めで止まるので、警告が
    /// 出るのは、ビルドへ進む前の経路だけである (中身の無い `Package.swift`)。
    private func makeSketchStoppingBeforeTheBuild(identity written: String) throws -> URL {
        let root = try makeWorkspace()
        try "// 中身の無い宣言\n".write(
            to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try written.write(
            to: root.appendingPathComponent(AppIdentity.fileName), atomically: true,
            encoding: .utf8)
        let sources = root.appendingPathComponent("Sources/mirror", isDirectory: true)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try "let camera = try? createCapture()\n".write(
            to: sources.appendingPathComponent("Mirror.swift"), atomically: true, encoding: .utf8)
        return root
    }

    /// 検査が `warnIfExample` を直に呼ぶだけだと、`run` の 1 行を消しても緑のままになる。
    /// `run` を通して、ビルドの前の警告が標準エラーへ出るのを固定する。
    @Test("束ねる経路は、見本の識別子ならビルドの前に警告を出し、作品ごとの識別子なら出さない")
    func runWarnsAboutTheExampleIdentifierBeforeBuilding() throws {
        let example = try makeSketchStoppingBeforeTheBuild(identity: AppIdentity.example)
        defer { try? FileManager.default.removeItem(at: example) }
        let warned = try capturingStandardError {
            #expect(throws: CommandFailure.self) { try BundleCommand.run([example.path]) }
        }
        let warning = try #require(
            AppIdentity(name: "Grain", identifier: AppIdentity.exampleIdentifier, version: "0.1.0")
                .warning)
        #expect(warned.contains(warning), "\(warned)")

        let own = try makeSketchStoppingBeforeTheBuild(
            identity: AppIdentity.example.replacingOccurrences(
                of: AppIdentity.exampleIdentifier, with: "com.studio.grain"))
        defer { try? FileManager.default.removeItem(at: own) }
        let silent = try capturingStandardError {
            #expect(throws: CommandFailure.self) { try BundleCommand.run([own.path]) }
        }
        #expect(!silent.contains("Warning: identifier"), "\(silent)")
    }

    /// 警告は束ねる前に 1 行出るだけで、続く `swift build` の出力で流れる。**成功の報せ
    /// (送る前に読むもの) にも載せる**。文は ``AppIdentity/warning`` から引く。
    @Test("成功の報せは、見本の識別子のままなら警告を末尾に繰り返し、作品ごとの識別子なら足さない")
    func theReportRepeatsTheExampleIdentifierWarning() throws {
        let app = URL(fileURLWithPath: "/tmp/Demo.app")
        let package = URL(fileURLWithPath: "/tmp/demo", isDirectory: true)
        let note = URL(fileURLWithPath: "/tmp/How to open Demo.txt")
        let example = AppIdentity(
            name: "Grain", identifier: AppIdentity.exampleIdentifier, version: "0.1.0")

        let report = BundleCommand.report(
            for: app, package: package, note: note, signedAs: nil, identity: example, leftOut: [], kept: [])
        let warning = try #require(example.warning)
        #expect(report.hasSuffix(warning), "\(report)")

        let own = BundleCommand.report(
            for: app, package: package, note: note, signedAs: nil, identity: identity, leftOut: [], kept: [])
        #expect(!own.contains("Warning:"))
        #expect(own == String(report.dropLast(warning.count + 2)))
    }

    /// **name に `/` があれば、組み立ての前に止まる** ([#2309](https://github.com/mokume-metal/mokume/issues/2309))。
    /// 中身の無い `Package.swift` なので、名乗りの段を越えていれば `dump-package` で別の失敗
    /// (`toolchainFailed`) になる。`../victim` は 2 回打っても、隣の `victim.app` を消さない。
    @Test("name に / があれば、ビルドへ進まずに止まり、bundle/ の下にも隣にも触れない")
    func bundlingStopsBeforeBuildingWithASlashInTheName() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try "// 中身の無い宣言\n".write(
            to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let identityFile = root.appendingPathComponent(AppIdentity.fileName)
        let victim = root.appendingPathComponent("victim.app", isDirectory: true)
        try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
        let keep = victim.appendingPathComponent("keep.txt")
        try "keep".write(to: keep, atomically: true, encoding: .utf8)

        for name in ["AC/DC", "../victim"] {
            try #"{"name": "\#(name)", "identifier": "org.example.bund", "version": "0.1.0"}"#
                .write(to: identityFile, atomically: true, encoding: .utf8)
            for _ in 0..<2 {
                #expect(
                    throws: CommandFailure.identityNameUnusable(path: identityFile.path, name: name)
                ) {
                    try BundleCommand.run([root.path])
                }
            }
            #expect(
                !FileManager.default.fileExists(
                    atPath: root.appendingPathComponent(BundleCommand.defaultOutputDirectory).path),
                "\(name) で bundle/ を作った")
            #expect(FileManager.default.fileExists(atPath: keep.path), "\(name) で隣の victim.app を消した")
        }
    }

    /// **name がファイル名に収まらない長さなら、組み立ての前に止まる** ([#2501](https://github.com/mokume-metal/mokume/issues/2501))。
    /// 直す前は release のビルドと署名の後に紙が書けずに止まり、署名済みの `.app` が `bundle/` に
    /// 残っていた。中身の無い `Package.swift` なので、名乗りの段を越えていれば `dump-package` で
    /// 別の失敗になる (上の `/` の検査と同じ形)。
    @Test("name がファイル名に収まらない長さなら、ビルドへ進まずに止まり、bundle/ を作らない")
    func bundlingStopsBeforeBuildingWithATooLongName() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        try "// 中身の無い宣言\n".write(
            to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let identityFile = root.appendingPathComponent(AppIdentity.fileName)

        for given in [RepeatedName("a", 240), RepeatedName("木", 240), RepeatedName("a", 245)] {
            try #"{"name": "\#(given.name)", "identifier": "org.example.bund", "version": "0.1.0"}"#
                .write(to: identityFile, atomically: true, encoding: .utf8)
            #expect(
                throws: CommandFailure.identityNameTooLong(
                    path: identityFile.path, name: given.name, length: given.units)
            ) {
                try BundleCommand.run([root.path])
            }
            #expect(
                !FileManager.default.fileExists(
                    atPath: root.appendingPathComponent(BundleCommand.defaultOutputDirectory).path),
                "\(given.testDescription) で bundle/ を作った")
        }
    }

    /// 名乗らないと「署名したのだから開くはず」と読まれる。往復はまだ残る。
    @Test("報せが、どちらの段で署名したかを名乗る")
    func theReportNamesTheSigningTier() {
        let app = URL(fileURLWithPath: "/tmp/Demo.app")
        let package = URL(fileURLWithPath: "/tmp/demo", isDirectory: true)
        let note = URL(fileURLWithPath: "/tmp/Demo を開くには.txt")

        #expect(
            BundleCommand.report(for: app, package: package, note: note, signedAs: nil, identity: identity, leftOut: [], kept: [])
                .contains("ad-hoc"))

        let named = BundleCommand.report(
            for: app, package: package, note: note, signedAs: "Developer ID Application: X",
            identity: identity, leftOut: [], kept: [])
        #expect(named.contains("Developer ID Application: X"))
        #expect(named.contains("has not been notarized yet"))
    }

    /// **場所は走らせた場所から絶対パスに解く** (#2323)。相対の `URL` のまま
    /// `swift package dump-package` の作業ディレクトリへ渡ると、先頭の `..` が落ちる (#2314)。
    @Test("スケッチの場所は、走らせた場所から絶対パスに解く")
    func theSketchIsResolvedFromWhereItWasTyped() throws {
        let typedFrom = URL(fileURLWithPath: "/work/plain", isDirectory: true)
        for (given, expected) in [("../bund", "/work/bund"), ("..", "/work"), ("bund", "/work/plain/bund")] {
            let directory = try BundleCommand.parse([given]).directory(from: typedFrom)
            #expect(directory.baseURL == nil)
            #expect(directory.path == expected)
        }
        // 渡さなければ走らせた場所
        #expect(
            try BundleCommand.parse([]).directory().standardizedFileURL.path
                == URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .standardizedFileURL.path)
    }

    /// **置き場も、走らせた場所から絶対パスに解く** (#2323 の反証)。場所と同じ規則で、
    /// help もそう言う。
    @Test("置き場の相対パスは、走らせた場所から絶対パスに解く")
    func theOutputDirectoryIsResolvedFromWhereItWasTyped() throws {
        let typedFrom = URL(fileURLWithPath: "/work/plain", isDirectory: true)
        let out = try #require(
            try BundleCommand.parse(["../bund", "--out", "../dist"]).outDirectory(from: typedFrom))
        #expect(out.baseURL == nil)
        #expect(out.path == "/work/dist")
        #expect(try BundleCommand.parse(["../bund"]).outDirectory(from: typedFrom) == nil)

        let entry = try #require(Command.Verb.bundle.usageEntry)
        let help = (entry.signature + " " + entry.description).replacingOccurrences(of: "\n", with: " ")
        #expect(help.contains("Relative paths start from where you run this"))
    }

    @Test("置き場を渡せる")
    func theOutputDirectoryCanBeGiven() throws {
        #expect(try BundleCommand.parse(["sketch", "--out", "dist"]).out == "dist")
        #expect(try BundleCommand.parse([]).out == nil)
        #expect(throws: (any Error).self) { try BundleCommand.parse(["--out"]) }
        #expect(throws: (any Error).self) { try BundleCommand.parse(["a", "b"]) }
    }

    /// 仕上げの順序 (資材の検め → 紙 → 署名) は `finish` が 1 か所で持つ (#2773)。ビルドも
    /// `codesign` も起こさず、署名の段を差し替えて、**署名の時点で何ができているか**を見る。
    @Test("紙が署名の前に書かれている — 署名の段に着いたとき、紙は既にある")
    func theNoteIsWrittenBeforeSigning() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeApplicationToSign(in: root)
        let note = app.deletingLastPathComponent()
            .appendingPathComponent(BundleCommand.noteFileName(for: identity))
        var noteExistedWhenSigning: Bool?

        let written = try BundleCommand.finish(app, identity: identity, bundles: []) {
            _ throws(CommandFailure) in
            noteExistedWhenSigning = FileManager.default.fileExists(atPath: note.path)
        }

        #expect(noteExistedWhenSigning == true, "署名の段に着いたとき、紙がまだ書かれていない")
        #expect(written.path == note.path)
    }

    @Test("紙が書けなければ、署名の段に進まずに止まる (署名済みの .app を残さない)")
    func anUnwritableNoteStopsBeforeSigning() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeApplicationToSign(in: root)
        // 紙の行き先に同じ名前のディレクトリを置く (置き換えて書けない)
        try FileManager.default.createDirectory(
            at: app.deletingLastPathComponent()
                .appendingPathComponent(BundleCommand.noteFileName(for: identity)),
            withIntermediateDirectories: false)
        var signed = false

        #expect(throws: CommandFailure.self) {
            try BundleCommand.finish(app, identity: identity, bundles: []) {
                _ throws(CommandFailure) in signed = true
            }
        }
        #expect(!signed, "紙が書けないのに署名の段に進んだ")
    }

    /// 確かめは通る (紙は無い) のに書くだけが失敗する回。置き場を書けない権限にする。
    @Test("確かめを通ったあと書くだけが失敗する回も、署名の段に進まずに止まる")
    func aNoteThatPassesTheCheckButCannotBeWrittenStopsBeforeSigning() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeApplicationToSign(in: root)
        let out = app.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: out.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: out.path)
        }
        try #require(
            !FileManager.default.isWritableFile(atPath: out.path), "書けない権限にできない (root で走っている)")
        var signed = false

        #expect(throws: CommandFailure.self) {
            try BundleCommand.finish(app, identity: identity, bundles: []) {
                _ throws(CommandFailure) in signed = true
            }
        }
        #expect(!signed, "紙が書けないのに署名の段に進んだ")
        #expect(
            !FileManager.default.fileExists(
                atPath: out.appendingPathComponent(BundleCommand.noteFileName(for: identity)).path))
    }

    @Test("資材の欠けは、紙も署名も出さずに止まる")
    func aMissingBundleStopsBeforeTheNoteAndSigning() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try makeApplicationToSign(in: root)
        var signed = false

        #expect(throws: CommandFailure.self) {
            try BundleCommand.finish(app, identity: identity, bundles: ["demo_other.bundle"]) {
                _ throws(CommandFailure) in signed = true
            }
        }
        #expect(!signed)
        #expect(
            !FileManager.default.fileExists(
                atPath: app.deletingLastPathComponent()
                    .appendingPathComponent(BundleCommand.noteFileName(for: identity)).path),
            "資材が欠けているのに紙が書かれた")
    }

    /// 利用ガイドと `maximumNameLength` の説明は、名前の検めでは止まらず組み立ての後で落ちうる形を
    /// 限界として書く (#2773)。書く 3 つの形を名指しする。
    @Test("利用ガイドと上限の説明が、検めでは止まらず組み立ての後で落ちうる形を書く")
    func theLimitsBeyondTheNameCheckAreDocumented() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // MokumeCLITests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // リポジトリ直下
        let guide = try String(
            contentsOf: root.appendingPathComponent("docs/guide.md"), encoding: .utf8)
        let source = try String(
            contentsOf: root.appendingPathComponent("Sources/MokumeCLI/AppIdentity.swift"),
            encoding: .utf8)
        for (label, text) in [("利用ガイド", guide), ("AppIdentity.swift", source)] {
            for phrase in ["exFAT", "1024"] {
                #expect(text.contains(phrase), "\(label) が「\(phrase)」の限界を書いていない")
            }
        }
        #expect(guide.contains("ビルドの後"), "利用ガイドがビルドの後で止まりうることを書いていない")
    }

    /// 書けなかった事情は、言語の設定に左右されない OS の文面で名乗る (#2839)。紙の場所のディレクトリは
    /// 書く前の確かめで断る (#3054) ので、ここで見るのは確かめを通ったあとの書く失敗 (無い置き場)。
    @Test("書けなかった事情は OS の文面で名乗る")
    func unwritableReasonsAreTheOSWords() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("no-such-folder")
        do {
            _ = try BundleCommand.writeOpeningNote(
                for: identity, beside: missing.appendingPathComponent("Demo.app"))
            Issue.record("無い置き場へ紙を書けてしまった")
        } catch {
            guard case .cannotCreate(_, let reason) = error else {
                Issue.record("cannotCreate で投げていない: \(error)")
                return
            }
            #expect(reason == String(cString: strerror(ENOENT)))
        }
        do {
            _ = try BundleCommand.writeEntitlements(["com.apple.security.app-sandbox": false], in: missing)
            Issue.record("無い置き場へ書けてしまった")
        } catch {
            guard case .cannotCreate(_, let reason) = error else {
                Issue.record("cannotCreate で投げていない: \(error)")
                return
            }
            #expect(reason == String(cString: strerror(ENOENT)))
        }
    }
}
