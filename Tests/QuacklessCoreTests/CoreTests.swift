import CoreAudio
import XCTest
@testable import QuacklessCore

final class CoreTests: XCTestCase {
    private func process(_ id: UInt32, _ bundle: String, mic: Bool) -> AudioProcess {
        AudioProcess(objectID: id, pid: Int32(id), bundleID: bundle, usesMicrophone: mic)
    }

    func testCallersAreMicrophoneUsersExceptIgnoredAndSelf() {
        let all = [process(9, "net.whatsapp.WhatsApp", mic: true), process(2, "com.spotify.client", mic: false),
                   process(3, "com.apple.CoreSpeech", mic: true), process(4, "me", mic: true),
                   process(5, "", mic: true)]
        let ids = CallPolicy.callers(in: all, ownPID: 4, ignored: CallPolicy.defaultIgnored).map(\.objectID)
        XCTAssertEqual(ids, [5, 9])
    }

    func testHoldCoversGraceThenEnds() {
        var hold = CallHold(grace: 3)
        XCTAssertFalse(hold.shouldProtect(mode: .calls, inCall: false, now: 0))
        XCTAssertTrue(hold.shouldProtect(mode: .calls, inCall: true, now: 1))
        XCTAssertTrue(hold.shouldProtect(mode: .calls, inCall: false, now: 3.9))
        XCTAssertFalse(hold.shouldProtect(mode: .calls, inCall: false, now: 4))
        XCTAssertFalse(hold.shouldProtect(mode: .off, inCall: true, now: 5))
        XCTAssertTrue(hold.shouldProtect(mode: .always, inCall: false, now: 99))
    }

    func testStartFailsOnlyWhileAnAppKeepsPlaying() {
        var wait = StartWait(limit: 10)
        XCTAssertFalse(wait.hasFailed(appIsPlaying: false, now: 0))
        XCTAssertFalse(wait.hasFailed(appIsPlaying: false, now: 60), "Silence is not a failure")
        XCTAssertFalse(wait.hasFailed(appIsPlaying: true, now: 62))
        XCTAssertFalse(wait.hasFailed(appIsPlaying: true, now: 72))
        XCTAssertTrue(wait.hasFailed(appIsPlaying: true, now: 72.1))
        XCTAssertFalse(wait.hasFailed(appIsPlaying: false, now: 74))
        XCTAssertFalse(wait.hasFailed(appIsPlaying: true, now: 76), "A pause starts the count again")
    }

    func testRetriesStartQuicklyAndSlowDown() {
        XCTAssertEqual((0...6).map { CallPolicy.retryDelay(failures: $0) }, [1, 2, 4, 8, 10, 10, 10])
    }

