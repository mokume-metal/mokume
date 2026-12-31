// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// 入口。
///
/// **引数の解釈は自前で持つ。** 外の道具を足すほどの形ではなく (コマンド 2 つと
/// 少数の選択肢)、依存はそれ自体が更新と互換の面倒を連れてくる。
enum Command {
    /// 打たれた名前。
    ///
    /// **案内文は書き固めず、起動された名前から出す。** 配布物は `mokume` という名前で
    /// 入り、開発中は `swift run mokume-cli` で呼ばれる — どちらか一方を書き固めると、
    /// 印字した行がもう一方ではそのまま打てない。名前の正典を 2 つ持たないための一手
    /// でもある (Package.swift の product 名は SwiftPM の制約で `mokume-cli` のまま)。
    ///
    /// **どこからでも読めるようにする** (`nonisolated`)。案内文は失敗の側にも書かれて
    /// おり ([CommandFailure])、そちらは隔離を持たないため。値は起動時に決まって
    /// 変わらない文字列なので、隔離を外しても競合しない。
    nonisolated static let name = invokedName()

    /// 起動に使われた道の末尾。取れなければ配布時の名前に倒す。
    ///
    /// **URL に通さず自分で切る。** 空の道を URL(fileURLWithPath:) に渡すと今いる
    /// ディレクトリとして解決され、末尾は作業ディレクトリの名前になる — 案内文が
    /// 打てない名前を名乗ることになる (検査が拾った)。
    nonisolated static func invokedName(_ path: String = CommandLine.arguments.first ?? "")
        -> String
    {
        let last = path.split(separator: "/").last.map(String.init) ?? ""
        return last.isEmpty ? "mokume" : last
    }

    /// `run` と `watch` のヘルプに載せる `--remote` の説明 (#4126)。2 つの口で同じ約束なので 1 か所に置く。
    static let remoteHelp = """
        Pass --remote to move the sketch's @Param knobs from a phone on the same network: it prints a QR code
        and a URL (with a one-time token) to open in the phone's browser, where each knob with a range, a
        Bool, a color or a list of choices gets a control. The sketch opens no port and needs no change;
        the phone's changes reach it the way the knob panel's do, and --record records them. For quick demos
        and prototypes on the local network: a bundled app (bundle) has no tool to serve the page.
        Each change the sketch takes is printed as one timestamped line once the knob settles
        (12:03:04.512  radius  0.40 → 0.55  (phone)).
        """

    /// どの口でも、値を取る選択肢の宣言の和集合。**宣言は各口が 1 つずつ持ち、ここは並べるだけ。**
    ///
    /// `doctor` が使う。値を取る選択肢を知らないと、`doctor --fps 60` の `60` が場所として診られる
    /// ([#2484](https://github.com/mokume-metal/mokume/issues/2484))。口に選択肢を足したら、
    /// ここに並べる — 並べ忘れは `ArgumentsTests` が全口の綴りで見つける。`mcp` は選択肢を取らない。
    static var valueOptions: [Arguments.Option] {
        Invocation.options + RecordOption.options + RenderCommand.options + BundleCommand.options
            + NewCommand.options
    }

    /// 打てる口。
    ///
    /// **綴りの正典はここ 1 つ。** かつては口の名前が dispatch の `switch` と案内文に
    /// 別々の文字列リテラルで並んでおり、対応を保つ機械が居なかった
    /// ([#814](https://github.com/mokume-metal/mokume/issues/814))。いまは口を足すと
    /// ``dispatch(_:)`` の網羅 `switch` と ``usageEntry`` の両方が**コンパイラに
    /// 問われる** — 案内に並べないなら、並べないと書くことになる。
    enum Verb: String, CaseIterable {
        case new, examples, run, watch, render, replay, mcp, bundle, doctor, help, version

        /// 慣習の綴り。名前とは別に受けるだけで、案内には並べない。
        var aliases: [String] {
            switch self {
            case .help: ["--help", "-h"]
            case .version: ["--version", "-v"]
            default: []
            }
        }

