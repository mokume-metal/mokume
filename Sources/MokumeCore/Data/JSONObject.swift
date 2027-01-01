// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import Foundation

/// JSON のオブジェクト (`{ "キー": 値, … }`)。ファイルか URL から読んで作り
/// (``SketchPart/loadJSONObject(_:)``・``SketchPart/parseJSONObject(_:)``)、キーで値を取り出す。
/// 空から作って (``init()``) キーに値を書き、``SketchPart/saveJSONObject(_:_:)`` で書き出すこともできる。
///
/// <!-- example: 文脈 var temp: Float? -->
/// ```swift
/// func setup() throws {
///     // 応答は { "name": "Sapporo", "main": { "temp": -3.5 } } の形
///     let weather = try loadJSONObject("data/weather.json")
///     temp = weather.getJSONObject("main").getFloat("temp")
/// }
/// ```
///
/// ## 型を書かずに読む
///
/// 読む前に応答の形を型として宣言しなくてよい。欲しい値を、キーを辿って取り出す
/// (``getJSONObject(_:)`` で入れ子へ降り、``getFloat(_:)`` で数を、``getString(_:)`` で文字を取る。
/// 配列は ``getJSONArray(_:)`` で ``JSONArray`` にして回す)。最上位が配列の JSON は
/// ``SketchPart/loadJSONArray(_:)`` で読む。
///
/// ## 型で読む
///
/// 形が決まっている JSON は、型として宣言して Foundation の `JSONDecoder` で読む方法もある。mokume の API では
/// なく、`import Foundation` を書き、手元のアセットの場所を ``SketchPart/assetURL(_:)`` で引いて渡す。次は
/// ``JSONArray`` の例と同じ地震の GeoJSON を、キーを辿る代わりに型で読む例である。
///
/// ```swift
/// import Foundation
///
/// var quakes: Quakes!
///
/// struct Quakes: Decodable {
///     struct Feature: Decodable {
///         struct Geometry: Decodable { let coordinates: [Float] }
///         struct Properties: Decodable {
///             let place: String   // 必須のキー
///             let mag: Float?     // 省いてよいキー
///         }
///         let geometry: Geometry
///         let properties: Properties
///     }
///     let features: [Feature]
/// }
///
/// func setup() throws {
///     let data = try Data(contentsOf: assetURL("data/quakes.geojson"))
///     quakes = try JSONDecoder().decode(Quakes.self, from: data)
/// }
///
/// func draw() {
///     background(23, 26, 31)
///     for feature in quakes.features {
///         let x = map(feature.geometry.coordinates[0], -180, 180, 0, width)
///         let y = map(feature.geometry.coordinates[1], 90, -90, 0, height)
///         circle(x, y, (feature.properties.mag ?? 1) * 4)
///     }
/// }
/// ```
///
/// **必須のキーと省いてよいキーが、型に出る。** 型で読むと、必須のキー (`place`) が 1 件でも欠ければ、読み全体が
/// `DecodingError` (`keyNotFound`) で失敗し、`setup() throws` の中の `try` が起動の失敗として止める。省いてよい
/// キー (`mag: Float?`) が欠ければ `nil` になる。型を書かずに読む側は逆で、どちらのキーが欠けても落ちず、空の
/// 値 (NaN や空の文字) を返してキーごとに 1 度通知する。欠けても絵を続けたい値は型を書かずに読む側が、欠けたら
/// 読み全体を止めたい値は型で読む側が向く。
///
/// **この方法は Foundation の API で、失敗は mokume の失敗 (``DataFailure``) ではなく Foundation の `DecodingError`
/// で届く。** 読めるのは手元のアセットで、URL から読むときは ``SketchPart/requestJSONObject(_:)`` か
/// ``SketchPart/loadJSONObject(_:)`` を使う。
///
/// ## 値の型である
///
/// 代入するとコピーになる (``Table`` と同じ)。書き換えるメソッド (``setFloat(_:_:)`` ほか) は `mutating` で、
/// `var` で持ったオブジェクトにだけ書ける。
///
/// **入れ子へは直に書けない。** 取り出した値 (``getJSONObject(_:)``) はコピーなので、
/// `o.getJSONObject("main").setFloat("temp", 1)` はコンパイルが止める。コピーを `var` で受けて書き換え、
/// ``setJSONObject(_:_:)`` で戻す:
///
/// <!-- example: 文脈 var weather = JSONObject() -->
/// ```swift
/// var main = weather.getJSONObject("main")
/// main.setFloat("temp", 1)
/// weather.setJSONObject("main", main)
/// ```
///
/// 読み出しは main actor の上にあるので、`DispatchQueue.concurrentPerform` などで並列に回すときは、分ける前に値へコピーしておく (形は ``map(_:_:_:_:_:)`` の説明)。
///
/// ## 値が無くても落ちない
///
/// 無いキーや、思っていたのと違う種類の値を取り出しても、取り出すメソッドは落ちない。``getFloat(_:)``
/// は NaN、``getString(_:)`` は空の文字、``getInt(_:)`` は 0、``getBoolean(_:)`` は `false`、
/// ``getJSONObject(_:)`` は空のオブジェクト、``getJSONArray(_:)`` は空の配列を返し、**キーごとに
/// 1 度だけ理由を通知する** ([ADR-0020] 決定 5)。だから入れ子を繋いだまま書ける — 途中のキーが
/// 欠けていれば、最後の数が NaN になり、通知が欠けたキーを名指す。キーがあるかを先に確かめたい
/// ときは ``hasKey(_:)`` で、通知なしに分かる。
///
/// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
public struct JSONObject: Equatable, Sendable {
    // 既定の main actor のまま: 読み出しが main actor の警告の口 (`warnOnce` など) を呼ぶ (#4098)
    /// キーと値。順は持たない (JSON のオブジェクトは順を約束しない)。
    var members: [String: JSONValue]

