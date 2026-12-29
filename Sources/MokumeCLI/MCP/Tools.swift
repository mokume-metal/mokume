// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import mokume

/// MCP サーバが差し出す道具立て。
///
/// **面を増やすのではなく、既にある区画の往復を包むだけ。** ここに無い能力は
/// 区画を直に読み書きすれば同じように使えるし、逆にここが増えても面は増えない。
struct Tools {
    /// 公開 API の一覧を指す名前。面の仕様と同じ入口 (`reference`) に並べる。
    static let apiDocument = "api"
    /// 起動の瞬間に決まるものの一覧を指す名前。
    ///
    /// **道具を増やさず、既にある入口の責務を広げる** (ADR-0008 決定 5)。応えないときの
    /// 案内はここを名指すので、一覧へ辿り着く経路が MCP サーバの中で閉じる (#380)。
    static let startupDocument = "startup"

    /// スケッチとやりとりする区画。基準は `MOKUME_WORK_DIR` が決める (#331)。
    let facets: Facets
    /// スケッチのパッケージの場所。**区画とは別の軸**で、SwiftPM に尋ねるときはこちらを
    /// 使う — `Package.swift` も `.build/` も、区画が動いてもここに留まる。
    let packageDirectory: URL
    /// 公開 API の一覧の在処。
    var apiList: APIListLocator
    /// 識別子の作り手。検査から固定できるようにする。
    var makeID: () -> String = { UUID().uuidString.prefix(8).lowercased() }
    /// 取り消して区画に置いたままにした要求 (``AbandonedRequests``)。道具を走らせる手だけが触る。
    let abandoned = AbandonedRequests()
    /// 呼び手へ渡す観測の絵の写し (``ObservationCopies``)。MCP サーバ 1 つにつき 1 つの置き場。
    var copies = ObservationCopies()

    /// 既定では 2 つの軸は重なる (区画の基準がパッケージの場所と同じ)。
    init(
        facets: Facets, packageDirectory: URL? = nil, apiList: APIListLocator? = nil,
        makeID: @escaping () -> String = { UUID().uuidString.prefix(8).lowercased() }
    ) {
        let package = packageDirectory ?? facets.directory
        // **MCP サーバを立てた場所の事実は、組む時点で決める** (#2487)。立てる口 (`MCPCommand.run`) は
        // 自分で渡す。渡されなければパッケージの場所を見て埋める — 検査が組む MCP サーバも、
        // 本物と同じく場所の事実を持つ
        var facets = facets
        if facets.place == nil { facets.place = .at(package) }
        self.facets = facets
        self.packageDirectory = package
        self.apiList = apiList ?? APIListLocator(directory: package)
        self.makeID = makeID
    }

    /// 差し出す道具。
    ///
    /// **綴りの正典はここ 1 つ。** かつては道具の名前が一覧の定義と ``call(_:arguments:)``
    /// の `switch` に別々の文字列リテラルで並んでいて、対応を保つ機械が居なかった
    /// ([#814](https://github.com/mokume-metal/mokume/issues/814))。いまは道具を足すと
    /// 定義と呼び出しの両方が**コンパイラに問われる**。
    enum ToolName: String, CaseIterable {
        case observe
        case buildStatus = "build_status"
        case input
        case reference

        /// 名前と説明と引数の形。一覧 (`tools/list`) はこれを並べたものである。
        var definition: [String: Any] {
            ["name": rawValue, "description": description, "inputSchema": inputSchema]
        }

        var description: String {
            switch self {
            case .observe:
                "Take a shot of the running sketch. Returns where the image is, along with a breakdown (frame number, time, size, a summary of the image, how hard it is working, the values the sketch exposed, and the source stamp). One shot of the current frame by default. Set count to 2 or more to take shots in succession without stopping the frames, and a catalogue in the order taken comes back — one frame cannot tell you whether motion is right, so use this for anything that moves. Cancelling a call ends only the wait: a series already placed is taken to the end, and the next call waits behind it. A stopped sketch still returns the last frame it drew. With time, redraw exactly one frame at those seconds (deltaTime=0). This changes the shown picture and retains draw side effects; it is not a rewind. noLoop stays stopped. External pause and recording refuse it. A null for an optional field (time / scale / count / every) reads the same as leaving it out; a name this tool does not list is refused, and so is a value of the wrong type."
            case .buildStatus:
                "Return the result of the most recent build (whether it passed, whether the sketch was started, the exit code, the output, a breakdown of how long it took, and the source stamp). A build that passed but did not start the new version (ok true, launched false) leaves the drawing as it was; notStartedReason says why. That includes a version that started but failed (a nonzero exit code, or a signal) before drawing its first frame; the version from before keeps running if it had drawn, otherwise nothing is running. While the watching tool is auditioning, a record of a version shown only in the preview carries audition true: the work's window still runs the version from before, and leaving the audition writes that version's record back. Read this when you want to know why the drawing did not change."
            case .input:
                "Send input events to the running sketch. Coordinates are in the canvas coordinate system. The types, and the fields each one needs: mouseDown, mouseUp and mouseMoved need x and y; keyDown and keyUp need code; pinched needs amount; fileDropped needs paths and the position x and y; fileSelected needs paths; focusChanged needs focused; mouseMovedBy and scrolled need nothing (dx and dy say how far). The other fields can be left out. Each field's own description gives its meaning, unit and default. An event missing a field it needs is counted in ignored and the rest still go through. amount is read on pinched only, clickCount on mouseDown only, paths on fileDropped and fileSelected only, serial on fileSelected only and focused on focusChanged only: on any other type they are not read and the reply's warnings name them. mouseMovedBy moves without changing mouseX / mouseY, as a sketch that holds the pointer (requestPointerLock()) receives it; it reaches mouseMoved(deltaX:deltaY:), or mouseDragged(deltaX:deltaY:) while a button is held. fileDropped calls the sketch's fileDropped(_ paths: [String]) once with the paths, while mouseX / mouseY move to x / y. fileSelected is the result of the dialog the sketch asked for with selectInput(), selectOutput() or selectFolder(); sent when none of them is waiting, it counts in ignored. The dialog is shown by the tool's window under mokume watch, so an old tool window shows none and the wait only ends when you send the result. focusChanged releases nothing: keys and buttons you injected stay held until you send their release, even while focused is false."
            case .reference:
                "Return a document this interface serves. With no argument you get the list; pass name for one of them. Pass api for the public API of the version currently depended on (which types and functions exist, and how to call them: the declarations only). To read what a function or type means (its scale, lifetime, cautions and an example, as written in the source of that same version), pass api as name together with symbol, for example symbol \"ambientLight\", or \"SoundFile.play\" to narrow it to one type (\"Camera.init\" for initializers, \"ArcMode.pie\" for an enum case); every overload comes back. Pass startup for the things decided the moment a process starts (the ones that have no effect while it runs). The rest are surface specs (the shape of requests and replies). symbol goes only with name api; with any other name it is refused."
            }
        }

