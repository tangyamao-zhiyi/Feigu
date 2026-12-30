import Foundation
import IOKit.hid
import AppKit
import IOKit.hidsystem

/// Send the Mac's output keys as a complete down/up pair. The foreground
/// player never receives a text key, and macOS owns the volume step and HUD.
enum MacSoundKey {
    case mute, louder, quieter
    private var code:Int {
        switch self {
        case .mute: return Int(NX_KEYTYPE_MUTE)
        case .louder: return Int(NX_KEYTYPE_SOUND_UP)
        case .quieter: return Int(NX_KEYTYPE_SOUND_DOWN)
        }
    }
    func events() -> (CGEvent,CGEvent)? {
        func make(_ state:Int) -> CGEvent? {
            let flags = state << 8
            return NSEvent.otherEvent(with:.systemDefined,location:.zero,
                modifierFlags:NSEvent.ModifierFlags(rawValue:UInt(flags)),
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:0,context:nil,
                subtype:Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS),data1:(code << 16) | flags,data2:-1)?.cgEvent
        }
        guard let down = make(Int(NX_KEYDOWN)), let up = make(Int(NX_KEYUP)) else { return nil }
        return (down,up)
    }
    func press() -> Bool {
        guard AXIsProcessTrusted(), let (down,up) = events() else { return false }
        down.post(tap:.cghidEventTap)
        up.post(tap:.cghidEventTap)
        return true
    }
}

