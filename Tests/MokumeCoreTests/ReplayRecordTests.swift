// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Synchronization
import Testing

@testable import MokumeCore
@testable import reference_sketches

/// 実行を頭から終わりまで 1 本の記録にする ([#3570])。
///
/// 形式・頼み方・終わり方・開始の状態は GPU を要らない部分 (``ReplayRecordFormatTests``) で、記録点が実行の
/// どこに在るか (入力の束・つまみ・時刻を指定した観測・照合の値) は GPU を要する部分
/// (``ReplayRecordingRuntimeTests``) で確かめる。
///
/// [#3570]: https://github.com/mokume-metal/mokume/issues/3570
@Suite("記録の頼みと書式")
@MainActor
struct ReplayRecordFormatTests {
    private func scratch() throws -> URL {
        try TestScratch.directory("mokume-replay-record")
    }

    private func object(at url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - 頼み

    @Test("頼みは絶対パスだけを受け、世代ごとの行き先は拡張子の前に番号を挟む")
    func theRequestTakesAnAbsolutePath() {
        #expect(ReplayRequest(destination: "/tmp/take.json", generation: false)?.environmentValue == "/tmp/take.json")
        #expect(ReplayRequest(destination: "take.json", generation: false) == nil, "相対の値は読む側の作業ディレクトリで別の場所になる")
        #expect(ReplayRequest(destination: "", generation: false) == nil)
        #expect(ReplayRequest(destination: "/", generation: false) == nil)
        // 前後の空白や改行は削らない (道具が言った綴りと、子が書く場所が食い違わない)
        #expect(ReplayRequest(destination: "/tmp/ take.json ", generation: false)?.destination.path == "/tmp/ take.json ")
        #expect(ReplayRequest(destination: " /tmp/take.json", generation: false) == nil, "先頭の空白は絶対パスではない")
        #expect(ReplayRequest(destination: "/tmp/take.json\n", generation: false)?.environmentValue == "/tmp/take.json\n")
        #expect(ReplayRequest.generation(of: "/tmp/out/take.json", number: 2) == "/tmp/out/take-2.json")
        #expect(ReplayRequest.generation(of: "/tmp/out/take", number: 1) == "/tmp/out/take-1")
        #expect(ReplayRequest.generation(of: "/tmp/a.b/take.rec.json", number: 3) == "/tmp/a.b/take.rec-3.json")
    }

    @Test("起動で読んだ合図は環境から消し、読めない値は言って記録しない")
    func startupConsumesTheEnvironment() {
        var unset: [String] = []
        var said: [String] = []
        let request = ReplayRequest.startup(
            environment: [StartupReads.record.key: "/tmp/take.json"], unset: { unset.append($0) },
            say: { said.append($0) })
        #expect(request?.destination.path == "/tmp/take.json")
        #expect(unset == [StartupReads.record.key], "子がさらに起こす子へ継がせない")
        #expect(said.isEmpty)

        unset = []
        let relative = ReplayRequest.startup(
            environment: [StartupReads.record.key: "take.json"], unset: { unset.append($0) },
            say: { said.append($0) })
        #expect(relative == nil)
        #expect(unset == [StartupReads.record.key], "読めない値も残さない")
        #expect(said.count == 1 && said[0].contains(StartupReads.record.key), "理由を 1 度言う: \(said)")

        #expect(ReplayRequest.startup(environment: [:], unset: { _ in }, say: { _ in }) == nil, "合図が無ければ何もしない")
        #expect(request?.isGeneration == false, "印が無ければ世代ではない")
    }

    @Test("世代の印は行き先と一緒に読み、値が 1 のときだけ立ち、行き先が無くても環境から消す (#3999)")
    func startupReadsTheGenerationMark() {
        let record = StartupReads.record.key
        let mark = StartupReads.recordGeneration.key
        var unset: [String] = []
        let marked = ReplayRequest.startup(
            environment: [record: "/tmp/take-3.json", mark: "1"], unset: { unset.append($0) }, say: { _ in })
        #expect(marked?.isGeneration == true)
        #expect(Set(unset) == [record, mark], "子がさらに起こす子へ継がせない")

        let odd = ReplayRequest.startup(
            environment: [record: "/tmp/take-3.json", mark: "yes"], unset: { _ in }, say: { _ in })
        #expect(odd?.isGeneration == false, "1 でない値は印にしない")

        unset = []
        let alone = ReplayRequest.startup(environment: [mark: "1"], unset: { unset.append($0) }, say: { _ in })
        #expect(alone == nil)
        #expect(unset == [mark], "行き先の無い印も残さない")
    }

    @Test("一覧が鍵を名乗り、読み場所は実在する")
    func theListNamesTheKey() {
        #expect(StartupReads.record.key == "MOKUME_RECORD")
        #expect(StartupReads.all.contains(StartupReads.record))
        #expect(StartupReads.record.decidedBy == .tool)
        #expect(StartupReads.recordGeneration.key == "MOKUME_RECORD_GENERATION")
        #expect(StartupReads.all.contains(StartupReads.recordGeneration))
        #expect(StartupReads.recordGeneration.decidedBy == .tool)
    }

    // MARK: - 記録器 (GPU なし)

    @Test("閉じ終えた記録だけが行き先に在り、書き途中は .partial で、完成の印は最後に書かれる")
    func onlyAFinishedRecordIsAtTheDestination() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let (opened, failure) = ReplayRecorder.open(destination: destination, generation: false)
        let recorder = try #require(opened, "開けなかった: \(failure ?? "")")
        let partial = recorder.partial
        #expect(partial.lastPathComponent == "take.json.\(getpid()).partial", "プロセス番号を含む名前")
        #expect(FileManager.default.fileExists(atPath: partial.path))
        #expect(!FileManager.default.fileExists(atPath: destination.path), "書き終えるまで行き先は作られない")

        recorder.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        recorder.noteStartClock(seconds: 8, paused: true)
        recorder.beginStep()
        recorder.endStep(frame: 1, drew: true) { nil }
        // 書き途中は完成として読めない (閉じていない JSON で、完成の印も無い)
        let partway = try String(contentsOf: partial, encoding: .utf8)
        #expect(!partway.contains("\"complete\""))

        recorder.finish(last: (1, String(repeating: "a", count: 64)))
        #expect(!FileManager.default.fileExists(atPath: partial.path), ".partial は行き先へ改名される")
        let record = try object(at: destination)
        #expect(record["complete"] as? Bool == true)
        #expect(record["schemaVersion"] as? Int == 2)
        #expect(record["id"] as? String == recorder.id)
        let start = try #require(record["start"] as? [String: Any])
        #expect(start["seconds"] as? Double == 8)
        #expect(start["paused"] as? Bool == true, "止めたまま作り直した世代は止めているかが真")
        #expect(start["seed"] as? Int == 0)
        let steps = try #require(record["steps"] as? [[String: Any]])
        #expect(steps.count == 1 && steps[0]["frame"] as? Int == 1 && steps[0]["drew"] as? Bool == true)
        #expect((record["last"] as? [String: Any])?["frame"] as? Int == 1)
        #expect(recorder.isFinished)
    }

