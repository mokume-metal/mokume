<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

**スケッチの設定は、インスタンスの `var settings` ではなく、型に `static var settings` と書くようになりました。** 1 つの実行は、起動のときにスケッチの型から設定を 1 度だけ読み、ウィンドウ・描画先・題名をその値で組み立てます ([#4182](https://github.com/mokume-metal/mokume/issues/4182))。`init` の中で画像や描画先を作れるようにする変更 ([#3813](https://github.com/mokume-metal/mokume/issues/3813)) の最初の段です。

```swift
// これまで
final class S: Sketch {
    var settings: SketchSettings { .size(800, 600) }
    func draw() { background(20) }
}

// これから
final class S: Sketch {
    static var settings: SketchSettings { .size(800, 600) }
    func draw() { background(20) }
}
```

**`static` を付けずに残した `var settings` は、コンパイルは通りますが読まれません。** スケッチは型の設定 (`static var settings` を書いていなければ既定の 960×540・60 fps) で起動します。残した値が型の設定と違えば、実行ごとに 1 度 (起動のときで、何フレーム進めても繰り返しません)、標準エラーへ次の警告が出ます (`S` はスケッチの型の名前)。

```text
mokume: S declares settings as an instance property (var settings), which is no longer read: settings are read from the type, so this run started with the type's settings (the defaults, unless it also declares static var settings). Change var settings to static var settings
```

あわせて、設定の中から繋がっているディスプレイを読めるよう、`static var displays` を足しました。`static var settings` の中の `displays.count >= 2 ? .fullScreen(2) : …` は、書き換えなしでそのまま動きます。`CommandLine.arguments` を読む設定も同じです。

移行:

1. 型注釈つきの宣言 (`var settings: SketchSettings { … }`・`let settings: SketchSettings = …`) に `static` を足します。リポジトリの中をまとめて置き換えるなら、次の式を使えます。**一括で当てた後、組み直して出る誤りを直す前提の式**で、次のものは見分けません。

   ```bash
   git grep -lE '^[[:space:]]*(var|let) settings: SketchSettings' -- '*.swift' \
     | xargs sed -i '' -E 's/^([[:space:]]*)(var|let) settings: SketchSettings/\1static \2 settings: SketchSettings/'
   ```

   - **型の本体の直下かどうか。** 計算型の本体や関数の中の局所変数 (`var settings: SketchSettings = .size(…)`) にも `static` が付き、`static properties may only be declared on a type` で組めなくなります。付いた `static` を外します。スケッチでない型が持つ同じ名前のプロパティ (`let settings: SketchSettings`) にも付きます。組めても意味が変わるので、差分を見て戻します
   - **前に修飾子や属性が付いた宣言** (`public`・`private`・`override`・`@MainActor`・`nonisolated(unsafe)` など)。置き換えません。次の式で一覧して、手で `static` を足します (`public static var settings` のように、修飾子の後ろに足します)

     ```bash
     git grep -nE '^[[:space:]]*(@[A-Za-z]+(\([^)]*\))?[[:space:]]+|(public|package|internal|private|fileprivate|open|final|override|nonisolated)(\([^)]*\))?[[:space:]]+)+(var|let) settings([^A-Za-z0-9_]|$)' -- '*.swift'
     ```

   - **継いだ型。** 下の「継いだスケッチ」を見ます

2. 型注釈の無い格納型 (`var settings = SketchSettings(…)`・`let settings = SketchSettings.size(…)`) は、次で一覧して、**型の本体の直下にあるものだけ**に `static` を足します。計算型の本体の中で値を組み立てる局所変数 (`var settings = SketchSettings.fullScreen(2)` に代入して `return settings`) は、そのままにします。

   ```bash
   git grep -nE '^[[:space:]]*(var|let) settings = ' -- '*.swift'
   ```

3. 組み直して、コンパイルエラーになった所を直します。上の式の限界で出るもののほかに、次の 2 つが出ます。
   - **設定の中でインスタンスのプロパティを読んでいる** (`instance member … cannot be used on type …`)。設定は実体なしで読むので、`init(density:)` に渡した値などは使えません。設定の違うスケッチは型を分けるか、その値を `static` のプロパティに移します
   - **インスタンスの `settings` へ代入している** (`static member 'settings' cannot be used on instance of type …`)。設定は起動のときにしか読まないので、代入はもともと効いていません。消すか、起動より前に `static var settings` へ入れます
4. 起動して、上の警告が出ないことを確かめます。出たら、名指しされた型に `static` の無い `settings` が残っています。**警告が見つけるのは、実行したスケッチの型そのものに残した `var settings` だけです。** 継いだ型で読まれていない設定 (下) は警告に出ないので、ウィンドウの大きさと題名で確かめます。

継いだスケッチ: 継いだ型で設定を変えるなら、親が `class var settings` を宣言し、子が `override class var settings` で差し替えます。**親が宣言しない設定を子に書いても (`static var settings` でも `var settings` でも) 読まれず、警告も出ません** (要件を満たすのは親の型で、子の宣言はそれと関係の無いプロパティになるため。以前の `var settings` でも、親が宣言しない設定を子に書いたときは同じく読まれていませんでした)。以前、親の `var settings` を子が `override var settings` で差し替えていたなら、親を `class var settings`、子を `override class var settings` にします (上の 1 の式は親に `static` を付けますが、`static` は子から差し替えられません)。

スケッチの中で設定を読み返していた所 (`settings.width` など) は、そのまま動きます (型の設定が返ります)。新しく書くときは `Self.settings.width` と書いてください。
