import Foundation

struct Metrics {
    var sid: UInt8 = 0
    var rate = 0
    var start = 0.0
    var first: Double?
    var last: Double?
    var stop: Double?
    var gap = 0.0
    var notifications = 0
    var frames = 0
    var samples = 0
    var peak = 0
    var recentPeak = 0
    var clipped = 0
    var span: Double { (last ?? 0) - (first ?? 0) }
    var pcm: Double { rate > 0 ? Double(samples) / Double(rate) : 0 }
    var issue: String? {
        guard let stop, let last, let first else { return "缺少完整音频帧。" }
        if frames != notifications { return "有通知未成功解码。" }
        if peak == 0 { return "音频全为零。" }
        if pcm < 0.50 { return "收音时间少于半秒。" }
        if gap > 0.12 { return "最大帧间隔超过 120 毫秒。" }
        if stop - last > 0.25 { return "末帧距停止通知 \(Int((stop-last)*1000)) 毫秒，超过 250 毫秒。" }
        if first - start > 1.5 { return "等待首帧超过 1.5 秒。" }
        if abs(pcm - span) > max(0.10,span * 0.02) { return "解码时长与收音跨度偏差过大。" }
        return nil
    }
    var good: Bool { issue == nil }
}

// A hold-to-talk transport, independent of input methods and of any consumer.
final class RemoteAudioManager {
    enum Phase { case idle, waiting, receiving }
    private var codec = ATVVProtocol()
    let log: DiagnosticLogger
    private(set) var ready = false
    private(set) var phase: Phase = .idle
    private(set) var metrics = Metrics()
    private(set) var streak = 0
    private(set) var bestStreak = 0
    private(set) var passedLong = false
    private(set) var lastReason = ""
    private var nextExtend = 0.0
    private var awaitingClose: (id: UInt8, deadline: Double)?
    var onStart: ((Int) -> Void)?
    static let centerHoldSeconds:Double = 3
    static let centerTapSeconds:ClosedRange<Double> = 0.04...0.60
    var onCenterTap:((Double) -> Void)?
    private var nextTap = 0.0
    var onCenterHold:(() -> Void)?
    var centerRecords = false
    var centerTest = false {
        didSet {
            if oldValue != centerTest {
                testTapCount = 0
                lastTapCheck = nil
            }
        }
    }
    private var testTapCount = 0
    private(set) var lastTapCheck:String?
    // One user recording may span several host-initiated ATVV streams.
    // Only the explicit white-key recording mode can own this state.
    private struct WhiteTake {
        var muteDown:Double?
        var resumeAt:Double?
        var resumedAt:Double?
        var retries = 0
    }
    private var take:WhiteTake?
    var recordingLatched:Bool { take != nil }
    var recordingNotice:String? {
        guard let take else { return nil }
        if take.muteDown != nil { return "静音键按满 2 秒将停止并保存" }
        if take.resumeAt != nil || (centerStream && openUntil != nil) || take.resumedAt != nil {
            return "正在恢复收音 · 请稍候"
        }
        if !centerStream || metrics.first == nil { return "白键可以松开了 · 等待麦克风就绪" }
        return "正在录音 · 长按静音键 2 秒停止并保存"
    }
    private static let recordingHold:Double = 2
    private var holdSeconds:Double { centerRecords && !centerTest ? Self.recordingHold : Self.centerHoldSeconds }
    private var centerAction:String { centerTest ? "测试收音" : centerRecords ? "开始本地录音" : "启动 Skydive" }
    private(set) var centerTestSummary = ""
    var onCenterNoAudio:(() -> Void)?
    var onPCM: (([Int16]) -> Void)?
    var onRecordingSync:(() -> Void)?
    var onEnd: ((String) -> Void)?
    var send: ((Data, String) -> Bool)?
    init(log: DiagnosticLogger) { self.log = log }
    var capabilitiesRequest: Data { codec.getCapabilitiesCommand }