    init(_ members: [String: JSONValue]) {
        self.members = members
    }

    /// 空のオブジェクトを作る。キーに値を書くのは ``setFloat(_:_:)`` ほかで、書き出すのは
    /// ``SketchPart/saveJSONObject(_:_:)`` である。Processing の `new JSONObject()`。
    ///
    /// <!-- example: 文脈 var record = JSONObject() -->
    /// ```swift
    /// func mousePressed() {
    ///     record.setInt("clicks", record.getInt("clicks") + 1)
    ///     record.setFloat("lastX", mouseX)
    ///     try? saveJSONObject(record, "out/record.json")
    /// }
    /// ```
    ///
    /// 最初の `getInt("clicks")` はキーが無いので 0 を返し、1 度だけ通知する。通知なしに分けるなら
    /// ``hasKey(_:)`` で先に確かめる。
    public init() {
        members = [:]
    }

    /// キーに真偽を書く。既にあるキーなら、値を置き換える (値の種類が変わってもよい)。
    ///
    /// <!-- example: 文脈 var settings = JSONObject() -->
    /// ```swift
    /// func keyPressed() {
    ///     if key == "g" { settings.setBoolean("grid", !settings.getBoolean("grid")) }
    /// }
    /// ```
    public mutating func setBoolean(_ key: String, _ value: Bool) {
        members[key] = .bool(value)
    }

