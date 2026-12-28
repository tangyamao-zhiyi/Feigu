import Accelerate
import Foundation

/// Preview only. The BLE queue and the original PCM never pass through this filter.
enum SpeechFilter {
    static func process(_ samples: [Int16], rate: Int) -> [Int16] {
        guard rate == 16000 || rate == 8000, samples.count >= rate / 10 else { return samples }
        let n = rate == 16000 ? 512 : 256
        let hop = n/2
        let bins = hop+1
        let logN = vDSP_Length(n.trailingZeroBitCount)
        guard let fft = vDSP_create_fftsetup(logN, FFTRadix(kFFTRadix2)) else { return samples }
        defer { vDSP_destroy_fftsetup(fft) }

        let window = (0..<n).map { sin(Float.pi * (Float($0) + 0.5) / Float(n)) }
        var re = [Float](repeating:0,count:n)
        var im = re
        var power = [Float](repeating:0,count:bins)
        func transform(_ direction:FFTDirection) {
            re.withUnsafeMutableBufferPointer { r in
                im.withUnsafeMutableBufferPointer { i in
                    var z = DSPSplitComplex(realp:r.baseAddress!,imagp:i.baseAddress!)
                    vDSP_fft_zip(fft,&z,1,logN,direction)
                }
            }
        }
        func analyze(_ offset:Int) {
            for k in 0..<n {
                let index = offset+k
                re[k] = samples.indices.contains(index) ? Float(samples[index])*window[k] : 0
                im[k] = 0
            }
            transform(FFTDirection(FFT_FORWARD))
            for k in 0..<bins { power[k] = re[k]*re[k] + im[k]*im[k] }
        }
        // A quiet percentile of windows spread across the clip. No requirement
        // to start with silence. Limit narrow peaks so a sustained vowel survives.
        let probes = min(256,1+(samples.count-n)/hop)
        var spectrum = [[Float]](repeating:[],count:bins)
        for j in 0..<probes {
            analyze(j*(samples.count-n)/max(1,probes-1))
            for k in 0..<bins { spectrum[k].append(power[k]) }
        }
        let raw = spectrum.map { $0.sorted()[probes/5] * 4.48 }
        var floorPower = [Float](repeating:0,count:bins)
        for k in 0..<bins {
            let around = raw[max(0,k-6)...min(hop,k+6)].sorted()
            let median = around[around.count/2]
            floorPower[k] = max(1, min(raw[k], 2*median)*0.65 + 0.35*median)
        }

        var gains = [Float](repeating:1,count:bins)
        var out = [Float](repeating:0,count:samples.count)
        for offset in stride(from:-hop,to:samples.count,by:hop) {
            analyze(offset)
            for k in 0..<bins {
                let left = max(0,k-1), right = min(hop,k+1)
                let energy = power[left]+2*power[k]+power[right]
                let noise = floorPower[left]+2*floorPower[k]+floorPower[right]
                // Smooth spectral gain, no hard noise gate or peak normalization.
                let ratio = energy / noise
                let target = min(1,max(0.26,(ratio-1.0)/(ratio+0.6)))
                let blend: Float = target > gains[k] ? 0.92 : 0.46
                gains[k] += blend*(target-gains[k])
            }
            for k in 0..<bins {
                let freq = Float(k*rate)/Float(n)
                let f2 = freq*freq
                let highPass = f2 / sqrt(f2*f2 + 80*80*80*80)
                let gain = highPass * (gains[max(0,k-1)]+2*gains[k]+gains[min(hop,k+1)]) * 0.25
                re[k] *= gain
                im[k] *= gain
                if k != 0 && k != hop { re[n-k] *= gain; im[n-k] *= gain }
            }
            transform(FFTDirection(FFT_INVERSE))
            // Squared sine windows at 50% overlap sum to unity, including both edges.
            for k in max(0,-offset)..<min(n,samples.count-offset) {
                out[offset+k] += re[k] * window[k] / Float(n)
            }
        }
        let peak = out.reduce(Float(0)) { max($0, abs($1)) }
        let scale = min(1,32750 / max(1,peak))
        return out.map { Int16(clamping:Int(($0*scale).rounded())) }
    }
}