    @Test("落ちた回は .partial のまま残り、行き先は作られず、前の回の完成品も残らない")
    func aCrashedRunLeavesNoRecord() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        // 前の回が残した完成品は、今回の回が落ちたときに取り違えられないよう、開始で消える
        try Data("{\"complete\":true}".utf8).write(to: destination)
        var recorder: ReplayRecorder? = ReplayRecorder.open(destination: destination, generation: false).recorder
        #expect(recorder != nil)
        let partial = try #require(recorder?.partial)
        #expect(!FileManager.default.fileExists(atPath: destination.path), "前の回の完成品は消す")
        recorder?.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        recorder?.beginStep()
        recorder?.endStep(frame: 1, drew: true) { nil }
        recorder = nil  // finish を呼ばずに手放す = 終わりの経路を通らなかった
        #expect(!FileManager.default.fileExists(atPath: destination.path), "完成として読まれるものが無い")
        #expect(FileManager.default.fileExists(atPath: partial.path))
    }

    @Test("行き先がフォルダなら開かず、理由を返す")
    func aDirectoryIsNotADestination() throws {
        let directory = try scratch()
        let (recorder, failure) = ReplayRecorder.open(destination: directory, generation: false)
        #expect(recorder == nil)
        #expect(failure?.contains("directory") == true, "理由: \(failure ?? "nil")")
    }

    @Test("回は溜めた入力・つまみ・観測をその回へ持ち込み、同じ理由の再現を保証しない印は 1 度だけ書く")
    func aStepCarriesWhatPiledUp() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        recorder.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        recorder.noteInput(.keyDown(code: .arrowRight, characters: "", isRepeat: false))
        recorder.noteInput(.mouseMovedBy(dx: .nan, dy: 1))
        recorder.noteInput(.mouseMovedBy(dx: .infinity, dy: 1))
        recorder.noteParam("radius", .float(150))
        recorder.noteTimedObservation(2.5)
        recorder.beginStep()
        recorder.noteExposed("score", .int(3))
        recorder.endStep(frame: 1, drew: true) { nil }
        // 何も起きなかった止めた回は載らない
        recorder.beginStep()
        recorder.endStep(frame: 1, drew: false) { nil }
        // 束は畳まない: 同じフレーム番号の 2 つの束はそれぞれの回に載る
        recorder.noteInput(.scrolled(dx: 0, dy: 5))
        recorder.beginStep()
        recorder.endStep(frame: 1, drew: false) { nil }
        recorder.noteInput(.scrolled(dx: 0, dy: 3))
        recorder.beginStep()
        recorder.endStep(frame: 1, drew: false) { nil }
        recorder.finish(last: nil)

        let record = try object(at: destination)
        let steps = try #require(record["steps"] as? [[String: Any]])
        try #require(steps.map { $0["step"] as? Int } == [0, 2, 3], "止めた何も無い回(1)は番号の欠けで表す")
        let first = steps[0]
        let inputs = try #require(first["inputs"] as? [[String: Any]])
        #expect(inputs.map { $0["type"] as? String } == ["keyDown", "mouseMovedBy", "mouseMovedBy"])
        #expect(inputs.first?["code"] as? Int == 124)
        #expect((first["params"] as? [[String: Any]])?.first?["name"] as? String == "radius")
        #expect((first["observe"] as? [String: Any])?["time"] as? Double == 2.5)
        #expect(((first["expose"] as? [String: Any])?["score"] as? [String: Any])?["value"] as? Int == 3)
        #expect(steps[1]["frame"] as? Int == 1 && steps[2]["frame"] as? Int == 1, "同じフレーム番号の束が並ぶ")
        #expect(((steps[1]["inputs"] as? [[String: Any]])?.first?["dy"] as? Double) == 5)
        #expect(((steps[2]["inputs"] as? [[String: Any]])?.first?["dy"] as? Double) == 3)
        let notes = try #require(record["unreproducible"] as? [[String: Any]])
        #expect(notes.count == 1, "NaN と無限は同じ理由で、1 度だけ: \(notes)")
        #expect(notes.first?["reason"] as? String == ReplayRecorder.Reason.nonFiniteInput)
        #expect(record["last"] == nil, "1 枚も描いていなければ最後の絵は無い")
    }

    @Test("画素のハッシュは、フレーム番号が 60 の倍数の描いた回にだけ付く")
    func theHashIsTakenEverySixtyFrames() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        recorder.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        var asked: [Int] = []
        for frame in 1...120 {
            recorder.beginStep()
            recorder.endStep(frame: frame, drew: true) {
                asked.append(frame)
                return "h\(frame)"
            }
        }
        recorder.finish(last: nil)
        #expect(asked == [60, 120])
        let steps = try #require(try object(at: destination)["steps"] as? [[String: Any]])
        let hashed = steps.compactMap { $0["pixelHash"] != nil ? $0["frame"] as? Int : nil }
        #expect(hashed == [60, 120])
    }

    // MARK: - 行き先の錠・前の回の残り・世代 (反証 1 回目)

    @Test("同じ行き先へ 2 つの実行は書けず、あとの実行は記録を始めず理由を言い、先の実行は壊れない")
    func aSecondRunCannotRecordToTheSameDestination() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let first = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        first.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        first.beginStep()
        first.endStep(frame: 1, drew: true) { nil }

        let (second, failure) = ReplayRecorder.open(destination: destination, generation: false)
        #expect(second == nil)
        #expect(failure?.contains("another run is already recording") == true, "理由: \(failure ?? "nil")")
        #expect(FileManager.default.fileExists(atPath: first.partial.path), "先の実行の書き途中に触らない")

        first.finish(last: nil)
        #expect(try object(at: destination)["complete"] as? Bool == true, "先の実行は完成する")
        // 終えたら錠は手放され、錠のファイルも残らない。次の実行は書ける
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names == ["take.json"], "錠も .partial も残らない: \(names)")
        #expect(ReplayRecorder.open(destination: destination, generation: false).recorder != nil)
    }

    @Test("落ちた実行の錠は手放される: 錠のファイルが残っていても次の実行は書け、死んだ実行の .partial は消える")
    func aCrashedRunsLockDoesNotBlockTheNext() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        var crashed: ReplayRecorder? = ReplayRecorder.open(destination: destination, generation: false).recorder
        let stale = try #require(crashed?.partial)
        crashed = nil  // 終わりの経路を通らずに手放す (プロセスが落ちて記述子が閉じるのと同じ)
        #expect(FileManager.default.fileExists(atPath: stale.path), "落ちた回の .partial は残る")
        // 別のプロセスの .partial (プロセス番号違い) と、無関係なファイル
        let other = directory.appendingPathComponent("take.json.99999.partial")
        try Data("x".utf8).write(to: other)
        let unrelated = directory.appendingPathComponent("take.json.notes")
        try Data("keep".utf8).write(to: unrelated)

        let next = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        #expect(!FileManager.default.fileExists(atPath: other.path), "死んだ実行の .partial は錠を握った実行が消す")
        #expect(FileManager.default.fileExists(atPath: unrelated.path), "無関係なファイルには触らない")
        #expect(next.partial.lastPathComponent == stale.lastPathComponent, "同じプロセスなので同じ名前になる")
    }

    /// 後始末が消してよいのは、記録が作った形 (通常ファイル) の `.partial` だけ ([#3943])。
    ///
    /// [#3943]: https://github.com/mokume-metal/mokume/issues/3943
    @Test("前の回の後始末は .partial の名前の通常ファイルだけを消し、同じ名前のフォルダは中身ごと残し、リンクは外すだけで指す先を残す")
    func theCleanupRemovesOnlyFilesNamedLikeAPartial() throws {
        let manager = FileManager.default
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        // 落ちた前回の残り (記録が作る形の通常ファイル)
        let stale = directory.appendingPathComponent("take.json.124.partial")
        try Data("half".utf8).write(to: stale)
        // 記録が作ったことのないフォルダ
        let folder = directory.appendingPathComponent("take.json.123.partial", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        let kept = folder.appendingPathComponent("keep.txt")
        try Data("mine".utf8).write(to: kept)
        // フォルダを指すシンボリックリンク
        let elsewhere = directory.appendingPathComponent("elsewhere", isDirectory: true)
        try manager.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        let pointed = elsewhere.appendingPathComponent("keep.txt")
        try Data("theirs".utf8).write(to: pointed)
        let link = directory.appendingPathComponent("take.json.125.partial")
        try manager.createSymbolicLink(at: link, withDestinationURL: elsewhere)

        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        #expect(!manager.fileExists(atPath: stale.path), "落ちた前回の .partial は片付ける")
        #expect((try? Data(contentsOf: kept)) == Data("mine".utf8), "フォルダとその中のバイトは残る")
        #expect((try? Data(contentsOf: pointed)) == Data("theirs".utf8), "リンクの指す先は残る")
        #expect((try? manager.destinationOfSymbolicLink(atPath: link.path)) == nil, "リンク自身は外す")
        #expect(manager.fileExists(atPath: recorder.partial.path))
    }

    @Test("今回の .partial の名前にフォルダが在れば、消さずに記録を始めず理由を返す")
    func aFolderAtThisRunsPartialNameIsKept() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let folder = directory.appendingPathComponent("take.json.\(getpid()).partial", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let kept = folder.appendingPathComponent("keep.txt")
        try Data("mine".utf8).write(to: kept)

        let opened = ReplayRecorder.open(destination: destination, generation: false)
        #expect(opened.recorder == nil)
        // 理由はその名前がフォルダで占められていることを名指す (`take()` と同じ言い方・#3943)
        #expect(opened.failure == "\(folder.path) is a directory, not a file")
        #expect((try? Data(contentsOf: kept)) == Data("mine".utf8))
    }

    @Test("前の回の残りを消すのは錠を取った実行だけで、取れなかった実行は先の実行の完成品に触らない")
    func onlyTheLockHolderDiscardsThePreviousRun() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        try Data("{\"complete\":true}".utf8).write(to: destination)
        let claim = try #require(ReplayClaim.take(destination: destination, generation: false).claim)
        // 錠を握っている間に、別の実行が来る
        let refused = ReplayClaim.take(destination: destination, generation: false)
        #expect(refused.claim == nil)
        #expect(FileManager.default.fileExists(atPath: destination.path), "取れなかった実行は消さない")
        #expect(claim.discardPrevious() == nil)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        claim.release()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test("錠を取った後に行き先がフォルダへ替わっていたら、前の回の完成品として消さずに理由を返す")
    func aDestinationThatBecameAFolderIsKept() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        try Data("{\"complete\":true}".utf8).write(to: destination)
        let claim = try #require(ReplayClaim.take(destination: destination, generation: false).claim)
        defer { claim.release() }
        // 錠を取ってから消すまでの間に、同じ名前がフォルダになる
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let kept = destination.appendingPathComponent("keep.txt")
        try Data("mine".utf8).write(to: kept)

        let failure = claim.discardPrevious()
        #expect(failure == "\(destination.path) is a directory, not a file")
        #expect((try? Data(contentsOf: kept)) == Data("mine".utf8))
    }

    // MARK: - watch の世代の行き先 (#3999)

    @Test("世代の行き先では、名前を選んだ後に置かれた記録でないファイルを消さずに理由を返し、記録の頭のファイルだけを消す")
    func aGenerationKeepsWhatIsNotARecord() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take-3.json")
        // 親が空きと判定した後、子が着く前に利用者が置く
        try Data("{\"keep\":true}".utf8).write(to: destination)
        let claim = try #require(ReplayClaim.take(destination: destination, generation: true).claim)
        defer { claim.release() }
        let failure = try #require(claim.discardPrevious(), "記録でないファイルを消した")
        #expect(failure.contains(destination.path) && failure.contains("not a record"), "理由: \(failure)")
        #expect((try? Data(contentsOf: destination)) == Data("{\"keep\":true}".utf8))

        // 前の回の完成品 (記録の頭で始まる通常ファイル) は消す
        try writeRecordHead(destination)
        #expect(claim.discardPrevious() == nil)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        // 何も無ければ消すものも無い
        #expect(claim.discardPrevious() == nil)
    }

    @Test("世代の行き先では、記録の頭を指すリンクも、フォルダも、空のファイルも記録として消さない")
    func aGenerationKeepsLinksFoldersAndEmptyFiles() throws {
        let directory = try scratch()
        let record = directory.appendingPathComponent("elsewhere.json")
        try writeRecordHead(record)
        let manager = FileManager.default

        let link = directory.appendingPathComponent("take-1.json")
        try manager.createSymbolicLink(at: link, withDestinationURL: record)
        let linked = try #require(ReplayClaim.take(destination: link, generation: true).claim)
        #expect(linked.discardPrevious() != nil)
        linked.release()
        #expect((try? manager.destinationOfSymbolicLink(atPath: link.path)) == record.path, "リンクを外した")

        let folder = directory.appendingPathComponent("take-2.json")
        let claim = try #require(ReplayClaim.take(destination: folder, generation: true).claim)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(claim.discardPrevious() != nil)
        claim.release()
        #expect(AtomicFile.isDirectory(folder, following: false))

        let empty = directory.appendingPathComponent("take-4.json")
        try Data().write(to: empty)
        let emptied = try #require(ReplayClaim.take(destination: empty, generation: true).claim)
        #expect(emptied.discardPrevious() != nil, "空のファイルは記録の頭で始まらない")
        emptied.release()
        #expect(manager.fileExists(atPath: empty.path))
    }

    @Test("世代でない行き先 (run --record) は、記録でないファイルも頼まれたとおり置き換える")
    func aRequestedDestinationIsStillReplaced() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        try Data("{\"keep\":true}".utf8).write(to: destination)
        let claim = try #require(ReplayClaim.take(destination: destination, generation: false).claim)
        #expect(!claim.isGeneration)
        #expect(claim.discardPrevious() == nil)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        claim.release()

        // 書いている間に置かれたものも、終わりで置き換える
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        try Data("{\"keep\":true}".utf8).write(to: destination)
        recorder.finish(last: nil)
        #expect(try object(at: destination)["complete"] as? Bool == true)
    }

    @Test("世代の行き先では、記録している間に置かれたファイルを終わりで上書きせず、書き終えた記録を掃除の当たらない名前に残す")
    func aGenerationDoesNotOverwriteWhatWasPlacedWhileRecording() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take-3.json")
        let opened = ReplayRecorder.open(destination: destination, generation: true)
        let recorder = try #require(opened.recorder, "開けなかった: \(opened.failure ?? "")")
        recorder.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        recorder.beginStep()
        recorder.endStep(frame: 1, drew: true) { nil }
        // 記録している間に利用者が置く
        try Data("{\"keep\":true}".utf8).write(to: destination)
        recorder.finish(last: nil)

        #expect((try? Data(contentsOf: destination)) == Data("{\"keep\":true}".utf8), "置かれたファイルを上書きした")
        let kept = recorder.keptAside
        #expect(kept.lastPathComponent == "take-3.kept-\(recorder.id.prefix(8)).json")
        #expect(try object(at: kept)["id"] as? String == recorder.id, "書き終えた記録を残す")
        #expect(!FileManager.default.fileExists(atPath: recorder.partial.path))
        #expect(recorder.isFinished)
        // 錠は手放している
        #expect(!FileManager.default.fileExists(atPath: destination.path + ReplayClaim.lockSuffix))
        let next = ReplayClaim.take(destination: destination, generation: false)
        #expect(next.claim != nil, "錠を握ったまま: \(next.failure ?? "")")
        next.claim?.release()

        // 次の watch --record の始まりの掃除が、残した記録に触れない
        let base = directory.appendingPathComponent("take.json").path
        ReplayRequest.discardGenerations(of: base)
        #expect(try object(at: kept)["id"] as? String == recorder.id, "次の watch の始まりが残した記録を消した")
    }

    @Test("掃除の当たらない名前も塞がれていれば、書き終えた記録を .partial に残し、どちらも上書きしない")
    func aGenerationLeavesThePartialWhenTheKeptNameIsTaken() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take-3.json")
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: true).recorder)
        try Data("{\"keep\":true}".utf8).write(to: destination)
        try Data("mine".utf8).write(to: recorder.keptAside)
        recorder.finish(last: nil)
        #expect((try? Data(contentsOf: destination)) == Data("{\"keep\":true}".utf8))
        #expect((try? Data(contentsOf: recorder.keptAside)) == Data("mine".utf8))
        #expect(try object(at: recorder.partial)["complete"] as? Bool == true)
        let notice = try #require(recorder.keepAsideNotice)
        #expect(
            notice.contains("left at \(recorder.partial.path), because \(recorder.keptAside.path) is already there"),
            "移せなかった理由を言わない: \(notice)")
    }

    @Test("掃除の当たらない名前へ移すのがほかの理由で失敗したら、.partial に残し、失敗の理由を言う")
    func aGenerationNamesWhyTheRecordCouldNotBeKeptAside() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take-3.json")
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: true).recorder)
        recorder.keepAside(exclusive: { _, _ in EACCES })
        #expect(FileManager.default.fileExists(atPath: recorder.partial.path), ".partial を残さない")
        #expect(!FileManager.default.fileExists(atPath: recorder.keptAside.path))
        let notice = try #require(recorder.keepAsideNotice)
        let reason = String(cString: strerror(EACCES))
        #expect(
            notice.contains("could not be moved to \(recorder.keptAside.path): \(reason)"),
            "失敗の理由を言わない: \(notice)")
        recorder.abandon(because: "test")
    }

    @Test("在れば断る改名を受けないボリューム (ENOTSUP・EOPNOTSUPP・EINVAL) では、見てから置き、在れば上書きしない", arguments: [ENOTSUP, EOPNOTSUPP, EINVAL])
    func placingFallsBackOnVolumesWithoutTheFlag(code: Int32) throws {
        let directory = try scratch()
        let partial = directory.appendingPathComponent("take-3.json.1.partial")
        let destination = directory.appendingPathComponent("take-3.json")
        let refusing: (URL, URL) -> Int32? = { _, _ in code }

        try Data("record".utf8).write(to: partial)
        try Data("mine".utf8).write(to: destination)
        #expect(ReplayRecorder.placeWithoutReplacing(partial, at: destination, exclusive: refusing) == EEXIST)
        #expect((try? Data(contentsOf: destination)) == Data("mine".utf8), "在るものを上書きした")
        #expect((try? Data(contentsOf: partial)) == Data("record".utf8), ".partial を残さない")

        try FileManager.default.removeItem(at: destination)
        #expect(ReplayRecorder.placeWithoutReplacing(partial, at: destination, exclusive: refusing) == nil)
        #expect((try? Data(contentsOf: destination)) == Data("record".utf8), "無ければ置く")
        #expect(!FileManager.default.fileExists(atPath: partial.path))

        // 受けない印でない失敗は、そのまま返す
        try Data("record".utf8).write(to: partial)
        try FileManager.default.removeItem(at: destination)
        #expect(ReplayRecorder.placeWithoutReplacing(partial, at: destination, exclusive: { _, _ in EACCES }) == EACCES)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test("書き途中のファイルの名前に何かが置かれていれば、置き換えずに記録を始めない")
    func theOpenDoesNotReplaceAFileAtThePartialName() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let claim = try #require(ReplayClaim.take(destination: destination, generation: false).claim)
        #expect(claim.discardPrevious() == nil)
        // 前の回の残りを消した後に置かれる
        let partial = directory.appendingPathComponent("take.json.\(getpid()).partial")
        try Data("mine".utf8).write(to: partial)
        let opened = ReplayRecorder.open(claim: claim)
        #expect(opened.recorder == nil)
        #expect(opened.failure?.contains(partial.path) == true, "理由: \(opened.failure ?? "nil")")
        #expect((try? Data(contentsOf: partial)) == Data("mine".utf8))
        claim.release()
    }

    @Test("世代の行き先でも、何も置かれなければ終わりで行き先へ改名する")
    func aGenerationStillFinishesWhenNothingWasPlaced() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take-3.json")
        try writeRecordHead(destination)
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: true).recorder)
        recorder.finish(last: nil)
        let record = try object(at: destination)
        #expect(record["id"] as? String == recorder.id, "前の回の記録を今回の記録へ置き換える")
        #expect(!FileManager.default.fileExists(atPath: recorder.partial.path))
    }

    @Test("ReplayClaim.isPartial は <名前>.<プロセス番号>.partial の形だけを指す")
    func thePartialNameIsRecognised() {
        #expect(ReplayClaim.isPartial("take.json.123.partial", of: "take.json"))
        #expect(!ReplayClaim.isPartial("take.json.partial", of: "take.json"))
        #expect(!ReplayClaim.isPartial("take.json.12a.partial", of: "take.json"))
        #expect(!ReplayClaim.isPartial("take.json.123.partial.bak", of: "take.json"))
        #expect(!ReplayClaim.isPartial("other.json.123.partial", of: "take.json"))
    }

    private func writeRecordHead(_ url: URL) throws {
        try Data("{\"schemaVersion\":1,\"id\":\"x\",\"complete\":true}\n".utf8).write(to: url)
    }

    @Test("watch の始まりは前の見張りの <stem>-<N>.<ext> の記録と .partial を消し、記録でないファイルや他の並びには触らない")
    func aWatchStartRemovesThePreviousGenerations() throws {
        let directory = try scratch()
        let first = directory.appendingPathComponent("take-1.json")
        let second = directory.appendingPathComponent("take-2.json")
        let tenth = directory.appendingPathComponent("take-10.json")
        let partial = directory.appendingPathComponent("take-3.json.4242.partial")
        try writeRecordHead(first)
        try writeRecordHead(second)
        try writeRecordHead(tenth)
        try Data("half".utf8).write(to: partial)
        // 触らないもの: 記録でないファイル・基の名前・別の並び・番号の無い名前
        let notARecord = directory.appendingPathComponent("take-4.json")
        try Data("my notes".utf8).write(to: notARecord)
        let base = directory.appendingPathComponent("take.json")
        try writeRecordHead(base)
        let otherStem = directory.appendingPathComponent("retake-1.json")
        try writeRecordHead(otherStem)
        let otherExt = directory.appendingPathComponent("take-5.txt")
        try writeRecordHead(otherExt)
        let named = directory.appendingPathComponent("take-final.json")
        try writeRecordHead(named)

        let removed = ReplayRequest.discardGenerations(of: base.path)
        #expect(
            Set(removed) == ["take-1.json", "take-2.json", "take-10.json", "take-3.json.4242.partial"],
            "消したもの: \(removed)")
        for gone in [first, second, tenth, partial] {
            #expect(!FileManager.default.fileExists(atPath: gone.path), "\(gone.lastPathComponent) が残っている")
        }
        for kept in [notARecord, base, otherStem, otherExt, named] {
            #expect(FileManager.default.fileExists(atPath: kept.path), "\(kept.lastPathComponent) を消した")
        }
        // 別の実行が書いている世代 (錠を握られている) は飛ばす
        try writeRecordHead(first)
        let busy = try #require(ReplayClaim.take(destination: first, generation: false).claim)
        #expect(ReplayRequest.discardGenerations(of: base.path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: first.path))
        busy.release()
    }

    @Test("拡張子の無い行き先の世代も同じ並びで消す")
    func generationsWithoutAnExtension() throws {
        let directory = try scratch()
        let base = directory.appendingPathComponent("take")
        let one = directory.appendingPathComponent("take-1")
        try writeRecordHead(one)
        #expect(ReplayRequest.discardGenerations(of: base.path) == ["take-1"])
    }

    @Test("watch の始まりも、世代の .partial の名前のフォルダは中身ごと残し、消したものに数えない (#3943)")
    func generationCleanupKeepsFoldersNamedLikeAPartial() throws {
        let directory = try scratch()
        let base = directory.appendingPathComponent("take.json")
        let stale = directory.appendingPathComponent("take-3.json.4242.partial")
        try Data("half".utf8).write(to: stale)
        let folder = directory.appendingPathComponent("take-3.json.4243.partial", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let kept = folder.appendingPathComponent("keep.txt")
        try Data("mine".utf8).write(to: kept)

        #expect(ReplayRequest.discardGenerations(of: base.path) == ["take-3.json.4242.partial"])
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect((try? Data(contentsOf: kept)) == Data("mine".utf8))
    }

    // MARK: - 錠のファイルの持ち主 (#3970)

    @Test("行き先の隣に元から在る通常ファイルの .lock は、錠に使っても終わった後に同じ内容で残る (#3970)")
    func anExistingLockFileIsKept() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let lock = directory.appendingPathComponent("take.json.lock")
        try Data("mine".utf8).write(to: lock)

        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        // 在るファイルを錠に使っても、排他は効く
        #expect(ReplayRecorder.open(destination: destination, generation: false).recorder == nil)
        recorder.finish(last: nil)
        #expect((try? Data(contentsOf: lock)) == Data("mine".utf8), "利用者の .lock を消した・書き換えた")
        #expect(try object(at: destination)["complete"] as? Bool == true)
    }

    @Test("今回作った .lock だけを終わりに消し、落ちた回が残した .lock は次の実行が使って残す (#3970)")
    func onlyTheLockFileThisRunMadeIsRemoved() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let lock = directory.appendingPathComponent("take.json.lock")
        // 落ちた回の残り (記録が作る形の、中身の無い通常ファイル)
        try Data().write(to: lock)

        let claim = try #require(ReplayClaim.take(destination: destination, generation: false).claim)
        claim.release()
        #expect(FileManager.default.fileExists(atPath: lock.path), "今回作っていない .lock を消した")

        // 何も無いところから始めた回は、自分の .lock を消す
        try FileManager.default.removeItem(at: lock)
        let fresh = try #require(ReplayClaim.take(destination: destination, generation: false).claim)
        #expect(FileManager.default.fileExists(atPath: lock.path))
        fresh.release()
        #expect(!FileManager.default.fileExists(atPath: lock.path), "今回作った .lock が残った")
    }

    @Test(
        ".lock の名前のシンボリックリンクはたどらず、リンクも指す先も残し、指す先が無ければ作らない (#3970)",
        arguments: [true, false])
    func aLockFileLinkIsNotFollowed(targetExists: Bool) throws {
        let manager = FileManager.default
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let target = directory.appendingPathComponent("elsewhere.txt")
        if targetExists { try Data("theirs".utf8).write(to: target) }
        let link = directory.appendingPathComponent("take.json.lock")
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)

        let taken = ReplayClaim.take(destination: destination, generation: false)
        taken.claim?.release()
        #expect(taken.claim == nil, "リンクを錠に使った")
        #expect(taken.failure?.contains("symbolic link") == true, "理由: \(taken.failure ?? "nil")")
        #expect((try? manager.destinationOfSymbolicLink(atPath: link.path)) == target.path, "リンクを外した")
        if targetExists {
            #expect((try? Data(contentsOf: target)) == Data("theirs".utf8), "指す先を書き換えた")
        } else {
            #expect(!manager.fileExists(atPath: target.path), "指す先にファイルを作った")
        }
    }

    /// `body` を別の糸で走らせ、期限 (10 秒) までに戻るか。戻らなければ `fifo` を書き手として開いて、読みに開いて
    /// 止まっている糸を起こしてから `false` を返す。
    private func returnsInTime(unblocking fifo: String, _ body: @escaping @Sendable () -> Void) -> Bool {
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            body()
            done.signal()
        }
        guard done.wait(timeout: .now() + 10) == .success else {
            let writer = open(fifo, O_WRONLY | O_NONBLOCK)
            if writer >= 0 { close(writer) }
            _ = done.wait(timeout: .now() + 10)
            return false
        }
        return true
    }

    @Test("watch の始まりは、記録を指すリンクの世代をリンクごと残し、指す先も残す (#3970)")
    func generationCleanupKeepsALinkToARecord() throws {
        let manager = FileManager.default
        let directory = try scratch()
        let base = directory.appendingPathComponent("take.json")
        let elsewhere = directory.appendingPathComponent("mine.json")
        try writeRecordHead(elsewhere)
        let link = directory.appendingPathComponent("take-1.json")
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: elsewhere.path)

        #expect(ReplayRequest.discardGenerations(of: base.path).isEmpty)
        #expect((try? manager.destinationOfSymbolicLink(atPath: link.path)) == elsewhere.path, "リンクを消した")
        #expect(ReplayRequest.isRecordFile(elsewhere.path))
        // 番号を選ぶ側も同じ判定で飛ばす
        #expect(ReplayRequest.nextGeneration(of: base.path, after: 0) == (2, ["take-1.json"]))
    }

    @Test("watch の始まりは、FIFO の世代を読みに開かずに残し、止まらない (#3970)")
    func generationCleanupDoesNotOpenAFIFO() throws {
        let directory = try scratch()
        let base = directory.appendingPathComponent("take.json").path
        let fifo = directory.appendingPathComponent("take-1.json").path
        try #require(mkfifo(fifo, 0o644) == 0)

        // 掃除も番号選びも期限の中で呼ぶ (どちらも FIFO を読みに開けば止まる)
        let next = Mutex<(Int, [String])?>(nil)
        let returned = returnsInTime(unblocking: fifo) {
            _ = ReplayRequest.discardGenerations(of: base)
            let found = ReplayRequest.nextGeneration(of: base, after: 0)
            next.withLock { $0 = (found.number, found.skipped) }
        }
        #expect(returned, "FIFO を読みに開いて止まった")
        var status = stat()
        #expect(lstat(fifo, &status) == 0 && (status.st_mode & S_IFMT) == S_IFIFO, "FIFO を消した")
        #expect(next.withLock { $0 }.map { $0 == (2, ["take-1.json"]) } == true)
    }

    /// 書き手が記録の頭を書き込んだ FIFO は、読めば記録の頭が返る。それでも通常ファイルでないので記録に数えない。
    @Test("記録の頭が読める FIFO も記録に数えず、掃除は残し、番号は飛ばす (#3970)")
    func aFIFOThatReadsLikeARecordIsNotARecord() throws {
        let directory = try scratch()
        let base = directory.appendingPathComponent("take.json").path
        let fifo = directory.appendingPathComponent("take-1.json").path
        try #require(mkfifo(fifo, 0o644) == 0)
        // 読み手を先に開いておくと、書き手も止まらずに開け、書いたバイトは管に溜まる
        let reader = open(fifo, O_RDONLY | O_NONBLOCK)
        try #require(reader >= 0)
        defer { close(reader) }
        let writer = open(fifo, O_WRONLY | O_NONBLOCK)
        try #require(writer >= 0)
        defer { close(writer) }
        let head = Array("{\"schemaVersion\":1}\n".utf8)
        let fill: @Sendable () -> Void = { _ = head.withUnsafeBytes { write(writer, $0.baseAddress, $0.count) } }

        fill()
        let isRecord = Mutex<Bool?>(nil)
        let removed = Mutex<[String]?>(nil)
        let next = Mutex<(Int, [String])?>(nil)
        let returned = returnsInTime(unblocking: fifo) {
            isRecord.withLock { $0 = ReplayRequest.isRecordFile(fifo) }
            fill()
            removed.withLock { $0 = ReplayRequest.discardGenerations(of: base) }
            fill()
            let found = ReplayRequest.nextGeneration(of: base, after: 0)
            next.withLock { $0 = (found.number, found.skipped) }
        }
        #expect(returned)
        #expect(isRecord.withLock { $0 } == false, "記録の頭が読める FIFO を記録に数えた")
        #expect(removed.withLock { $0 } == [], "FIFO を消した")
        var status = stat()
        #expect(lstat(fifo, &status) == 0 && (status.st_mode & S_IFMT) == S_IFIFO)
        #expect(next.withLock { $0 }.map { $0 == (2, ["take-1.json"]) } == true)
    }

    @Test("空のファイル・頭の違うファイル・読めないファイルは記録でなく、掃除は残し、番号は飛ばす (#3970)")
    func filesThatAreNotRecordsAreKeptAndSkipped() throws {
        let directory = try scratch()
        let base = directory.appendingPathComponent("take.json").path
        let empty = directory.appendingPathComponent("take-1.json")
        try Data().write(to: empty)
        let otherHead = directory.appendingPathComponent("take-2.json")
        try Data("{\"version\":1}".utf8).write(to: otherHead)
        var expected = ["take-1.json", "take-2.json"]
        // 読めないファイル (権限なし) は root では読めてしまうので、root でないときだけ置く
        let unreadable = directory.appendingPathComponent("take-3.json")
        if getuid() != 0 {
            try writeRecordHead(unreadable)
            try #require(chmod(unreadable.path, 0) == 0)
            expected.append("take-3.json")
        }
        defer { chmod(unreadable.path, 0o644) }

        #expect(ReplayRequest.discardGenerations(of: base).isEmpty)
        #expect(FileManager.default.fileExists(atPath: empty.path))
        #expect((try? Data(contentsOf: otherHead)) == Data("{\"version\":1}".utf8))
        let found = ReplayRequest.nextGeneration(of: base, after: 0)
        #expect(found.number == expected.count + 1)
        #expect(found.skipped == expected)
        if getuid() != 0 { #expect(FileManager.default.fileExists(atPath: unreadable.path)) }
    }

    @Test("世代の錠の名前にフォルダ・リンク・FIFO が在る番号は飛ばし、通常ファイルなら使う (#3970)")
    func aGenerationWhoseLockNameIsTakenIsSkipped() throws {
        let manager = FileManager.default
        let directory = try scratch()
        let base = directory.appendingPathComponent("take.json").path
        try manager.createDirectory(
            at: directory.appendingPathComponent("take-1.json.lock"), withIntermediateDirectories: false)
        try manager.createSymbolicLink(
            atPath: directory.appendingPathComponent("take-2.json.lock").path, withDestinationPath: "/nowhere")
        let fifo = directory.appendingPathComponent("take-3.json.lock").path
        try #require(mkfifo(fifo, 0o644) == 0)
        try Data("mine".utf8).write(to: directory.appendingPathComponent("take-4.json.lock"))

        // 飛ばした名前は、塞いでいた錠の名前を名指す。FIFO の錠の名前でも期限の中で返る
        let next = Mutex<(Int, [String])?>(nil)
        let returned = returnsInTime(unblocking: fifo) {
            let found = ReplayRequest.nextGeneration(of: base, after: 0)
            next.withLock { $0 = (found.number, found.skipped) }
        }
        #expect(returned)
        #expect(
            next.withLock { $0 }.map { $0 == (4, ["take-1.json.lock", "take-2.json.lock", "take-3.json.lock"]) }
                == true, "\(String(describing: next.withLock { $0 }))")
    }

    @Test(".lock の名前がフォルダなら錠に使わず断り、フォルダは残す (#3970)")
    func aLockNameThatIsAFolderIsRefused() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let folder = directory.appendingPathComponent("take.json.lock", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let kept = folder.appendingPathComponent("keep.txt")
        try Data("mine".utf8).write(to: kept)

        let taken = ReplayClaim.take(destination: destination, generation: false)
        taken.claim?.release()
        #expect(taken.claim == nil, "フォルダを錠に使った")
        #expect(taken.failure?.contains("not a regular file") == true, "理由: \(taken.failure ?? "nil")")
        #expect((try? Data(contentsOf: kept)) == Data("mine".utf8))
    }

    @Test(".lock の名前が FIFO でも止まらずに断り、FIFO は残す (#3970)")
    func aLockNameThatIsAFIFOIsRefusedInTime() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let fifo = destination.path + ReplayClaim.lockSuffix
        try #require(mkfifo(fifo, 0o644) == 0)

        let failure = Mutex<String?>(nil)
        let returned = returnsInTime(unblocking: fifo) {
            let taken = ReplayClaim.take(destination: destination, generation: false)
            taken.claim?.release()
            failure.withLock { $0 = taken.failure }
        }
        #expect(returned, "FIFO の錠を開いて止まった")
        #expect(failure.withLock { $0 }?.contains("not a regular file") == true)
        var status = stat()
        #expect(lstat(fifo, &status) == 0 && (status.st_mode & S_IFMT) == S_IFIFO, "FIFO を消した")
    }

    @Test("錠を握っている間に .lock の名前が別のファイルに替わっていたら、手放すときにそれを消さない (#3970)")
    func aReplacedLockFileIsNotRemoved() throws {
        let manager = FileManager.default
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let lock = directory.appendingPathComponent("take.json.lock")
        let claim = try #require(ReplayClaim.take(destination: destination, generation: false).claim)
        // 今回作った錠のファイルを別の名前へ退け、同じ名前に利用者のファイルを置く
        try manager.moveItem(at: lock, to: directory.appendingPathComponent("moved.lock"))
        try Data("theirs".utf8).write(to: lock)

        claim.release()
        #expect((try? Data(contentsOf: lock)) == Data("theirs".utf8), "替わった .lock を消した")
    }

    @Test("watch の始まりも、世代の隣に元から在る .lock を残す (#3970)")
    func generationCleanupKeepsAnExistingLockFile() throws {
        let directory = try scratch()
        let base = directory.appendingPathComponent("take.json")
        let first = directory.appendingPathComponent("take-1.json")
        try writeRecordHead(first)
        let lock = directory.appendingPathComponent("take-1.json.lock")
        try Data("mine".utf8).write(to: lock)

        #expect(ReplayRequest.discardGenerations(of: base.path) == ["take-1.json"])
        #expect((try? Data(contentsOf: lock)) == Data("mine".utf8), "利用者の .lock を消した")
        // 今回作った世代の .lock は残さない
        let second = directory.appendingPathComponent("take-2.json")
        try writeRecordHead(second)
        #expect(ReplayRequest.discardGenerations(of: base.path) == ["take-2.json"])
        #expect(!FileManager.default.fileExists(atPath: second.path + ".lock"))
    }

    @Test("合図は使わなくても環境から消す: 記録しない実行 (ホストのアプリ・書き出しの子) が孫へ継がせない")
    func theSignalIsForgottenEvenWhenUnused() {
        var unset: [String] = []
        let skipped = ReplayRequest.startup(
            forRun: false, environment: [StartupReads.record.key: "/tmp/take.json"],
            unset: { unset.append($0) }, say: { _ in })
        #expect(skipped == nil)
        #expect(unset == [StartupReads.record.key, StartupReads.recordGeneration.key], "読まなくても消す")

        unset = []
        let used = ReplayRequest.startup(
            forRun: true, environment: [StartupReads.record.key: "/tmp/take.json"],
            unset: { unset.append($0) }, say: { _ in })
        #expect(used?.destination.path == "/tmp/take.json")
        #expect(unset == [StartupReads.record.key])
    }

    @Test("有限でない @Param の開始値は、文字列 nan / inf で完成品に書く (null にして壊れた完成品にしない)")
    func nonFiniteStartParamsAreWrittenAsStrings() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        recorder.noteStart(
            seed: 0,
            params: [
                NamedParamValue(name: "gain", value: .float(.nan)),
                NamedParamValue(name: "ceiling", value: .float(.infinity)),
                NamedParamValue(name: "floor", value: .float(-.infinity)),
                NamedParamValue(name: "ok", value: .float(2.5)),
            ], frameRate: 60, width: 4, height: 2)
        recorder.beginStep()
        recorder.endStep(frame: 1, drew: true) { nil }
        recorder.finish(last: nil)

        let record = try object(at: destination)
        #expect(record["complete"] as? Bool == true)
        let params = try #require((record["start"] as? [String: Any])?["params"] as? [[String: Any]])
        #expect(params.map { $0["value"] as? String } == ["nan", "inf", "-inf", nil])
        #expect(params.map { $0["type"] as? String } == ["float", "float", "float", "float"])
        #expect(params[3]["value"] as? Double == 2.5)
        let text = try String(contentsOf: destination, encoding: .utf8)
        #expect(!text.contains("null"), "スキーマに無い null が入った")
    }

    @Test("ウィンドウで回したかは 1 欄で残る")
    func theRecordSaysWhetherItRanInAWindow() throws {
        let directory = try scratch()
        for window in [true, false] {
            let destination = directory.appendingPathComponent("take-\(window).json")
            let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
            recorder.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2, window: window)
            recorder.beginStep()
            recorder.endStep(frame: 1, drew: true) { nil }
            recorder.finish(last: nil)
            #expect(try object(at: destination)["window"] as? Bool == window)
        }
    }

    @Test("完成と呼べない終わり方 (abandon) は行き先を作らず、.partial を残し、完成の印を書かない")
    func anAbandonedRecordIsNotComplete() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        recorder.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        recorder.abandon(because: "the sketch's setup() threw")
        recorder.finish(last: nil)  // 閉じの経路が続けて呼んでも、完成にならない
        #expect(recorder.isFinished)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let partial = try String(contentsOf: recorder.partial, encoding: .utf8)
        #expect(!partial.contains("\"complete\""))
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names == [recorder.partial.lastPathComponent], "錠は手放される: \(names)")
    }

    @Test("読み戻せなかった絵と、描けなかった枚は、黙って欠けず理由を名乗り、描けなかった枚はハッシュを取らない")
    func missingPicturesAreNamed() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        recorder.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        recorder.beginStep()
        recorder.endStep(frame: 60, drew: true) { nil }  // 読み戻せない
        recorder.beginStep()
        var asked = false
        recorder.endStep(frame: 120, drew: false, drawFailed: true) {
            asked = true
            return "never"
        }
        recorder.finish(last: nil)
        #expect(!asked, "描けなかった枚の絵は読まない")
        let record = try object(at: destination)
        let steps = try #require(record["steps"] as? [[String: Any]])
        #expect(steps.count == 2, "描けなかった枚も載る (drew は偽): \(steps)")
        #expect(steps[0]["pixelHash"] == nil && steps[0]["frame"] as? Int == 60)
        #expect(steps[1]["drew"] as? Bool == false && steps[1]["pixelHash"] == nil)
        let reasons = (record["unreproducible"] as? [[String: Any]])?.compactMap { $0["reason"] as? String }
        #expect(
            Set(reasons ?? []) == [ReplayRecorder.Reason.pictureUnreadable, ReplayRecorder.Reason.drawFailed],
            "\(reasons ?? [])")

        // 描けなかった枚が入力を持っていれば載り、drew は偽で、理由を名乗る
        let again = directory.appendingPathComponent("failed.json")
        let second = try #require(ReplayRecorder.open(destination: again, generation: false).recorder)
        second.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        second.noteInput(.scrolled(dx: 0, dy: 1))
        second.beginStep()
        second.endStep(frame: 60, drew: false, drawFailed: true) { "never" }
        second.finish(last: nil)
        let failedRecord = try object(at: again)
        let failedSteps = try #require(failedRecord["steps"] as? [[String: Any]])
        #expect(failedSteps.first?["drew"] as? Bool == false && failedSteps.first?["pixelHash"] == nil)
        let failedReasons = (failedRecord["unreproducible"] as? [[String: Any]])?.compactMap {
            $0["reason"] as? String
        }
        #expect(failedReasons == [ReplayRecorder.Reason.drawFailed])
    }

    @Test("ドロップしたファイルと選んだファイルは届いた回に名乗り、パスの無い落としや取り消しは名乗らない")
    func filesArriveByPathOnly() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let recorder = try #require(ReplayRecorder.open(destination: destination, generation: false).recorder)
        recorder.noteStart(seed: 0, params: [], frameRate: 60, width: 4, height: 2)
        recorder.beginStep()
        recorder.endStep(frame: 1, drew: true) { nil }
        recorder.noteInput(.fileDropped(paths: [], x: 1, y: 1))
        recorder.noteInput(.fileSelected(path: nil))
        recorder.beginStep()
        recorder.endStep(frame: 2, drew: true) { nil }
        recorder.noteInput(.fileDropped(paths: ["/tmp/a.png"], x: 1, y: 1))
        recorder.noteInput(.fileSelected(path: "/tmp/b.csv"))
        recorder.beginStep()
        recorder.endStep(frame: 3, drew: true) { nil }
        recorder.finish(last: nil)

        let notes = try #require(try object(at: destination)["unreproducible"] as? [[String: Any]])
        #expect(notes.count == 1, "同じ理由は 1 度だけ: \(notes)")
        #expect(notes[0]["reason"] as? String == ReplayRecorder.Reason.fileByPath)
        #expect(notes[0]["step"] as? Int == 2, "届いた回 (3 回目の advance) に名乗る")
    }

    @Test("有限でない数を持つ出来事を見分ける")
    func nonFiniteEventsAreRecognised() {
        #expect(InputEvent.mouseMoved(x: .nan, y: 0).hasNonFiniteNumber)
        #expect(InputEvent.mouseDown(x: 0, y: .infinity, button: .left).hasNonFiniteNumber)
        #expect(InputEvent.scrolled(dx: 0, dy: -.infinity).hasNonFiniteNumber)
        #expect(InputEvent.pinched(amount: .nan).hasNonFiniteNumber)
        #expect(!InputEvent.mouseMovedBy(dx: 3e38, dy: 3e38).hasNonFiniteNumber, "極端でも有限なら生の形で残せる")
        #expect(!InputEvent.keyUp(code: .a).hasNonFiniteNumber)
    }
}