    // Only an authenticated center-down from the remote's HID interface can
    // arm a host-requested ATVV stream. A black-key stream is always separate.
    private var centerDown:Double?
    private var openUntil:Double?
    private var closeUntil:Double?
    private static let closeTimeout = 1.5
    // A0 / 26.2 may report STOP(02) just before the HID key-up. Pair the
    // two channels only for diagnostics, never for AI delivery.
    private static let pairingWindow = 0.45
    private var remoteStopAt:Double?
    private var canPairButtonStop:Bool {
        centerTest && codec.capabilities?.frameSize == 160 && metrics.sid == 0
    }
    private var blockedUntil = 0.0
    private(set) var centerStream = false
    private(set) var centerStatus = ""
    var centerBusy:Bool { centerDown != nil || centerStream || openUntil != nil || recordingLatched }

    func center(_ edge:CenterReport.Edge, at t:Double) {
        lastTapCheck = nil
        switch edge {
        case .ringDown, .ringUp, .ringCancelled, .bottomDown, .bottomUp, .zoom, .zoomUp: return
        case .homeDown, .shortcut, .shortcutHeld, .ignoredShortcut, .netflixHeld, .backDown, .backUp, .backCancelled: return
        case .muteDown:
            if recordingLatched && take?.muteDown == nil { take?.muteDown = t }
        case .muteUp:
            guard let down = take?.muteDown else { return }
            take?.muteDown = nil
            if t >= down + Self.recordingHold { stopWhiteRecording(at:t) }
            else { centerStatus = "静音键未按满 2 秒 · 继续录音" }
        case .other:
            if !centerBusy { centerStatus = "收到其他按键，未开麦" }
        case .down:
            guard ready, phase == .idle, !centerBusy, t >= blockedUntil else {
                if !centerBusy { centerStatus = "请等上次收音结束再按" }
                return
            }
            centerDown = t
            centerTestSummary = "未收到中键音频"
            centerStatus = "按住白色中键 · \(Int(holdSeconds)) 秒后\(centerAction)"
        case .cancel:
            abortCenter(at:t,reason:"按键中断，已取消")
        case .up, .quickUp:
            guard let down = centerDown else { return }
            centerDown = nil
            if centerRecords && !centerTest && ready && phase == .idle && t >= down + holdSeconds && t-down < 180 {
                startWhiteRecording(at:t)
                return
            }
            if let stop = remoteStopAt {
                let matched = canPairButtonStop && t >= down + Self.centerHoldSeconds &&
                    abs(stop - t) <= Self.pairingWindow
                finish(matched ? "release" : "center_interrupted",stop,close:false)
                return
            }
            if openUntil != nil { abortCenter(at:t,reason:"未等到开麦，已取消");return }
            guard centerStream else {
                // A release can arrive between the deadline and the next
                // watchdog tick. Activate once, never reopen a released mic.
                if ready, phase == .idle, t >= down + Self.centerHoldSeconds, t - down < 180 {
                    onCenterHold?()
                    onCenterNoAudio?()
                    centerStatus = "已按满 3 秒 · 已松开，未收音"
                } else {
                    finishTap(down:down,up:t,fullQuickPair:edge == .quickUp)
                }
                return
            }
            guard let bytes = try? codec.micCloseCommand(streamID:metrics.sid),
                  send?(bytes,"center_close") == true else {
                abortCenter(at:t,reason:"关麦请求失败，未发送")
                return
            }
            closeUntil = t + Self.closeTimeout
            centerStatus = "中键已松开，正在关麦"
        }
    }
    private func finishTap(down:Double,up:Double,fullQuickPair:Bool) {
        let minimum = fullQuickPair ? CenterReport.quickMinimum : Self.centerTapSeconds.lowerBound
        let duration = String(format:"%.0f 毫秒",(up-down)*1000)
        let failure:String?
        if !ready || phase != .idle { failure = "收音未结束" }
        else if down < nextTap { failure = "重复按下，间隔至少半秒" }
        else if !up.isFinite || up < down + minimum { failure = "按得太短" }
        else if up > down + Self.centerTapSeconds.upperBound { failure = "按得过长" }
        else { failure = nil }
        if let failure {
            centerStatus = "白键忽略 \(duration) · \(failure)"
        } else {
            nextTap = up + 0.5
            if centerTest { testTapCount += 1 }
            centerStatus = centerTest ? "白键短按 ✓ \(testTapCount) 次 · \(duration)" : "已识别中键短按"
        }
        if centerTest { lastTapCheck = centerStatus }
        if failure == nil { onCenterTap?(down) }
    }
    private func startWhiteRecording(at t:Double) {
        centerDown = nil
        take = WhiteTake()
        requestOpen(at:t)
    }
    func stopWhiteRecording(at t:Double) {
        guard recordingLatched else { return }
        if centerStream {
            finish("release",t,close:take?.resumeAt == nil)
        } else {
            abortCenter(at:t,reason:"开麦前已停止 · 未保存")
        }
    }
    func abortCenter(at t:Double, reason:String) {
        guard centerBusy else { return }
        if centerTest && !centerStream { centerTestSummary = reason }
        centerDown = nil
        if openUntil != nil && !centerStream {
            onCenterNoAudio?()
            if let cmd = try? codec.micCloseCommand(streamID:0) { _ = send?(cmd,"cancel_open") }
            openUntil = nil
            blockedUntil = t + 1.5
        }
        if centerStream { finish("center_cancelled",t,close:remoteStopAt == nil && take?.resumeAt == nil) }
        take = nil
        centerStatus = reason
    }
    private func tickRecording(_ t:Double) {
        if let down = take?.muteDown {
            let left = down + Self.recordingHold - t
            if left <= 0 { stopWhiteRecording(at:t);return }
            centerStatus = "按住静音键 · \(Int(ceil(left))) 秒后停止并保存"
        }
        if let deadline = openUntil, t >= deadline {
            guard take?.retries == 0 else { abortCenter(at:t,reason:"开麦超时，录音已停止");return }
            take?.resumeAt = t
        }
        if let resume = take?.resumeAt, t >= resume {
            guard let attempts = take?.retries, attempts < 2 else {
                abortCenter(at:t,reason:"遥控器反复停麦，录音已停止")
                return
            }
            take?.retries = attempts + 1
            take?.resumeAt = nil
            requestOpen(at:t)
        }
    }
    private func centerTick(_ t:Double) {
        if recordingLatched { tickRecording(t); return }
        if let stop = remoteStopAt {
            if t - stop > Self.pairingWindow { finish("center_interrupted",stop,close:false) }
            return
        }
        if let limit = closeUntil {
            if t >= limit { abortCenter(at:t,reason:"未确认关麦，已取消") }
            return
        }
        guard let down = centerDown else { return }
        if t - down >= 180 { abortCenter(at:t,reason:"中键超时，已取消");return }
        if let limit = openUntil {
            if t >= limit { abortCenter(at:t,reason:"遥控器未响应中键开麦") }
            return
        }
        guard !centerStream, ready, phase == .idle else { return }
        let remaining = down + holdSeconds - t
        guard remaining <= 0 else {
            centerStatus = "按住白色中键 · \(Int(ceil(remaining))) 秒后\(centerAction)"
            return
        }
        if centerRecords && !centerTest { startWhiteRecording(at:t); return }
        onCenterHold?()
        requestOpen(at:t)
    }
    private func requestOpen(at t:Double) {
        codec.prepareForAudioStream()
        guard let bytes = try? codec.micOpenCommand(), send?(bytes,"center_open") == true else {
            if recordingLatched { abortCenter(at:t,reason:"未能请求开麦，录音已停止");return }
            centerDown = nil
            onCenterNoAudio?()
            centerStatus = "未能请求开麦"
            if centerTest { centerTestSummary = centerStatus }
            return
        }
        openUntil = t+1.6
        centerStatus = recordingLatched ? (centerStream ? "正在恢复收音" : "已按满 2 秒 · 可以松手，等待开麦") : "已按满 3 秒 · 等待遥控器开麦"
    }

