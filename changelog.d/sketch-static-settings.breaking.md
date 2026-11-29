<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

**スケッチの設定は、インスタンスの `var settings` ではなく、型に `static var settings` と書くようになりました。** 起動のときに、スケッチの型から 1 度だけ読みます ([#4182](https://github.com/mokume-metal/mokume/issues/4182))。`init` の中で画像や描画先を作れるようにする変更 ([#3813](https://github.com/mokume-metal/mokume/issues/3813)) の最初の段です。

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

**`static` を付けずに残した `var settings` は、コンパイルは通りますが読まれません。** スケッチは型の設定 (`static var settings` を書いていなければ既定の 960×540・60 fps) で起動します。残した値が型の設定と違えば、起動のときに 1 度だけ、標準エラーへ次の警告が出ます (`S` はスケッチの型の名前)。

```text
mokume: S declares settings as an instance property (var settings), which is no longer read: settings are read from the type, so this run started with the type's settings (the defaults, unless it also declares static var settings). Change var settings to static var settings
```

あわせて、設定の中から繋がっているディスプレイを読めるよう、`static var displays` を足しました。`static var settings` の中の `displays.count >= 2 ? .fullScreen(2) : …` は、書き換えなしでそのまま動きます。`CommandLine.arguments` を読む設定も同じです。

移行:

1. 型注釈つきの宣言 (`var settings: SketchSettings { … }`・`let settings: SketchSettings = …`) に `static` を足します。リポジトリの中をまとめて置き換えるなら:

   ```bash
   git grep -lE '^[[:space:]]*(var|let) settings: SketchSettings' -- '*.swift' \
     | xargs sed -i '' -E 's/^([[:space:]]*)(var|let) settings: SketchSettings/\1static \2 settings: SketchSettings/'
   ```

2. 型注釈の無い格納型 (`var settings = SketchSettings(…)`・`let settings = SketchSettings.size(…)`) は、次で一覧して、**型の本体の直下にあるものだけ**に `static` を足します。計算型の本体の中で値を組み立てる局所変数 (`var settings = SketchSettings.fullScreen(2)` に代入して `return settings`) は、そのままにします。

   ```bash
   git grep -nE '^[[:space:]]*(var|let) settings = ' -- '*.swift'
   ```

3. 組み直して、コンパイルエラーになった所を直します。出るのは次の 2 つです。
   - **設定の中でインスタンスのプロパティを読んでいる** (`instance member … cannot be used on type …`)。設定は実体なしで読むので、`init(density:)` に渡した値などは使えません。設定の違うスケッチは型を分けるか、その値を `static` のプロパティに移します
   - **インスタンスの `settings` へ代入している** (`static member 'settings' cannot be used on instance of type …`)。設定は起動のときにしか読まないので、代入はもともと効いていません。消すか、起動より前に `static var settings` へ入れます
4. 起動して、上の警告が出ないことを確かめます。出たら、名指しされた型に `static` の無い `settings` が残っています。

スケッチの中で設定を読み返していた所 (`settings.width` など) は、そのまま動きます (型の設定が返ります)。新しく書くときは `Self.settings.width` と書いてください。