/// 錠の排他を、別のプロセスが握った錠で確かめる ([#3970])。
///
/// 落ちた回が残した `.lock` (錠のファイル) を、**別のプロセス** (`perl` の `flock`) が握っている間は、このプロセスは
/// 記録を始めない。手放されたら使え、使い終えても今回作っていないので残す。待つのは期限つき。
///
/// [#3970]: https://github.com/mokume-metal/mokume/issues/3970
@Suite(
    "記録の錠: 別のプロセスとの排他",
    .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/perl"), "/usr/bin/perl が要る"))
struct ReplayClaimProcessTests {
    @Test("別のプロセスが握る .lock は取れず、手放された後は使えて、今回作っていない .lock は残る")
    func anotherProcessHoldsTheLock() throws {
        let directory = try TestScratch.directory("mokume-replay-claim-process")
        let destination = directory.appendingPathComponent("take.json")
        let lock = directory.appendingPathComponent("take.json.lock")
        try Data().write(to: lock)
        let marker = directory.appendingPathComponent("held")

        // 錠を握ったら印を書き、標準入力が閉じるまで握り続ける
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [
            "-e",
            "use Fcntl ':flock'; open(my $f, '<', $ARGV[0]) or die; flock($f, LOCK_EX) or die; "
                + "open(my $m, '>', $ARGV[1]) or die; close($m); <STDIN>;",
            lock.path, marker.path,
        ]
        let input = Pipe()
        process.standardInput = input
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }

        let held = try ReplayRecordProcess.wait(upTo: .seconds(30)) {
            FileManager.default.fileExists(atPath: marker.path)
        }
        try #require(held, "別のプロセスが錠を握らない")

        let refused = ReplayClaim.take(destination: destination, generation: false)
        #expect(refused.claim == nil)
        #expect(refused.failure?.contains("another run is already recording") == true, "理由: \(refused.failure ?? "nil")")

        try input.fileHandleForWriting.close()
        let exited = try ReplayRecordProcess.wait(upTo: .seconds(30)) { !process.isRunning }
        try #require(exited, "別のプロセスが終わらない")

        let claim = try #require(ReplayClaim.take(destination: destination, generation: false).claim)
        claim.release()
        #expect(FileManager.default.fileExists(atPath: lock.path), "今回作っていない .lock を消した")
    }
}

