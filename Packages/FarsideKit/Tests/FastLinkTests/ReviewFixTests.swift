@testable import FastLink
import Testing

struct ReviewFixTests {
    @Test func anOldTimeoutDoesNotCancelANewerWait() {
        var waiters = Waiters()
        var answers: [String] = []
        let first = waiters.add { answers.append("first \($0)") }
        waiters.answer(true)
        _ = waiters.add { answers.append("second \($0)") }
        waiters.expire(first)
        #expect(answers == ["first true"])
        waiters.answer(true)
        #expect(answers == ["first true", "second true"])
    }

    @Test func windowsAddUpToOneStatus() {
        var one = FastServerStatus(), two = FastServerStatus()
        (one.framesPerSecond, one.megabitsPerSecond, one.ageMs) = (60, 20, 8)
        (two.framesPerSecond, two.megabitsPerSecond, two.ageMs) = (30, 10, 12)
        let both = FastServerStatus.combined([one, two])
        #expect(both.framesPerSecond == 90 && both.megabitsPerSecond == 30 && both.ageMs == 12)
    }
}
