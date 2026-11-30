// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
@testable import MokumeMac

extension SketchApplication {
    /// 検査が `didFinishLaunching()` で開いたウィンドウを閉じ、位置の自動保存の名前を外す。ウィンドウが無ければ何もしない。
    ///
    /// **ウィンドウを開く検査は、抜けるときに必ずこれを呼ぶ** (`defer`)。`willTerminate()` は駆動源を畳むだけで
    /// ウィンドウを閉じない — 本物のプロセスはその直後に終わるが、検査のプロセスは終わらないので、閉じないウィンドウは
    /// 画面に並んだまま AppKit が持ち続ける。逆にこれは駆動源 (画面のリフレッシュ・予備のタイマー) を畳まないので、
    /// 抜けるときは `willTerminate()` も呼ぶ — 閉じたウィンドウに駆動を残さない。
    func closeTestWindow() {
        window?.closeReleasingAutosaveName()
    }

    /// 生きているウィンドウから、作品のウィンドウの位置の自動保存の名前 (`WindowPlacement.autosaveName`) を外す。
    ///
    /// **名前が付くことを厳密に見る検査は、ウィンドウを開く前にこれを呼ぶ。** `await` を挟む検査は待つ間ウィンドウを
    /// 開いたままにし、その間に並んで走る検査のウィンドウには名前が付かない。呼んでから名前を確かめるまでを `await` を
    /// 挟まずに走らせれば、他の検査は間に割り込めない。名前を外される側の検査は名前を見ていない。
    static func releaseSketchWindowAutosaveName() {
        // `NSApp` は `NSApplication.shared` に最初に触れるまで nil なので、`shared` から読む
        for window in NSApplication.shared.windows where window.frameAutosaveName == WindowPlacement.autosaveName {
            window.setFrameAutosaveName("")
        }
    }
}

extension NSWindow {
    /// 位置の自動保存の名前を外してから閉じる。
    ///
    /// 名前 (`WindowPlacement.autosaveName`) はプロセスの中で 1 枚のウィンドウにしか付かず、2 枚目の
    /// `setFrameAutosaveName` は `false` を返して名前を付けない。名前はウィンドウを閉じても外れず、ウィンドウが
    /// 解放されるまで残る。検査のプロセスは終わらないので、残すと後に走る検査が開いたウィンドウに名前が付かない (#4237)。
    func closeReleasingAutosaveName() {
        setFrameAutosaveName("")
        close()
    }
}
