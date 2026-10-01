import CoreAudio
import Foundation

/// Real-time safe gain stage shared between the UI and a HAL IO thread.
///
/// State lives in a raw buffer of aligned 32-bit floats; single-word loads and stores are
/// atomic on Apple silicon and x86-64, so the IO thread never takes a lock or allocates.
final class TapRenderer: @unchecked Sendable {
    private enum Slot: Int, CaseIterable { case targetGain, currentGain, peak, inputStreamOffset, targetDuck, currentDuck }

    /// Per-sample step for the duck fade: ~250 ms end to end at 48 kHz.
    private static let duckStep: Float = 1 / 12_000

    private let state: UnsafeMutablePointer<Float>

    init(gain: Float = 1) {
        state = .allocate(capacity: Slot.allCases.count)
        state.initialize(repeating: 0, count: Slot.allCases.count)
        state[Slot.targetGain.rawValue] = gain
        state[Slot.currentGain.rawValue] = gain
        state[Slot.targetDuck.rawValue] = 1
        state[Slot.currentDuck.rawValue] = 1
    }

    deinit { state.deallocate() }

    /// Linear gain the renderer ramps towards. 0 = silent, 1 = unity, >1 = boost (soft-limited).
    var gain: Float {
        get { state[Slot.targetGain.rawValue] }
        set { state[Slot.targetGain.rawValue] = max(0, newValue) }
    }

    /// Extra attenuation applied on top of `gain`, faded slowly (used to lower apps during calls).
    var duck: Float {
        get { state[Slot.targetDuck.rawValue] }
        set { state[Slot.targetDuck.rawValue] = min(max(newValue, 0), 1) }
    }

    /// Number of leading input streams that belong to the physical device, not the tap.
    var inputStreamOffset: Int {
        get { Int(state[Slot.inputStreamOffset.rawValue]) }
        set { state[Slot.inputStreamOffset.rawValue] = Float(newValue) }
    }

    /// Returns the pre-fader peak since the last call and resets it.
    func takePeak() -> Float {
        let peak = state[Slot.peak.rawValue]
        state[Slot.peak.rawValue] = 0
        return peak
    }

    @inline(__always)
    private static func softClip(_ x: Float) -> Float {
        let threshold: Float = 0.85
        let magnitude = abs(x)
        guard magnitude > threshold else { return x }
        let knee = 1 - threshold
        let shaped = threshold + knee * tanh((magnitude - threshold) / knee)
        return x < 0 ? -shaped : shaped
    }

    /// Called on the HAL IO thread. Copies the tap's stereo mix to the device output with gain.
    func render(input inputList: UnsafePointer<AudioBufferList>, output outputList: UnsafeMutablePointer<AudioBufferList>) {
        let input = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputList))
        let output = UnsafeMutableAudioBufferListPointer(outputList)

        for buffer in output where buffer.mData != nil {
            memset(buffer.mData, 0, Int(buffer.mDataByteSize))
        }

        // Locate the tap's left/right channels (skipping any physical device inputs).
        var left: UnsafeMutablePointer<Float>?
        var right: UnsafeMutablePointer<Float>?
        var leftStride = 1, rightStride = 1
        var inFrames = Int.max
        var channel = 0
        let offset = inputStreamOffset
        for (index, buffer) in input.enumerated() where index >= offset {
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            inFrames = min(inFrames, Int(buffer.mDataByteSize) / (channels * MemoryLayout<Float>.size))
            for c in 0..<channels where channel < 2 {
                if channel == 0 { left = data + c; leftStride = channels } else { right = data + c; rightStride = channels }
                channel += 1
            }
            if channel >= 2 { break }
        }
        guard let left else { return }
        if right == nil { right = left; rightStride = leftStride }

        // Locate the device's first stereo pair (or a mono output).
        var outLeft: UnsafeMutablePointer<Float>?
        var outRight: UnsafeMutablePointer<Float>?
        var outLeftStride = 1, outRightStride = 1
        var outFrames = Int.max
        channel = 0
        for buffer in output {
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            outFrames = min(outFrames, Int(buffer.mDataByteSize) / (channels * MemoryLayout<Float>.size))
            for c in 0..<channels where channel < 2 {
                if channel == 0 { outLeft = data + c; outLeftStride = channels } else { outRight = data + c; outRightStride = channels }
                channel += 1
            }
            if channel >= 2 { break }
        }
        guard let outLeft else { return }

        let frames = min(inFrames, outFrames)
        guard frames > 0 else { return }

        let target = state[Slot.targetGain.rawValue]
        var g = state[Slot.currentGain.rawValue]
        let step = (target - g) / Float(frames)
        let limit = target > 1 || g > 1
        let duckTarget = state[Slot.targetDuck.rawValue]
        var d = state[Slot.currentDuck.rawValue]
        var peak = state[Slot.peak.rawValue]
        let r = right!

        for f in 0..<frames {
            let l = left[f * leftStride]
            let rr = r[f * rightStride]
            peak = max(peak, abs(l), abs(rr))
            g += step
            if d != duckTarget {
                d = d < duckTarget ? min(d + Self.duckStep, duckTarget) : max(d - Self.duckStep, duckTarget)
            }
            var ol = l * g * d
            var or = rr * g * d
            if limit {
                ol = Self.softClip(ol)
                or = Self.softClip(or)
            }
            if let outRight {
                outLeft[f * outLeftStride] = ol
                outRight[f * outRightStride] = or
            } else {
                outLeft[f * outLeftStride] = (ol + or) * 0.5
            }
        }

        state[Slot.currentGain.rawValue] = target
        state[Slot.currentDuck.rawValue] = d
        state[Slot.peak.rawValue] = peak
    }
}