        /// 打たれた綴りから口を解く。
        static func named(_ spelling: String) -> Verb? {
            allCases.first { $0.rawValue == spelling || $0.aliases.contains(spelling) }
        }

        /// 案内文に並べる 1 項目。**並べないものは `nil`。**
        ///
        /// `version` が `nil` なのは意図である — 古い版を持つ人はこの綴りを知らないので、
        /// 到達できる口は help のほうであり (#634 の完了条件 3)、案内は末尾で道具の版を
        /// 既に名乗っている。ここは慣習の綴りを受けるだけの口である。
        var usageEntry: (signature: String, description: String)? {
            switch self {
            case .new:
                (
                    "new <name> [--from <example>] [--path <directory>] [--local <library path>]",
                    """
                    Create a sketch package. Pass --from to start from one of the examples (see examples)
                    instead of the spinning circle. Pass --local to point at this repository (for development).
                    --local goes into the new Package.swift as is, so a relative one starts from the
                    new sketch, not from where you run this
                    """
                )
            case .examples:
                (
                    "examples",
                    """
                    List the examples that ship with the tool, by the names the reference uses.
                    Open one as a new sketch with new <name> --from <example>
                    """
                )
            case .run:
                (
                    """
                    run [<directory>] [-c <configuration>] [--scratch-path <directory>] [--record <path>] \
                    [--remote] [--plain]
                    """,
                    """
                    Build a sketch and run it. Defaults to the current directory.
                    -c takes debug or release (defaults to release; -c debug builds faster).
                    Build products are shared per version by default. Pass --scratch-path
                    to put them in a directory of your own instead (doctor reports where they are).
                    Relative paths start from where you run this, --scratch-path included
                    Pass --record to write the run, from its first frame to its end, into one file
                    that can be replayed. There is no default place for it: --record takes the file
                    (a relative one starts from where you run this too). Only a sketch on the frame
                    clock (clock: .frames) is recorded; on the wall clock it says why, does not
                    record, and keeps running. The previous run's file at that path is removed when
                    the sketch starts (also when it does not record), and a second run writing to the
                    same path does not record. What a TCP, UDP, WebSocket or OSC port, a serial port, a
                    MIDI device or a gamepad brings in is recorded with the frame and time it reached the
                    sketch, and so are the lists serialPorts(), midiDevices(), midiOutputs() and gamepads()
                    whenever they change, and whether each of those ports and devices was running (state,
                    report) and how many clients a server had (clientCount), whenever that changes.
                    While a run is recorded or replayed, these change only at the start of a frame, at
                    most one frame late. mokume replay hands them back at the same frame without opening
                    a port or a device. The record keeps the names of the ports and devices as they are
                    (a host, a URL, the path of a serial port, the name of a device): look before handing
                    it to someone. What the record cannot hold
                    is named under unreproducible with its reason, and mokume replay names it too: other
                    input from outside the sketch (a camera or microphone, a movie, a hand pose; not the
                    frames you give createCapture(frames:)), a dropped or chosen file, a file fetched
                    from a URL,
                    a request… load (the frame its result arrives at), a .metal fragment swapped in while
                    it runs, and in a window, reading a sound's analysis (level, spectrum, waveform,
                    isBeat) or a value that follows the sound's clock (soundTime, a sound file's
                    position or isPlaying; a sound that only plays is fine). Read outside setup(),
                    draw() and the input callbacks (in Task.detached or a GCD block), a sound is
                    named in the run of the sketch that made it, and not at all once that run has
                    ended: after the sketch stops, or for a sound kept outside the sketch and read
                    after the run that made it. A file or URL loaded outside the callbacks is hashed
                    and named only when loaded through the sketch itself, not through a SketchPart
                    value or the canvas. The record also keeps a
                    hash of each local file the sketch loads (images, data, SVG, models, fonts, sounds,
                    .metal fragments), names a file that changed while it ran, and mokume replay names
                    one whose contents differ from what the record read. Date() and Swift's own
                    random numbers cannot be noticed: use random() and time instead to replay what
                    they give. The record keeps the names of the files the sketch loads and the paths
                    of the files dropped or chosen as they are, so an absolute one carries your home
                    directory and user name, and it keeps the messages that arrived with the name of
                    the port they came through (the host of createTCPClient, the URL of
                    createWebSocketClient): look inside before you hand the record to someone else
                    \(remoteHelp)
                    \(PlainOption.help)
                    """
                )
            case .watch:
                (
                    """
                    watch [<directory>] [-c <configuration>] [--scratch-path <directory>] \
                    [--keep-time] [--record <path>] [--remote] [--plain]
                    """,
                    """
                    Rebuild the sketch and swap it in whenever you save.
                    -c takes debug or release (defaults to release, as run does; -c debug builds faster).
                    Pass --record to write each build's run, from its first frame to its end, into a file
                    that can be replayed. Every rebuild starts a new record, a cut between two files:
                    --record take.json writes take-1.json, take-2.json and so on, one per build,
                    numbered from 1: the files a previous watch left under those names are removed first.
                    Pass --keep-time to carry the sketch's clock across a rebuild: the new version starts
                    from where the old one was (a time you stopped with pauseTime() stays stopped), instead
                    of at 0. It carries only that clock's seconds and whether it is stopped, not frameCount,
                    random numbers or anything built up from deltaTime; with clock .frames the time continues
                    from the carried second while frameCount starts at 1 again, and a pauseTime(), playTime()
                    or jumpTime() in setup() wins. If the old version crashed or had stopped drawing
                    with noLoop(), the new one starts from the second it last wrote or last showed,
                    without the time that passed. A version under audition starts from the clock of
                    the version in the work's window but never moves it, so after a leave the next
                    build continues from that version's clock. After a send, the clock goes on from
                    the sent version once the one it replaced has stopped. run and render always
                    start at 0.
                    What it watches: Package.swift, every .swift under Sources/ (also inside a symbolic
                    link to a directory), and the regular files under Sources/<directory>/assets/ (not
                    hidden files, and no symbolic links inside assets/). A .metal fragment is not
                    rebuilt: it swaps in while the sketch keeps running.
                    Assets count only in Sources/<directory>/assets/. In the assets/ of a target moved out
                    of Sources/ with path:, under another source directory such as src/, or nested deeper
                    (Sources/<directory>/<sub>/assets/), a missing resources declaration is not caught
                    before running (it shows only when the sketch cannot load the file) and saving a file
                    does not rebuild; only a .metal fragment there swaps in, when the target declares
                    that assets/ with .copy.
                    A change anywhere else does not rebuild — resources Package.swift declares outside
                    assets/ (.process("Resources"), .copy("data.json"), a target moved out of Sources/
                    with path:), Package.resolved, a dependency given by path (--local). After those,
                    place a rebuild request in
                    .mokume/watch/request.json ({"id": "<new each time>", "action": "rebuild"}): it builds
                    and swaps in once without stopping watch. "restart" starts the running version again
                    from the beginning (time from 0, also with --keep-time) without building
                    (Schemas/watch-request.schema.json).
                    \(remoteHelp) A rebuild pauses the knobs on the phone; the page comes back with the
                    new version's knobs without reloading.
                    \(PlainOption.help) Each build gets a number (#1, #2, …) there, and a version is said to be
                    showing only once its first frame is on screen.
                    """
                )
            case .render:
                (
                    """
                    render [<directory>] [-c <configuration>] [--scratch-path <directory>] \
                    --fps <n> --seconds <s> --out <path> [--scale <n>] [--plain]
                    """,
                    """
                    Build the sketch and write its motion at a fixed frame rate, with no window.
                    The time the sketch sees steps by 1/fps per frame, so the same arguments give
                    the same motion. --out takes a .mov (ProRes 4444) or a numbered series with a
                    run of # in the file name for the number (out/frame-####.png) — the forms to
                    keep, which give the same pixels from the same arguments — or a .mp4 (H.264)
                    or .gif to share, which do not promise that. A .gif holds 256 colours, shows
                    colour as sRGB, and writes each pixel opaque or transparent (alpha 128 or
                    more is opaque), and its frame time is a whole number of 1/100 seconds, so
                    --fps must divide 100 (50, 25, 20 …); a .mp4 writes colour as sRGB with no
                    transparency, and H.264 can drop a pixel from an odd width or height (65x49
                    comes out 64x48) — it says so on stderr when it does. Ends by itself after
                    fps × seconds frames. --scale <n> (a whole
                    number from 1, default 1) writes n times the pixels each way without changing the
                    sketch's coordinates: a 1920×1080 sketch is written at 3840×2160 with --scale 2.
                    Drawing targets from createGraphics are scaled too, and one whose size times n is
                    past 16384 pixels a side is refused where setup() or draw() creates it
                    \(PlainOption.help)
                    """
                )
            case .replay:
                (
                    "replay <record> [<directory>] [-c <configuration>] [--scratch-path <directory>]",
                    """
                    Build the sketch and play a record (from run --record or watch --record) back with no
                    window, at full speed, checking every frame against what the record holds: the values the
                    sketch exposed and the picture every 60 frames and at the end. It feeds the record's input,
                    knob writes and timed observations to the same frames, hands back what the record holds
                    from a TCP, UDP, WebSocket or OSC port, a serial port, a MIDI device or a gamepad at the
                    frame it arrived, the states of those sources and the device lists as the run saw them, without opening a port or a
                    device or looking for one (nothing is sent either), starts from the record's knob values and
                    clock, and opens no facets. A camera or microphone still opens as in a run, so what it
                    brings in reaches the sketch; the replay names such input as not promised to replay. A
                    message goes back to the port with the same name that the
                    sketch first took from in the same order; if the sketch now makes two ports of the same name
                    in the other order, the replay notices only when they were first taken at different frames
                    or carry different types. It reads records of the version this mokume writes. Ends with 0 when every
                    check matched; otherwise it names the first frame that differed and ends with 1. Either way
                    it writes .mokume/replay/report.json, with the time each frame took and the heaviest frame.
                    What is not promised to replay frame for frame (see run --record), as the record names it
                    and as the replay finds it itself, is listed on its last line and under unreproducible in
                    the report; it does not change whether the checks matched.
                    A relative <record> starts from where you run this
                    """
                )
            case .mcp:
                ("mcp [<directory>]", "Serve the agent interface (speaks over stdin and stdout)")
            case .bundle:
                (
                    "bundle [<directory>] [--out <directory>]",
                    """
                    Package the sketch to run on another machine (its identity goes in \(AppIdentity.fileName)).
                    Relative paths start from where you run this, --out included
                    """
                )
            case .doctor:
                (
                    "doctor [<directory>]",
                    """
                    List what the environment provides and what is here, for when things do not run.
                    When Package.resolved has no pin named mokume, it evaluates Package.swift
                    (swift package dump-package, in SwiftPM's sandbox) to find which dependency provides mokume;
                    that compiles Package.swift in a temporary directory and leaves the sketch as it is
                    """
                )
            case .help:
                (
                    "help [<command>]",
                    "Show the commands, or pass one to see only what it takes"
                )
            case .version:
                nil
            }
        }
    }