        /// 引数の形。**余りの名前は断る** (`additionalProperties: false`・#2486)。
        var inputSchema: [String: Any] {
            var schema = properties
            schema["additionalProperties"] = false
            return schema
        }

        /// 受ける名前 (`inputSchema` の `properties` のキー)。**受ける名前の正典はここ 1 つ**で、
        /// `Tools.call` が余りを断るときも、この一覧を見る。
        var acceptedArguments: [String] {
            ((properties["properties"] as? [String: Any]) ?? [:]).keys.sorted()
        }

        private var properties: [String: Any] {
            switch self {
            case .observe:
                [
                    "type": "object",
                    "properties": [
                        "time": [
                            "type": "number", "minimum": 0,
                            "maximum": Double(Float.greatestFiniteMagnitude),
                            "description": "Draw and capture one frame at these seconds, rounded to Float. Requires count=1 and every=1. Only draw() reads this time; input callbacks, a playing video and a recorded sound follow the author's clock. Update the sketch dependency if its reply lacks appliedTime.",
                        ],
                        "scale": [
                            "type": "number",
                            "exclusiveMinimum": 0,
                            "maximum": 1,
                            "description": "How far to scale the written image down (above 0, up to 1). Omit for full size.",
                        ],
                        "count": [
                            "type": "integer",
                            "minimum": ObservationRequest.minimumCount,
                            "maximum": ObservationRequest.maximumCount,
                            "description":
                                "How many shots to take (\(ObservationRequest.minimumCount)…\(ObservationRequest.maximumCount)). Omit for one.",
                        ],
                        "every": [
                            "type": "integer",
                            "minimum": ObservationRequest.minimumEvery,
                            "maximum": ObservationRequest.maximumEvery,
                            "description":
                                """
                                Take a shot every N frames (\(ObservationRequest.minimumEvery)…\(ObservationRequest.maximumEvery)). \
                                Omit to take every frame. Counted in frames rather than seconds, \
                                and the sketch being observed runs on the wall clock unless it chose \
                                `clock: .frames`, so the shots are not evenly spaced in time — lay the series out by each entry's \
                                `time` in the reply's catalogue, rather than assuming an even gap. \
                                For motion with evenly spaced times, write it with `mokume render` \
                                instead (a fixed frame rate, every frame written).
                                """,
                        ],
                    ],
                ]
            case .buildStatus:
                ["type": "object", "properties": [:]]
            case .input:
                [
                    "type": "object",
                    "required": ["events"],
                    "properties": [
                        "events": [
                            "type": "array",
                            "description": "The events to send. Any number of them in one call.",
                            "items": ["type": "object", "properties": Self.eventFields],
                        ]
                    ],
                ]
            case .reference:
                [
                    "type": "object",
                    "properties": [
                        "name": [
                            "type": "string",
                            "description": "The document's name (for example api, startup, observe-report).",
                        ],
                        "symbol": [
                            "type": "string",
                            "description": "With name api: the name of a function, property or type to read in full (its description and example, from the version depended on), by its base name without parameters (ambientLight), or Type.name (SoundFile.play, Camera.init) for the members of that type. Omit it to get the declarations of the whole public API.",
                        ],
                    ],
                ]
            }
        }

