<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

# ADR-0051: スケッチの設定は型に書き、実体はランタイムの文脈の中で作る

## 状態

採用 (2026-11-29)

決定 1・4 は実装済み ([#4182](https://github.com/mokume-metal/mokume/issues/4182))。決定 2 はランタイムの側を実装済み ([#4183](https://github.com/mokume-metal/mokume/issues/4183))。`let` でリソースを持つ書き方は、型の側の API で実装済み ([#4292](https://github.com/mokume-metal/mokume/issues/4292)、音・カメラ・通信など、実行中のスケッチへ追加する API は [#4417](https://github.com/mokume-metal/mokume/issues/4417))。参照スケッチと説明文の例の書き換えは [#4184](https://github.com/mokume-metal/mokume/issues/4184) が持つ。

## 文脈

### 二段階の初期化が、資源を Optional で持たせていた

`Sketch` は引数なしの `init()` で作られ、ランタイム (`SketchRuntime`) はその後に、作られた実体の `settings` を読んで、ウィンドウ・描画先・時計を組み立てていた。`init` とプロパティの初期値はランタイムより前に走るので、その中では `loadImage` も `createGraphics` も `width` も使えない。画像・描画先・音などの資源は `setup()` で作り、プロパティは Optional か暗黙アンラップ (`!`) で持つしかなかった。

```swift
final class S: Sketch {
    var settings: SketchSettings { .size(800, 600) }
    var img: Image!                                  // 一度読んだら変わらないのに、let にできない
    func setup() throws { img = try loadImage("a.png") }
    func draw() { image(img, 0, 0) }
}
```

2026-11-08 の時点で、参照スケッチには資源を `?` か `!` で持つプロパティが 46 件あり (`?` 38 件・`!` 8 件)、公開 API の説明文の例にも `var x: T!` を文脈として置く行が 132 行あった ([#3813](https://github.com/mokume-metal/mokume/issues/3813))。入門の例が最初に見せる形が `!` で、`?` で持てば `draw()` の全行に `guard let` か `?.` が付く。

### 設定がインスタンスにある限り、実体より先にランタイムを立てられない

`settings` はインスタンスのプロパティだった。ランタイムは実体が無いと設定を読めないので、実体を作るのが先になる。`init` の中で資源を作れるようにするには、ランタイムを実体より先に立てる必要があり、そのためには設定を実体なしで読めなければならない。

`settings` には別の問題もあった。起動のときにしか読まれないのに、格納型で持てば走っている最中に代入でき、読み返すと代入した値が返る。変えられたように見えるので、起動のときと違う値になったら警告していた ([#1323](https://github.com/mokume-metal/mokume/issues/1323))。「代入できるのに効かない」を、型ではなく警告で知らせていた。

### 二段階の初期化を決めた ADR は無かった

`init()` と `setup()` の二段階は、Processing の `setup()` を写した形としてはじめから在り、採った理由も退けた案も書かれていなかった (`docs/decisions/` と `history/` を `init()`・`setup` で検索)。[ADR-0020](0020-api-naming-and-surface.md) 決定 5 は、二段階を前提に「読み取りは、走っていない時点 (初期化子の中) から呼ばれうるので落ちない」と決めている。

## 決定

判断の基準は「Swift で書く自然さ」である (2026-11-08・メンテナ。#3813)。不変な資源は `let` で持ち、投げる読み込みは `init() throws` に書く、という Swift の普通の形で書けることを、Processing の形をそのまま写すことより優先する。

### 1. 設定は型に書く (`static var settings`)。ランタイムは型から読む

`Sketch` の要件は `static var settings: SketchSettings { get }` で、既定は `SketchSettings()` である。1 つの実行は起動のときに 1 度だけ、スケッチの型から設定を読み、その値を持ち回る。ウィンドウの経路は読んだ値をランタイムの組み立てへ渡し、ウィンドウの題名・別のアプリへ絵を渡すか・メニューバーの名乗りの題名も同じ値から採る。計算型の設定は読むたびに別の値を返しうるので (`displays`・乱数・時刻を読む設定)、読み直すと題名と大きさが別の読みから来るためである。実体の状態は読まない。例外は、走っている最中に格納型の設定の `frameRate` へ代入したことを見つける読み (#1323) だけで、型を読み返すが、値は組み立てにも名乗りにも使わない。

```swift
final class S: Sketch {
    static var settings: SketchSettings { .size(800, 600) }
    func draw() { background(20) }
}
```

設定の中で繋がっているディスプレイを読めるよう、`Sketch` に `static var displays: [Display]` を置く (スケッチの中の `displays` と同じ一覧)。`static var settings` の中で `displays.count >= 2 ? .fullScreen(2) : …` と書くと、これが読まれる。

> 破れたとき: 実体から設定を読む経路が残ると、決定 2 (実体をランタイムの文脈の中で作る) が組めなくなる。

### 2. 実体はランタイムの文脈の中で作る (`init() throws`)

要件を `init() throws` にし、ランタイムを立てた後に、その文脈の中で実体を作る。`init` とプロパティの初期値の中で、`width`・`height`・`loadImage`・`createShader`・`createGraphics` などが `setup()` の中と同じに働く。`init` が投げたら、`setup()` が投げたときと同じ報告で止まる。

> 追補 (2026-12-08・#4183): インスタンスの側の API は `self` を使う。Swift は格納プロパティを全部埋める前に `self` を使うことを禁じるので、`let img: Image` を埋める式の中で `loadImage` は呼べず、`let half: Float` を埋める式の中で `width` も読めない (`constant 'self.img' used before being initialized`)。スケッチ自身のプロパティの初期値も `self` を読めない。`let` を埋める式には、下の「`let` を埋める式で使う、型の側の API」を使う。
>
> 文脈の中で作るのは、ランタイムが実体を作る経路 (`Game.main()`・`SketchView(Game())`・`HeadlessRun(Game())`) だけである。`SketchView` と `HeadlessRun` は引数を `@autoclosure` で受け、呼ぶ側の書き方は変わらない。呼ぶ側が先に作った実体 (`@State private var game = Game()` を渡す・検査) の `init` は、走っていない時点のままである。`init` の失敗は `RenderFailure.initFailed(reason:)` で運び、文面は `setup()` の失敗と同じ形で名乗りだけが違う (`init() threw, so the sketch did not start: …`)。

```swift
final class S: Sketch {
    static var settings: SketchSettings { .size(800, 600) }
    let img: Image
    let half: Float
    init() throws {
        img = try Self.loadImage("a.png")
        half = Self.width / 2
    }
    func draw() { image(img, half, 0) }
}
```

Swift ではプロパティの初期値に `try` を書けないので、投げる読み込みは `init() throws` の中に書く。

#### `let` を埋める式で使う、型の側の API (2026-12-31・#4292)

**リソースを読む・作る同期の API と、`width`・`height` を、`SketchPart` の型の側 (`static`) にも置く。** 名前・引数・投げるエラーの型はインスタンスの側と同じで、付け足すのは呼ぶときの `Self.` だけである。

- **範囲。** `loadImage` (2 つの形)・`createImage`・`createGraphics`・`loadShape`・`loadModel`・`loadFont`・`createShader`・`loadShader`・`makeEffect`・`loadEffect`・`makeNumbers`・`makeComputation`・`loadComputation`・`makeParticles`・`loadBytes`・`loadStrings`・`loadTable`・`loadJSONObject`・`loadJSONArray`・`loadXML`・`width`・`height`。音・カメラ・通信など、作ったものを実行中のスケッチへ追加する API は下の「実行中のスケッチへ追加する API」にある
- **実行中のスケッチへ追加する API (#4417)。** `loadSound`・合成音とエフェクトの `create…`・`createAudioIn`・`createCapture`・`createVideo`・`createHandPose`・`createOSC`・`createTCPServer`・`createTCPClient`・`createUDP`・`createWebSocketServer`・`createWebSocketClient`・`createMIDI`・`createMIDIOutput`・`createSerial`・`createGamepad` を、`Sketch` の型の側に置く。インスタンスの側が部品に無いので、型の側も部品には置かない (#2671)。デバイスを選ぶ一覧 (`captureDevices`・`audioInputDevices`・`serialPorts`・`midiDevices`・`midiOutputs`) も置く。`createMIDI(_:)`・`createMIDIOutput(_:)` に渡すデバイスは一覧からしか得られず、一覧が無ければ `let` を埋められない
- **`init` の中で追加したものの持ち主。** `init` の最中は実体を参照できないので、実行が持つ代理を持ち主にし、実体ができたら持ち主をその実体にする。`init` で作ったものと `setup()` で作ったものは、時計・音のミックス・停止・記録と再生での扱いが同じになる
- **例外。** `createShape { }` と `createPath { }` は置かない。渡すクロージャの中で `vertex` などを呼ぶこと自体が `self` を使うので、型の側に置いても `let` を埋められない。`var` に書き、`setup()` で代入する
- **本体は 1 つ。** 型の側は、インスタンスの側の本体を呼ぶだけにする。エラー・警告・記録に残るものが、2 つの側で食い違わないようにするためである
- **説明の正本はインスタンスの側に置く** (ADR-0020 決定 4)。型の側は、そこを指す短い説明だけを持つ
- **実行の外から呼んだとき。** スケッチの型から呼んだときは、いま `init`・`setup()`・`draw()` などを呼んでいる実行だけを使う。インスタンスの側は自分に結ばれた実行を使えるが、型にはそれが無く、ウィンドウに映している別の実体の実行を代わりに使うと、別のスケッチのリソースを作ることになる。部品の型から呼んだときは、部品のインスタンスと同じ引き方 (ADR-0020 決定 7) にする。使う実行が決まらなければ、投げる API は `notRunning` を投げ、`width`・`height` は 0 を返して 1 度だけ警告する

代償: 同じ名前の API が 2 つの側に並び、補完と一覧が長くなる。`static var settings` の中に `width` と書いても、以前のようにコンパイルが止まらず、0 が返って警告が出る。

退けた案:

- **リソースの型に初期化子を置く (`img = try Image("a.png")`)。** Swift で最も普通の形だが、同じことをする名前が `loadImage` と `Image(_:)` の 2 つになる。`width` は読めないままで、走っていない所から呼ばれうる初期化子が増える
- **API を持つ値を公開する (`img = try stage.loadImage("a.png")`)。** 足す公開 API は 1 つで済むが、新しい概念と名前を覚えることになり、どこからでも呼べる値になる
- **公開 API を足さず、部品の型を自分で書いてもらう (`struct Loader: SketchPart {}` を置き、`img = try load.loadImage("a.png")`)。** 使う人が毎回 1 行の型を書く。音・カメラ・通信の API は部品から使えないので、その分は解けない
- **`var img: Image!` のままにする。** この決定の基準 (不変なリソースは `let` で持つ) を満たせない

### 3. `setup()` は残す。呼ぶ順は `init` → `setup()` → `draw()`

Processing から写したコードの `setup()` は、書き換えずにそのまま動く。`let` で持ちたい資源だけを `init() throws` に移せばよい。

### 4. 移行は 1 つの版で切り替え、残した `var settings` には起動のときに警告する

破壊的変更は 1 つの版で一度に切り替える。インスタンスの `settings` と型の `settings` の両方を設定として読む期間は置かない。

`static` を付けずに残した `var settings` は、要件でなくなるとコンパイルが通り、読まれないまま型の設定 (書いていなければ既定値) で起動する。黙って無視しないよう、**残した値が型の設定と違えば、実行 (ランタイム) ごとに 1 度、起動のときに、`static var settings` へ移すよう促す警告を標準エラーへ出す** (ADR-0020 決定 5 の「黙って変えない」)。何フレーム進めても繰り返さない。値が同じなら起動は書いたとおりなので、言わない。

単位をプロセスではなく実行にするのは、他の 1 度だけ言う注意 (ランタイムが持つ控え) と揃え、実行ごとに標準エラーを読む利用者と検査に見えるようにするためである。同じプロセスで同じ型の実行を 2 つ作れば (`SketchView` を作り直す・`HeadlessRun` を 2 つ作る)、2 度出る。

**見つけるのは、実行したスケッチの型そのものに残した `var settings` だけである。** 継いだ型で、親が設定を宣言していないのに子が設定を書いた場合 (`static var settings` でも `var settings` でも)、要件を満たすのは親の適合の既定の実装で、子の宣言は関係の無いプロパティになる。読まれず、警告も出ない。以前のインスタンスの要件でも、親が宣言しない設定を子に書けば同じく読まれなかった (この版で生まれた制約ではない)。実行時に見分ける手は確実でない: `Mirror` が映すのは格納型のインスタンスのプロパティだけで、計算型と `static` は映らない。Objective-C のランタイムのプロパティ一覧は、`NSObject` を継がない Swift のクラスのプロパティを 1 つも返さない (Swift 6.3.3・6.4.2 で試した)。誤った警告を作らないよう検出は足さず、説明 (`Sketch.settings` の説明文と移行の断片) で、親が `class var settings` を宣言し子が `override class var settings` で差し替える形を案内する。

検出の形: 以前のインスタンスの要件 `var settings: SketchSettings { get }` を `Sketch` に残し、要件と既定の実装に `@_documentation(visibility: internal)` を付けて、API リファレンスと公開 API の一覧 (どちらもシンボルグラフから組む) から外す。スケッチが自分で宣言していればその値が、していなければ既定の実装が型の値を返す。ランタイムは型の設定で組み立てた後に、この値を型の設定と比べる。**比べるだけで、組み立てには使わない。** 比べている間、既定の実装はランタイムが型から読んだ値そのものを返す。計算型の `static var settings` を読み直すと、読むたびに値が変わる設定で比較が食い違うためである。

検出の形で退けた案 (Swift 6.3.3 と 6.4.2 で試した):

- **下線つきの公開プロトコルに要件を移し、`Sketch` がそれを継ぐ。** 下線つきの属性は要らないが、Swift 6.3.3 では継いだプロトコルに `@MainActor` を明示しないと、適合する全部の型が `conformance … crosses into main actor-isolated code` で組めなかった (6.4.2 は通る)。適合の隔離の推論に版の差がある所へ、新しい継承を足すことになる
- **`@_spi` で隠す。** SPI を import しない側から既定の実装が見えず、`static` に移したスケッチが適合しなくなる
- **既定の実装を非推奨 (`@available(*, deprecated)`) にする。** 移行済みの全スケッチに「非推奨の既定の実装で要件を満たした」という警告が出る
- **要件を公開のまま非推奨として残す。** 公開 API の一覧にインスタンスの要件が残り、どちらに書けばよいかが一覧から読めない
- **`Mirror` で実体のプロパティを探す。** 計算型のプロパティは映らない (以前の雛形と参照スケッチは計算型だった)

### 退けた案

- **`setup()` を `init` に統合する。** 初期化の入口は 1 つになるが、Processing から写したコードの `setup()` に書き換えが要る
- **資源のプロパティラッパ (`@Loaded("a.png") var img: Image`)。** `settings` は変えずに済むが、ラッパの規則を新しく覚える必要がある。Swift の普通の `let` と `init` で書ける形のほうが自然である
- **現状維持 (説明文で `!` の使い方を案内し続ける)。** 入門の例が `!` から始まる形が残る
- **2 つの版に分けて移行する (先にどちらの書き方も読む版を出す)。** どちらが効くかを利用者が版ごとに読み分けることになり、決定 2 を組めない期間が延びる

### ADR-0020 決定 5 との関係

ADR-0020 決定 5 の「読み取りは決して落ちない」「資源の生成は型のついたエラーを投げる」は覆さない。変わるのは、その理由に挙がっている「走っていない時点 (初期化子の中)」が指す範囲である。決定 2 の後は、ランタイムが作る実体の初期化子は走っている時点になり、読み取りは実際の値を返し、資源の生成は成功する。利用者のコードがランタイムの外で実体を作る場面 (ホストのアプリのコード・検査) は走っていない時点のままで、ADR-0020 決定 5 がそのまま効く。

## 影響

- 設定を書いているすべてのスケッチに `static` が 1 語増える。移行は `var settings` を `static var settings` に置き換える。置き換えた後で、設定の中でインスタンスのプロパティを読んでいる所と、インスタンスの `settings` へ代入している所がコンパイルエラーになる
- **実体の状態から設定を決められない。** `init(density:)` に渡した値で描くピクセル密度を変える、という書き方はできなくなる。設定の違うスケッチは型を分けるか (継いだ型で `class var` を差し替えるなど)、値を型に持つ (`static var`)
- 格納型の `static var settings = …` は、走っている最中に `Self.settings.frameRate` へ代入できる。効かないことは引き続き警告で知らせる (#1323)。参照スケッチと説明文の例は計算型で書く (`make api` が見る)
- 以前のインスタンスの要件は、公開の ABI としては残る。説明の面には出ないが、スケッチの中で `settings` と書けば読める (型の設定が返る)。警告を出し続ける間は外せない。外す時期は決めていない
- 下線つきの属性 `@_documentation(visibility: internal)` を使う。説明の面から外すだけで、コンパイルの意味は変えない
- 設定とは関係の無い用途で、インスタンスに `var settings: SketchSettings` を持つスケッチ (子のスケッチへ渡す値を持つなど) にも、値が型の設定と違えば警告が出る。残した要件と名前と型が同じプロパティは、要件を満たす実装になるからである。以前はその宣言が設定そのものだったので、名前と型が同じものは移行の対象と読む。避けるなら名前を変える
- 継いだ型で設定を変えるなら、親が `class var settings` を宣言し、子が `override class var settings` で差し替える。親が宣言しない設定を子に書いても読まれず、警告も出ない (決定 4)
- ADR-0045 と ADR-0050 の例と文面に残る `var settings`・`sketch.settings` は採択時の書き方で、書き換えていない。いまの書き方は決定 1 にある
- 決定 2 の後、参照スケッチと説明文の例のうち、`setup()` で作って `draw()` で外すだけの資源は `let` と `init() throws` へ移す (#4184)。届くまで本当に nil の資源は Optional のまま残る