    /// 口の説明の各行。**全体の使い方と口のヘルプが同じ値から出る** (写しを持たない・#3425)。
    private static func descriptionLines(_ entry: (signature: String, description: String)) -> [String] {
        entry.description.split(separator: "\n").map { "      \($0)" }
    }

    static func usage(_ name: String = name) -> String {
        var lines = ["Usage: \(name) <command>", ""]
        for verb in Verb.allCases {
            guard let entry = verb.usageEntry else { continue }
            lines.append("  \(entry.signature)")
            lines += descriptionLines(entry)
            lines.append("")
        }
        lines.append("Tool: \(ToolVersion.describe())")
        return lines.joined(separator: "\n")
    }

    /// その口だけの使い方 (`<口> --help`・`help <口>`)。**`usageEntry` から作る** — 新しい説明は書かない。
    ///
    /// 使い方の宣言を持たない口 (`version`) は、全体の使い方を返す (版はその末尾の `Tool:` が名乗る・#634)。
    static func help(for verb: Verb, _ name: String = name) -> String {
        guard let entry = verb.usageEntry else { return usage(name) }
        return (["Usage: \(name) \(entry.signature)", ""] + descriptionLines(entry))
            .joined(separator: "\n")
    }

    /// 誤りの後ろに置く 1 行。**全体の使い方は繰り返さない** (#3425)。
    static func pointer(to verb: Verb) -> String {
        "See \(name) help \(verb.rawValue) for what \(verb.rawValue) takes."
    }

