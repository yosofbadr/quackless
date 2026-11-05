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

    func testRetriesStartQuicklyAndSlowDown() {
        XCTAssertEqual((0...6).map { CallPolicy.retryDelay(failures: $0) }, [1, 2, 4, 8, 10, 10, 10])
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
}
