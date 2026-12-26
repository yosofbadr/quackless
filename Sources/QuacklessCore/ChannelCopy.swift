import CoreAudio

/// Copies interleaved or split Float32 audio between buffer lists. Runs on the audio thread:
/// no allocation, locks or logging.
public enum ChannelCopy {
    public static func replay(from input: UnsafeMutableAudioBufferListPointer, firstInput: Int,
                              to output: UnsafeMutableAudioBufferListPointer) {
        for buffer in output {
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        var sourceChannels = 0
        for index in firstInput..<max(firstInput, input.count) { sourceChannels += Int(input[index].mNumberChannels) }
        guard sourceChannels > 0 else { return }
        var outputChannels = 0
        for buffer in output { outputChannels += Int(buffer.mNumberChannels) }

        if outputChannels == 1, sourceChannels > 1 {
            // Headset mode is mono: mix the first two channels instead of dropping one.
            add(channel: 0, of: input, firstInput: firstInput, toChannel: 0, of: output, gain: 0.5)
            add(channel: 1, of: input, firstInput: firstInput, toChannel: 0, of: output, gain: 0.5)
            return
        }
        for channel in 0..<outputChannels {
            if channel < sourceChannels {
                add(channel: channel, of: input, firstInput: firstInput, toChannel: channel, of: output, gain: 1)
            } else if sourceChannels == 1, channel == 1 {
                add(channel: 0, of: input, firstInput: firstInput, toChannel: 1, of: output, gain: 1)
            }
        }
    }

    private static func locate(_ channel: Int, in list: UnsafeMutableAudioBufferListPointer, from first: Int)
        -> (UnsafeMutablePointer<Float32>, stride: Int, frames: Int)? {
        var remaining = channel
        for index in first..<max(first, list.count) {
            let buffer = list[index]
            let channels = Int(buffer.mNumberChannels)
            if remaining < channels {
                guard let data = buffer.mData else { return nil }
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels)
                return (data.assumingMemoryBound(to: Float32.self) + remaining, channels, frames)
            }
            remaining -= channels
        }
        return nil
    }

    private static func add(channel: Int, of input: UnsafeMutableAudioBufferListPointer, firstInput: Int,
                            toChannel: Int, of output: UnsafeMutableAudioBufferListPointer, gain: Float32) {
        guard let source = locate(channel, in: input, from: firstInput),
              let target = locate(toChannel, in: output, from: 0) else { return }
        for frame in 0..<min(source.frames, target.frames) {
            target.0[frame * target.stride] += source.0[frame * source.stride] * gain
        }
    }
}

/// Smoothly fades audio between full volume and silence on the audio thread to avoid clicks.
public struct GainRamp: Sendable {
    public private(set) var gain: Float32 = 1
    public let step: Float32

    public init(sampleRate: Double = 48_000, rampSeconds: Double = 0.01) {
        let frames = max(1, sampleRate * rampSeconds)
        self.step = Float32(1.0 / frames)
    }

    public mutating func apply(muted: Bool, to output: UnsafeMutableAudioBufferListPointer) {
        if !muted, gain >= 1 { return }
        if muted, gain <= 0 {
            for buffer in output {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
            return
        }
        var frameCount = 0
        for buffer in output {
            let channels = max(1, Int(buffer.mNumberChannels))
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels)
            if frames > frameCount { frameCount = frames }
        }
        guard frameCount > 0 else { return }
        var level = gain
        for frame in 0..<frameCount {
            if muted {
                level = max(0, level - step)
            } else {
                level = min(1, level + step)
            }
            for buffer in output {
                guard let raw = buffer.mData else { continue }
                let channels = max(1, Int(buffer.mNumberChannels))
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels)
                guard frame < frames else { continue }
                let samples = raw.assumingMemoryBound(to: Float32.self)
                let base = frame * channels
                for ch in 0..<channels {
                    samples[base + ch] *= level
                }
            }
        }
        gain = level
    }
}

/// Smoothly ramps arbitrary per-app gain (0.0...4.0) on the audio thread with soft-clipping
/// above 0.9 so boosted audio does not harshly distort.
public struct VolumeRamp: Sendable {
    public private(set) var gain: Float32
    public let step: Float32

    public init(sampleRate: Double = 48_000, rampSeconds: Double = 0.015, initialGain: Float32 = 1) {
        let frames = max(1, sampleRate * rampSeconds)
        self.step = Float32(1.0 / frames)
        self.gain = initialGain
    }

    public mutating func apply(target: Float32, to output: UnsafeMutableAudioBufferListPointer) {
        let clampedTarget = max(0, min(Float32(AppVolume.maxVolume), target))
        if abs(clampedTarget - 1) < 0.0005, abs(gain - 1) < 0.0005 {
            gain = 1
            return
        }
        if clampedTarget <= 0, gain <= 0 {
            gain = 0
            for buffer in output {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
            return
        }
        var frameCount = 0
        for buffer in output {
            let channels = max(1, Int(buffer.mNumberChannels))
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels)
            if frames > frameCount { frameCount = frames }
        }
        guard frameCount > 0 else { return }
        var level = gain
        let rampRate = max(step, step * max(1, abs(clampedTarget - level)))
        for frame in 0..<frameCount {
            if level < clampedTarget {
                level = min(clampedTarget, level + rampRate)
            } else if level > clampedTarget {
                level = max(clampedTarget, level - rampRate)
            }
            let needsLimiter = level > 1.0
            for buffer in output {
                guard let raw = buffer.mData else { continue }
                let channels = max(1, Int(buffer.mNumberChannels))
                let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float32>.size * channels)
                guard frame < frames else { continue }
                let samples = raw.assumingMemoryBound(to: Float32.self)
                let base = frame * channels
                for ch in 0..<channels {
                    let scaled = samples[base + ch] * level
                    samples[base + ch] = needsLimiter ? Self.softClip(scaled) : scaled
                }
            }
        }
        gain = level
    }

    @inline(__always)
    public static func softClip(_ sample: Float32) -> Float32 {
        let knee: Float32 = 0.9
        let absVal = abs(sample)
        guard absVal > knee else { return sample }
        let excess = absVal - knee
        let headroom: Float32 = 1.0 - knee
        let compressed = knee + headroom * (excess / (excess + headroom))
        return sample < 0 ? -compressed : compressed
    }
}
