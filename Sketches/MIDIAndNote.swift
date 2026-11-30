// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import mokume

/// 円をクリックすると、MIDI の出力へ C3 (ノート 60) を送る。同じ出力へ 120 BPM の MIDI クロックも送る (#1963 の作例 3)。
///
/// **見どころは、mokume が DAW を鳴らし、DAW のテンポを決める側に立つこと。** 円を押している間はノートオンを、
/// 離すとノートオフを送り、円が明るくなる。DAW の音源をこの出力に繋げば鳴り、DAW の「外部の MIDI クロックに同期」を
/// 入れれば 120 BPM で再生が進む。左右の矢印キーでテンポを 10 ずつ変えると、DAW のテンポもついてくる。
/// 左上の点は出力の状態で、送れるあいだ緑、出力先が無い・抜かれたあいだ灰色になる。
///
/// **出力と同じ名前の入力があれば、そこから受け直して拍を数える** (IAC バスのように、送ったものが同じ名前の
/// 入力に戻る出力先のとき)。下の 4 つの四角が受けた拍で進むので、送ったクロックが等間隔に届いていることが見える。
///
/// 出力先は `midiOutputs()` の最初の 1 台で、無ければ何も送らない。macOS だけで確かめるなら、Audio MIDI 設定の
/// IAC ドライバを有効にすると、IAC バスが出力と入力の両方に並ぶ。
///
/// **書き出しと台帳では回さない** (カタログの `reachesOutside`)。実物の出力を開くので、外の機材の様子が絵に入る。
/// 確認: ウィンドウで走らせ、円をクリックして DAW の音源が鳴ること、DAW が 120 BPM で追従すること。
final class MIDIAndNote: Sketch {
    static var settings: SketchSettings {
        SketchSettings(width: 960, height: 540, title: "midi and note")
    }

    /// 送るノート (C3)。
    private static let note = 60
    private static let radius: Float = 120

    private var output: MIDIOutput?
    private var input: MIDIPort?
    private var pressing = false

    func setup() {
        guard let device = midiOutputs().first else { return }
        output = createMIDIOutput(device)
        output?.startClock(bpm: 120)
        // 送ったものが同じ名前の入力に戻るなら、そこから受け直して拍を数える
        if let back = midiDevices().first(where: { $0.name == device.name }) { input = createMIDI(back) }
    }

    func draw() {
        background(18, 18, 24)
        noStroke()
        if pressing {
            fill(244, 204, 84)
        } else {
            fill(90, 110, 160)
        }
        circle(width / 2, height / 2 - 40, Self.radius * 2)

        // 受け直した拍。4 拍で 1 周し、いまの拍の四角が明るい
        if let beat = input?.beat {
            for index in 0..<4 {
                if index == beat % 4 {
                    fill(250, 250, 250)
                } else {
                    fill(70, 70, 84)
                }
                rect(width / 2 + Float(index - 2) * 60 + 8, height - 110, 44, 44)
            }
        }

        // 出力の状態
        if output?.state == .running {
            fill(96, 200, 120)
        } else {
            fill(90, 90, 100)
        }
        circle(28, 28, 16)
        fill(200, 200, 210)
        text("\(Int(output?.bpm ?? 0)) bpm", 48, 34)
    }

    func mousePressed() {
        let dx = mouseX - width / 2
        let dy = mouseY - (height / 2 - 40)
        guard dx * dx + dy * dy <= Self.radius * Self.radius else { return }
        pressing = true
        output?.send(.noteOn(channel: 1, note: Self.note, velocity: 100))
    }

    func mouseReleased() {
        guard pressing else { return }
        pressing = false
        output?.send(.noteOff(channel: 1, note: Self.note, velocity: 0))
    }

    func keyPressed() {
        guard let output else { return }
        if keyCode == .arrowRight { output.bpm = min(output.bpm + 10, 300) }
        if keyCode == .arrowLeft { output.bpm = max(output.bpm - 10, 30) }
    }
}