// IOHIDManager is scheduled exclusively on the main run loop. Only the
// Chromecast is matched, before opening. No global event tap or key logging.
final class CenterKeyHID {
    private var manager:IOHIDManager?
    private var parser = CenterReport()
    var edge:((CenterReport.Edge,Double) -> Void)?
    private var generation = 0
    private func eventTime(_ stamp:UInt64) -> Double? {
        // Use hardware timing, so a blocked main loop cannot compress a
        // sustained hold into a tap. Drop stale or invalid input.
        let ticks = mach_absolute_time()
        var info = mach_timebase_info_data_t()
        guard stamp > 0, stamp <= ticks, mach_timebase_info(&info) == KERN_SUCCESS, info.denom != 0 else { return nil }
        let delay = Double(ticks-stamp) * Double(info.numer) / Double(info.denom) / 1e9
        return delay <= 0.5 ? uptime()-delay : nil
    }
    private func invalidatePress() {
        generation &+= 1
        parser = CenterReport()
        edge?(.cancel,uptime())
    }
    var otherButton:((String) -> Void)?
    var removed:(() -> Void)?
    var active:Bool { manager != nil }
    static func openDevice(testing:Bool, using open:(IOOptionBits)->IOReturn) -> IOReturn {
        // A shared handle is only safe in the dedicated foreground check.
        // Never weaken the exclusive requirement for live submissions.
        open(testing ? 0 : IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
    }
    func start(testing:Bool) -> String? {
        guard manager == nil else { return nil }
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault,0)
        IOHIDManagerSetDeviceMatching(mgr, [
            kIOHIDVendorIDKey:0x18D1, kIOHIDProductIDKey:0x9450,
            kIOHIDTransportKey:"Bluetooth Low Energy"
        ] as CFDictionary)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterInputReportWithTimeStampCallback(mgr,{ ctx,result,_,type,id,bytes,length,stamp in
            guard result == kIOReturnSuccess, type == kIOHIDReportTypeInput, let ctx,
                  id == 1 || id == 2, length > 0, length <= 12 else { return }
            let owner = Unmanaged<CenterKeyHID>.fromOpaque(ctx).takeUnretainedValue()
            guard owner.active else { return }
            let payload = Array(UnsafeBufferPointer(start:bytes,count:length))
            guard let time = owner.eventTime(stamp) else { owner.invalidatePress();return }
            if let change = owner.parser.accept(id:id,data:payload,at:time) {
                if change == .other {
                    let body = CenterReport.payload(id:id,data:payload)
                    // Show only this remote's single usage in a foreground
                    // test. Never write a history or include it in exports.
                    let bytes = body.map { String(format:"%02X",$0) }.joined(separator:" ")
                    owner.otherButton?("遥控器报告 \(id) · \(bytes)")
                }
                owner.edge?(change,time)
            }
        },context)
        let menuUsages = (0x41...0x45).map { usage in
            [kIOHIDElementUsagePageKey:Int(kHIDPage_Consumer), kIOHIDElementUsageKey:usage]
        }
        IOHIDManagerSetInputValueMatchingMultiple(mgr,menuUsages as CFArray)
        IOHIDManagerRegisterInputValueCallback(mgr,{ ctx,result,_,value in
            guard result == kIOReturnSuccess, let ctx else { return }
            let owner = Unmanaged<CenterKeyHID>.fromOpaque(ctx).takeUnretainedValue()
            let element = IOHIDValueGetElement(value)
            let id = IOHIDElementGetReportID(element)
            let usage = IOHIDElementGetUsage(element)
            guard owner.active, id == 1 || id == 2,
                  IOHIDElementGetUsagePage(element) == kHIDPage_Consumer,
                  id == 1 ? (0x41...0x45).contains(usage) : usage == 0x41 else { return }
            let bit = IOHIDValueGetIntegerValue(value)
            let stamp = IOHIDValueGetTimeStamp(value)
            let generation = owner.generation
            // Give a full report priority over its decoded element.
            DispatchQueue.main.asyncAfter(deadline:.now()+0.025) { [weak owner] in
                guard let owner, owner.active, generation == owner.generation else { return }
                let edge = id == 1 ? owner.parser.menuElement(bit,usage:usage,id:id) : owner.parser.menuPick(bit,id:id)
                guard let change = edge else { return }
                guard let time = owner.eventTime(stamp) else { owner.invalidatePress();return }
                owner.edge?(change,time)
            }
        },context)
        IOHIDManagerRegisterDeviceMatchingCallback(mgr,{ ctx,_,_,_ in
            guard let ctx else { return }
            let owner = Unmanaged<CenterKeyHID>.fromOpaque(ctx).takeUnretainedValue()
            guard let current = owner.manager, let devices = IOHIDManagerCopyDevices(current),
                  CFSetGetCount(devices) != 1 else { return }
            owner.invalidatePress()
            owner.stop()
            owner.removed?()
        },context)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr,{ ctx,_,_,_ in
            guard let ctx else { return }
            let owner = Unmanaged<CenterKeyHID>.fromOpaque(ctx).takeUnretainedValue()
            guard owner.active else { return }
            owner.invalidatePress()
            let generation = owner.generation
            DispatchQueue.main.async { [weak owner] in
                guard let owner, owner.generation == generation else { return }
                owner.stop()
                owner.removed?()
            }
        },context)
        IOHIDManagerScheduleWithRunLoop(mgr,CFRunLoopGetMain(),CFRunLoopMode.commonModes.rawValue)
        manager = mgr
        let result = Self.openDevice(testing:testing) { IOHIDManagerOpen(mgr,$0) }
        guard result == kIOReturnSuccess else {
            stop()
            if !testing && result == kIOReturnNotPrivileged {
                return "系统拒绝独占按键。为防误按回车，中键未启用。可关闭发送做前台测试。"
            }
            return String(format:"未能接入中键（%08X），请检查输入监控权限",UInt32(bitPattern:result))
        }
        guard let devices = IOHIDManagerCopyDevices(mgr), CFSetGetCount(devices) == 1 else {
            stop()
            return "未找到唯一的 Chromecast 按键设备"
        }
        return nil
    }
    func stop() {
        guard let mgr = manager else { return }
        generation &+= 1
        manager = nil
        parser = CenterReport()
        IOHIDManagerUnscheduleFromRunLoop(mgr,CFRunLoopGetMain(),CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(mgr,0)
    }
}