/// 記録点が実行のどこに在るか。GPU を要する。**記録を頼まない実行が変わらない**ことも、同じ組み方で見る。
@Suite(
    "実行の記録",
    .serialized,
    .enabled(
        if: RenderDevice.isAvailable,
        "この世代のコマンド構造に対応した GPU が無い実行環境ではスキップする")
)
@MainActor
struct ReplayRecordingRuntimeTests {
    /// つまみ 1 つで状態が変わり、押されたキーとフレーム番号を `expose` する検査用のスケッチ。
    final class Playground: Sketch {
        @Param(0...300) var radius: Double = 100
        static var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
        func draw() {
            background(Float(radius / 300))
            expose("frame", frameCount)
            expose("radius", radius)
            expose("right", keyboard.isPressed(.arrowRight))
        }
    }

    /// 止めて、入力の束ごとに描き直す検査用のスケッチ。
    final class Stopper: Sketch {
        var scrolled: [Float] = []
        static var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
        func setup() { noLoop() }
        func draw() {
            background(0.2)
            expose("scroll", scrollY)
        }
        func mouseWheel(deltaX: Float, deltaY: Float) { redraw() }
    }

    private func scratch() throws -> URL { try TestScratch.directory("mokume-replay-runtime") }

    private func makeRuntime(
        _ sketch: any Sketch, to destination: URL, clock: Clock = .frameIndex(frameRate: 60),
        observer: FrameObserver? = nil, handover: ClockHandover? = nil, onScreen: Bool = false
    ) throws -> SketchRuntime {
        let runtime: SketchRuntime
        if onScreen {
            runtime = try SketchRuntime(
                sketch: sketch, gpu: RenderDevice(), clock: clock, now: { 0 }, onScreen: true,
                persistsParams: false)
        } else if let handover {
            runtime = try SketchRuntime(
                sketch: sketch, gpu: RenderDevice(), clock: clock, now: { 500 }, persistsParams: false,
                handover: handover)
        } else if let observer {
            runtime = try SketchRuntime(
                sketch: sketch, gpu: RenderDevice(), clock: clock, now: { 0 }, observer: observer)
        } else {
            runtime = try SketchRuntime(
                sketch: sketch, gpu: RenderDevice(), clock: clock, persistsParams: false)
        }
        let request = try #require(ReplayRequest(destination: destination.path, generation: false))
        runtime.startRecording(request)
        return runtime
    }

