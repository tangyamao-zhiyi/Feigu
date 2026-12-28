
// Same-file extension for this test executable only. Use the real ATVV decoder.
extension BluetoothManager {
    func connectFake(_ id:UUID) {
        queue.sync {
            targetID = id
            running = true
            linked = true
            session.send = { _,_ in true }
            session.control(Data([0x0B,1,0,2,3,0,247]),at:0)
            refresh()
        }
    }
    func disconnectFake() { queue.sync { resetPeripheral(); refresh() } }
    func pairingLossFake(_ id:UUID)->Bool { queue.sync { stopAfterPairingChange(id) } }
    func step(_ t:Double) { queue.sync { session.tick(at:t); refresh() } }
    func blackTap(_ t:Double) {
        queue.sync {
            session.control(Data([4,3,2,25]),at:t)
            session.control(Data([0,2]),at:t+0.18)
            refresh()
        }
    }
    func simulateAudio(white:Bool,at t:Double) {
        queue.sync {
            session.control(white ? Data([4,0,2,0]) : Data([4,3,2,25]),at:t)
            for i in 0..<32 {
                session.audio(Data(repeating:0x19,count:128),at:t+0.05+Double(i)*0.016)
            }
            if !white { session.control(Data([0,2]),at:t+0.57) }
            refresh()
        }
    }
    func flush() { queue.sync {}; audioWriter.sync {}; queue.sync {} }
    func skyStart(_ t:Double) {
        queue.sync {
            session.control(Data([4,3,2,25]),at:t)
            for i in 0..<30 { session.audio(Data(repeating:0x19,count:128),at:t+0.05+Double(i)*0.016) }
        }
    }
    func skyRelease(_ t:Double) { queue.sync { session.control(Data([0,2]),at:t+0.70) } }
    func skyFrame(_ t:Double,preroll:Bool = false) {
        queue.sync { session.audio(Data(repeating:preroll ? 0x19 : 0x61,count:128),at:t+(preroll ? 0.535 : 0.56)) }
    }
    var armed:Bool { queue.sync { whiteRecorder != nil && session.centerRecords && utterance.enabled && !centerCheck && !session.centerTest } }
    var off:Bool { queue.sync { whiteRecorder == nil && !session.centerRecords && !utterance.enabled } }
    var recording:Bool { queue.sync { session.recordingLatched } }
}
