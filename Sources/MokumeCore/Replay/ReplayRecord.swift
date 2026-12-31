// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation
import MokumeDiagnostics

/// 読んだ記録 (`Schemas/replay-record.schema.json`・#3571)。流す側 (``ReplayPlayer``) が当てる値と照らす値を持つ。
///
/// **読めない記録は流さない。** 版が違う・完成の印が無い・この mokume が知らない入力を持つ記録は、理由を 1 文で
/// 返して断る (``Unreadable``)。流してから食い違ったと名乗ると、記録の誤りと作品の変化の見分けが付かない。
/// 道具 (`mokume replay`) もビルドの前に同じ型で読み、断る理由を先に言う。回を 1 つも持たない記録も断る。
///
/// **同じ版の中の知らない鍵は読み飛ばす** (`JSONDecoder` の既定)。だから、流す側が当てるべきもの (外から届く入力など) を
/// 記録に足す変更は `schemaVersion` を上げる — 同じ版のまま足すと、この読み手は当てずに流して偽の一致を名乗る。同じ版の
/// 中で足してよいのは、読み飛ばしても照合の結果が変わらない欄だけである。版 2 は、外の入れ物から取り出された値
/// (`external`) を足した (#3572)。版 1 の記録は、その値を持たずに外の入り口を「記録が持たない」と名乗っていたもので、
/// この読み手は版の違いを理由に断る。版 3 は、機材の一覧 (`devices`) を開始と回に足した。版 2 の記録は一覧を持たず、
/// シリアル・MIDI・ゲームパッド・OSC を「記録が持たない」と名乗っていたもので、同じく版の違いを理由に断る。版 4 は、
/// 入り口の状態 (`states`) を開始と回に足した (#4230)。版 3 の記録は、状態を読んだことを「記録が持たない」と名乗っていた。
package struct ReplayRecord {
    /// 読めない理由 (1 文・英語)。
    package struct Unreadable: Error, Equatable {
        package let reason: String
    }

    /// `advance()` 1 回ぶんの記録 (記録の `steps` の 1 項目)。
    struct Step {
        /// 入力を配った `advance()` の通し番号 (0 から)。
        let step: Int
        /// その回の終わりのフレーム番号。
        let frame: Int
        /// その回がフレームを描いたか。
        let drew: Bool
        /// その回に届いた入力 (届いた順)。
        let inputs: [InputEvent]
        /// その回の前に外から書かれたつまみの値 (収めた後の値)。
        let params: [NamedParamValue]
        /// 時刻を指定した観測の秒。
        let observeTime: Float?
        /// その回に差し出された値。**照らす相手。**
        let expose: [String: ParamValue]
        /// その枚の画素のハッシュ。60 フレームごとの描いた枚にだけある。
        let pixelHash: String?
        /// その回に外の入れ物から取り出された値 (取り出した順・#3572)。
        let external: [External]
        /// その回に変わった機材の一覧 (呼んだ順・#3572)。
        let devices: [DeviceList]
        /// その回に変わった入り口の状態 (控えた順・#4230)。
        let states: [State]
    }

    /// 入り口の状態の変化 1 件 (記録の `start.states`・`steps[].states` の 1 項目)。
    struct State: Decodable {
        /// 入り口の見分け。`instance` は省かれていれば 0。
        let key: ExternalChannels.Key
        /// 同じ局面 (開始か回) の中で、その入り口の状態を控えた何回目か (``PhasedCalls``)。省かれていれば 0。
        let take: Int
        /// 変わった後の状態。`clients` は省かれていれば 0。
        let status: SourceStatus

        private enum CodingKeys: String, CodingKey {
            case name, instance, take, state, clients
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            key = ExternalChannels.Key(
                name: try container.decode(String.self, forKey: .name),
                instance: try container.decodeIfPresent(Int.self, forKey: .instance) ?? 0)
            take = try container.decodeIfPresent(Int.self, forKey: .take) ?? 0
            // `SourceState` は公開の型なので `Decodable` を足さない (``ExternalRecordable`` と同じ理由)
            let raw = try container.decode(String.self, forKey: .state)
            guard let state = SourceState(rawValue: raw) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .state, in: container, debugDescription: "\(raw) is not a state of an input")
            }
            status = SourceStatus(state: state, clients: try container.decodeIfPresent(Int.self, forKey: .clients) ?? 0)
        }
    }

    /// 値が変わった機材の一覧の呼び出し 1 回 (記録の `start.devices`・`steps[].devices` の 1 項目)。
    struct DeviceList: Decodable {
        /// 一覧の名前 (`serialPorts` など)。
        let list: String
        /// 同じ局面 (開始か回) の中で、その一覧を呼んだ何回目か (``PhasedCalls``)。省かれていれば 0。
        let take: Int
        /// 一覧の全体。**型を知るのは一覧を引く所**なので、読む時点では JSON の木のまま持つ。
        let value: Fragment

        private enum CodingKeys: String, CodingKey {
            case list, take, value
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            list = try container.decode(String.self, forKey: .list)
            take = try container.decodeIfPresent(Int.self, forKey: .take) ?? 0
            value = try container.decode(Fragment.self, forKey: .value)
        }
    }

    /// 外の入れ物から取り出された値 1 件 (記録の `steps[].external` の 1 項目)。
    struct External: Decodable {
        /// 入れ物の名前。
        let name: String
        /// 同じ名前の入れ物の中の順 (``ExternalChannels/Key/instance``)。省かれていれば 0。
        let instance: Int
        /// 同じ回の中で、その入れ物を取り出した何回目か。省かれていれば 0。
        let take: Int
        /// 値。**型を知るのは取り出す入れ物**なので、読む時点では JSON の木のまま持つ。
        let value: Fragment
        /// 記録した実行がその入れ物から最初に取り出したフレームの番号 (``ExternalChannels/Taken/firstFrame``)。
        /// 入れ物ごとに最初の 1 件にだけある。
        let firstFrame: Int?
        /// 入れ物の値の型の名前 (``ExternalChannels/Taken/valueType``)。``firstFrame`` と同じ 1 件にだけある。
        let type: String?

        private enum CodingKeys: String, CodingKey {
            case name, instance, take, value, firstFrame, type
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            instance = try container.decodeIfPresent(Int.self, forKey: .instance) ?? 0
            take = try container.decodeIfPresent(Int.self, forKey: .take) ?? 0
            value = try container.decode(Fragment.self, forKey: .value)
            firstFrame = try container.decodeIfPresent(Int.self, forKey: .firstFrame)
            type = try container.decodeIfPresent(String.self, forKey: .type)
        }
    }

    /// 型を決めずに持つ JSON の値。入れ物の値の型へは ``decoded(as:)`` で読み直す。
    ///
    /// 整数は 64 bit のまま持つ (`Double` を経ると 2⁵³ を越える桁が落ちる)。負の 0 は符号を保つ。有限でない数は、
    /// 記録が書いた文字列 (`"nan"`・`"inf"`・`"-inf"`) のまま持ち、読み直すときに数へ戻す。
    indirect enum Fragment: Codable, Equatable {
        case null
        case bool(Bool)
        case integer(Int64)
        case unsigned(UInt64)
        case number(Double)
        case string(String)
        case array([Fragment])
        case object([String: Fragment])

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let value = try? container.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? container.decode(Int64.self) {
                // `-0` と `-0.0` も整数の 0 として読めるので、負の 0 は数として持つ (整数を経ると符号が落ちる)
                if value == 0, let number = try? container.decode(Double.self), number.sign == .minus {
                    self = .number(number)
                } else {
                    self = .integer(value)
                }
            } else if let value = try? container.decode(UInt64.self) {
                self = .unsigned(value)
            } else if let value = try? container.decode(String.self) {
                // 文字列は数より先に見る。記録の読み手は "nan"・"inf" を数としても読めるので、後に回すと
                // 有限でない数になり、JSON へ書き戻せない
                self = .string(value)
            } else if let value = try? container.decode(Double.self) {
                self = .number(value)
            } else if let value = try? container.decode([Fragment].self) {
                self = .array(value)
            } else {
                self = .object(try container.decode([String: Fragment].self))
            }
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .null: try container.encodeNil()
            case .bool(let value): try container.encode(value)
            case .integer(let value): try container.encode(value)
            case .unsigned(let value): try container.encode(value)
            case .number(let value): try container.encode(value)
            case .string(let value): try container.encode(value)
            case .array(let value): try container.encode(value)
            case .object(let value): try container.encode(value)
            }
        }

        /// 入れ物の値の型として読み直す。記録する係と同じ書き方 (有限でない数は文字列) で読む。
        func decoded<Value: Decodable>(as type: Value.Type) throws -> Value {
            let decoder = JSONDecoder()
            decoder.nonConformingFloatDecodingStrategy = .convertFromString(
                positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
            return try decoder.decode(type, from: try JSONEncoder().encode(self))
        }
    }

    /// 記録の識別子。
    package let id: String
    /// フレームの時計の刻み (1 秒あたりの枚数)。
    package let frameRate: Int
    /// 画素のハッシュを取った絵の大きさ。
    package let width: Int
    package let height: Int
    /// ウィンドウに出しながら録ったか。
    package let window: Bool
    /// 最初の枚の作者の時計の秒と、止めているか。
    let startSeconds: Double
    let startPaused: Bool
    /// `setup()` の前のつまみの値 (宣言した順)。
    let startParams: [NamedParamValue]
    /// 最初の回の前 (束の `open()` と `setup()`) に変わった機材の一覧 (呼んだ順・#3572)。
    let startDevices: [DeviceList]
    /// 最初の回の前に変わった入り口の状態 (控えた順・#4230)。
    let startStates: [State]
    /// 記録された回 (通し番号の順)。何も起きなかった止めた回は無い (番号の欠け)。
    let steps: [Step]
    /// 記録が名乗った、再現を保証しない理由 (記録の順)。
    package let unreproducible: [String]
    /// 記録の実行が読んだ資源の名前と、最初に読んだ中身の SHA-256 (#4092)。**任意の欄** — 持たない記録 (欄を足す前の
    /// 記録) は空で、流す側は資源を照らさない。照合 (`matched`) には使わない。
    let resources: [String: String]
    /// 最後に描いた枚の番号とハッシュ。
    let last: (frame: Int, pixelHash: String)?

    /// ファイルから読む。**読めなければ理由つきで投げる。**
    package static func read(from url: URL) throws(Unreadable) -> ReplayRecord {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw Unreadable(reason: "Could not read \(url.path): \(Diagnostics.reason(error))")
        }
        return try decode(data, from: url.path)
    }

    /// 中身から読む。`place` は理由の文面に入れる名前。
    static func decode(_ data: Data, from place: String) throws(Unreadable) -> ReplayRecord {
        let decoder = JSONDecoder()
        // 記録は有限でない数を文字列で書く (``ReplayRecorder``)
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        // 版と完成の印を先に見る — 版の違う記録の中身を、この版の形として読み違えない
        let head: Head
        do {
            head = try decoder.decode(Head.self, from: data)
        } catch {
            throw Unreadable(reason: "\(place) is not a record of a run: \(Diagnostics.reason(error))")
        }
        guard head.schemaVersion == ReplayRecorder.schemaVersion else {
            let found = head.schemaVersion.map { "version \($0)" } ?? "no version"
            throw Unreadable(
                reason: "\(place) has \(found), and this mokume reads records of version "
                    + "\(ReplayRecorder.schemaVersion)")
        }
        guard head.complete == true else {
            throw Unreadable(
                reason: "\(place) is not a finished record (it has no \"complete\": true, so the run that wrote "
                    + "it did not end cleanly)")
        }
        let file: File
        do {
            file = try decoder.decode(File.self, from: data)
        } catch {
            throw Unreadable(reason: "\(place) is not a record this mokume reads: \(Diagnostics.reason(error))")
        }
        guard file.clock.kind == "frames", file.clock.frameRate > 0 else {
            throw Unreadable(reason: "\(place) is not on the frame clock, so it cannot be replayed")
        }
        // 回を 1 つも持たない記録は、流しても何も照らさない。一致と書かずに断る
        guard !file.steps.isEmpty else {
            throw Unreadable(reason: "\(place) has no steps (the run it records drew no frame), so there is nothing to check")
        }
        var steps: [Step] = []
        steps.reserveCapacity(file.steps.count)
        var previous = -1
        for entry in file.steps {
            guard entry.step > previous else {
                throw Unreadable(reason: "\(place) lists step \(entry.step) after step \(previous)")
            }
            previous = entry.step
            var inputs: [InputEvent] = []
            for raw in entry.inputs ?? [] {
                guard let event = raw.event else {
                    throw Unreadable(
                        reason: "\(place) has an input this mokume does not read at step \(entry.step) "
                            + "(type \(raw.type))")
                }
                inputs.append(event)
            }
            steps.append(
                Step(
                    step: entry.step, frame: entry.frame, drew: entry.drew, inputs: inputs,
                    params: entry.params ?? [], observeTime: entry.observe.map { Float($0.time) },
                    expose: (entry.expose ?? [:]).mapValues(\.value), pixelHash: entry.pixelHash,
                    external: entry.external ?? [], devices: entry.devices ?? [], states: entry.states ?? []))
        }
        return ReplayRecord(
            id: file.id, frameRate: file.clock.frameRate, width: file.size.width, height: file.size.height,
            window: file.window, startSeconds: file.start.seconds, startPaused: file.start.paused,
            startParams: file.start.params, startDevices: file.start.devices ?? [],
            startStates: file.start.states ?? [], steps: steps,
            unreproducible: (file.unreproducible ?? []).map(\.reason),
            // 同じ名前が重なっていれば、最初のもの (記録する係は名前ごとに 1 つしか書かない)
            resources: Dictionary((file.resources ?? []).map { ($0.name, $0.sha256) }, uniquingKeysWith: { first, _ in first }),
            last: file.last.map { ($0.frame, $0.pixelHash) })
    }

    // MARK: - 読む形

    /// 版と完成の印だけ。
    private struct Head: Decodable {
        let schemaVersion: Int?
        let complete: Bool?
    }

    private struct File: Decodable {
        struct Clock: Decodable {
            let kind: String
            let frameRate: Int
        }
        struct Size: Decodable {
            let width: Int
            let height: Int
        }
        struct Start: Decodable {
            let seconds: Double
            let paused: Bool
            let params: [NamedParamValue]
            let devices: [DeviceList]?
            let states: [State]?
        }
        struct Observe: Decodable {
            let time: Double
        }
        /// `{"type", "value"}` の 1 つ。書き方は ``ExposedValue`` (= ``ParamValue``) のもの。
        struct Exposed: Decodable {
            let value: ParamValue
            init(from decoder: any Decoder) throws { value = try ParamValue(from: decoder) }
        }
        struct Entry: Decodable {
            let step: Int
            let frame: Int
            let drew: Bool
            let inputs: [RawInputEvent]?
            let params: [NamedParamValue]?
            let observe: Observe?
            let expose: [String: Exposed]?
            let pixelHash: String?
            let external: [External]?
            let devices: [DeviceList]?
            let states: [State]?
        }
        struct Note: Decodable {
            let reason: String
        }
        struct Last: Decodable {
            let frame: Int
            let pixelHash: String
        }
        let id: String
        let clock: Clock
        let size: Size
        let window: Bool
        let start: Start
        let steps: [Entry]
        let unreproducible: [Note]?
        let resources: [ReplayRecorder.Resource]?
        let last: Last?
    }
}
