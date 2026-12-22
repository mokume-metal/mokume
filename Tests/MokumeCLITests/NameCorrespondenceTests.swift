// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeTestSupport
import Testing
import mokume

@testable import MokumeCLI

/// 名前の対応が、型の話になっているか。
///
/// コマンドの綴りは dispatch と案内文に、道具の名前は一覧の定義と `call` の `switch` に、
/// それぞれ**別々の文字列リテラル**で並んでいた ([#854]・親は [#814])。対応を保つ機械が
/// 居なかったので、`version` は dispatch にあって案内文には無い、という状態が誰にも
/// 気付かれずに続いていた。
///
/// 列挙に寄せたいまは、口や道具を足すと網羅 `switch` がコンパイラに問われる。**ここが
/// 見るのは、その列挙から出た 2 つの面 (案内文・一覧) が列挙と食い違わないこと**である
/// — コンパイラは「書いたか」までしか見ず、「案内に並べたか」までは見ない。
///
/// [#854]: https://github.com/mokume-metal/mokume/issues/854
/// [#814]: https://github.com/mokume-metal/mokume/issues/814
@Suite("名前の対応")
struct NameCorrespondenceTests {
    // ------------------------------------------------------------ 打てる口

    /// **列挙が綴りの正典。** 名前も慣習の綴りも、そこから dispatch へ解ける。
    @Test("列挙にある綴りは、すべて口として解ける")
    func everySpellingResolvesToAVerb() {
        for verb in Command.Verb.allCases {
            #expect(Command.Verb.named(verb.rawValue) == verb, "\(verb.rawValue) が解けない")
            for alias in verb.aliases {
                #expect(Command.Verb.named(alias) == verb, "\(alias) が解けない")
            }
        }
        #expect(Command.Verb.named("なにか") == nil)
    }

    /// 慣習の綴りは help と version の 2 つだけが持つ。
    @Test("慣習の綴りは、help と version だけが受ける")
    func onlyHelpAndVersionCarryAliases() {
        #expect(Command.Verb.named("--help") == .help)
        #expect(Command.Verb.named("-h") == .help)
        #expect(Command.Verb.named("--version") == .version)
        #expect(Command.Verb.named("-v") == .version)
        let withAliases = Command.Verb.allCases.filter { !$0.aliases.isEmpty }
        #expect(withAliases == [.help, .version])
    }

    /// **案内に並べないなら、並べないと書くことになる。** 口を足した人が案内を書き忘れ
    /// たら、ここが赤くなる。
    @Test("案内に並べる口は、すべて案内文に現れる")
    func everyListedVerbAppearsInTheUsage() {
        let usage = Command.usage("mokume")
        for verb in Command.Verb.allCases {
            guard let entry = verb.usageEntry else { continue }
            #expect(usage.contains(entry.signature), "案内に \(verb.rawValue) の行が無い")
            for line in entry.description.split(separator: "\n") {
                #expect(usage.contains(String(line)), "案内に \(verb.rawValue) の説明が無い")
            }
        }
    }

    /// `version` を並べないのは意図である (#634 の完了条件 3) — 古い版を持つ人はこの綴りを
    /// 知らないので、到達できる口は help のほうであり、案内は末尾で道具の版を既に名乗る。
    /// **並べないのはここ 1 つだけ**で、増えたらそれは意図ではなく書き忘れである。
    @Test("案内に並べないのは version だけ")
    func onlyVersionStaysOutOfTheUsage() {
        let unlisted = Command.Verb.allCases.filter { $0.usageEntry == nil }
        #expect(unlisted == [.version])
        #expect(!Command.usage("mokume").contains("  version"))
    }

