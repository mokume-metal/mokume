// SPDX-FileCopyrightText: 2026 mokume-metal
// SPDX-License-Identifier: MIT

/// GPU が投入を打ち切ったことにする検査の材料 (`RenderDevice.dropsNextSubmissionForTesting`)。
enum DroppedWorkFixture {
    /// #1812 の run 36463335392 で実際に届いた理由。
    static let victim =
        "Discarded (victim of GPU error/recovery) (00000005:kIOGPUCommandBufferCallbackErrorInnocentVictim)"
}
