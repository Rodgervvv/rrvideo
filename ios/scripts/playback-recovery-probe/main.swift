import Foundation

var failures = 0

func expect(_ actual: PlaybackRecoveryAction, _ expected: PlaybackRecoveryAction, _ name: String) {
    if actual == expected {
        print("  ✅ \(name)")
    } else {
        print("  ❌ \(name): got \(actual), want \(expected)")
        failures += 1
    }
}

let policy = PlaybackRecoveryPolicy(maxRetriesPerLine: 2, maxLineSwitches: 2)

print("== 原地重试上限 ==")
expect(policy.action(retries: 0, lineSwitches: 0, canSwitchLine: true), .retrySameEpisode, "首次失败先重试")
expect(policy.action(retries: 1, lineSwitches: 0, canSwitchLine: true), .retrySameEpisode, "第二次失败仍可重试")
expect(policy.action(retries: 2, lineSwitches: 0, canSwitchLine: true), .switchLine, "达到重试上限后换线路")

print("== 换线路上限 ==")
expect(policy.action(retries: 2, lineSwitches: 1, canSwitchLine: true), .switchLine, "第二次换线路允许")
expect(policy.action(retries: 2, lineSwitches: 2, canSwitchLine: true), .giveUp, "换线路达到上限后放弃")

print("== 边界 ==")
expect(policy.action(retries: 2, lineSwitches: 0, canSwitchLine: false), .giveUp, "没有下一条线路时放弃")
let zero = PlaybackRecoveryPolicy(maxRetriesPerLine: 0, maxLineSwitches: 0)
expect(zero.action(retries: 0, lineSwitches: 0, canSwitchLine: true), .giveUp, "零重试零换线路直接放弃")

let none = PlaybackRecoveryPolicy(maxRetriesPerLine: -1, maxLineSwitches: -1)
expect(none.action(retries: 0, lineSwitches: 0, canSwitchLine: true), .giveUp, "负数配置被钳到 0")

if failures > 0 {
    print("\(failures) 项失败")
    exit(1)
}
print("全部通过")