    func control(_ data: Data, at t: Double) {
        // v1 STOP without a reason must not inherit the upstream parser's 0 default.
        if data.first == 0 && data.count < 2 {
            log.record(t, "invalid_stop")
            finish("malformed_stop", t, close: true)
            return
        }
        switch codec.parseControl(data) {
        case .capabilities(let caps):
            guard !ready else { log.record(t,"duplicate_caps"); return }
            guard caps.version == .v10, caps.interactionModel == 3,
                  (try? codec.acceptCapabilities(caps)) != nil else {
                log.record(t,"unsupported_caps",0,"model=\(caps.interactionModel) codecs=\(caps.codecs)")
                return
            }
            ready = true
            log.record(t,"ready",0,"v=1.0 model=3 frame=\(caps.frameSize) codecs=\(caps.codecs)")
        case .audioStart(let reason, let format, let id):
            guard ready, data.count >= 4,
                  let caps = codec.capabilities, caps.codecs & format.rawValue != 0 else {
                log.record(t,"ignored_start",id,"reason=\(reason)")
                return
            }
            if recordingLatched && centerStream && reason == 0 && id == 0,
               let deadline = openUntil, t < deadline {
                guard format.sampleRate == metrics.rate else { finish("rate_changed",t,close:true);return }
                openUntil = nil
                codec.beginAudioStream(codec:format)
                take?.resumedAt = t
                onRecordingSync?()
                nextExtend = t + 4
                centerStatus = "已重新开麦 · 等待声音"
                log.record(t,"recording_resumed",id)
                return
            }
            if phase != .idle && metrics.sid == id && !(recordingLatched && reason == 3) {
                log.record(t,"duplicate_start",id); return
            }
            if reason == 0 {
                guard id == 0, let limit = openUntil, t < limit, centerDown != nil || recordingLatched, phase == .idle else {
                    if id == 0, let bytes = try? codec.micCloseCommand(streamID:0) { _ = send?(bytes,"reject_open") }
                    log.record(t,"rejected_host_stream",id)
                    return
                }
                openUntil = nil
                centerStream = true
                centerStatus = centerTest ? "中键测试收音中 · 不保存" : centerRecords ? "已开麦 · 等待声音" : "白色中键 · 已开麦"
            } else if reason == 3 {
                if centerBusy {
                    abortCenter(at:t,reason:"两个按键同时操作，已取消")
                    if let bytes = try? codec.micCloseCommand(streamID:id) { _ = send?(bytes,"conflict") }
                    return
                }
                centerStatus = ""
            } else {
                log.record(t,"ignored_start",id,"reason=\(reason)")
                return
            }
            if phase != .idle { finish("superseded", t, close:false) }
            awaitingClose = nil
            codec.beginAudioStream(codec:format)
            metrics = Metrics(sid:id,rate:format.sampleRate,start:t)
            onStart?(format.sampleRate)
            phase = .waiting
            lastReason = ""
            nextExtend = t + 4
            log.record(t,"start",id,"reason=\(reason) rate=\(format.sampleRate) state=waiting")
        case .audioSync(let format, let seq, let predictor, let index):
            guard ready else { return }
            if phase != .idle && format.sampleRate != metrics.rate {
                finish("rate_changed", t, close:true)
                return
            }
            codec.applyAudioSync(codec:format,sequence:seq,predictor:predictor,stepIndex:index)
            if recordingLatched && centerStream { onRecordingSync?() }
            log.record(t,"sync",phase == .idle ? 0 : metrics.sid,"seq=\(seq)")
        case .audioStop(let reason):
            if phase == .idle {
                log.record(t,awaitingClose == nil ? "late_stop" : "stop_after_close",
                           awaitingClose?.id ?? metrics.sid,"reason=\(reason)")
                if reason == 0 { awaitingClose = nil }
                return
            }
            let why: [UInt8:String] = [0:"external_close",2:"release",4:"remote_restart",
                                      8:"remote_timeout",16:"notify_disabled",128:"remote_other"]
            log.record(t,"stop_rx",metrics.sid,"reason=\(reason)")
            if centerStream {
                // A0 can close the host stream on a button release. Keep the
                // writer open, reject stale PCM and require a new START.
                if recordingLatched && (reason == 2 || reason == 8) {
                    if take?.resumeAt != nil || openUntil != nil { return }
                    codec.endAudioStream()
                    take?.resumeAt = t + 0.08
                    centerStatus = "遥控器停麦 · 正在恢复收音"
                    return
                }
                if reason == 2, canPairButtonStop {
                    if remoteStopAt != nil { return }
                    if centerDown != nil && closeUntil == nil {
                        remoteStopAt = t
                        centerStatus = "遥控器已停麦，正在核对中键松开"
                        return
                    }
                    if let limit = closeUntil, centerDown == nil,
                       abs(t - (limit - Self.closeTimeout)) <= Self.pairingWindow {
                        finish("release",t,close:false)
                        return
                    }
                }
                let released = reason == 0 && closeUntil.map { t <= $0 } == true && centerDown == nil
                finish(released ? "release" : "center_interrupted", t, close:false)
                return
            }
            finish(why[reason] ?? "unknown_stop", t, close:false)
        case .micOpenError(let code):
            log.record(t,"remote_error",0,"code=\(code)")
            if openUntil != nil { abortCenter(at:t,reason:String(format:"遥控器拒绝开麦 · %04X",code)) }
        case .startSearch: log.record(t,"ignored_search")
        case .unknown: log.record(t,"unknown_control",0,"length=\(data.count)")
        }
    }
    func audio(_ data: Data, at t: Double) {
        guard closeUntil == nil, remoteStopAt == nil, take?.resumeAt == nil, openUntil == nil else { return }
        guard phase != .idle else {
            log.record(t,"out_of_session",0,"bytes=\(data.count)")
            return
        }
        let detail = "n=\(metrics.notifications + 1) bytes=\(data.count)"
        if let why = expiry(t) {
            metrics.notifications += 1
            log.record(t,"late_packet",metrics.sid,detail)
            finish(why, t, close:true)
            return
        }
        metrics.notifications += 1
        guard let decoded = codec.decodeAudio(data), !decoded.samples.isEmpty else {
            log.record(t,"invalid_packet",metrics.sid,detail)
            return
        }
        if recordingLatched && (metrics.first == nil || take?.resumedAt != nil) {
            take?.resumedAt = nil
            take?.retries = 0
            centerStatus = "正在本地录音 · 长按静音键 2 秒保存"
        }
        if let last = metrics.last { metrics.gap = max(metrics.gap,t-last) }
        else {
            metrics.first = t
            phase = .receiving
            log.record(t,"receiving",metrics.sid,"first_ms=\(Int((t-metrics.start)*1000))")
        }
        metrics.last = t
        metrics.frames += 1
        metrics.samples += decoded.samples.count
        var peak = 0
        for sample in decoded.samples {
            let n = abs(Int(sample))
            peak = max(peak,n)
            if n >= 32760 { metrics.clipped += 1 }
        }
        onPCM?(decoded.samples)
        metrics.recentPeak = peak
        metrics.peak = max(metrics.peak,peak)
        log.record(t,"packet",metrics.sid,"\(detail) samples=\(decoded.samples.count)")
    }
    private func expiry(_ t: Double) -> String? {
        if let resume = take?.resumedAt { return t-resume >= 1.5 ? "no_resume_audio" : nil }
        if let last = metrics.last {
            return t-last >= 1.0 ? "packet_gap" : nil
        }
        if t-metrics.start >= 1.5 {
            return metrics.notifications == 0 ? "no_first_notification" : "no_decodable_frame"
        }
        return nil
    }
    func tick(at t: Double) {
        centerTick(t)
        if closeUntil != nil || remoteStopAt != nil || take?.resumeAt != nil || openUntil != nil { return }
        if let pending = awaitingClose, t >= pending.deadline {
            log.record(t,"close_unconfirmed",pending.id)
            awaitingClose = nil
        }
        guard phase != .idle else { return }
        if let why = expiry(t) {
            // Some remotes report button-up just over one second after the
            // last packet. Wait only for STOP. Never accept late audio or
            // extend a stalled stream, and never infer release from silence.
            if why == "packet_gap", let last = metrics.last, t-last < 1.20 { return }
            finish(why, t, close:true)
            return
        }
        if t >= nextExtend {
            let id = metrics.sid
            guard let bytes = try? codec.keepAliveCommand(streamID:id),
                  send?(bytes,"extend") == true else {
                finish("extend_failed",t,close:true)
                return
            }
            log.record(t,"extend_sent",id)
            nextExtend = t + 4
        }
    }
    func finish(_ reason: String, _ t: Double, close: Bool) {
        guard phase != .idle else { return }
        phase = .idle
        lastReason = reason
        metrics.stop = t
        let m = metrics
        let success = reason == "release" && m.good
        streak = success ? streak + 1 : 0
        bestStreak = max(streak,bestStreak)
        let long = success && m.span >= 60 && m.pcm >= 60
        passedLong = passedLong || long
        if let last = m.last { log.record(t,"tail",m.sid,"ms=\(Int((t-last)*1000))") }
        log.record(t,"end",m.sid,
          "reason=\(reason) notifications=\(m.notifications) frames=\(m.frames) samples=\(m.samples) span_ms=\(Int(m.span*1000)) pcm_ms=\(Int(m.pcm*1000)) max_gap_ms=\(Int(m.gap*1000)) clipped=\(m.clipped) signal=\(m.peak>0) streak=\(streak) long=\(long)")
        if close, let bytes = try? codec.micCloseCommand(streamID:m.sid) {
            if send?(bytes,"close") == true {
                awaitingClose = (m.sid,t+1)
                log.record(t,"close_sent",m.sid,"cause=\(reason)")
            } else { log.record(t,"close_failed",m.sid,"cause=\(reason)") }
        }
        codec.endAudioStream()
        if centerStream {
            centerTestSummary = "中键长按 " + String(format:"%.2f 秒 · %d/%d 帧",m.pcm,m.frames,m.notifications)
                + (reason == "release" ? " · 已关麦" : " · 收音中断")
            centerStatus = reason == "release" ? "白色中键已松开 · 已确认关麦" : "中键收音中止 · 未发送"
            if recordingLatched {
                centerStatus = reason == "release" ? "本地录音已停止" : "录音中断 · 未发送"
                take = nil
                openUntil = nil
            }
            centerStream = false
            centerDown = nil
            remoteStopAt = nil
            closeUntil = nil
            if reason != "release" { blockedUntil = t + 1.5 }
        }
        onEnd?(reason)
    }
    func disconnected(at t: Double) {
        finish("disconnected",t,close:false)
        take = nil
        centerDown = nil
        openUntil = nil
        closeUntil = nil
        remoteStopAt = nil
        blockedUntil = 0
        centerStatus = ""
        centerTest = false
        centerTestSummary = ""
        streak = 0
        ready = false
        awaitingClose = nil
        codec = ATVVProtocol()
        log.record(t,"transport_reset")
    }
}