    /// キーに数を書く。既にあるキーなら、値を置き換える (値の種類が変わってもよい)。
    ///
    /// <!-- example: 文脈 var weather = JSONObject() -->
    /// ```swift
    /// weather.setString("name", "Sapporo")
    /// weather.setFloat("temp", -3.5)
    /// ```
    ///
    /// 書き出すと、`Float` の最も短い 10 進の表記になる (`0.1` は `0.1`、`2` は `2.0`)。整数の表記で
    /// 書くのは ``setInt(_:_:)`` である。
    ///
    /// **NaN と無限は書かず、初回だけ理由を通知する** (キーごとに 1 度)。JSON には NaN と無限の表記が
    /// 無く、書けば読み直せないファイルになるためで、投げない ([ADR-0020] 決定 5)。既にあるキーの値も
    /// 置き換えない。Processing は例外を投げる。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    public mutating func setFloat(_ key: String, _ value: Float) {
        guard value.isFinite else {
            DocumentValues.warnOnce(
                .notFinite(key: key),
                "setFloat(\"\(key)\", \(value)): JSON has no spelling for \(value), so nothing was "
                    + "written (said once per key)")
            return
        }
        members[key] = .number(shortest: value)
    }

    /// キーに整数を書く。既にあるキーなら、値を置き換える (値の種類が変わってもよい)。
    ///
    /// <!-- example: 文脈 var record = JSONObject() -->
    /// ```swift
    /// record.setInt("count", 2)
    /// ```
    ///
    /// 整数の表記 (`2`) で書き、``getInt(_:)`` で読み直すと同じ整数に戻る。
    public mutating func setInt(_ key: String, _ value: Int) {
        members[key] = .integer(value)
    }

    /// キーに文字を書く。既にあるキーなら、値を置き換える (値の種類が変わってもよい)。
    ///
    /// <!-- example: 文脈 var record = JSONObject() -->
    /// ```swift
    /// record.setString("name", "Sapporo")
    /// ```
    ///
    /// 引用符・`\`・改行などの制御文字は、JSON の決まりで逃がして書く。読み直すと同じ文字に戻る。
    public mutating func setString(_ key: String, _ value: String) {
        members[key] = .string(value)
    }

    /// キーにオブジェクトを書く。入れ子は、コピーを書き換えてここで戻す (``JSONObject`` の「値の型である」)。
    ///
    /// <!-- example: 文脈 var weather = JSONObject() -->
    /// ```swift
    /// var main = JSONObject()
    /// main.setFloat("temp", 1)
    /// weather.setJSONObject("main", main)
    /// ```
    ///
    /// 書くのは渡した時点のコピーで、後で `main` を書き換えても `weather` の中は変わらない。
    public mutating func setJSONObject(_ key: String, _ value: JSONObject) {
        members[key] = .object(value.members)
    }

    /// キーに配列を書く。渡した時点のコピーを書く (``setJSONObject(_:_:)`` と同じ)。
    ///
    /// <!-- example: 文脈 var record = JSONObject(); var history: JSONArray! -->
    /// ```swift
    /// record.setJSONArray("history", history)
    /// ```
    public mutating func setJSONArray(_ key: String, _ value: JSONArray) {
        members[key] = .array(value.items)
    }

    /// キーの値を数として読む。
    ///
    /// <!-- example: 文脈 let weather: JSONObject -->
    /// <!-- example: 文脈 init() throws { weather = try Self.loadJSONObject("data/weather.json") } -->
    /// ```swift
    /// let temp = weather.getJSONObject("main").getFloat("temp")
    /// circle(width / 2, height / 2, 100 + temp * 4)
    /// ```
    ///
    /// 数の値はそのまま、数の文字 (`"18.5"`) は数として読む。数の文字とするのは **10 進の表記
    /// だけ** (`"-2"`・`"+5"`・`".5"`・`"1e3"`) で、前後の空白は改行も含めて取り除く。`Float` に
    /// 収まらない数 (`1e39`・`"1e39"`) は無限大になる。
    ///
    /// **数にならないときは NaN を返し、初回だけ理由を通知する** — キーが無い・値が
    /// `true` / `false` / `null`・オブジェクト・配列・数でない文字のどれでも (キーごとに 1 度)。
    /// 文字の `"nan"`・`"NaN"`・`"inf"`・`"Infinity"`・16 進 (`"0x10"`) も、数でない文字である。
    /// 読み取りは落ちない ([ADR-0020] 決定 5)。NaN は表の ``TableRow/getFloat(_:)-(String)`` が
    /// 欠けた値に返すものと同じで、0 のように通知なしに別の値に化けない。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    public func getFloat(_ key: String) -> Float {
        guard let value = member(key, call: "getFloat") else { return .nan }
        if let number = value.asFloat { return number }
        DocumentValues.warnOnce(
            .notANumber(key: key),
            "getFloat(\"\(key)\"): the value of \"\(key)\" is \(value.spoken), which is not a number. "
                + "Reading it as NaN (said once per key)")
        return .nan
    }

    /// キーの値を、入れ子のオブジェクトとして読む。
    ///
    /// <!-- example: 文脈 let weather: JSONObject -->
    /// <!-- example: 文脈 init() throws { weather = try Self.loadJSONObject("data/weather.json") } -->
    /// ```swift
    /// let main = weather.getJSONObject("main")
    /// let warmth = constrain(norm(main.getFloat("temp"), -10, 35), 0, 1)
    /// background(lerp(70, 240, warmth), lerp(130, 140, warmth), lerp(220, 60, warmth))
    /// ```
    ///
    /// **オブジェクトでないときは空のオブジェクトを返し、初回だけ理由を通知する** — キーが
    /// 無い・値が数や文字や配列のどれでも (キーごとに 1 度)。空のオブジェクトから
    /// ``getFloat(_:)`` で読むと NaN になるので、繋いだまま書いてよい。
    public func getJSONObject(_ key: String) -> JSONObject {
        guard let value = member(key, call: "getJSONObject") else { return JSONObject([:]) }
        if case .object(let members) = value { return JSONObject(members) }
        DocumentValues.warnOnce(
            .notAnObject(key: key),
            "getJSONObject(\"\(key)\"): the value of \"\(key)\" is \(value.spoken), which is not "
                + "an object. Reading it as an empty object (said once per key)")
        return JSONObject([:])
    }

    /// キーの値を、文字として読む。
    ///
    /// <!-- example: 文脈 let weather: JSONObject -->
    /// <!-- example: 文脈 init() throws { weather = try Self.loadJSONObject("data/weather.json") } -->
    /// ```swift
    /// let name = weather.getString("name")
    /// text(name, 20, 40)
    /// ```
    ///
    /// **文字の値だけを読む。** 数や真偽を文字に変換して返すことはしない (`18.5` は文字ではない)。
    ///
    /// **文字にならないときは空の文字を返し、初回だけ理由を通知する** — キーが無い・値が文字
    /// でない (数・`true` / `false` / `null`・オブジェクト・配列) のどれでも (キーごとに 1 度)。
    /// 読み取りは落ちない ([ADR-0020] 決定 5)。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    public func getString(_ key: String) -> String {
        guard let value = member(key, call: "getString") else { return "" }
        if let text = value.asString { return text }
        DocumentValues.warnOnce(
            .notAString(key: key),
            "getString(\"\(key)\"): the value of \"\(key)\" is \(value.spoken), which is not a string. "
                + "Reading it as an empty string (said once per key)")
        return ""
    }

    /// キーの値を、整数として読む。
    ///
    /// <!-- example: 文脈 let quake: JSONObject -->
    /// <!-- example: 文脈 init() throws { quake = try Self.loadJSONObject("data/quake.json") } -->
    /// ```swift
    /// let stations = quake.getInt("nst")
    /// for i in 0..<stations {
    ///     circle(20 + Float(i) * 12, height / 2, 8)
    /// }
    /// ```
    ///
    /// **丸めない** — `2` と `2.0` は `2` で、`2.5` は `0` を返して通知する (通知なしに別の値を返さない。
    /// OSC の `int(_:)` と同じく、整数の値だけを読む)。小数が要るときは ``getFloat(_:)``。
    /// 数の文字は、``getFloat(_:)`` と同じ 10 進の表記で整数の値のもの (`"3"`・`"1e3"`) だけを読む。
    ///
    /// **JSON の数の値は、`JSONSerialization` が返した値で整数かを決める。** 読み込みの時点で、端数や
    /// 下位の桁が失われる場合がある (表記が 17 桁前後の端数、2⁵³ を越える小数つきの表記、39 桁以上の表記)。失われた後の値が
    /// 整数なら、そのまま整数として読む。正確な整数が要るときは、同じ桁を文字で渡す。数の文字は
    /// 表記の桁を丸めずに読む。
    ///
    /// ```
    /// {"id": 9007199254740993.0}    getInt("id") → 9007199254740992 (数の値。下位の桁が失われた後の整数)
    /// {"id": "9007199254740993.0"}  getInt("id") → 9007199254740993 (数の文字。桁のまま)
    /// ```
    ///
    /// **整数にならないときは 0 を返し、初回だけ理由を通知する** — キーが無い・整数でない数・`Int`
    /// に収まらない数・数でない値のどれでも (キーごとに 1 度)。読み取りは落ちない
    /// ([ADR-0020] 決定 5)。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    public func getInt(_ key: String) -> Int {
        guard let value = member(key, call: "getInt") else { return 0 }
        if let number = value.asInt { return number }
        DocumentValues.warnOnce(
            .notAnInteger(key: key),
            "getInt(\"\(key)\"): the value of \"\(key)\" is \(value.spoken), which is not an integer "
                + "that fits in an Int. Reading it as 0 (said once per key)")
        return 0
    }

    /// キーの値を、真偽として読む。
    ///
    /// <!-- example: 文脈 let quake: JSONObject -->
    /// <!-- example: 文脈 init() throws { quake = try Self.loadJSONObject("data/quake.json") } -->
    /// ```swift
    /// if quake.getBoolean("tsunami") {
    ///     background(200, 40, 40)
    /// }
    /// ```
    ///
    /// **`true` / `false` だけを読む。** 数の `1` / `0` や文字の `"true"` は真偽ではない。
    ///
    /// **真偽にならないときは `false` を返し、初回だけ理由を通知する** — キーが無い・値が真偽でない
    /// のどれでも (キーごとに 1 度)。読み取りは落ちない ([ADR-0020] 決定 5)。
    ///
    /// [ADR-0020]: https://github.com/mokume-metal/mokume/blob/main/docs/decisions/0020-api-naming-and-surface.md
    public func getBoolean(_ key: String) -> Bool {
        guard let value = member(key, call: "getBoolean") else { return false }
        if let flag = value.asBool { return flag }
        DocumentValues.warnOnce(
            .notABoolean(key: key),
            "getBoolean(\"\(key)\"): the value of \"\(key)\" is \(value.spoken), which is not a boolean. "
                + "Reading it as false (said once per key)")
        return false
    }

    /// キーの値を、配列として読む。
    ///
    /// <!-- example: 文脈 let quakes: JSONObject -->
    /// <!-- example: 文脈 init() throws { quakes = try Self.loadJSONObject("data/quakes.json") } -->
    /// ```swift
    /// for feature in quakes.getJSONArray("features") {
    ///     let magnitude = feature.getJSONObject("properties").getFloat("mag")
    ///     circle(width / 2, height / 2, magnitude * 8)
    /// }
    /// ```
    ///
    /// 返る ``JSONArray`` は `for-in` で回せる。
    ///
    /// **配列でないときは空の配列を返し、初回だけ理由を通知する** — キーが無い・値が配列でない
    /// のどれでも (キーごとに 1 度)。空の配列は何も回さないので、繋いだまま書いてよい。
    public func getJSONArray(_ key: String) -> JSONArray {
        guard let value = member(key, call: "getJSONArray") else { return JSONArray([]) }
        if case .array(let items) = value { return JSONArray(items) }
        DocumentValues.warnOnce(
            .notAnArray(key: key),
            "getJSONArray(\"\(key)\"): the value of \"\(key)\" is \(value.spoken), which is not an "
                + "array. Reading it as an empty array (said once per key)")
        return JSONArray([])
    }

    /// そのキーがあるか。値が `null` でも、キーがあれば `true`。
    ///
    /// <!-- example: 文脈 let weather: JSONObject -->
    /// <!-- example: 文脈 init() throws { weather = try Self.loadJSONObject("data/weather.json") } -->
    /// ```swift
    /// if weather.hasKey("rain") {
    ///     fill(80, 120, 220)
    /// }
    /// ```
    ///
    /// **通知しない** — キーが無いかもしれないことを分かって尋ねるメソッドである。
    public func hasKey(_ key: String) -> Bool {
        members[key] != nil
    }

    /// キーの値が `null` か。**キーが無いときも `true`** (Processing の `isNull()` と同じ)。
    ///
    /// <!-- example: 文脈 let weather: JSONObject -->
    /// <!-- example: 文脈 init() throws { weather = try Self.loadJSONObject("data/weather.json") } -->
    /// ```swift
    /// if !weather.isNull("rain") {
    ///     fill(80, 120, 220)
    ///     circle(width / 2, height / 2, weather.getFloat("rain") * 10)
    /// }
    /// ```
    ///
    /// 値が `null` なのか、キーが無いのかを分けるなら ``hasKey(_:)`` と組み合わせる
    /// (`hasKey("rain") && isNull("rain")` は「キーはあり、値が `null`」)。
    ///
    /// **通知しない** — 値が欠けているかもしれないことを分かって尋ねるメソッドである。`null` の値を
    /// ``getFloat(_:)`` などで読むと空の値と通知になるので、読む前にこれで確かめる。
    public func isNull(_ key: String) -> Bool {
        guard let value = members[key] else { return true }
        return value == .null
    }

    /// キーの一覧。**文字の順に並べる。**
    ///
    /// <!-- example: 文脈 let weather: JSONObject -->
    /// <!-- example: 文脈 init() throws { weather = try Self.loadJSONObject("data/weather.json") } -->
    /// ```swift
    /// for (i, key) in weather.keys.enumerated() {
    ///     text(key, 20, 30 + Float(i) * 20)
    /// }
    /// ```
    ///
    /// Swift の辞書の順は実行ごとに変わるので、そのまま渡すと同じ JSON から違う絵ができる。
    /// 文字の順にそろえてあるので、何度実行しても同じ並びになる (JSON のオブジェクトは書かれた順を
    /// 保証しないので、書かれた順では返さない)。
    public var keys: [String] {
        members.keys.sorted()
    }

    /// キーの値。無ければ初回だけ知らせて `nil`。
    private func member(_ key: String, call: String) -> JSONValue? {
        if let value = members[key] { return value }
        DocumentValues.warnOnce(
            .noKey(key),
            "\(call)(\"\(key)\"): the JSON object has no key \"\(key)\". "
                + DocumentValues.listing("Its keys are", members.keys))
        return nil
    }
}
