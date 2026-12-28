import Foundation

// Run against command-line language defaults, without changing saved settings.
let english = CommandLine.arguments.last == "en"
let pairs = [
    ("飞咕 · 0.3.58", "Feigu · 0.3.58"),
    ("连接与授权", "Connection & permissions"),
    ("设备和权限已就绪", "Device & permissions ready"),
    ("A0 · 固件 26.2 · HID 0x0110 · 已匹配", "A0 · Firmware 26.2 · HID 0x0110 · Matched"),
    ("长按黑键", "Hold Black"),
    ("已保存 · 录音-123.wav", "Saved · 录音-123.wav"),
    ("短按白键", "Tap White"),
    ("已撤销一段听写 · 还可撤销 3 段", "Dictation undone · 3 left"),
    ("信号源 1 秒", "Input · 1s"),
    ("进入 Skydive 语音", "Start Skydive"),
    ("请在 Skydive 选择「飞咕 · 遥控器麦克风」", "Select “飞咕 · 遥控器麦克风” in Skydive"),
    ("1.0 / 90 秒", "1.0 / 90 s"),
    ("自定义文件名.wav", "自定义文件名.wav")
]
for (zh, en) in pairs {
    let result = fg(zh)
    precondition(result == (english ? en : zh), "Unexpected label: \(result)")
}
for (source, target) in FeiguLanguage.labels {
    precondition(source.components(separatedBy: "{}").count == target.components(separatedBy: "{}").count)
    precondition(!target.isEmpty)
}
print("PASS \(pairs.count) interface checks (\(FeiguLanguage.current)), \(FeiguLanguage.labels.count) labels validated")