    /// 案内文の形。**印字された行がそのまま打てる**ように、口の行は 2 字下げで始まる。
    @Test("案内文は、名前・口の並び・道具の版の 3 段でできている")
    func theUsageKeepsItsShape() {
        let usage = Command.usage("mokume")
        let lines = usage.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.first == "Usage: mokume <command>")
        #expect(lines.dropFirst().first == "")
        #expect(lines.last == "Tool: \(ToolVersion.describe())")
        // 口の行は 2 字下げ、説明は 6 字下げ (畳む前と同じ)
        #expect(usage.contains(
                "\n  new <name> [--from <example>] [--path <directory>] [--local <library path>]\n"))
        #expect(
            usage.contains(
                "\n      -c takes debug or release (defaults to release; -c debug builds faster).\n"))
    }

    // ------------------------------------------------------------ 差し出す道具

    /// **一覧は列挙から出す。** かつては定義と `call` の `switch` が別々のリテラルだった。
    @Test("一覧に並ぶ名前は、列挙と同じ並びで同じ数")
    func theListingComesFromTheEnumeration() {
        let listed = Tools.definitions.compactMap { $0["name"] as? String }
        #expect(listed == Tools.ToolName.allCases.map(\.rawValue))
        #expect(listed == ["observe", "build_status", "input", "reference"])
    }

    /// **MCP サーバは面より狭くも広くもならない。**
    ///
    /// 範囲の端の数値は面の仕様 (`Schemas/observe-request.schema.json`)・型の定数
    /// (`ObservationRequest`)・MCP サーバの `inputSchema`・MCP サーバの散文の 4 箇所に現れていて、
    /// **対応を見る機械が居なかった**。MCP サーバが型の定数から出すようにしたので、残る
    /// 突き合わせは仕様との一致だけである — そこがずれると、MCP サーバが通した要求を
    /// スケッチが切り詰めることになり、頼んだ側は MCP サーバの説明からその理由を知れない。
    @Test("MCP サーバが名乗る上限は、面の仕様と一致する")
    func theWindowAnnouncesTheSameLimitsAsTheSchema() throws {
        let declared = try Self.declaredObserveProperties()
        let announced = try #require(
            Tools.ToolName.observe.inputSchema["properties"] as? [String: Any])
        for name in ["scale", "count", "every", "time"] {
            let fromSchema = try #require(declared[name] as? [String: Any], "\(name)")
            let fromWindow = try #require(announced[name] as? [String: Any], "\(name)")
            // **型も突き合わせる。** 面の仕様が型を広げても、MCP サーバの `inputSchema` との差が見えなくなる
            // のを防ぐ。`null` の差だけは許し、`null` 以外の型の差は赤にする。
            //
            // `observe` の引数は MCP サーバが自分で読み、`null` は落として区画の要求に載せない (#2393)。
            // `null` は面の仕様の値としては届かないので、`inputSchema` は値のある形だけを名乗る。
            // `input` の出来事は中を読まずに区画へ渡し、面の仕様がそのまま相手の約束になるうえ、
            // クライアントが 1 件の `null` で断ると残りの出来事も失われるので、`null` まで揃える
            // (``theInputEventFieldsMatchTheSchema()``)
            let schemaTypes = Self.types(fromSchema["type"])
            #expect(
                schemaTypes.subtracting(["null"]) == Self.types(fromWindow["type"]).subtracting(["null"]),
                "\(name) の type が食い違う: 面 \(schemaTypes.sorted()) と MCP サーバ \(Self.types(fromWindow["type"]).sorted())")
            guard name != "time" else { continue }
            for bound in ["minimum", "maximum", "exclusiveMinimum"] {
                #expect(
                    "\(fromWindow[bound] ?? "—")" == "\(fromSchema[bound] ?? "—")",
                    "\(name) の \(bound) が食い違う")
            }
        }
    }

    /// **数値は型の定数から出る。** MCP サーバの散文に手で書くと、範囲の端を動かした日に
    /// 説明だけが古い数を言い続ける。下限も同じ (#1699)。
    @Test("MCP サーバの説明に出る範囲の両端も、型の定数から出ている")
    func theProseCarriesTheSameNumbers() throws {
        let announced = try #require(
            Tools.ToolName.observe.inputSchema["properties"] as? [String: Any])
        let count = try #require(
            (announced["count"] as? [String: Any])?["description"] as? String)
        let every = try #require(
            (announced["every"] as? [String: Any])?["description"] as? String)
        #expect(
            count.contains("\(ObservationRequest.minimumCount)…\(ObservationRequest.maximumCount)"))
        #expect(
            every.contains("\(ObservationRequest.minimumEvery)…\(ObservationRequest.maximumEvery)"))
    }

    /// **「枚数で並べれば速さが揃う」と読ませない。** 観測を受けるスケッチ
    /// (`mokume run` / `watch`) は実時計で走るので、撮れた枚の時刻の間隔は揃わない
    /// — 説明が応答の `time` を指していないと、読み手は枚数のまま並べて**黙って速さの
    /// 狂った動きを作る** ([#1285])。
    ///
    /// 同じ前提は面の仕様・MCP サーバの散文・型の doc の 3 箇所に写されていて、**揃って
    /// 古びていた**。ここが見るのは前の 2 つで、どちらも並べ直す先を名指しすること
    /// である (型の doc はコンパイラも機械も読まないので、書く人とレビューが担う)。
    ///
    /// **並べ直さずに済む行き先も名指す** ([#1282])。時刻の揃った動きが要るなら、観測で
    /// 撮って並べ直すより、固定の fps で書き出す口 (`render`) のほうが歪まない — 作品の証跡を
    /// 観測から並べ直して半コマずれたのが、その口を足した理由である。
    ///
    /// [#1282]: https://github.com/mokume-metal/mokume/issues/1282
    /// [#1285]: https://github.com/mokume-metal/mokume/issues/1285
    @Test("間隔の説明は、並べ直しに応答の time を指し、揃った動きには render を指す")
    func theIntervalProsePointsAtTheReplyTime() throws {
        let surfaces: [(String, [String: Any])] = [
            ("面の仕様", try Self.declaredObserveProperties()),
            (
                "MCP サーバの散文",
                try #require(Tools.ToolName.observe.inputSchema["properties"] as? [String: Any])
            ),
        ]
        for (surface, properties) in surfaces {
            let every = try #require(
                (properties["every"] as? [String: Any])?["description"] as? String, "\(surface)")
            #expect(every.contains("`time`"), "\(surface) が並べ直す先を名指ししていない")
            #expect(
                every.contains("`mokume \(Command.Verb.render.rawValue)`"),
                "\(surface) が時刻の揃った動きの行き先を名指ししていない")
            // 実時計で走る以上、走らせるたびに同じ列が返るとは言えない
            #expect(
                !every.contains("the same series"), "\(surface) が列の再現を名乗っている")
        }
    }

    /// **`input` の出来事の欄は、名前も型も面の仕様と揃う。** 欄は `inputSchema` と
    /// `Schemas/input-request.schema.json` の 2 か所にあり、片方だけに足す・型を変えると、繋いだ側は
    /// 読まれない欄を送るか、送れる欄を知らないままになる。省略できる欄の `null` も型に含めて比べる。
    @Test("input の出来事の欄は、名前も型も面の仕様と一致する")
    func theInputEventFieldsMatchTheSchema() throws {
        let declared = try #require(
            try Self.eventItems(in: Self.declaredProperties("input-request"))["properties"]
                as? [String: [String: Any]])
        let announced = try #require(
            try Self.eventItems(in: Self.announcedInputProperties())["properties"]
                as? [String: [String: Any]])
        #expect(announced.keys.sorted() == declared.keys.sorted())
        for (name, field) in announced {
            let fromSchema = try #require(declared[name], "\(name)")
            #expect(Self.types(field["type"]) == Self.types(fromSchema["type"]), "\(name) の type が食い違う")
            // どの種類にも使わない欄があり、その `null` は省いたのと同じに読まれる。どの出来事にも要るのは
            // `type` だけ
            #expect(Self.types(field["type"]).contains("null") == (name != "type"), "\(name) の null")
            #expect(
                Self.types((field["items"] as? [String: Any])?["type"])
                    == Self.types((fromSchema["items"] as? [String: Any])?["type"]),
                "\(name) の要素の type が食い違う")
            #expect((field["description"] as? String)?.isEmpty == false, "\(name) に説明が無い")
        }
    }

    /// **型のほかの制約は宣言しない。** 読めない出来事は区画の読み手がその 1 件だけを `ignored` に
    /// 数えて残りを通す (#1132)。`required` などを宣言すると、スキーマで検めるクライアントが
    /// 残りの出来事ごと呼び出しを断りうる。
    @Test("input の出来事は、型と説明のほかの制約を宣言しない")
    func theInputEventsDeclareNothingBeyondTypes() throws {
        let items = try Self.eventItems(in: Self.announcedInputProperties())
        #expect(items.keys.sorted() == ["properties", "type"])
        #expect(items["type"] as? String == "object")
        for (name, field) in try #require(items["properties"] as? [String: [String: Any]]) {
            #expect(
                Set(field.keys).isSubset(of: ["type", "description", "items"]),
                "\(name) が \(field.keys.sorted()) を宣言している")
            if let elements = field["items"] as? [String: Any] {
                #expect(elements.keys.sorted() == ["type"], "\(name) の要素")
            }
        }
    }

    /// 道具の説明を長さで切るクライアントがある (Claude Code は 4,096 文字、v2.1.296 より前は 2,048 文字)。
    /// 切られた先はモデルに届かないので、短いほうに収める。
    @Test("input の説明文は 2,048 文字以内")
    func theInputDescriptionStaysShort() {
        let length = Tools.ToolName.input.description.utf16.count
        #expect(length <= 2048, "\(length) 文字ある")
    }

    /// **要る欄は `inputSchema` に制約として宣言しないので、説明文の一覧だけが伝える。** 種類と、種類ごとに
    /// 要る欄を、一覧の文だけを切り出して面の仕様と比べる — 種類の名前は説明文のほかの文にも
    /// 現れるので、全体を見ると一覧から落ちても気付けない。
    @Test("input の説明が並べる出来事の種類と要る欄は、面の仕様と一致する")
    func theInputListsMatchTheSchema() throws {
        let items = try Self.eventItems(in: Self.declaredProperties("input-request"))
        let fields = try #require(items["properties"] as? [String: [String: Any]])
        let kinds = try #require(fields["type"]?["examples"] as? [String])
        // 面の仕様: 種類ごとの条件 (`allOf`) が課す `required` を足し合わせる
        var required = Dictionary(uniqueKeysWithValues: kinds.map { ($0, Set<String>()) })
        for branch in try #require(items["allOf"] as? [[String: Any]]) {
            let condition = (branch["if"] as? [String: Any])?["properties"] as? [String: [String: Any]]
            let names = try #require((branch["then"] as? [String: Any])?["required"] as? [String])
            for kind in try #require(condition?["type"]?["enum"] as? [String]) {
                required[kind, default: []].formUnion(names)
            }
        }

        // 説明文: 「A, B and C need x and y; …」の並び。括弧の中は補足なので読まない
        let list = try #require(
            Tools.ToolName.input.description
                .firstMatch(of: /The types, and the fields each one needs: (.+?)\./)?.1
        ).replacing(/\([^)]*\)/, with: "")
        var listed: [String: Set<String>] = [:]
        for clause in list.split(separator: ";") {
            let parts = clause.split(separator: /\bneeds?\b/)
            try #require(parts.count == 2, "読めない並び: \(clause)")
            let needs = Set(parts[1].split { !$0.isLetter }.map(String.init)).intersection(fields.keys)
            for word in parts[0].split(whereSeparator: { !$0.isLetter }) where word != "and" {
                #expect(listed.updateValue(needs, forKey: String(word)) == nil, "\(word) が 2 度並ぶ")
            }
        }
        #expect(listed == required)

        // `type` の欄の説明にある、もう 1 つの並び
        let announced = try #require(
            try Self.eventItems(in: Self.announcedInputProperties())["properties"]
                as? [String: [String: Any]])
        let typeList = try #require(
            (announced["type"]?["description"] as? String)?.firstMatch(of: /: (.+)\.$/)?.1)
        #expect(typeList.split(separator: " / ").map(String.init).sorted() == kinds.sorted())
    }

    /// 型の綴り (`"integer"` でも `["integer", "null"]` でも) を集合にする。
    private static func types(_ type: Any?) -> Set<String> {
        if let single = type as? String { return [single] }
        return Set(type as? [String] ?? [])
    }

    /// `events` の要素の形。
    private static func eventItems(in properties: [String: Any]) throws -> [String: Any] {
        let events = try #require(properties["events"] as? [String: Any])
        return try #require(events["items"] as? [String: Any])
    }

    /// MCP サーバが名乗る `input` の引数。
    private static func announcedInputProperties() throws -> [String: Any] {
        try #require(Tools.ToolName.input.inputSchema["properties"] as? [String: Any])
    }

    /// 面の仕様が名乗る `observe` の引数。
    private static func declaredObserveProperties() throws -> [String: Any] {
        try declaredProperties("observe-request")
    }

    /// 面の仕様 (`Schemas/<名前>.schema.json`) の最上位の欄。**在処を 1 箇所に保つ** — 読む検査が増える
    /// たびにパスを写すと、動かした日に片方だけ古いファイルを読む。
    private static func declaredProperties(_ name: String) throws -> [String: Any] {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Schemas/\(name).schema.json")
        let document = try #require(
            try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return try #require(document["properties"] as? [String: Any])
    }

    /// 名前だけでなく、一覧が差し出す 3 つの欄が全部埋まっていること。
    @Test("一覧の各項目は、説明と引数の形を持つ")
    func everyDefinitionCarriesItsDescriptionAndSchema() {
        for definition in Tools.definitions {
            let name = definition["name"] as? String
            #expect(name != nil)
            #expect((definition["description"] as? String)?.isEmpty == false, "\(name ?? "?")")
            let schema = definition["inputSchema"] as? [String: Any]
            #expect(schema?["type"] as? String == "object", "\(name ?? "?")")
        }
    }

    /// **一覧に載っているものには、全部応える。** `tools/list` が名乗った名前を、そのまま
    /// `tools/call` へ渡す — 名前を引く受け手 (`MCPServer`) まで通して、一覧の綴りと引ける綴りの
    /// ずれを見る。
    @Test("一覧に載る道具は、すべて呼べる")
    func everyListedToolAnswers() throws {
        let place = try TestScratch.directory("tools")
        defer { try? FileManager.default.removeItem(at: place) }

        let server = MCPServer(
            tools: Tools(facets: Facets(directory: place, waitLimit: 0.2), makeID: { "fixed" }),
            readLine: { nil }, write: { _ in })
        func answer(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
            let request: [String: Any] = [
                "jsonrpc": "2.0", "id": 1, "method": method, "params": params,
            ]
            let line = String(
                decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
            guard case .call(let call) = JSONRPC.parse(line) else {
                Issue.record("呼び出しとして読めない: \(line)")
                return [:]
            }
            let reply = try #require(server.respond(to: call))
            return try #require(
                try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
        }
        // 在らない道具への答えの形を、先に見る。**その形が実際に出ること**を見てから、一覧の道具が
        // その形で答えないことを見る (答え方が変わったまま古びると、否定が何も見ない)
        let unknown = try answer("tools/call", ["name": "なにか"])
        try #require(
            (unknown["error"] as? [String: Any])?["code"] as? Int == -32602,
            "在らない道具への答え方が変わった: \(unknown)")
        try #require(unknown["result"] == nil)

        let listing = try #require(try answer("tools/list", [:])["result"] as? [String: Any])
        let listed = try #require(listing["tools"] as? [[String: Any]])
            .compactMap { $0["name"] as? String }
        try #require(listed.count == Tools.ToolName.allCases.count)
        for name in listed {
            let reply = try answer("tools/call", ["name": name])
            // 走っていないので道具は失敗して構わない。**在らない道具だとは答えず、道具の結果を返すこと**を見る
            #expect(reply["error"] == nil, "\(name) に応えていない: \(reply)")
            let result = try #require(reply["result"] as? [String: Any], "\(name)")
            let content = try #require(result["content"] as? [[String: Any]], "\(name)")
            #expect((content.first?["text"] as? String)?.isEmpty == false, "\(name) が何も言わない")
        }
    }
}