        /// `input` の出来事 (`events` の要素) の欄。名前と型は `Schemas/input-request.schema.json` と揃える。
        ///
        /// **型のほかの制約 (`required`・`additionalProperties`・`enum`・値の範囲や形) を宣言しない。**
        /// 読めない出来事は区画の読み手がその 1 件だけを `ignored` に数えて残りを通す。制約を宣言すると、
        /// スキーマで検めるクライアントが、残りの出来事ごと呼び出しを断りうる。
        private static let eventFields: [String: [String: Any]] = [
            "type": [
                "type": "string",
                "description": "What happened, needed on every event: mouseDown / mouseUp / mouseMoved / mouseMovedBy / scrolled / pinched / fileDropped / fileSelected / focusChanged / keyDown / keyUp.",
            ],
            "x": [
                "type": ["number", "null"],
                "description": "The horizontal position in canvas coordinates. For fileDropped, where the files were dropped.",
            ],
            "y": [
                "type": ["number", "null"],
                "description": "The vertical position in canvas coordinates. For fileDropped, where the files were dropped.",
            ],
            "button": [
                "type": ["integer", "null"],
                "description": "The macOS button number: 0 = left, the primary one, and the default; 1 = right; 2 = center. This is not the browser order, where 1 is the middle button and 2 the secondary one.",
            ],
            "clickCount": [
                "type": ["integer", "null"],
                "description": "For mouseDown, which press in a run this is: 1 = a single press, the default; 2 = the second press of a double-click. A value that is not a non-negative integer counts that event in ignored.",
            ],
            "amount": [
                "type": ["number", "null"],
                "description": "For pinched, the change in magnification, as a trackpad pinch gives it: 0.1 = opened to 1.1 times, negative = closed. The sketch reads a frame's total as pinch.",
            ],
            "paths": [
                "type": ["array", "null"],
                "items": ["type": "string"],
                "description": "Absolute file paths; an element that does not start with / such as a URL or a relative path counts that event in ignored. For fileDropped, the files dropped on the window; an empty array counts that event in ignored too. For fileSelected, the one chosen file, place to save or folder, or an empty array for a cancel (the sketch's call then returns nil); without paths, or with two or more, that event counts in ignored.",
            ],
            "serial": [
                "type": ["integer", "null"],
                "description": "For fileSelected, the number of the request it answers (an integer from 1). Leave it out to answer the wait there is now; a result whose serial is not the one waiting counts in ignored.",
            ],
            "focused": [
                "type": ["boolean", "null"],
                "description": "For focusChanged, true when the window came to the front, false when it left, as with Command-Tab. The sketch reads it as focused from that frame (it starts true).",
            ],
            "dx": [
                "type": ["number", "null"],
                "description": "The horizontal amount; 0 when left out. For scrolled, in points, taken as they are and never converted: a wheel notch is about 10, a trackpad swipe tens to hundreds, and the tail of motion after the fingers leave a trackpad is the same kind of amount. For mouseMovedBy, in canvas pixels.",
            ],
            "dy": [
                "type": ["number", "null"],
                "description": "The vertical amount; 0 when left out. The units are those of dx. For mouseMovedBy, down is positive.",
            ],
            "code": [
                "type": ["integer", "null"],
                "description": "For keyDown and keyUp, the macOS virtual key code: 49 = Space, 0 = A, 126 = up arrow. The modifier keys (56 / 60 = Shift, 59 / 62 = Control, 58 / 61 = Option, 55 / 54 = Command) only change which keys are held, which the sketch reads with keyboard.isPressed(.shift).",
            ],
            "characters": [
                "type": ["string", "null"],
                "description": "For keyDown, the characters the key types; empty when left out.",
            ],
            "isRepeat": [
                "type": ["boolean", "null"],
                "description": "For keyDown, whether this is the key repeat of a key that stays held; false when left out. keyPressed() fires only when a key that is not held goes down, so a repeat reaches keyTyped() alone.",
            ],
        ]
    }

    /// 一覧。名前と説明と引数の形。
    static let definitions: [[String: Any]] = ToolName.allCases.map(\.definition)

    /// 道具を呼ぶ。
    ///
    /// **在る道具だけを受ける。** 名前から道具を引くのは `tools/call` の受け手
    /// (``MCPServer/respond(to:cancellation:)``) で、引けない名前は道具の結果ではなく呼び出しの誤りとして
    /// 答える。ここが返す `isError` は、在る道具を呼んだ結果の失敗だけを表す。
    ///
    /// - Parameter cancellation: 立てられたら、区画を待つ道具は待ちを切って戻る
    ///   ([#2355](https://github.com/mokume-metal/mokume/issues/2355))。戻った答えは MCP サーバが書かない。
    func call(
        _ tool: ToolName, arguments: [String: Any], cancellation: Cancellation? = nil
    ) -> (text: String, isError: Bool) {
        // **余りの名前は、値によらず (`null` でも) 道具を走らせずに断る** (#2486)。黙って捨てると、
        // `scal` の綴り違いが既定で撮る頼みに化け、撮る側の警告にも載らない。範囲は `arguments` の
        // 直下だけで、`input` の各出来事の中の欄は区画の読み手が扱う
        let unknown = arguments.keys.filter { !tool.acceptedArguments.contains($0) }.sorted()
        if !unknown.isEmpty { return (Self.unknownArgumentsText(unknown, tool: tool), true) }
        switch tool {
        case .observe: return observe(arguments, cancellation: cancellation)
        case .buildStatus: return buildStatus()
        case .input: return sendInput(arguments, cancellation: cancellation)
        case .reference: return reference(arguments)
        }
    }

    /// 余りの引数を断る文。知らない名前と、受ける名前を言う。
    static func unknownArgumentsText(_ unknown: [String], tool: ToolName) -> String {
        let accepted = tool.acceptedArguments
        let names = unknown.joined(separator: ", ")
        let lead = unknown.count == 1 ? "Unknown argument: \(names)." : "Unknown arguments: \(names)."
        return accepted.isEmpty
            ? "\(lead) \(tool.rawValue) takes no arguments."
            : "\(lead) \(tool.rawValue) accepts \(accepted.joined(separator: ", "))."
    }

    /// 値が `null` の欄を「渡していない」ことにする (#2393)。
    ///
    /// **省略可能な欄の `null` は、型の誤りではなく省略と同じに読む。** LLM は省略できる欄に
    /// `null` を入れることがあり、断ると呼び出しが失敗する。型の違う値 (`"3"`・`true`) は断る
    /// ままである (#2408)。必須の欄 (`events`) の `null` は省略ではないので、`input` では使わず、
    /// 従来どおり `events needs an array of events` と断る。
    static func droppingNulls(_ arguments: [String: Any]) -> [String: Any] {
        arguments.filter { !($0.value is NSNull) }
    }

