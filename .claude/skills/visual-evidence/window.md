<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

# ウィンドウを撮る (経路 B)

**描画結果ではなく、ウィンドウ・GUI・操作そのものを見せたいときだけ読む。** スケッチの絵は [SKILL.md](SKILL.md) の
経路 A (`observe`) で撮る。エンコード・アップロード・貼り方は SKILL.md と同じで、ここが持つのは撮り方の違いだけである。

## 撮る

ウィンドウの一覧を `gyazo_list_capturable_windows` で取得する。得た id はそのまま `screencapture` に渡せる。
gyazo-mac の MCP が無ければ、下の「ウィンドウの矩形と子ウィンドウを取得する」の Swift (`CGWindowListCopyWindowInfo`) の
一覧の先頭の列 (ウィンドウ番号) を id に使う。

```bash
screencapture -l <windowId> -o shot.png       # 静止画 (ウィンドウの影を含めない)
```

動きは、この静止画を続けて撮ってつなぐ (下の「ウィンドウの動きを撮る」)。

**全画面 (`-l` を省く形) は撮らない** — 他アプリ・通知・手元のパスが写る。

`-l` を既定にするのは、写り込みが規律ではなく仕組みとして起きないからである (いずれも実測):

- **ウィンドウの外は透明で、背後のものは 1 ピクセルも入らない** (ウィンドウとパネルの隙間が `RGBA 0,0,0,0`)
- **背面のままで撮れる。** 他のウィンドウの下でも、アプリが非アクティブでも同じ画像になる。前面へ出すと他のウィンドウを隠すので、
  撮れているなら出さない
