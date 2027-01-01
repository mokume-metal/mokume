# mokume

[![Release](https://img.shields.io/github/v/release/mokume-metal/mokume?label=version)](https://github.com/mokume-metal/mokume/releases/latest)
[![Release workflow](https://github.com/mokume-metal/mokume/actions/workflows/release.yml/badge.svg?branch=main&event=schedule)](https://github.com/mokume-metal/mokume/actions/workflows/release.yml?query=event%3Aschedule)
[![Reference](https://img.shields.io/badge/reference-DocC-8A2BE2)](https://mokume.org/documentation/mokume/)
[![Swift 6.2+](https://img.shields.io/badge/Swift-6.2%2B-F05138?logo=swift&logoColor=white)](https://www.swift.org)
[![Platform macOS 26+](https://img.shields.io/badge/platform-macOS%2026%2B%20%C2%B7%20Apple%20Silicon-blue?logo=apple)](https://developer.apple.com/macos/)
[![License MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

Swift と Metal で、絵と動きをつくるクリエイティブコーディング環境。Processing や p5.js のように書き、コードを保存すると、その場で絵が変わります。

[公式サイト](https://mokume.org) · [API リファレンス](https://mokume.org/documentation/mokume/) · [作例](Sketches)

![左にスケッチのコード、右に実行中の絵。fill の行を書き換えて保存すると橙の円が水色に、circle の大きさを書き換えて保存すると円が大きくなる](https://i.gyazo.com/bf9796f5fcfea45e426a854e6c9e11ce.webp)

## できること

- **保存したら、その場で変わる** — ライブリロードで、動いている絵を見ながらコードを育てられます。
- **小さなスケッチから、3D やパーティクルまで** — Processing / p5.js になじみのある API で、図形・文字・3D・ライティング・パーティクルを扱えます。
- **Metal で描き、GPU で計算する** — Apple Silicon の GPU を使い、ポストエフェクトや計算した場を絵にできます。
- **音・カメラ・外の機材とつなぐ** — マイクや音声ファイルの解析、カメラと動画、OSC・MIDI・ゲームパッドを、同じスケッチの中で扱えます。
- **作品を持ち出す** — 動画・連番画像・GIF・MP4 への書き出しや、配布用の macOS アプリの作成ができます。

## 作例

| | |
| --- | --- |
| <img src="https://i.gyazo.com/6bdc7377d8f3bb2ca9e5669caeb52825.webp" width="400" alt="格子に並んだ点が、中心から外へ広がる波紋に合わせてふくらんだりしぼんだりし、輪ごとに青から紫へ色が移ろう"><br>波紋の点 (はじめての 1 本に) | <img src="https://i.gyazo.com/3fe9b8205db55f0714adab7727c08b0f.webp" width="400" alt="暗い背景に、青緑から紫の細い線が流れに沿って積もり、絹糸のような模様が育っていく"><br>ノイズの流れと糸 |
| <img src="https://i.gyazo.com/ce34f6d11049445bedeab8c3f312174d.webp" width="400" alt="生成りの背景に、枝分かれを繰り返した木が立ち、桃色の花をつけた梢が風に揺れる"><br>再帰の木と風 | <img src="https://i.gyazo.com/5fa63a0e8e840a15da1d91d22a29d85c.webp" width="400" alt="床の上に、英語の名札の付いた箱・球・卵形・板・円柱・円錐・輪が円く並び、視点が回るにつれて光の当たる面と影の見え方が変わる"><br>3D とライティング |

ソースは [Sketches](Sketches) にあります。短い API の例は `mokume examples` で探せます。

## はじめる

<a id="必要な環境"></a>
<a id="インストール"></a>

Apple Silicon の Mac・macOS 26 以降・Command Line Tools 26 以降が必要です。Xcode は要りません。Command Line Tools は [Homebrew](https://brew.sh) の導入時に入ります。

```bash
brew install mokume-metal/tap/mokume
mokume new my-sketch
cd my-sketch
mokume watch
```

初回はライブラリの取得とビルドに少し時間がかかります。ウィンドウが開いたら、`Sources/my-sketch/MySketch.swift` を編集して保存してください。

<details>
<summary>最初のスケッチを見る</summary>

```swift
import mokume

@main
final class MySketch: Sketch {
    static var settings: SketchSettings {
        SketchSettings(width: 960, height: 540, title: "my-sketch")
    }

    func draw() {
        background(15, 18, 23)
        fill(242, 115, 51)
        let angle = time * 0.8
        circle(width / 2 + cos(angle) * 160, height / 2 + sin(angle) * 120, 80)
    }
}
```

`fill(77, 191, 242)` に変えて保存すると、円が水色になります。

</details>

## ドキュメント

- [利用ガイド](docs/guide.md) — 別のインストール方法、コマンド、動画の書き出し、アプリの配布、AI エージェントとの連携
- [API リファレンス](https://mokume.org/documentation/mokume/) — 絵とコードで調べる API
- [Processing / p5.js からはじめる](https://mokume.org/documentation/mokume/#Swift-で-3-つだけ違うこと) — Swift で最初に知っておくこと
- [リリース](https://github.com/mokume-metal/mokume/releases) — 更新内容とダウンロード

[開発に参加する](CONTRIBUTING.md) · [脆弱性の報告](SECURITY.md) · [MIT ライセンス](LICENSE)