    static func dispatch(_ arguments: [String]) throws(CommandFailure) {
        guard let first = arguments.first else { throw .usage(usage()) }
        let rest = Array(arguments.dropFirst())
        guard let verb = Verb.named(first) else {
            throw .usage("Unknown command: \(first)\nSee \(name) help for the commands.")
        }
        switch verb {
        case .help:
            try help(arguments: rest)
        case .version:
            try version(arguments: rest)
        default:
            do {
                try perform(verb, rest)
            } catch .helpRequested {
                print(help(for: verb))
            } catch .usage(let text) {
                // 誤りの文と、どこを読めばよいかの 1 行だけ。全体の使い方は付けない
                throw .usage(text + "\n" + pointer(to: verb))
            }
        }
    }

    /// `help [<command>]`。**余る引数を黙って捨てない** (#2321 と同じ約束)。
    private static func help(arguments: [String]) throws(CommandFailure) {
        guard let spelling = arguments.first else {
            print(usage())
            return
        }
        guard let target = Verb.named(spelling) else {
            throw .usage("Unknown command: \(spelling)\nSee \(name) help for the commands.")
        }
        if let extra = arguments.dropFirst().first {
            throw .usage(
                "\(name) help takes at most one command (got \(GivenPath.shellWord(display: extra)))\n"
                    + pointer(to: .help))
        }
        print(help(for: target))
    }

