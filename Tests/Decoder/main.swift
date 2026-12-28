import Foundation

// All 89 initial step indices, both signs, then a sequence split across calls.
var decoder = ADPCMDecoder()
for index in UInt8(0)...88 {
    for n in 0..<16 {
        decoder.reset(predictor: 0, stepIndex: index)
        print(decoder.decode([UInt8(n << 4)])[0])
    }
}
decoder.reset(predictor: 0, stepIndex: 0)
for frame in 0..<75 {
    let packet = (0..<128).map { UInt8(truncatingIfNeeded: ($0 + 128 * frame) * 61 + 27) }
    for sample in decoder.decode(packet) { print(sample) }
}