- **シート・パネルなどの子ウィンドウも一緒に入る。** 親の id でも子の id でも同じ画像が返り、サイズは親と子の
  合併矩形まで広がる。子のために撮り方を変えなくてよい ([#1127](https://github.com/mokume-metal/mokume/issues/1127))

**シートが写っていないなら、まだ表示されていない。** 要求してから表示されるまでに間があり、表示されないこともある。
撮る前に下の一覧で子ウィンドウがあることを確かめ、撮った後も画像を見る — `-l` はあるものを省かない。

### 撮れないとき — `-R` へ逃げない

ウィンドウが「いま画面に出ているウィンドウ」から消えている (別の Space にある・最小化されている) と、`-l` は何も言わずに親だけの画像を
作るのではなく、

```
could not create image from window
```

とエラーを出してファイルを作らずに終了する。MCP の一覧に出ないのも同じ原因で、下の一覧を
`[.optionOnScreenOnly]` で取得して消えていればこれである。ウィンドウをいまの画面へ出して再実行する:

```bash
osascript -e 'tell application "System Events" to set frontmost of first process whose unix id is <pid> to true'
```

**領域を撮る形 (`-R <x,y,w,h>`) は最後の手段である。** 撮るのは「その領域にいま見えているもの」なので、
対象が前面でなければ手前のアプリが入り、別の Space にあれば前面へ出した後でも対象は 1 ピクセルも写らない
(#1127 では無関係のアプリの画面を撮ったファイルが 2 度できた)。使うなら前面へ出してから撮り、
**アップロードする前に撮った画像を目で確かめる** (SKILL.md の「守ること」)。

### ウィンドウの矩形と子ウィンドウを取得する

MCP の一覧が返すのは id と名前だけで、しかもいま画面に出ているウィンドウだけである。矩形と子ウィンドウはこちらで
見る。座標は左上原点で、`-R` がそのまま要求する形である。シートはタイトルが空のウィンドウとして出る:

```bash
swift - <<'WINDOWS' | grep <アプリ名>
import CoreGraphics

// 画面に出ているウィンドウも、出ていないウィンドウも返る。表題が空の行は子ウィンドウ (シート・パネル)。
// [] を [.optionOnScreenOnly] にすると、いま画面に出ているウィンドウだけになる — `-l` が撮れるのはこちら。
let all = CGWindowListCopyWindowInfo([], kCGNullWindowID) as? [[String: Any]] ?? []
for window in all where (window[kCGWindowLayer as String] as? Int) == 0 {
    let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let name = window[kCGWindowName as String] as? String ?? ""
    print(window[kCGWindowNumber as String] ?? "", window[kCGWindowOwnerPID as String] ?? "",
          window[kCGWindowOwnerName as String] ?? "", "'\(name)'",
          bounds["X"] ?? "", bounds["Y"] ?? "", bounds["Width"] ?? "", bounds["Height"] ?? "")
}
WINDOWS
```

目的のウィンドウがここにしか出ず MCP の一覧に無ければ、別の Space にある (`-R` を実行しても写らない側)。

## ウィンドウの動きを撮る

**既定は、`-l` の静止画を続けて撮り、撮れた間隔どおりにつなぐ形である。** 静止画は写り方が上の「撮る」と同じ
(ウィンドウの外は透明・背面でも撮れる・子ウィンドウも入る) で、1 枚ずつ中身を確かめられる。撮れる間隔は機械と
ウィンドウの大きさ・負荷で決まり、固定できない (実測で 1 枚あたり約 0.13〜0.8 秒) ので、撮り始めた時刻の差をそのフレームの `-d` にする。
可逆のままエンコードする理由とサイズの目安は SKILL.md の「動きをエンコードする」のとおり。リファレンスへ出すときは
SKILL.md の「リファレンスへ出す GIF」へ (下の `list.txt` から作る)。

下は、出力先 (`frames`) の前回の `f.*.png`・`list.txt`・`motion.webp` を**消してから**撮る (別の撮影のフレームが混ざらない)。
途中でシートが出る・大きさを変えるとウィンドウの大きさが変わるので、**全部のフレームを最大の大きさにそろえる** — 幅が 720 を
越えるときだけ同じ倍率で縮め、足りない分は右と下に透明の余白を足す (代償: 大きさの変わったフレームに余白が付く)。

```bash
python3 - <windowId> 12 frames <<'STILLS'
import pathlib, subprocess, sys, time

window, count, out = sys.argv[1], int(sys.argv[2]), pathlib.Path(sys.argv[3])
out.mkdir(parents=True, exist_ok=True)
for old in [*out.glob("f.*.png"), *out.glob("raw.*.png"), out / "list.txt", out / "motion.webp"]:
    old.unlink(missing_ok=True)
# 最初の 1 回は撮り始めまでが長いことがある (実測 8.6 秒) ので、1 枚撮って捨ててから数える
subprocess.run(["screencapture", "-x", "-l", window, "-o", str(out / "raw.warm.png")], check=True)
(out / "raw.warm.png").unlink()
stamps, sizes = [], []
for i in range(count):
    stamps.append(time.monotonic())
    raw = out / f"raw.{i:04d}.png"
    subprocess.run(["screencapture", "-x", "-l", window, "-o", str(raw)], check=True)
    probe = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", str(raw)],
                           capture_output=True, text=True, check=True).stdout.split()
    sizes.append((int(probe[probe.index("pixelWidth:") + 1]), int(probe[probe.index("pixelHeight:") + 1])))
# 幅が 720 を越えるときだけ縮める (-l の静止画は Retina の 2 倍で撮れる)。倍率は全部のフレームで同じ
scale = min(1.0, 720 / max(w for w, _ in sizes))
width = round(max(w for w, _ in sizes) * scale)
height = round(max(h for _, h in sizes) * scale)
args, listing = ["img2webp", "-loop", "0"], ["ffconcat version 1.0"]
for i, (w, h) in enumerate(sizes):
    raw, frame = out / f"raw.{i:04d}.png", out / f"f.{i:04d}.png"
    fit = f"scale={round(w * scale)}:{round(h * scale)}:flags=lanczos,format=rgba,pad={width}:{height}:0:0:color=0x00000000"
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(raw), "-vf", fit, str(frame)], check=True)
    raw.unlink()
    # 次の静止画を撮り始めるまでの実測を、そのフレームの表示時間にする (最後は直前と同じ)
    gap = stamps[i + 1] - stamps[i] if i + 1 < count else stamps[i] - stamps[i - 1]
    args += ["-d", str(round(gap * 1000)), str(frame)]
    listing += [f"file '{frame.name}'", f"duration {gap:.3f}"]
# concat は最後のフレームの表示時間を使わないので、最後のフレームをもう 1 度並べる
listing.append(f"file 'f.{count - 1:04d}.png'")
(out / "list.txt").write_text("\n".join(listing) + "\n")
subprocess.run(args + ["-o", str(out / "motion.webp")], check=True, capture_output=True)
size = (out / "motion.webp").stat().st_size
print(f"{count} 枚・{width}x{height}・平均 {(stamps[-1] - stamps[0]) / (count - 1) * 1000:.0f} ミリ秒ごと・"
      f"{size:,} バイト → {out / 'motion.webp'}")
if size > 4_000_000:
    print("4MB の目安を越えた。枚数を減らすか、720 を小さくして撮り直す (SKILL.md「動きをエンコードする」)")
STILLS
```

代償: 間隔が 0.1 秒より細かくならず、負荷で揺れるので、速い動き (スピナー・弾む球) は粗くなる。`list.txt` はフレームと
表示時間の一覧で、リファレンスへ出す GIF はここから作る (SKILL.md の「リファレンスへ出す GIF」)。

### 速い動きだけ `-V` で録る — 録ったら同じ id の静止画と比べる

`screencapture -l <windowId> -V <秒> motion.mov` は等間隔 (120fps) で録れるが、**ウィンドウの中身を 1 フレームも写さず、
全フレームが黒の動画をエラーなしで作ることがある** ([#4123](https://github.com/mokume-metal/mokume/issues/4123)。
同じ macOS 27.2.1 でも写る回と黒い回があり、条件は分かっていない)。また、ウィンドウの外は透明ではなく黒で埋まる。
録ったら、同じ id の静止画 (確実に写る) と比べてから使う。比べるのは**中央 (縦横半分) の領域だけ**で、タイトルバーと
黒い余白を外す — タイトルバーだけが写り中身が黒い録画を、写っていると取り違えない:

```bash
screencapture -l <windowId> -V 5 motion.mov
screencapture -l <windowId> -o still.png
python3 - motion.mov still.png <<'CHECK'
import subprocess, sys

movie, still = sys.argv[1], sys.argv[2]

def frame(source, at=None):
    """中央 (縦横半分) の画素 (RGB の並び)。at は動画の秒"""
    seek = [] if at is None else ["-ss", f"{at:.3f}"]
    return subprocess.run(["ffmpeg", "-v", "error", *seek, "-i", source, "-vf", "crop=iw/2:ih/2",
                           "-frames:v", "1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                          capture_output=True, check=True).stdout

def lit(raw):
    """どれかの成分が 8 を越える画素の割合 (黒い録画は 0 になる。暗いスケッチの背景も数える)"""
    return sum(1 for i in range(0, len(raw), 3) if max(raw[i:i + 3]) > 8) / (len(raw) // 3)

length = float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", movie],
                              capture_output=True, text=True, check=True).stdout)
expected = lit(frame(still))
frames = [frame(movie, length * part) for part in (0.25, 0.5, 0.75)]
shares = [lit(raw) for raw in frames]
print(f"静止画 {expected:.0%}・録画の 1/4・1/2・3/4 {' '.join(f'{s:.0%}' for s in shares)}")
if expected == 0 or min(shares) < expected / 2:
    sys.exit("写っていないフレームがある。この録画は使わず、静止画をつなぐ形で撮る")
# 1/4 と 3/4 で、どれかの成分が 16 を越えて変わった画素の割合 (圧縮の揺らぎは数えない)
first, last = frames[0], frames[2]
moved = sum(1 for i in range(0, len(first), 3)
            if max(abs(a - b) for a, b in zip(first[i:i + 3], last[i:i + 3])) > 16) / (len(first) // 3)
print(f"1/4 と 3/4 で変わった画素 {moved:.1%}")
if moved < 0.001:
    print("写っているが、中央がほとんど動いていない。動きの証跡にはならない (静止画 1 枚で足りる)")
CHECK
```

**3 つのフレームのどれか 1 つでも静止画の半分に届かなければ、録画ごと使わない** (先頭だけ・途中だけ黒い録画もこれで外す)。
写っていれば連番に変換してつなぐ。録画は等間隔なので `-d` は一定でよい (15fps なら 67 ミリ秒)。**可逆の WebP は
大きくなる** — 5 秒・幅 720・15fps で 16〜21MB (実測) と、4MB の目安を大きく越える。越えたら fps を下げる・短くする・
SKILL.md「動きをエンコードする」の `-near_lossless` を使う:

```bash
rm -f frames/f.*.png && mkdir -p frames
ffmpeg -y -i motion.mov -vf "fps=15,scale=720:-1:flags=lanczos" frames/f.%04d.png
img2webp -loop 0 -d 67 frames/f.*.png -o motion.webp
```

## うまくいかないとき

| 症状 | 対処 |
| --- | --- |
| ウィンドウの一覧に目的のウィンドウが出ない | 一覧はいま画面に出ているウィンドウだけを返す。バックグラウンドで起動した (`nohup` 等) スケッチや、最小化・別の Space のウィンドウは出ない。前面に出してから取得し直す |
| `could not create image from window` | ウィンドウが画面から消えている (背面にあるだけなら撮れる)。いまの画面へ出して再実行する。`-R` へ逃げない |
| ウィンドウの一覧が空 / 撮れない | 画面収録の許可が要る。付与は GUI 操作なので代行せず人に頼む |
| `-V` の録画が黒い (終了コードは 0。同じ id の静止画は写る。比べる式が「写っていないフレームがある」で止まる) | `-V` がウィンドウの中身を写さなかった ([#4123](https://github.com/mokume-metal/mokume/issues/4123))。録り直さず、「ウィンドウの動きを撮る」の静止画をつなぐ形で撮る |
| `img2webp` が `dimension mismatched` で落ちる | フレームの大きさがそろっていない (シートが出た・大きさを変えた)。「ウィンドウの動きを撮る」のスクリプトは最大の大きさにそろえるので、それで撮り直す。自分でつなぐなら、同じ倍率で縮めて透明の余白でそろえる |