    private func observe(_ given: [String: Any], cancellation: Cancellation?) -> (String, Bool) {
        let arguments = Self.droppingNulls(given)
        let id = makeID()
        var request: [String: Any] = ["id": id]
        // **数でない縮尺は断る。** 黙って落とすと等倍の頼みに化け、撮る側の警告にも載らない。
        // 真偽値は `NSNumber` 経由で 1 に読めてしまうので、型で見分ける (`time` と揃える・#2319)。
        // 有限でない数も断る — 通すと区画を作った後で書けずに、置き場所のせいにした案内が
        // 返る。MCP サーバの入口 (`JSONRPC.parse`) が、木に残った `-1e400` (`-inf` と読まれる) を行ごと
        // 断るので、ここへは通常来ない。**多層防御として残す** — 入口が見るのは読んだ木で、
        // 同じキーを 2 度書いた行の後ろの値のように木から落ちた数は見ないが、落ちた数は
        // ここへも届かない。`Tools` を直に呼ぶ口 (検査・将来の呼び元) のためにも判定は持つ。
        // 範囲では切らない — 範囲の外は撮る側が
        // 等倍で書いて警告で名乗る (observe-request の約束)。`null` は入口で落としてあり、
        // 省略と同じに読む (#2393)
        if let raw = arguments["scale"] {
            guard let scale = JSONRPC.number(raw), scale.doubleValue.isFinite else {
                return ("scale must be a finite number", true)
            }
            request["scale"] = scale.doubleValue
        }
        var requestedTime: Double?
        if let raw = arguments["time"] {
            guard let value = JSONRPC.number(raw),
                value.doubleValue.isFinite, value.doubleValue >= 0,
                value.doubleValue <= Double(Float.greatestFiniteMagnitude) else {
                return ("time must be finite, non-negative seconds within the Float range", true)
            }
            // 1 かも枚数・間隔と同じ読みで見る。`doubleValue == 1` は `1.00000000000000000000001` を
            // 1 と読む (#3959)
            for key in ["count", "every"] {
                if let raw = arguments[key] {
                    guard Self.seriesArgument(raw, key: key) == .value(1) else {
                        return ("A specified time requires count=1 and every=1", true)
                    }
                }
            }
            requestedTime = value.doubleValue
            request["time"] = value.doubleValue
        }
        // **範囲では切らずに、そのまま渡す。** 範囲の外の頼みは撮る側が端へ丸め、切ったことを
        // 応答の警告で名乗る (observe-request の約束)。ここで切ると、その警告が出ない (#2045)
        var series: [String: Int] = [:]
        for key in ["count", "every"] {
            switch Self.seriesArgument(arguments[key], key: key) {
            case .omitted: break
            case .value(let value): series[key] = value
            case .refused(let text): return (text, true)
            }
        }
        let count = series["count"]
        let every = series["every"]
        if let count { request["count"] = count }
        if let every { request["every"] = every }
        let report: [String: Any]
        switch roundTrip(
            facet: facets.observeFacet, entry: StartupReads.observe, request: request, id: id,
            extraWait: Self.extraWait(count: count, every: every), cancellation: cancellation)
        {
        case .refused(let text): return (text, true)
        case .answered(let answer): report = answer
        }

        if let requestedTime, let failure = Self.timeObservationFailure(report, requested: requestedTime) {
            return (failure + "\n\n" + pretty(report), true)
        }
        var lines: [String] = []
        let frames = (report["frames"] as? [[String: Any]]) ?? []
        var names = frames.compactMap { $0["image"] as? String }
        // **目録が無ければ単数形へ落ちる。** 目録 (#408) を書かない版のライブラリと繋がる
        // ことは避けられない — 作品は再現のために版を固定してコミットし、道具は独立に
        // 新しくなる。落ちなければ、絵が在るのに「採れませんでした」と答えることになる
        // (#635)。**判定は形から行う** — 目録を足したとき schemaVersion は据え置かれたので、
        // 版を名乗る値では新旧を分けられない (ADR-0018 決定 5 の追補)
        let manifestMissing = names.isEmpty
        if manifestMissing, let single = report["image"] as? String { names = [single] }

        // **絵は区画から自分の置き場へ写し、写し終えた後に応答がまだ自分の識別子かを確かめてから渡す**
        // (#2992)。区画の中の場所をそのまま返すと、呼び手が読む前に別の書き手の撮り始めで同じ名前へ
        // 書き直される。掃除は応答を先に消すので、写した後も応答が自分のままなら、写している間に
        // 掃除は始まっていない
        var location = facets.observeFacet
        var elsewhere: String?
        if manifestMissing, !names.isEmpty {
            // **目録を書かない版 (#408 より前) は、応答を消さずに絵を先に上書きする。** 応答が自分の
            // 識別子のままでも他人の絵でありうるので、写した後の確かめは何も言えない。写さず、
            // 区画の場所と、確かめられないことを名乗る (補ったら名乗る・ADR-0018 決定 6)
            elsewhere = Self.notCopiedNote(
                reason: """
                    This reply has no catalogue, so the library that wrote it overwrites a picture \
                    in place before it writes its reply, and a copy cannot be checked as this request's picture
                    """)
        } else if !names.isEmpty {
            switch copies.copy(names: names, from: facets.observeFacet, id: id) {
            case .copied(let directory):
                guard answerIsStillMine(id) else {
                    copies.discard(id: id)
                    return (facets.contestedWhileCopying(StartupReads.observe, repeatable: requestedTime == nil), true)
                }
                location = directory
            case .failed(let reason):
                // 掃除が始まっていて写せなかった回は取り合い。応答が自分のままなら掃除ではなく、
                // 取り合ったとは言えない (読めない・容量など)。区画の場所を返し、次の要求までと添える
                guard answerIsStillMine(id) else {
                    return (facets.contestedWhileCopying(StartupReads.observe, repeatable: requestedTime == nil), true)
                }
                elsewhere = Self.notCopiedNote(reason: "The picture could not be copied (\(reason))")
            }
        }

        if names.isEmpty {
            lines.append("No image could be taken")
        } else if names.count == 1 {
            lines.append("Image: \(location.appendingPathComponent(names[0]).path)")
        } else {
            // 何枚あるかを先に言う。頼んだ枚数と食い違っていたら、そこで気付ける
            lines.append(
                """
                Images (\(names.count)): \(location.path)/
                  \(names.joined(separator: " "))
                """)
        }
        if let elsewhere { lines.append(elsewhere) }
        // **黙って寛容にはしない。** 目録は面の仕様が要求しているもの (ADR-0018 決定 4) で、
        // 無いまま読めたのは読み手が補ったからである。補ったことは読み手が名乗る
        if manifestMissing, !names.isEmpty {
            lines.append(Self.manifestMissingNote(count: count ?? 1))
        }
        lines.append(pretty(Self.namingPlaces(report, under: location)))
        return (lines.joined(separator: "\n\n"), false)
    }

