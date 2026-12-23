import Testing
@testable import SwaplessCore

/// The reads the watcher schedules are never cancelled. These sequences play them the way
/// `WindowWatcher.schedule` does, so a read left over from a cancelled attempt does arrive.
@Suite("Quit · attempts and stale reads")
struct QuitAttemptTests {
    let pid: Int32 = 42
    let facts = AppFacts(pid: 42, bundleId: "com.example.app", name: "App", launchTime: 0)
    let open = WindowReading(ax: [AXWin(id: 7)], cg: [], visibleSpaces: [1])
    let none = WindowReading(ax: [], cg: [], visibleSpaces: [1])

    enum Event {
        case close
        case deactivate
        case reopen
        case pauseStart
        case pauseEnd
    }

    struct Run {
        var quits: [Double] = []
        var reasons: [String] = []
    }

    /// Tracked with a window at t=50, then `events` in order; every scheduled read fires.
    func play(_ events: [(Double, Event)]) -> Run {
        let t = QuitTracker()
        var run = Run()
        var windowOpen = true
        var pause: String?
        var queue: [(at: Double, run: (Double) -> [TrackerOutput])] = [(50, { t.track(facts, at: $0) })]
        for (at, e) in events {
            queue.append((at, { now in
                switch e {
                case .close:
                    windowOpen = false
                    return t.trigger(pid, .destroyed, pause: pause, at: now)
                case .deactivate:
                    return t.trigger(pid, .deactivated, pause: pause, at: now)
                case .reopen:
                    windowOpen = true
                    return t.windowCreated(pid, at: now)
                case .pauseStart:
                    pause = "display-change"
                    return t.cancelAll(reason: "display-change", at: now)
                case .pauseEnd:
                    pause = nil
                    return []
                }
            }))
        }
        while let i = queue.indices.min(by: { queue[$0].at < queue[$1].at }) {
            let next = queue.remove(at: i)
            for o in next.run(next.at) {
                switch o {
                case let .read(p, at, purpose):
                    queue.append((at, { now in
                        let env = QuitEnvironment(settings: QuitSettings(status: .ok, enabled: true, apps: []), pause: pause)
                        return t.reading(p, windowOpen ? open : none, facts: facts, env: env, purpose: purpose, at: now)
                    }))
                case .decision(let d): run.reasons.append(d.reason)
                case .terminate: run.quits.append(next.at)
                }
            }
        }
        return run
    }

    @Test func aSingleCloseQuitsAfterTheGrace() {
        #expect(play([(100, .close)]).quits == [105.5])
    }

    /// The first close's decide read (105) used to decide the second close: a quit 1.5 s after it.
    @Test func aStaleDecideReadDoesNotShortenTheNextGrace() {
        let r = play([(100, .close), (102, .reopen), (104, .close)])
        #expect(r.quits == [109.5])
        #expect(r.reasons == ["cancelled-window", "quit"])
    }

    /// The first close's confirm read (105.5) used to quit 0.4 s after the second close.
    @Test func aStaleConfirmReadDoesNotQuitTheNextAttempt() {
        let r = play([(100, .close), (105.05, .reopen), (105.1, .close)])
        #expect(r.quits.count == 1)
        #expect(abs((r.quits.first ?? 0) - 110.6) < 0.001)
    }

    @Test func aTriggerDuringAPauseIsDropped() {
        let r = play([(100, .pauseStart), (108, .close), (110, .pauseEnd)])
        #expect(r.quits.isEmpty)
        #expect(r.reasons == ["display-change"])
    }

    /// The pause is over by the settle read (110.2), but the close came during it.
    @Test func aCloseJustBeforeAPauseEndsIsDropped() {
        let r = play([(100, .pauseStart), (109.9, .close), (110, .pauseEnd)])
        #expect(r.quits.isEmpty)
        #expect(r.reasons == ["display-change"])
    }

    /// The settle read (100.3) falls inside the pause, or after a pause shorter than it.
    @Test(arguments: [100.2, 104]) func aPauseBeforeTheSettleReadDropsTheClose(end: Double) {
        #expect(play([(100, .close), (100.1, .pauseStart), (end, .pauseEnd)]).quits.isEmpty)
    }

    @Test func aPauseDuringTheGraceCancelsAndTheNextTriggerStartsOver() {
        let r = play([(100, .close), (102, .pauseStart), (103, .pauseEnd), (104, .deactivate)])
        #expect(r.quits == [109.5])
        #expect(r.reasons == ["display-change", "quit"])
    }

    /// Spaces can't be trusted during a display change, so a settle read then marks nothing.
    @Test func aSettleReadDuringAPauseMarksNothing() {
        let t = QuitTracker()
        let env = QuitEnvironment(settings: QuitSettings(status: .ok, enabled: true, apps: []), pause: "display-change")
        _ = t.track(facts, at: 0)
        _ = t.reading(pid, open, facts: facts, env: env, purpose: .arm, at: 0)
        guard case let .read(_, at, purpose)? = t.trigger(pid, .destroyed, at: 100).first else {
            Issue.record("no settle read")
            return
        }
        let r = WindowReading(ax: [], cg: [CGWin(id: 9, spaces: [])], visibleSpaces: [1])
        _ = t.reading(pid, r, facts: facts, env: env, purpose: purpose, at: at)
        #expect(t.closedMarks(pid).isEmpty)
    }
}
