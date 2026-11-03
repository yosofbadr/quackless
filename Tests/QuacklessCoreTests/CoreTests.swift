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
}