    /// 応答の `image` と `frames[].image` を、返す場所の絶対の綴りに書き換える (#2992)。
    ///
    /// 応答の名前は区画からの相対で、MCP サーバが渡す絵は区画の外の写しにある。**本文の JSON だけが区画を
    /// 基準にしたままだと、読み手が組み立てた場所は上書きされうる区画の中を指す。**
    static func namingPlaces(_ report: [String: Any], under location: URL) -> [String: Any] {
        func place(_ name: Any?) -> Any? {
            guard let name = name as? String else { return name }
            return location.appendingPathComponent(name).path
        }
        var shown = report
        if let image = report["image"] { shown["image"] = place(image) }
        if let frames = report["frames"] as? [[String: Any]] {
            shown["frames"] = frames.map { frame -> [String: Any] in
                var frame = frame
                if let image = frame["image"] { frame["image"] = place(image) }
                return frame
            }
        }
        return shown
    }

    /// 区画の応答が、いまも自分の要求のものか。
    private func answerIsStillMine(_ id: String) -> Bool {
        facets.read(WorkDirectory.reportURL(under: facets.observeFacet))?["id"] as? String == id
    }

    /// 絵を写せず、区画の中の場所を返すときに添える。**黙って区画を指さない。**
    static func notCopiedNote(reason: String) -> String {
        """
        \(reason), so the path above is inside the sketch's facet. \
        It holds this picture only until the next request is placed there; read or copy it before then.
        """
    }

    /// 版だけで成功とは判断しない。旧版は未知の要求を無視するため、適用の印と絵の時刻を照合する。
    static func timeObservationFailure(_ report: [String: Any], requested: Double) -> String? {
        guard let applied = report["appliedTime"] as? Double else {
            let warnings = (report["warnings"] as? [String]) ?? []
            if report["image"] == nil, !warnings.isEmpty { return warnings.joined(separator: "\n") }
            return "The reply does not confirm the requested time (appliedTime is missing). "
                + "The sketch may use an older mokume. Update the sketch's own dependency; this image is not a time-specific result."
        }
        let expected = Double(Float(requested))
        guard applied == expected,
            JSONRPC.number(report["appliedTime"]) != nil,
            let topTime = JSONRPC.number(report["time"]), topTime.doubleValue == expected,
            let frames = report["frames"] as? [[String: Any]], frames.count == 1,
            let frameTime = JSONRPC.number(frames[0]["time"]), frameTime.doubleValue == expected,
            let image = report["image"] as? String, !image.isEmpty,
            frames[0]["image"] as? String == image else {
            return "The reply does not match the requested time or single image. No time-specific result was accepted."
        }
        return nil
    }

    /// 目録を書かない書き手と繋がったときに添える。
    ///
    /// **頼んだ枚数が返らないときは、そちらを先に言う。** 絵が 1 枚返っている以上、読み手は
    /// 成功と受け取る — 続けて撮ることは目録を書く版でしか成立しないので、黙っていると
    /// 「動きを見た」と誤って判断される (#635)。
    static func manifestMissingNote(count: Int) -> String {
        let cause = """
            This reply has no catalogue (frames). The mokume the sketch depends on predates
            the version that added one. The image name was read from the singular image field.
            """
        guard count > 1 else { return cause }
        return """
            \(count) shots were asked for and only one came back. \(cause)
            To take a series, update the sketch's own dependency.
            """
    }

    /// 列を撮り終えるまでにかかるぶん、待ちに足す時間。
    ///
    /// 撮り終えるまでにフレームが `(count - 1) * every + 1` 枚ぶん進む。**足さないと、
    /// 応答は後から正しく書かれるのに読み手だけが諦めた状態**になり、次の要求が
    /// その古い目録を掴む。
    ///
    /// フレームレートは分からないので、遅い側 (30fps) を見込んで換算する。
    ///
    /// **撮る側が丸めた値で見積もる** (#2045)。範囲の外の頼みは撮る側が端へ丸めて撮るので、
    /// 丸め方は撮る側の `ObservationRequest.clamped()` をそのまま使い、範囲を写さない。
    /// 丸めずに掛けると、スキーマの外の値 (`every = Int.max` など) で Int が溢れ、
    /// MCP サーバのプロセスごと落ちる。
    static func extraWait(count: Int?, every: Int?) -> TimeInterval {
        let limits = ObservationRequest(id: "", count: count ?? 1, every: every ?? 1).clamped()
        return Double((limits.count - 1) * limits.every + 1) / 30
    }