    func testRequestChangesOnlyGivenFields() throws {
        let config = Config(mode: .calls, micLock: true, ignoredApps: ["a"])
        let empty = try JSONDecoder().decode(Request.self, from: Data("{}".utf8))
        XCTAssertEqual(empty.apply(to: config), config)
        XCTAssertEqual(Request(mode: .off).apply(to: config), Config(mode: .off, micLock: true, ignoredApps: ["a"]))
        XCTAssertThrowsError(try JSONDecoder().decode(Request.self, from: Data(#"{"mode":"loud"}"#.utf8)))
    }

    func testOldConfigStillLoads() throws {
        XCTAssertEqual(try JSONDecoder().decode(Config.self, from: Data("{}".utf8)), Config())
    }

    func testCommandsMapToRequests() throws {
        XCTAssertEqual(try CLI.parse(["status", "--json"]), .send(Request(), json: true))
        XCTAssertEqual(try CLI.parse(["on"]), .send(Request(mode: .calls), json: false))
        XCTAssertEqual(try CLI.parse(["--json", "mic-unlock"]), .send(Request(micLock: false), json: true))
        XCTAssertEqual(try CLI.parse(["hide-icon"]), .send(Request(menuIcon: false), json: false))
        XCTAssertEqual(try CLI.parse(["login-on"]), .send(Request(openAtLogin: true), json: false))
        XCTAssertEqual(try CLI.parse([]), .help)
        XCTAssertEqual(try CLI.parse(["off", "--help"]), .help)
        for bad in [["loud"], ["on", "off"], ["status", "--jsn"], ["--json"]] {
            XCTAssertThrowsError(try CLI.parse(bad), "\(bad)")
        }
    }

    func testBlockedProtectionIsNotReportedAsSuccess() {
        func status(_ permission: Permission, error: String? = nil) -> Status {
            Status(version: "", mode: .calls, micLock: false, menuIcon: true, openAtLogin: false, permission: permission, protecting: false,
                   callApps: [], output: nil, input: nil, error: error)
        }
        XCTAssertEqual(CLI.exitCode(for: Request(mode: .calls), status(.granted)), 0)
        XCTAssertEqual(CLI.exitCode(for: Request(mode: .calls), status(.undecided)), 4)
        XCTAssertEqual(CLI.exitCode(for: Request(mode: .always), status(.granted, error: "x")), 4)
        XCTAssertEqual(CLI.exitCode(for: Request(mode: .off), status(.denied)), 0)
        XCTAssertEqual(CLI.exitCode(for: Request(), status(.denied)), 0)
        XCTAssertEqual(CLI.exitCode(for: Request(openAtLogin: true), status(.granted)), 4)
        XCTAssertEqual(CLI.exitCode(for: Request(openAtLogin: false), status(.granted)), 0)
    }

    func testMeterSeparatesSkippedCyclesFromGapsInTheSound() {
        var meter = DropoutMeter()
        var time = 0.0
        func feed(_ value: Float32, _ frames: Int, jump: Double = 0) {
            time += jump
            let samples = [Float32](repeating: value, count: frames * 2)
            meter.cycle(sampleTime: time, samples: samples, stride: 2, frames: frames)
            time += Double(frames)
        }
        feed(0, 512)
        feed(0.5, 8192)
        XCTAssertEqual([meter.skips, meter.gaps], [0, 0], "Starting to play is not a cutoff")
        feed(0, 1024)
        feed(0.5, 8192)
        XCTAssertEqual([meter.skips, meter.gaps], [0, 1])
        XCTAssertEqual(meter.lastGapFrames, 1024)
        feed(0.5, 512, jump: 512)
        XCTAssertEqual([meter.skips, meter.gaps], [1, 1])
        XCTAssertEqual(meter.lastSkipFrames, 512)
        feed(0, 44_100)
        feed(0.5, 8192)
        XCTAssertEqual(meter.gaps, 1, "Pausing is not a cutoff")
        meter.restart()
        feed(0.5, 512, jump: 9999)
        XCTAssertEqual([meter.skips, meter.gaps], [2, 1], "A restart is one cutoff and keeps the earlier counts")
        var fresh = DropoutMeter()
        fresh.restart()
        XCTAssertEqual(fresh.skips, 0, "The first start is not a cutoff")
    }

    private func replay(_ inputs: [(Int, [Float32])], first: Int, outputs: [(Int, Int)]) -> [[Float32]] {
        func list(_ buffers: [(Int, [Float32])]) -> UnsafeMutableAudioBufferListPointer {
            // allocate() rejects zero buffers, but a device without input delivers exactly that.
            let list = AudioBufferList.allocate(maximumBuffers: max(1, buffers.count))
            list.count = buffers.count
            for (index, buffer) in buffers.enumerated() {
                let data = UnsafeMutablePointer<Float32>.allocate(capacity: buffer.1.count)
                data.initialize(from: buffer.1, count: buffer.1.count)
                list[index] = AudioBuffer(mNumberChannels: UInt32(buffer.0), mDataByteSize: UInt32(buffer.1.count * 4), mData: data)
            }
            return list
        }
        let source = list(inputs)
        let target = list(outputs.map { ($0.0, [Float32](repeating: 7, count: $0.0 * $0.1)) })
        defer {
            for buffers in [source, target] {
                for buffer in buffers { buffer.mData?.deallocate() }
                free(buffers.unsafeMutablePointer)
            }
        }
        ChannelCopy.replay(from: source, firstInput: first, to: target)
        return target.map { buffer in
            Array(UnsafeBufferPointer(start: buffer.mData!.assumingMemoryBound(to: Float32.self), count: Int(buffer.mDataByteSize) / 4))
        }
    }

    func testStereoIsUnchangedAndDeviceInputIsSkipped() {
        XCTAssertEqual(replay([(1, [9, 9]), (2, [1, 2, 3, 4])], first: 1, outputs: [(2, 2)]), [[1, 2, 3, 4]])
    }

    func testStereoMixesToMonoHeadset() {
        XCTAssertEqual(replay([(2, [1, 3, 2, 4])], first: 0, outputs: [(1, 2)]), [[2, 3]])
    }

    func testMonoFillsBothSidesAndExtraChannelsAreSilent() {
        XCTAssertEqual(replay([(1, [1, 2])], first: 0, outputs: [(1, 2), (1, 2), (1, 2)]), [[1, 2], [1, 2], [0, 0]])
    }

    func testShortInputLeavesSilenceNotStaleAudio() {
        XCTAssertEqual(replay([(2, [1, 2])], first: 0, outputs: [(2, 2)]), [[1, 2, 0, 0]])
        XCTAssertEqual(replay([], first: 0, outputs: [(2, 1)]), [[0, 0]])
    }

    func testDictationAppsAreDetectedAndExcludedFromCallers() {
        let all = [process(1, "com.superduper.superwhisper", mic: true),
                   process(2, "net.whatsapp.WhatsApp", mic: true),
                   process(3, "com.example.dictate", mic: true),
                   process(4, "com.superduper.superwhisper", mic: false),
                   process(5, "com.electron.wispr-flow", mic: true),
                   process(6, "com.goodsnooze.macwhisper", mic: true)]
        let callers = CallPolicy.callers(in: all, ownPID: 99, ignored: CallPolicy.defaultIgnored + ["com.example.dictate"])
        XCTAssertEqual(callers.map(\.objectID), [2])
        let active = DictationPolicy.activeApps(in: all, ownPID: 99, apps: DictationPolicy.defaultApps + ["com.example.dictate"])
        XCTAssertEqual(active.map(\.objectID), [1, 3, 5, 6])
    }

    func testCustomDictationAppAddRemoveAndCLI() throws {
        var config = Config()
        config = Request(addDictationApp: "com.example.VoiceTool.helper").apply(to: config)
        XCTAssertEqual(config.dictationApps, ["com.example.VoiceTool"])
        config = Request(addDictationApp: "com.example.voicetool").apply(to: config)
        XCTAssertEqual(config.dictationApps, ["com.example.VoiceTool"], "Deduplicates case-insensitively")
        config = Request(removeDictationApp: "com.example.voicetool").apply(to: config)
        XCTAssertTrue(config.dictationApps.isEmpty)

        XCTAssertEqual(try CLI.parse(["dictation-app", "add", "com.example.voice"]),
                       .send(Request(addDictationApp: "com.example.voice"), json: false))
        XCTAssertEqual(try CLI.parse(["dictation-app", "remove", "com.example.voice"]),
                       .send(Request(removeDictationApp: "com.example.voice"), json: false))
    }

    func testDictationGateMutesImmediatelyAndHoldsBrieflyAfterRelease() {
        var gate = DictationGate(releaseHold: 0.25)
        XCTAssertFalse(gate.shouldMute(dictating: false, now: 0))
        XCTAssertTrue(gate.shouldMute(dictating: true, now: 1.0))
        XCTAssertTrue(gate.shouldMute(dictating: false, now: 1.20))
        XCTAssertFalse(gate.shouldMute(dictating: false, now: 1.25))
        XCTAssertTrue(gate.shouldMute(dictating: true, now: 2.0))
        gate.reset()
        XCTAssertFalse(gate.shouldMute(dictating: false, now: 2.01))
    }

    func testGainRampFadesSmoothlyBetweenFullAndSilent() {
        var ramp = GainRamp(sampleRate: 1000, rampSeconds: 0.004) // 4 frames
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        list.count = 1
        let data = UnsafeMutablePointer<Float32>.allocate(capacity: 8)
        defer { data.deallocate(); free(list.unsafeMutablePointer) }
        for i in 0..<8 { data[i] = 1 }
        list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 8 * 4, mData: data)

        ramp.apply(muted: true, to: list)
        let fadedOut = Array(UnsafeBufferPointer(start: data, count: 8))
        XCTAssertEqual(fadedOut, [0.75, 0.75, 0.5, 0.5, 0.25, 0.25, 0.0, 0.0])
        XCTAssertEqual(ramp.gain, 0)

        for i in 0..<8 { data[i] = 1 }
        ramp.apply(muted: true, to: list)
        XCTAssertEqual(Array(UnsafeBufferPointer(start: data, count: 8)), [Float32](repeating: 0, count: 8))

        for i in 0..<8 { data[i] = 1 }
        ramp.apply(muted: false, to: list)
        let fadedIn = Array(UnsafeBufferPointer(start: data, count: 8))
        XCTAssertEqual(fadedIn, [0.25, 0.25, 0.5, 0.5, 0.75, 0.75, 1.0, 1.0])
        XCTAssertEqual(ramp.gain, 1)
    }

    func testDictationCommandsAndExitCodes() throws {
        XCTAssertEqual(try CLI.parse(["dictation-mute"]), .send(Request(dictationMute: true), json: false))
        XCTAssertEqual(try CLI.parse(["dictation-unmute", "--json"]), .send(Request(dictationMute: false), json: true))

        let noDriver = Status(version: "", mode: .off, micLock: false, menuIcon: true, openAtLogin: false,
                              permission: .undecided, protecting: false, callApps: [], output: nil, input: nil,
                              error: nil, dictationMute: true, micDriverInstalled: false, micPermission: .granted)
        XCTAssertEqual(CLI.exitCode(for: Request(dictationMute: true), noDriver), 4)

        let noMicPerm = Status(version: "", mode: .off, micLock: false, menuIcon: true, openAtLogin: false,
                               permission: .undecided, protecting: false, callApps: [], output: nil, input: nil,
                               error: nil, dictationMute: true, micDriverInstalled: true, micPermission: .denied)
        XCTAssertEqual(CLI.exitCode(for: Request(dictationMute: true), noMicPerm), 4)

        let ready = Status(version: "", mode: .off, micLock: false, menuIcon: true, openAtLogin: false,
                           permission: .undecided, protecting: false, callApps: [], output: nil, input: nil,
                           error: nil, dictationMute: true, micDriverInstalled: true, micPermission: .granted)
        XCTAssertEqual(CLI.exitCode(for: Request(dictationMute: true), ready), 0)
    }

    func testAppVolumeRequestsAndNormalization() throws {
        var config = Config()
        config = Request(setAppVolume: AppVolumeUpdate(app: "com.google.Chrome.helper", volume: 0.5)).apply(to: config)
        XCTAssertEqual(config.appVolumes["com.google.Chrome"], AppVolume(volume: 0.5, muted: false))

        config = Request(setAppVolume: AppVolumeUpdate(app: "com.google.Chrome", muted: true)).apply(to: config)
        XCTAssertEqual(config.appVolumes["com.google.Chrome"], AppVolume(volume: 0.5, muted: true))

        config = Request(setAppVolume: AppVolumeUpdate(app: "com.google.Chrome", volume: 1.0, muted: false)).apply(to: config)
        XCTAssertNil(config.appVolumes["com.google.Chrome"], "Default volume/mute removes override")

        config = Request(setAppVolume: AppVolumeUpdate(app: "com.example.music", volume: 9.0)).apply(to: config)
        XCTAssertEqual(config.appVolumes["com.example.music"]?.volume, AppVolume.maxVolume)

        config = Request(resetAppVolume: "com.example.music").apply(to: config)
        XCTAssertTrue(config.appVolumes.isEmpty)

        XCTAssertEqual(try CLI.parse(["volume", "com.example.music", "150%"]),
                       .send(Request(setAppVolume: AppVolumeUpdate(app: "com.example.music", volume: 1.5)), json: false))
        XCTAssertEqual(try CLI.parse(["volume", "com.example.music", "reset"]),
                       .send(Request(resetAppVolume: "com.example.music"), json: false))
        XCTAssertEqual(try CLI.parse(["mute", "com.example.music"]),
                       .send(Request(setAppVolume: AppVolumeUpdate(app: "com.example.music", muted: true)), json: false))
        XCTAssertEqual(try CLI.parse(["unmute", "com.example.music"]),
                       .send(Request(setAppVolume: AppVolumeUpdate(app: "com.example.music", muted: false)), json: false))
    }

    func testSliderPositionRoundTripsAcrossUnityAndBoost() {
        for v in [0.0, 0.5, 1.0, 2.0, 4.0] {
            let pos = AppIdentity.sliderPosition(forVolume: v)
            XCTAssertEqual(AppIdentity.volume(forSliderPosition: pos), v, accuracy: 0.0001)
        }
        XCTAssertEqual(AppIdentity.sliderPosition(forVolume: 1.0), AppIdentity.unitySliderPosition, accuracy: 0.0001)
    }

    func testVolumeRampAppliesBoostWithSoftClipping() {
        var ramp = VolumeRamp(sampleRate: 1000, rampSeconds: 0.002, initialGain: 2.0)
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        list.count = 1
        let data = UnsafeMutablePointer<Float32>.allocate(capacity: 4)
        defer { data.deallocate(); free(list.unsafeMutablePointer) }
        data[0] = 0.2; data[1] = -0.2; data[2] = 0.8; data[3] = -0.8
        list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 4 * 4, mData: data)

        ramp.apply(target: 2.0, to: list)
        XCTAssertEqual(data[0], 0.4, accuracy: 0.001)
        XCTAssertEqual(data[1], -0.4, accuracy: 0.001)
        XCTAssertLessThan(data[2], 1.0)
        XCTAssertGreaterThan(data[2], 0.9)
        XCTAssertGreaterThan(data[3], -1.0)
        XCTAssertLessThan(data[3], -0.9)
    }

    func testBluetoothStereoPolicyRecoversStuckHFPRate() {
        XCTAssertEqual(BluetoothStereoPolicy.recoverySampleRate(currentRate: 16_000, availableMaxRates: [16_000, 44_100]), 44_100)
        XCTAssertEqual(BluetoothStereoPolicy.recoverySampleRate(currentRate: 24_000, availableMaxRates: [24_000, 48_000]), 48_000)
        XCTAssertNil(BluetoothStereoPolicy.recoverySampleRate(currentRate: 44_100, availableMaxRates: [16_000, 44_100, 48_000]))
        XCTAssertNil(BluetoothStereoPolicy.recoverySampleRate(currentRate: 16_000, availableMaxRates: [8_000, 16_000]))
        XCTAssertNil(BluetoothStereoPolicy.recoverySampleRate(currentRate: 0, availableMaxRates: [16_000, 44_100]))
    }

    func testBluetoothStereoPolicyMatchesPairedInputAndOutputUIDs() {
        XCTAssertTrue(BluetoothStereoPolicy.sameBluetoothDevice(outputUID: "AA-BB-CC:output", inputUID: "AA-BB-CC:input"))
        XCTAssertTrue(BluetoothStereoPolicy.sameBluetoothDevice(outputUID: "AA-BB-CC", inputUID: "AA-BB-CC"))
        XCTAssertFalse(BluetoothStereoPolicy.sameBluetoothDevice(outputUID: "AA-BB-CC:output", inputUID: "DD-EE-FF:input"))
        XCTAssertFalse(BluetoothStereoPolicy.sameBluetoothDevice(outputUID: "", inputUID: ""))
    }
}