    private func read(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("キーを送った回のフレーム番号に wireLine の 1 行で並び、毎フレームの expose と 60 フレームごと・最後の画素のハッシュがある")
    func inputsAndCheckValuesLandOnTheirFrames() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let runtime = try makeRuntime(Playground(), to: destination)
        #expect(runtime.recordingStatus?.frame == 0, "記録中は識別子といまのフレーム番号が読める")
        let id = try #require(runtime.recordingStatus?.id)
        for frame in 1...130 {
            if frame == 10 { runtime.input.enqueue(.keyDown(code: .arrowRight, characters: "", isRepeat: false)) }
            if frame == 40 { runtime.input.enqueue(.keyUp(code: .arrowRight)) }
            try runtime.advance()
        }
        #expect(runtime.recordingStatus?.frame == 130)
        runtime.closePlugins()
        #expect(runtime.recordingStatus == nil, "閉じ終えた記録は記録中ではない")

        let record = try read(destination)
        #expect(record["id"] as? String == id)
        #expect(record["complete"] as? Bool == true)
        let steps = try #require(record["steps"] as? [[String: Any]])
        try #require(steps.count == 130)
        func step(_ frame: Int) -> [String: Any] { steps[frame - 1] }
        func exposed(_ frame: Int, _ name: String) -> Any? {
            ((step(frame)["expose"] as? [String: Any])?[name] as? [String: Any])?["value"]
        }
        let down = try #require(step(10)["inputs"] as? [[String: Any]])
        #expect(down.count == 1 && down[0]["type"] as? String == "keyDown" && down[0]["code"] as? Int == 124)
        let up = try #require(step(40)["inputs"] as? [[String: Any]])
        #expect(up.count == 1 && up[0]["type"] as? String == "keyUp")
        #expect(steps.filter { $0["inputs"] != nil }.count == 2, "送っていない回に入力は載らない")
        for (index, entry) in steps.enumerated() {
            #expect(entry["frame"] as? Int == index + 1)
            let exposed = try #require(entry["expose"] as? [String: Any], "毎フレームの expose がある")
            #expect(Set(exposed.keys) == ["frame", "radius", "right"])
        }
        #expect(exposed(9, "right") as? Bool == false && exposed(10, "right") as? Bool == true)
        #expect(exposed(39, "right") as? Bool == true && exposed(40, "right") as? Bool == false)
        let hashed = steps.compactMap { $0["pixelHash"] != nil ? $0["frame"] as? Int : nil }
        #expect(hashed == [60, 120], "60 フレームごと")
        let last = try #require(record["last"] as? [String: Any])
        #expect(last["frame"] as? Int == 130)
        #expect((last["pixelHash"] as? String)?.count == 64)
        let start = try #require(record["start"] as? [String: Any])
        #expect(start["seed"] as? Int == 0 && start["seconds"] as? Double == 0 && start["paused"] as? Bool == false)
        let params = try #require(start["params"] as? [[String: Any]])
        #expect(params.first?["name"] as? String == "radius" && params.first?["value"] as? Double == 100)
    }