    /// 枚数・間隔の引数の読み方。
    enum SeriesArgument: Equatable {
        /// 渡されていない。撮る側の既定 (1) に任せる
        case omitted
        /// 整数として読めた値。範囲の外でも切らない
        case value(Int)
        /// 整数として読めない。理由の文
        case refused(String)
    }

    /// 枚数・間隔の引数を、範囲では切らずに整数として読む (#2045)。
    ///
    /// **整数でない値は断る。** 黙って既定の 1 へ倒すと、`every = 2.5` や `count = "3"` が
    /// 毎フレーム 1 枚の頼みに化け、撮る側の警告にも載らない。`time` が型の違いを断るのと
    /// 揃える。
    ///
    /// **Int に収まらない整数は、符号の側の端へ寄せる。** `1e19` も `Int.max` も「上限より
    /// 大きい」ことに変わりはなく、撮る側が上限へ丸めて警告で名乗る。
    static func seriesArgument(_ raw: Any?, key: String) -> SeriesArgument {
        guard let raw else { return .omitted }
        let refusal = SeriesArgument.refused("\(key) must be a whole number")
        // 整数かは読み手が渡した値そのもので見る (``JSONRPC/wholeNumber(_:)``・#3959)
        guard let number = JSONRPC.number(raw), let whole = JSONRPC.wholeNumber(number) else {
            return refusal
        }
        return .value(whole)
    }

    private func buildStatus() -> (String, Bool) {
        guard let status = facets.read(facets.buildStatus) else {
            let missing = """
                No build has been recorded yet. Either `\(Command.name) watch` is not running,
                or it has not built anything so far.
                """
            // **記録を書くのは `watch` で、書く先は `watch` の区画の基準** (スケッチの場所)。
            // MCP サーバの区画の基準がスケッチでない場所に落ちていれば、走っている `watch` の記録は
            // ここからは読めない (#2487)。その場所から組み上げた実行ファイルを起こす使い方では
            // 作り直しがそもそも無いので、そう言い分ける — 一手を勧めるのは前者に対してだけである
            guard facets.facetsOutsideSketch, let place = facets.place else { return (missing, true) }
            return (
                """
                \(missing)

                \(place.note)

                `\(Command.name) watch` records its builds under the sketch's own directory, so an interface
                started elsewhere does not see them. A built app started from \(place.directory.path)
                itself is never rebuilt, so for that one there is no record to read.
                """, true
            )
        }
        return (pretty(status), false)
    }

    private func sendInput(_ arguments: [String: Any], cancellation: Cancellation?) -> (String, Bool) {
        // 見るのは配列かどうかだけで、要素の型は見ない。オブジェクトでない要素も読めない出来事の 1 件で、
        // `ignored` に数えて残りを通すのは区画の読み手 (`InputInbox`) である (#4336)
        guard let events = arguments["events"] as? [Any] else {
            return ("events needs an array of events", true)
        }
        let id = makeID()
        switch roundTrip(
            facet: facets.inputFacet, entry: StartupReads.input,
            request: ["id": id, "events": events], id: id, cancellation: cancellation)
        {
        case .refused(let text): return (text, true)
        case .answered(let report): return (pretty(report), false)
        }
    }

    /// 区画へ 1 往復した結果。
    private enum Exchange {
        /// 応答が返った。
        case answered([String: Any])
        /// 返らなかった。**何が起きたのかと、次に何をすればよいか**を持つ。
        case refused(String)
    }

    /// 区画へ要求を置き、応答が返るまで待つ。
    ///
    /// **観測と入力で骨格を 2 度書かない。** 置く → 待つ → 返らなければ「なぜ返らないか」を
    /// 名乗る、という並びは同じで、違うのは区画と要求の中身だけである。2 度書いていたころ、
    /// 片方だけが `existed` を控え忘れる形の間違いが成立していた。
    ///
    /// **区画の有無は要求を置く前に控える。** ``Facets/exchange(facet:request:id:...)`` は
    /// 待つ前に自分で区画を作るので、後から見ても「元から在ったのか」が分からなくなる
    /// ([#227](https://github.com/mokume-metal/mokume/issues/227)) — その区別で案内が
    /// 変わるので、控える場所を間違えると読み手を直らない道へ送る。
    private func roundTrip(
        facet: URL, entry: StartupReads.Entry, request: [String: Any], id: String,
        extraWait: TimeInterval = 0, cancellation: Cancellation? = nil
    ) -> Exchange {
        let existed = facets.hasFacet(facet)
        // 撮り直してよいのは、副作用を残さない観測だけ。`time` 付きは 1 フレームを描き直す (#2857)
        let repeatable = entry == StartupReads.observe && request["time"] == nil
        do {
            switch try facets.exchange(
                facet: facet, request: request, id: id, extraWait: extraWait,
                isCancelled: { cancellation?.isCancelled == true })
            {
            case .answered(let report):
                abandoned.clear(facet: facet)
                return .answered(report)
            case .cancelled(let placed):
                // **置いた後に切った要求は、スケッチが撮り終えるまで区画を塞ぎうる** (#3030)。覚えて
                // おき、次の呼び出しが時間切れになったときに「応えない」と取り違えない
                if placed { abandoned.abandon(facet: facet, id: id) }
                // MCP サーバは取り消された要求に答えを書かない。この文は呼ぶ側にだけ届く
                return .refused("The call was cancelled")
            case .contested:
                return .refused(facets.contested(entry, repeatable: repeatable))
            case .timedOut(let replaced):
                // 前に取り消した要求の応答がまだ出ていなければ、スケッチはそれを撮っている
                if !replaced, let earlier = abandoned.id(for: facet) {
                    if facets.read(WorkDirectory.reportURL(under: facet))?["id"] as? String == earlier {
                        abandoned.clear(facet: facet)  // 撮り終えている。いまの無応答は別の理由
                    } else {
                        return .refused(facets.stillTaking(entry, cancelledID: earlier))
                    }
                }
                // 期限の時点で別の書き手が要求を置き換えていたら、走っていないとは言わず、取り合いとして答える
                return .refused(
                    replaced
                        ? facets.replacedAtDeadline(entry, repeatable: repeatable)
                        : facets.notRunning(entry, existed: existed))
            }
        } catch {
            // **置けなかった回も、場所の手を添える** (#2487)。MCP サーバは在る場所なら受けるので、
            // `/` や読み取り専用の場所でも立つ。区画の基準がそこに落ちていれば、書き込めるか・
            // 容量・`MOKUME_WORK_DIR` だけを言うと、場所を渡す手が抜ける
            guard facets.facetsOutsideSketch, let place = facets.place else {
                return .refused(error.message)
            }
            return .refused("\(error.message)\n\n\(place.note)")
        }
    }

