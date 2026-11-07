import CoreAudio

/// Counts two kinds of cutoff in the replayed sound. Runs on the audio thread: no allocation,
/// locks or logging.
public struct DropoutMeter: Sendable {
    /// Cycles this process missed, usually because the Mac was too busy, and restarts of the replay.
    public private(set) var skips: UInt32 = 0
    /// Short silences in the middle of the sound the other apps delivered.
    public private(set) var gaps: UInt32 = 0
    public private(set) var lastSkipFrames: Float64 = 0
    public private(set) var lastGapFrames: Int = 0
    public private(set) var cycles: UInt64 = 0

    private var nextSampleTime: Float64?
    private var silentRun = 0
    private var soundRun = 0

    static let minimumGap = 64
    static let maximumGap = 22_050
    static let minimumSound = 4_096

    public init() {}

    /// Call before the replay starts again. Rebuilding it cuts the sound, so that counts as a skip.
    public mutating func restart() {
        if cycles > 0 {
            skips &+= 1
            lastSkipFrames = 0
        }
        cycles = 0
        nextSampleTime = nil
        silentRun = 0
        soundRun = 0
    }

    public mutating func cycle(sampleTime: Float64?, samples: UnsafePointer<Float32>?, stride: Int, frames: Int) {
        cycles &+= 1
        if let sampleTime {
            if let expected = nextSampleTime, abs(sampleTime - expected) > 1 {
                skips &+= 1
                lastSkipFrames = sampleTime - expected
            }
            nextSampleTime = sampleTime + Float64(frames)
        }
        guard let samples else { return }
        for frame in 0..<frames {
            if samples[frame * stride] == 0 {
                silentRun += 1
                // Short zero runs are ordinary audio; a long one means playback stopped.
                if silentRun > Self.maximumGap { soundRun = 0 }
            } else {
                if silentRun >= Self.minimumGap {
                    if soundRun >= Self.minimumSound {
                        gaps &+= 1
                        lastGapFrames = silentRun
                    }
                    soundRun = 0
                }
                silentRun = 0
                soundRun += 1
            }
        }
    }
}
