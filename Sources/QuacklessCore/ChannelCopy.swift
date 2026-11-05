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