    private func reference(_ given: [String: Any]) -> (String, Bool) {
        let arguments = Self.droppingNulls(given)
        let name = arguments["name"] as? String
        // **文字列でない名前は断る。** 「引数なし」に倒すと、頼んだ文書の代わりに一覧が成功として
        // 返り、頼み方を誤ったことに気付けない (#2319)。`null` は入口で落としてあり、省略と同じに読む (#2393)
        if arguments["name"] != nil, name == nil {
            return ("name must be a string (a document's name). Omit it to get the list.", true)
        }
        // **文字列でない `symbol` も断る** (同じ理由)。口の説明を頼んだのに索引が成功で返ると、頼み方の誤りに気付けない
        let symbol = arguments["symbol"] as? String
        if arguments["symbol"] != nil, symbol == nil {
            return ("symbol must be a string (the name of a function or type). Omit it to get the list.", true)
        }
        // 公開 API は面の仕様と出所が違う (版ごとの資産) が、**入口は 1 つに保つ**
        if let symbol {
            // **`api` 以外の文書に渡された `symbol` は、黙って捨てずに断る** — 捨てると、頼んだ口の説明の
            // 代わりに別の文書が成功として返る (#2319 と同じ扱い)
            guard name == Self.apiDocument else {
                let which = name.map { "The document \($0) takes no symbol." } ?? "Pass name \(Self.apiDocument) with it."
                return (
                    "symbol goes with name \(Self.apiDocument) only (the description of one function or type of the public API). \(which)",
                    true
                )
            }
            return apiSymbolReference(symbol)
        }
        if name == Self.apiDocument { return apiReference() }
        if name == Self.startupDocument { return (startupReference(), false) }

        let root = SchemasLocator.directory(workDirectory: packageDirectory)
        guard let name else { return (catalog(schemas: root), false) }
        guard let root else { return (schemasMissing(), true) }
        guard let text = SchemasLocator.contents(of: name, in: root) else {
            return ("There is no document by that name: \(name)", true)
        }
        return (text, false)
    }

    /// 配っているものの一覧。
    func catalog(schemas root: URL?) -> String {
        var lines = [
            "Documents this interface serves (pass one as name to get its contents):",
            "",
            "Public API:",
            "- \(Self.apiDocument) — the public API of the version currently depended on (declarations; pass symbol too to read one function or type in full)",
            "",
            "Decided at launch:",
            "- \(Self.startupDocument) — what has no effect while a process is running",
            "",
            "Surface specs:",
        ]
        if let root {
            lines += SchemasLocator.names(in: root).map { "- \($0)" }
        } else {
            lines.append(schemasMissing())
        }
        return lines.joined(separator: "\n")
    }

    /// 公開 API の一覧。**どこから得たかを添える。**
    private func apiReference() -> (String, Bool) {
        do {
            let found = try apiList.read()
            return ("Source: \(found.source.text)\n\n\(found.text)", false)
        } catch let missing as APIListLocator.Missing {
            return apiMissing(missing)
        } catch {
            return ("Could not read the public API list: \(error)", true)
        }
    }