    @Test("作例 BricksAndBall を 3600 フレーム記録する: → を 30 フレーム押す操作が送った回に並び、4 値と画素のハッシュが揃う")
    func bricksAndBallIsRecordedFromTheFirstFrame() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("bricks.json")
        let runtime = try makeRuntime(BricksAndBall(), to: destination)
        for frame in 1...3600 {
            if frame == 100 { runtime.input.enqueue(.keyDown(code: .arrowRight, characters: "", isRepeat: false)) }
            if frame == 130 { runtime.input.enqueue(.keyUp(code: .arrowRight)) }
            try runtime.advance()
        }
        runtime.closePlugins()

        let record = try read(destination)
        #expect(record["complete"] as? Bool == true)
        let steps = try #require(record["steps"] as? [[String: Any]])
        try #require(steps.count == 3600)
        let withInputs = steps.filter { $0["inputs"] != nil }
        try #require(withInputs.map { $0["frame"] as? Int } == [100, 130], "送った回のフレーム番号に並ぶ")
        let down = try #require(withInputs[0]["inputs"] as? [[String: Any]])
        #expect(down.map { $0["type"] as? String } == ["keyDown"] && down[0]["code"] as? Int == 124)
        let up = try #require(withInputs[1]["inputs"] as? [[String: Any]])
        #expect(up.map { $0["type"] as? String } == ["keyUp"])
        for entry in steps {
            let exposed = try #require(entry["expose"] as? [String: Any])
            #expect(Set(exposed.keys) == ["score", "paddleX", "ballY", "balls"], "毎フレームの 4 値")
        }
        func paddle(_ frame: Int) -> Double? {
            ((steps[frame - 1]["expose"] as? [String: Any])?["paddleX"] as? [String: Any])?["value"] as? Double
        }
        let moved = try #require(paddle(129)) - #require(paddle(99))
        #expect(moved == 150, "押している 30 枚で 5 ずつ進む: \(moved)")
        let hashed = steps.compactMap { $0["pixelHash"] != nil ? $0["frame"] as? Int : nil }
        #expect(hashed == Array(stride(from: 60, through: 3600, by: 60)), "60 フレームごと")
        let last = try #require(record["last"] as? [String: Any])
        #expect(last["frame"] as? Int == 3600 && (last["pixelHash"] as? String)?.count == 64)
        #expect(
            last["pixelHash"] as? String == steps[3599]["pixelHash"] as? String, "最後の枚が 60 の倍数なら、同じ絵の同じハッシュ")
        #expect(record["unreproducible"] == nil, "鳴らすだけの合成音は保証の内")
    }

    @Test("つまみの書き込みと時刻を指定した観測が、起きた回のフレーム番号に載る。作者の代入は載らない")
    func knobWritesAndTimedObservationsLandOnTheirFrames() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let facet = directory.appendingPathComponent("observe", isDirectory: true)
        try FileManager.default.createDirectory(at: facet, withIntermediateDirectories: true)
        let sketch = Playground()
        let runtime = try makeRuntime(sketch, to: destination, observer: FrameObserver(directory: facet))
        for frame in 1...20 {
            if frame == 5 {
                // ウィンドウのつまみも区画も `ParamBox.write` を通る。範囲の外は収めた値が載る
                #expect(runtime.paramRegistry.write(.float(400), to: "radius") != nil)
            }
            if frame == 12 {
                try AtomicFile.write(
                    Data(#"{"id":"t1","time":2.5}"#.utf8), to: facet.appendingPathComponent("request.json"))
            }
            if frame == 15 { sketch.radius = 7 }  // 作者の代入
            try runtime.advance()
        }
        runtime.closePlugins()

        let record = try read(destination)
        let steps = try #require(record["steps"] as? [[String: Any]])
        let written = steps.filter { $0["params"] != nil }
        try #require(written.count == 1, "作者の代入(frame 15)は載らない: \(written)")
        #expect(written[0]["frame"] as? Int == 5)
        try #require(written.count == 1)
        let write = try #require((written[0]["params"] as? [[String: Any]])?.first)
        #expect(write["name"] as? String == "radius" && write["value"] as? Double == 300, "収めた後の値")
        let observed = steps.filter { $0["observe"] != nil }
        try #require(observed.count == 1)
        #expect((observed[0]["observe"] as? [String: Any])?["time"] as? Double == 2.5)
        #expect(observed[0]["frame"] as? Int == 12)
    }

    /// 作者の時計の秒を `expose` する検査用のスケッチ。
    final class Timed: Sketch {
        static var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
        func draw() {
            background(0.1)
            expose("time", time)
        }
    }

    private func handover(_ snapshot: ClockHandover.Snapshot) -> ClockHandover {
        ClockHandover(
            read: { .found(snapshot) }, write: { _ in }, isAlive: { _ in true }, warn: { _ in })
    }

    @Test("watch --keep-time で作り直した世代は、開始の秒が 0 でなく、止めたまま作り直した世代は止めているかが真")
    func aKeptClockIsTheStartOfTheRecord() throws {
        // 動いていた前の世代: 8 秒で、実時間 1 秒で 1 秒進む。最初の枚はその少し先から始まる
        let running = ClockHandover.Snapshot(
            seconds: 8, isHeld: false, isStill: false, rate: 1, at: 490, writer: 1, generation: 1)
        let directory = try scratch()
        let movingFile = directory.appendingPathComponent("moving.json")
        let moving = try makeRuntime(Timed(), to: movingFile, handover: handover(running))
        for _ in 0..<3 { try moving.advance() }
        moving.closePlugins()
        let movingRecord = try read(movingFile)
        let movingStart = try #require(movingRecord["start"] as? [String: Any])
        let seconds = try #require(movingStart["seconds"] as? Double)
        #expect(seconds > 8 && movingStart["paused"] as? Bool == false, "0 でない秒から始まった: \(seconds)")
        // 記録の開始の秒は、最初の枚が実際に使った値 (流すときに setup() の前へ当てると、同じ秒から始まる)
        let steps = try #require(movingRecord["steps"] as? [[String: Any]])
        let first = try #require(
            ((steps.first?["expose"] as? [String: Any])?["time"] as? [String: Any])?["value"] as? Double)
        #expect(abs(first - seconds) < 1e-4, "最初の枚の time \(first) と開始の秒 \(seconds)")

        // 止めたまま作り直した世代
        let held = ClockHandover.Snapshot(
            seconds: 8, isHeld: true, isStill: false, rate: 1, at: 490, writer: 1, generation: 1)
        let heldFile = directory.appendingPathComponent("held.json")
        let paused = try makeRuntime(Timed(), to: heldFile, handover: handover(held))
        for _ in 0..<3 { try paused.advance() }
        paused.closePlugins()
        let pausedStart = try #require(try read(heldFile)["start"] as? [String: Any])
        #expect(pausedStart["seconds"] as? Double == 8 && pausedStart["paused"] as? Bool == true)

        // 引き継ぎの無い実行は 0 秒から
        let plainFile = directory.appendingPathComponent("plain.json")
        let plain = try makeRuntime(Timed(), to: plainFile)
        try plain.advance()
        plain.closePlugins()
        let plainStart = try #require(try read(plainFile)["start"] as? [String: Any])
        #expect(plainStart["seconds"] as? Double == 0 && plainStart["paused"] as? Bool == false)
    }

    @Test("開始の状態に、保存から戻した @Param の値が入り、戻す書き込み自体は束に載らない")
    func theStartHoldsTheRestoredParams() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let saved = directory.appendingPathComponent("params.json")
        try Data(#"{"values":[{"name":"radius","type":"float","value":250}]}"#.utf8).write(to: saved)
        let sketch = Playground()
        let store = ParamStore(registry: ParamRegistry(of: sketch), at: saved, warn: { _ in })
        let runtime = try SketchRuntime(
            sketch: sketch, gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), now: { 0 },
            observer: nil, paramStore: store)
        runtime.startRecording(try #require(ReplayRequest(destination: destination.path, generation: false)))
        try runtime.advance()
        runtime.closePlugins()
        let record = try read(destination)
        let start = try #require(record["start"] as? [String: Any])
        let params = try #require(start["params"] as? [[String: Any]])
        #expect(params.map { $0["name"] as? String } == ["radius"], "\(params)")
        #expect(params.first?["value"] as? Double == 250, "保存から戻した値が開始の値")
        let steps = try #require(record["steps"] as? [[String: Any]])
        #expect(steps.allSatisfy { $0["params"] == nil }, "戻す書き込みは束に載らない")
        let exposed = (steps.first?["expose"] as? [String: Any])?["radius"] as? [String: Any]
        #expect(exposed?["value"] as? Double == 250, "最初の枚も戻した値で描く")
    }

    @Test("止めた作品は回ごとに束を配り、同じフレーム番号の束を畳まずに載せる")
    func aStoppedSketchKeepsOneBundlePerAdvance() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let sketch = Stopper()
        let runtime = try makeRuntime(sketch, to: destination)
        try runtime.advance()  // 最初の 1 枚 (setup() が noLoop() を呼んでも描く)
        runtime.input.enqueue(.scrolled(dx: 0, dy: 5))
        try runtime.advance()
        runtime.input.enqueue(.scrolled(dx: 0, dy: 3))
        try runtime.advance()
        runtime.closePlugins()

        let steps = try #require(try read(destination)["steps"] as? [[String: Any]])
        let scrolls = steps.compactMap { ($0["inputs"] as? [[String: Any]])?.first?["dy"] as? Double }
        #expect(scrolls == [5, 3], "束は回ごとに別: \(steps)")
        let frames = steps.filter { $0["inputs"] != nil }.map { $0["frame"] as? Int }
        #expect(frames.count == 2)
        // 最後に描いた枚の scrollY は 3 (8 ではない) — 束を畳むと量が変わる
        let lastDrew = steps.last { $0["drew"] as? Bool == true }
        let scroll = ((lastDrew?["expose"] as? [String: Any])?["scroll"] as? [String: Any])?["value"] as? Double
        #expect(scroll == 3)
    }

    @Test("実時間の時計なら記録を始めず、ファイルは作らず、走り続ける")
    func aWallClockSketchIsNotRecorded() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let runtime = try makeRuntime(Playground(), to: destination, clock: .wallClock)
        #expect(runtime.replay == nil && runtime.recordingStatus == nil)
        for _ in 0..<3 { try runtime.advance() }
        runtime.closePlugins()
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(leftovers.isEmpty, "実時間の時計では、.partial も錠も残さない: \(leftovers)")
    }

    @Test("記録を頼まない実行は、記録の係も入力の聴き手も持たない")
    func withoutARequestNothingIsHooked() throws {
        let runtime = try SketchRuntime(
            sketch: Playground(), gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), persistsParams: false)
        #expect(runtime.replay == nil && runtime.input.enqueueObserver == nil)
        for knob in runtime.paramRegistry.knobs { knob.observeWrites(nil) }  // 聴き手が無くても外せる
        #expect(runtime.recordingStatus == nil)
        try runtime.advance()
    }

    @Test("非有限の入力を enqueue すると、記録に理由つきで書く。極端な有限の値は生の形で 2 件残る")
    func nonFiniteAndExtremeInputs() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let runtime = try makeRuntime(Playground(), to: destination)
        runtime.input.enqueue(.mouseMovedBy(dx: 3e38, dy: 0))
        runtime.input.enqueue(.mouseMovedBy(dx: 3e38, dy: 0))
        try runtime.advance()
        #expect(runtime.input.warnings.hasWarned(.nonFiniteEvent), "和が溢れて 2 件目を捨てる警告は記録時に出る")
        runtime.input.enqueue(.mouseMoved(x: .nan, y: 1))
        try runtime.advance()
        runtime.closePlugins()

        let record = try read(destination)
        let steps = try #require(record["steps"] as? [[String: Any]])
        try #require(steps.count >= 1)
        let first = try #require(steps[0]["inputs"] as? [[String: Any]])
        #expect(first.count == 2, "2 件とも生の形で残る")
        #expect(first.allSatisfy { abs(($0["dx"] as? Double ?? 0) - 3e38) < 1e31 })
        #expect(record["unreproducible"] != nil, "NaN は理由つき")
        let notes = try #require(record["unreproducible"] as? [[String: Any]])
        #expect(notes.map { $0["reason"] as? String } == [ReplayRecorder.Reason.nonFiniteInput])
        #expect(notes.first?["step"] as? Int == 1, "NaN を入れた回")
    }

    @Test("途中で落ちた回は完成の印が無い形で残る")
    func aRunThatEndsWithoutClosingIsNotComplete() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        var runtime: SketchRuntime? = try makeRuntime(Playground(), to: destination)
        for _ in 0..<70 { try runtime?.advance() }
        runtime = nil  // 終わりの経路 (closePlugins) を通らずに手放す
        #expect(!FileManager.default.fileExists(atPath: destination.path), "完成として読まれるものが無い")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { ReplayClaim.isPartial($0, of: "take.json") }
        let partial = try String(
            contentsOfFile: directory.appendingPathComponent(try #require(leftovers.first)).path,
            encoding: .utf8)
        #expect(!partial.contains("\"complete\""))
    }

    // MARK: - 反証 1 回目

    /// 外から値が届く入り口 (`report` を名乗る)。
    final class Doorbell: Inlet {
        let input = ExternalInput<Float>(name: "Doorbell", state: .running)
        func supply() {}
        var report: SourceReport? { input.report }
    }

    /// 入り口を登録する束。
    struct InletPlugin: Plugin {
        let inlets: [any Inlet]
        func register(into registry: PluginRegistry) {
            for inlet in inlets { registry.add(inlet: inlet) }
        }
    }

    /// 束を持つ検査用のスケッチ。
    final class Wired: Sketch {
        var bundle: [any Inlet] = []
        static var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
        var plugins: [any Plugin] { [InletPlugin(inlets: bundle)] }
        init() {}
        convenience init(_ inlets: [any Inlet]) {
            self.init()
            bundle = inlets
        }
        func draw() { background(0.1) }
    }

    private func reasons(of record: [String: Any]) -> [String] {
        (record["unreproducible"] as? [[String: Any]])?.compactMap { $0["reason"] as? String } ?? []
    }

    private func run(_ runtime: SketchRuntime, frames: Int = 3, at destination: URL) throws -> [String: Any] {
        for _ in 0..<frames { try runtime.advance() }
        runtime.closePlugins()
        return try read(destination)
    }

    @Test("外から値が届く入り口を足すと、記録の保証の外と名乗る。束で登録しても実行中に足しても同じで、足さない作品には付かない")
    func outsideInputsAreNamedInTheRecord() throws {
        let directory = try scratch()
        // 束で登録する (registerPlugins)
        let registered = directory.appendingPathComponent("registered.json")
        let wired = try makeRuntime(Wired([Doorbell()]), to: registered)
        let first = try run(wired, at: registered)
        #expect(
            reasons(of: first) == [ReplayRecorder.Reason.outsideInput("Doorbell")], "\(reasons(of: first))")
        #expect((first["unreproducible"] as? [[String: Any]])?.first?["step"] as? Int == 0)

        // 実行中に足す (attachNow)。同じ種類を 2 つ足しても 1 度
        let attached = directory.appendingPathComponent("attached.json")
        let runtime = try makeRuntime(Playground(), to: attached)
        try runtime.advance()
        runtime.attach(Doorbell())
        runtime.attach(Doorbell())
        let second = try run(runtime, at: attached)
        #expect(reasons(of: second) == [ReplayRecorder.Reason.outsideInput("Doorbell")], "\(reasons(of: second))")
        #expect((second["unreproducible"] as? [[String: Any]])?.first?["step"] as? Int == 1, "足した回に名乗る")

        // 足さない作品には付かない
        let plain = directory.appendingPathComponent("plain.json")
        let third = try run(try makeRuntime(Playground(), to: plain), at: plain)
        #expect(third["unreproducible"] == nil)
    }

    @Test("作例 BricksAndBall (音は beep で鳴らすだけ) をウィンドウで録っても、音を記録の保証の外と名乗らない (#3575)")
    func bricksAndBallInAWindowNamesNoSound() throws {
        // 音の束 (合成の入り口) は `setup()` の `createTriOsc()` で足される。足しただけでは名乗らない
        let windowed = try scratch().appendingPathComponent("windowed.json")
        let record = try run(try makeRuntime(BricksAndBall(), to: windowed, onScreen: true), at: windowed)
        #expect(record["window"] as? Bool == true)
        #expect(record["unreproducible"] == nil, "\(reasons(of: record))")
    }

    @Test("記録している実行は、拡大した字の焼きを次のフレームへ送らない。記録を頼まないウィンドウは送ったまま")
    func aRecordedRunDoesNotDeferGlyphBakes() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let runtime = try SketchRuntime(
            sketch: Playground(), gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), now: { 0 },
            onScreen: true, persistsParams: false)
        runtime.defersEnlargedGlyphBakes = true  // ウィンドウの経路が立てる
        runtime.startRecording(try #require(ReplayRequest(destination: destination.path, generation: false)))
        #expect(!runtime.defersEnlargedGlyphBakes, "記録を始めたら切る")
        runtime.closePlugins()

        let plain = try SketchRuntime(
            sketch: Playground(), gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), now: { 0 },
            onScreen: true, persistsParams: false)
        plain.defersEnlargedGlyphBakes = true
        #expect(plain.defersEnlargedGlyphBakes, "記録を頼まない実行は変わらない")
    }

    @Test("ドロップ・選んだファイルは届いた回に、URL から読んだ本文はその回に、記録の保証の外と名乗る")
    func fileContentsAreNotInTheRecord() throws {
        final class Fetcher: Sketch {
            var url = ""
            static var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
            init() {}
            convenience init(_ url: String) {
                self.init()
                self.url = url
            }
            func draw() {
                background(0.1)
                if frameCount == 3 { _ = try? loadStrings(url) }
            }
        }
        let directory = try scratch()
        let dropped = directory.appendingPathComponent("dropped.json")
        let runtime = try makeRuntime(Playground(), to: dropped)
        try runtime.advance()
        runtime.input.enqueue(.fileDropped(paths: ["/tmp/a.png"], x: 1, y: 1))
        let first = try run(runtime, at: dropped)
        #expect(reasons(of: first) == [ReplayRecorder.Reason.fileByPath], "\(reasons(of: first))")
        #expect((first["unreproducible"] as? [[String: Any]])?.first?["step"] as? Int == 1)

        let fetched = directory.appendingPathComponent("fetched.json")
        let url = CannedResponses.serve("a\nb\n")
        let web = try makeRuntime(Fetcher(url), to: fetched)
        let second = try run(web, frames: 5, at: fetched)
        #expect(reasons(of: second) == [ReplayRecorder.Reason.webFile], "\(reasons(of: second))")
        #expect((second["unreproducible"] as? [[String: Any]])?.first?["step"] as? Int == 2, "3 枚目の draw の中")

        // 読み込みを呼ばない作品には付かない
        let local = directory.appendingPathComponent("local.json")
        let third = try run(try makeRuntime(Playground(), to: local), at: local)
        #expect(third["unreproducible"] == nil)
    }

    @Test("URL から読んだ画像も、その回に記録の保証の外と名乗る (#3715)", arguments: [false, true])
    func aWebImageIsNotInTheRecord(withKind: Bool) throws {
        final class ImageFetcher: Sketch {
            var url = ""
            var withKind = false
            static var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
            init() {}
            convenience init(_ url: String, withKind: Bool) {
                self.init()
                self.url = url
                self.withKind = withKind
            }
            func draw() {
                background(0.1)
                guard frameCount == 3 else { return }
                _ = withKind ? try? loadImage(url, extension: "png") : try? loadImage(url)
            }
        }
        let directory = try scratch()
        let fetched = directory.appendingPathComponent("fetched.json")
        let url = CannedResponses.serve("not an image")
        let record = try run(try makeRuntime(ImageFetcher(url, withKind: withKind), to: fetched), frames: 5, at: fetched)
        #expect(reasons(of: record) == [ReplayRecorder.Reason.webFile], "\(reasons(of: record))")
        #expect((record["unreproducible"] as? [[String: Any]])?.first?["step"] as? Int == 2, "3 枚目の draw の中")
    }

    @Test("描くのに失敗した枚は drew が偽で画素のハッシュを取らず、理由を名乗り、最後の絵も書かない")
    func aFailedDrawIsNotHashed() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let runtime = try makeRuntime(Playground(), to: destination)
        for _ in 0..<59 { try runtime.advance() }
        runtime.canvas.failureForTesting = .encoderUnavailable
        #expect(throws: RenderFailure.self) { try runtime.advance() }  // 60 枚目 (ハッシュの間隔の倍数)
        runtime.closePlugins()

        let record = try read(destination)
        let steps = try #require(record["steps"] as? [[String: Any]])
        let failed = try #require(steps.last)
        #expect(failed["frame"] as? Int == 60 && failed["drew"] as? Bool == false)
        #expect(failed["pixelHash"] == nil, "失敗した枚の画素をハッシュにしない")
        #expect(record["last"] == nil, "最後の枚が描けていなければ、最後の絵は無い")
        #expect(reasons(of: record) == [ReplayRecorder.Reason.drawFailed], "\(reasons(of: record))")
        #expect(record["complete"] as? Bool == true)
    }

    /// `setup()` が投げるスケッチ。
    final class BadSetup: Sketch {
        struct Failure: Error {}
        static var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
        func setup() throws { throw Failure() }
        func draw() { background(0.1) }
    }

    @Test("setup() が投げて終わった実行は完成と呼ばない: 行き先は作られず、.partial が残る")
    func aRunWhoseSetupThrewIsNotComplete() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let runtime = try makeRuntime(BadSetup(), to: destination)
        #expect(throws: RenderFailure.self) { try runtime.advance() }
        runtime.closePlugins()
        #expect(!FileManager.default.fileExists(atPath: destination.path), "完成として読まれるものが無い")
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let partials = names.filter { ReplayClaim.isPartial($0, of: "take.json") }
        #expect(partials.count == 1 && names.count == 1, "\(names)")
        let partial = try #require(partials.first, "setup() が投げた回の .partial が無い")
        let text = try String(contentsOf: directory.appendingPathComponent(partial), encoding: .utf8)
        #expect(!text.contains("\"complete\""))
        #expect(runtime.recordingStatus == nil)
    }

    @Test("実時間の時計では記録を始めないが、前の回の完成品は消す。同じ行き先の 2 つ目の実行は始めず、1 つ目を壊さない")
    func thePreviousRecordIsClearedAndAnotherRunCannotShare() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        // 実時間の時計: 前の回の完成品は残らない (道具は「No record was written」と言う)
        try Data("{\"schemaVersion\":1,\"complete\":true}".utf8).write(to: destination)
        let wall = try makeRuntime(Playground(), to: destination, clock: .wallClock)
        #expect(wall.replay == nil)
        #expect(!FileManager.default.fileExists(atPath: destination.path), "前の回の完成品を残さない")
        for _ in 0..<2 { try wall.advance() }
        wall.closePlugins()

        // 同じ行き先の 2 つ目の実行: 始めず、先の実行は完成する
        let first = try makeRuntime(Playground(), to: destination)
        let second = try SketchRuntime(
            sketch: Playground(), gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), persistsParams: false)
        #expect(!second.startRecording(try #require(ReplayRequest(destination: destination.path, generation: false))))
        #expect(second.replay == nil)
        try second.advance()
        second.closePlugins()
        for _ in 0..<3 { try first.advance() }
        first.closePlugins()
        let record = try read(destination)
        #expect(record["complete"] as? Bool == true && (record["steps"] as? [[String: Any]])?.count == 3)
    }

    @Test("watch の世代の行き先に記録でないファイルが在れば、記録を始めずに走り続け、ファイルを残す (#3999)")
    func aGenerationRunKeepsAForeignFileAndRunsOn() throws {
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take-3.json")
        try Data("{\"keep\":true}".utf8).write(to: destination)
        let runtime = try SketchRuntime(
            sketch: Playground(), gpu: RenderDevice(), clock: .frameIndex(frameRate: 60), persistsParams: false)
        let request = try #require(ReplayRequest(destination: destination.path, generation: true))
        #expect(!runtime.startRecording(request))
        #expect(runtime.replay == nil)
        for _ in 0..<2 { try runtime.advance() }
        runtime.closePlugins()
        #expect((try? Data(contentsOf: destination)) == Data("{\"keep\":true}".utf8))
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names == ["take-3.json"], "書き途中も錠も残さない: \(names)")
    }

    @Test("非有限の @Param の既定値でも、完成品はスキーマの形で書ける (関所が零へ畳んだ値が開始の値になる)")
    func aNonFiniteParamDefaultStillMakesAValidRecord() throws {
        final class Wild: Sketch {
            @Param var gain: Double = .nan
            static var settings: SketchSettings { SketchSettings(width: 16, height: 16, frameRate: 60) }
            func draw() { background(0.1) }
        }
        let directory = try scratch()
        let destination = directory.appendingPathComponent("take.json")
        let record = try run(try makeRuntime(Wild(), to: destination), at: destination)
        #expect(record["complete"] as? Bool == true)
        let params = try #require((record["start"] as? [String: Any])?["params"] as? [[String: Any]])
        // @Param の関所が、生まれのときの非有限を型の零へ畳む (ADR-0030 決定 3)。畳んだ後の値が開始の値
        #expect(params.first?["name"] as? String == "gain" && params.first?["value"] as? Double == 0)
        let text = try String(contentsOf: destination, encoding: .utf8)
        #expect(!text.contains("null"))
    }
}
