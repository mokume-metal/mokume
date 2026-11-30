// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

import AppKit
@testable import MokumeMac

extension SketchApplication {
    /// 検査が `didFinishLaunching()` で開いたウィンドウを閉じ、位置の自動保存の名前を外す。ウィンドウが無ければ何もしない。
    ///
    /// **ウィンドウを開く検査は、抜けるときに必ずこれを呼ぶ** (`defer`)。`willTerminate()` は駆動源を畳むだけで
    /// ウィンドウを閉じない — 本物のプロセスはその直後に終わるが、検査のプロセスは終わらないので、閉じないウィンドウは
    /// 画面に並んだまま AppKit が持ち続ける。
    func closeTestWindow() {
        window?.closeReleasingAutosaveName()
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