    /// 公開 API の口ごとの説明と例 (`symbol`)。**依存している版の資産だけから答える** — 得られなければ、
    /// 別の版 (最新・`main` の API リファレンス) で穴埋めせず、失敗として言う (#3420)。
    private func apiSymbolReference(_ symbol: String) -> (String, Bool) {
        let named = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !named.isEmpty else {
            return ("symbol is empty. Pass the name of a function or type, or omit it to get the list.", true)
        }
        let index = "`reference` with name \(Self.apiDocument) and no symbol"
        do {
            let found = try apiList.readDetails()
            switch found.details.lookup(named) {
            case .found(let entries):
                // 型そのものを引いたときは、その型の `init` と列挙の case へ辿る綴りを添える
                let members =
                    entries.contains { $0.owner.isEmpty }
                    ? found.details.members(of: APIDetails.baseName(named)) : nil
                return (
                    "Source: \(found.source.text)\n\n\(Self.symbolText(named, entries: entries, members: members))",
                    false
                )
            case .unknown(let candidates):
                return (
                    """
                    There is no public symbol named \(named) in the version depended on. Names are matched \
                    exactly (case matters), by the name without parameters. Look the spelling up in the list \
                    (\(index)), or name the type too (Type.name).\(Self.candidatesNote(candidates))
                    """, true
                )
            case .notOnOwner(let type, let base, let owners, let candidates):
                let held = owners.map { $0.isEmpty ? "(top level)" : $0 }.joined(separator: ", ")
                return (
                    """
                    \(base) is not declared on \(type). It is declared on: \(held). \
                    Pass one of those as Type.\(base), or just \(base) for all of them.\(Self.candidatesNote(candidates))
                    """, true
                )
            }
        } catch let missing as APIListLocator.Missing {
            // 取りに行けない・読めない回は、索引なら引けることを添える (版が引けない回は、索引も同じ理由で引けない)
            let (text, isError) = apiMissing(missing)
            // **索引が引けると分かっているときだけ「引ける」と言う** (取りに行って確かめない。応答がさらに止まる)。
            // 最近取れなかったと分かっていれば書かず、分からなければ引けるとは断言しない
            guard missing.cause != .versionUnknown else { return (text, isError) }
            switch apiList.indexOutlook() {
            case .readable:
                return ("\(text)\n\nThe list of declarations does not need this file: use \(index) to read it.", true)
            case .unreadable:
                return (text, isError)
            case .unknown:
                return (
                    "\(text)\n\nThe list of declarations is a separate file: \(index) tries to read it (it may not be available either).",
                    true
                )
            }
        } catch {
            return ("Could not read the public API details: \(error)", true)
        }
    }

    /// 口の説明を、宣言ごとに並べた本文にする。説明は資産の全文のまま (要約も整形もしない)。
    static func symbolText(
        _ symbol: String, entries: [APIDetails.Entry], members: APIDetails.Members? = nil
    ) -> String {
        var lines = ["# \(symbol) — \(entries.count) \(entries.count == 1 ? "declaration" : "declarations")", ""]
        for entry in entries {
            // 見出しは経路全体 (`PixelSurface.ColorTable`)。`owner` だと入れ子の型のメンバが最外の型に見える (#3674)
            let held = entry.effectiveOwnerPath
            lines.append("## \(held.isEmpty ? "(top level)" : held)")
            lines.append("")
            lines += ["```swift", entry.declaration, "```", ""]
            lines += [entry.doc.isEmpty ? "(no description in the source)" : entry.doc, ""]
        }
        if let members, !members.isEmpty {
            let type = APIDetails.baseName(symbol)
            var hints: [String] = []
            if members.hasInit { hints.append("`\(type).init` for its initializers") }
            if !members.keys.isEmpty {
                let more = members.omitted > 0 ? ", and \(members.omitted) more" : ""
                hints.append("`" + members.keys.joined(separator: "`, `") + "`" + more + " (cases and nested types)")
            }
            lines.append(
                "This is the type itself; its members are read the same way, with the type in front: "
                    + hints.joined(separator: "; ") + ". Any other member: `\(type).<name>`.")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// 綴りの候補 (入れ子の型の case など、`.` を含む名前の後ろが一致したもの)。引けたことにはしない。
    static func candidatesNote(_ candidates: [String]) -> String {
        guard !candidates.isEmpty else { return "" }
        return " Did you mean " + candidates.map { "`\($0)`" }.joined(separator: ", ") + "?"
    }

    /// 版が引けない・取れない・読めないときの答え。
    private func apiMissing(_ missing: APIListLocator.Missing) -> (String, Bool) {
        // **版が引けない回だけ、場所の手を添える** (#2487)。スケッチでない場所には
        // `Package.resolved` も無いので、理由を「パスで指しているとき」とだけ言うと取り違える。
        // 版を読むのはパッケージの場所なので、区画の基準 (`MOKUME_WORK_DIR`) には依らない。
        // 取りに行けない・読めない回は場所のせいではないので添えない
        guard missing.cause == .versionUnknown, let place = facets.place
        else { return (missing.advice, true) }
        if !place.isSketch { return ("\(missing.advice)\n\n\(place.note)", true) }
        // 立てたときはスケッチだったが、いまは `Package.swift` が無い (後で消えた) 回は、
        // 立てたときの事実 (`place`) は古い。**いまの場所**で見て、次の一手を添える (#3419)
        let now = InterfacePlace.at(apiList.directory)
        if !now.isSketch { return ("\(missing.advice)\n\n\(now.restartMove)", true) }
        return (missing.advice, true)
    }

    /// 起動の瞬間に決まるものの一覧。
    func startupReference() -> String {
        StartupReadsReport.document(
            base: facets.directory, given: facets.workDirectoryGiven,
            package: packageDirectory)
    }

    /// 面の仕様が見つからないときの答え。**どこを見たかまで書く。**
    func schemasMissing() -> String {
        let searched = SchemasLocator.candidates(workDirectory: packageDirectory)
            .map { "- \($0.path)" }.joined(separator: "\n")
        return """
            Cannot find the surface specs. Looked in:

            \(searched)

            If you depend on mokume as a package, build the sketch once with
            `\(Command.name) run <directory>` (or `\(Command.name) watch`) — that puts the files in place, in
            the build directory the tool shares, and they are read from there. If this interface
            was started in a different directory, pass the sketch's directory
            (`\(Command.name) mcp <directory>`).
            """
    }

    private func pretty(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
            let text = String(data: data, encoding: .utf8)
        else { return "\(object)" }
        return text
    }
}
