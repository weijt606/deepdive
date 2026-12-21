import Testing
@testable import deepdive

@Suite("Waiting for the interface to settle")
struct UISettleTests {
    let timing = UISettle.Timing(minimum: 0.1, quiet: 0.2, maximum: 2)

    @Test func neverBeforeTheMinimum() {
        #expect(!UISettle.isSettled(elapsed: 0.05, lastChange: nil, timing: .init(minimum: 0.1, quiet: 0, maximum: 2)))
    }

    @Test func nothingChangedSettlesAfterTheQuietPeriod() {
        #expect(!UISettle.isSettled(elapsed: 0.15, lastChange: nil, timing: timing))
        #expect(UISettle.isSettled(elapsed: 0.2, lastChange: nil, timing: timing))
    }

    @Test func eachChangeRestartsTheQuietPeriod() {
        #expect(!UISettle.isSettled(elapsed: 0.5, lastChange: 0.4, timing: timing))
        #expect(UISettle.isSettled(elapsed: 0.61, lastChange: 0.4, timing: timing))
    }

    @Test func givesUpAtTheMaximum() {
        #expect(!UISettle.isSettled(elapsed: 1.99, lastChange: 1.98, timing: timing))
        #expect(UISettle.isSettled(elapsed: 2, lastChange: 1.99, timing: timing))
    }

    @Test func presetsAreConsistent() {
        for t in [UISettle.Timing.afterActions, .afterOpeningURL, .afterOpeningApp] {
            #expect(t.minimum >= 0 && t.quiet > 0 && t.maximum > t.minimum + t.quiet)
        }
        // Normal actions should settle faster than the old fixed 350 ms sleep when nothing is happening.
        let a = UISettle.Timing.afterActions
        #expect(max(a.minimum, a.quiet) < 0.35)
    }
}
