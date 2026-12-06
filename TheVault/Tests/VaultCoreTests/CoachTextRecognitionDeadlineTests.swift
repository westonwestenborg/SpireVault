import Foundation
import XCTest
@testable import VaultCore

final class CoachTextRecognitionDeadlineTests: XCTestCase {
    func testLateRecognitionAndSlowCancellationDoNotBlockFallback() async {
        let releaseWorker = DispatchSemaphore(value: 0)
        let releaseCancellation = DispatchSemaphore(value: 0)
        let workStarted = expectation(description: "recognition started")
        let workReturned = expectation(description: "late recognition finished")
        let cancellationStarted = expectation(description: "cancel called once")
        let task = Task {
            await CoachTextRecognitionDeadline.recognize(timeout: 0.25) {
                workStarted.fulfill()
                _ = releaseWorker.wait(timeout: .now() + 3)
                workReturned.fulfill()
                return ["late title"]
            } cancel: {
                cancellationStarted.fulfill()
                _ = releaseCancellation.wait(timeout: .now() + 3)
            }
        }
        await fulfillment(of: [workStarted, cancellationStarted], timeout: 2)
        let answer = await task.value
        XCTAssertEqual(answer, [])
        releaseCancellation.signal()
        releaseWorker.signal()
        await fulfillment(of: [workReturned], timeout: 2)
    }

    func testSuccessfulRecognitionDoesNotCancelAfterDeadline() async {
        let cancellation = expectation(description: "completed request not cancelled")
        cancellation.isInverted = true
        let answer = await CoachTextRecognitionDeadline.recognize(timeout: 0.5) {
            ["Haze+"]
        } cancel: {
            cancellation.fulfill()
        }
        XCTAssertEqual(answer, ["Haze+"])
        await fulfillment(of: [cancellation], timeout: 0.6)
    }

    func testAlreadyCancelledCallerDoesNotStartWorker() async {
        let worker = expectation(description: "cancelled worker does not start")
        worker.isInverted = true
        let (gate, start) = AsyncStream<Void>.makeStream()
        let task = Task.detached {
            var pending = gate.makeAsyncIterator()
            _ = await pending.next()
            return await CoachTextRecognitionDeadline.recognize(timeout: 1) {
                worker.fulfill()
                return ["unexpected"]
            } cancel: {}
        }
        task.cancel()
        start.finish()
        let answer = await task.value
        XCTAssertEqual(answer, [])
        await fulfillment(of: [worker], timeout: 0.1)
    }
}