    /// `version`。引数を取らない。`--help` / `-h` は全体の使い方を出す (版はその末尾が名乗る)。
    private static func version(arguments: [String]) throws(CommandFailure) {
        if arguments.contains(where: { Arguments.helpSpellings.contains($0) }) {
            print(usage())
            return
        }
        if let extra = arguments.first {
            throw .usage(
                "\(name) version takes no arguments (got \(GivenPath.shellWord(display: extra)))")
        }
        print(ToolVersion.describe())
    }

    /// 口を走らせる。`help` と `version` は ``dispatch(_:)`` が先に受ける。
    private static func perform(_ verb: Verb, _ rest: [String]) throws(CommandFailure) {
        switch verb {
        case .new:
            try NewCommand.run(rest)
        case .examples:
            try ExamplesCommand.run(rest)
        case .run:
            try RunCommand.run(rest)
        case .watch:
            try WatchCommand.run(rest)
        case .render:
            try RenderCommand.run(rest)
        case .replay:
            try ReplayCommand.run(rest)
        case .mcp:
            try EarlyStop.covering { () throws(CommandFailure) in try MCPCommand.run(rest) }
        case .bundle:
            try EarlyStop.covering { () throws(CommandFailure) in try BundleCommand.run(rest) }
        case .doctor:
            // ヘルプを頼まれたら診断を走らせない。それ以外の知らない引数は、これまでどおり脇へ置いて診る
            // (切り分けの口が使い方で止まると、いちばん要るときに読めない)
            if DoctorCommand.asksForHelp(rest) { throw .helpRequested }
            EarlyStop.covering { DoctorCommand.run(rest) }
        case .help, .version:
            // ``dispatch(_:)`` が先に受けるので、ここへは来ない
            preconditionFailure("handled by dispatch")
        }
    }
}
