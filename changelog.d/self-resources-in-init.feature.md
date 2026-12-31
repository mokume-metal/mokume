<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

変わらないリソースと値を、`let` で宣言して `init` で埋められるようになりました ([#4292](https://github.com/mokume-metal/mokume/issues/4292))。`loadImage`・`createGraphics`・`loadShape`・`loadModel`・`loadFont`・`createShader`・`makeEffect`・`makeNumbers`・`makeComputation`・`makeParticles`・`loadStrings`・`loadTable`・`loadJSONObject` など、リソースを読む・作る API と `width`・`height` を、`init` の中では `Self.` を付けて呼びます。名前・引数・投げるエラーは、付けない形と同じです。部品 (`SketchPart` を名乗った型) の `init` でも同じに書けます。

```swift
final class Poster: Sketch {
    static var settings: SketchSettings { .size(800, 600) }
    let photo: Image
    let half: Float

    init() throws {
        photo = try Self.loadImage("assets/photo.png")
        half = Self.width / 2     // 400
    }

    func draw() { image(photo, half, 0) }
}
```

`var photo: Image!` と `setup()` の書き方は、これまでどおり使えます。`createShape { }` と `createPath { }` は、クロージャの中で `self` を使うので `Self.` では呼べません。`var` に書いて `setup()` で代入してください。音・カメラ・通信などの API は、まだ `Self.` では呼べません。

`static var settings` の中に `width`・`height` と書くと、これまではコンパイルが止まりましたが、この版からは 0 が返り、警告が 1 度出ます。
