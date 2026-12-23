import XCTest
@testable import UITest

final class PlayerCheckTests: XCTestCase {
    private typealias Tuple = (ts: Double, status: PlayerStatus, position: Double)

    private let kinds: [CheckKind] = [.playerStatus, .playerPosition, .playerSkipped, .playerAudio, .playerSubtitles,
                                      .playerSubtitleText, .playerPicture, .playerLoads, .playerError, .playerNoErrors]

    private let english = PlayerOption(name: "English", language: "en")
    private let french = PlayerOption(name: "French", language: "fr")

    /// Ends at its last sample unless `to` says otherwise.
    private func window(_ tuples: [Tuple] = [], events: [PlayerEvent] = [], to: Double? = nil,
                        edit: (inout PlayerState) -> Void = { _ in }) -> PlayerWindow {
        let samples = tuples.map { t in
            var state = PlayerState(status: t.status, position: t.position, rate: 1, muted: false)
            edit(&state)
            return PlayerSample(ts: t.ts, player: 1, item: 1, state: state)
        }
        return PlayerWindow(from: 0, to: to ?? tuples.last?.ts ?? 1, samples: samples, events: events)
    }

    private func event(_ kind: PlayerEvent.Kind, from: Double? = nil, to: Double? = nil, domain: String? = nil,
                       code: Int? = nil, http: Int? = nil) -> PlayerEvent {
        PlayerEvent(ts: 1, player: 1, main: true, kind: kind, from: from, to: to, domain: domain, code: code, http: http)
    }

    private func check(_ kind: CheckKind, _ edit: (inout Check) -> Void = { _ in }) -> Check {
        var c = Check(id: "c-00000001", kind: kind)
        edit(&c)
        return c
    }

    private func eval(_ c: Check, _ w: PlayerWindow) -> CheckResult { PlayerCheckEval.evaluate(c, .window(w)) }

    private func valid(_ kind: CheckKind) -> Check {
        check(kind) {
            switch kind {
            case .playerStatus: $0.status = .playing
            case .playerPosition: $0.seconds = 30; $0.compare = .at
            case .playerSkipped: $0.seconds = -10
            case .playerAudio: $0.option = english
            case .playerSubtitleText: $0.text = "Hello"
            case .playerPicture: $0.number = 720; $0.compare = .atMost
            case .playerLoads: $0.number = 0; $0.compare = .atMost
            default: break
            }
        }
    }

    func testPositionIgnoresSamplesWithoutAPosition() {
        for status in [PlayerStatus.loading, .none] {
            let start = check(.playerPosition) { $0.seconds = 0; $0.compare = .at }
            XCTAssertFalse(eval(start, window([(1, status, 0), (2, .playing, 600)])).passed, "\(status)")

            let atLeast = check(.playerPosition) { $0.seconds = 0; $0.compare = .atLeast }
            let r = eval(atLeast, window([(1, .playing, 40), (2, status, 40)]))
            XCTAssertFalse(r.passed, "\(status)")
            XCTAssertEqual(r.actual, status.rawValue)
        }
    }

    func testLoadingDoesNotCountAsMovement() {
        let c = check(.playerStatus) { $0.status = .playing }
        XCTAssertFalse(eval(c, window([(1, .loading, 0), (1.25, .playing, 600), (1.5, .playing, 600)])).passed)
    }

    func testNoPlayerFailsEveryKind() {
        for kind in kinds {
            let c = valid(kind)
            // The server's answer alone does not show that there was a player.
            for w in [window(), window(events: [event(.answer, http: 200)])] {
                let r = eval(c, w)
                XCTAssertFalse(r.passed, "\(kind)")
                XCTAssertEqual(r.actual, "No AVPlayer found in the app", "\(kind)")
                XCTAssertFalse(r.expected.isEmpty, "\(kind)")
            }
            let outOfDate = PlayerCheckEval.evaluate(c, .outOfDate)
            XCTAssertFalse(outOfDate.passed)
            XCTAssertEqual(outOfDate.actual, "The probe in the app is out of date")
            let unreadable = PlayerCheckEval.evaluate(c, .unreadable(known: PlayerWindow(from: 0, to: 1)))
            XCTAssertFalse(unreadable.passed)
            XCTAssertEqual(unreadable.actual, "Couldn't read the player")
        }
    }

    func testCheckEvalHandsTheReadingOn() {
        let c = valid(.playerStatus)
        let without = CheckEval.evaluate(c, snapshot: nil, requests: [], events: [])
        XCTAssertEqual(without.actual, "Couldn't read the player")
        let with = CheckEval.evaluate(c, snapshot: nil, requests: [], events: [],
                                      player: .window(window([(0, .playing, 1), (1, .playing, 2)])))
        XCTAssertTrue(with.passed)
    }

    func testPlayingNeedsMovement() {
        let c = valid(.playerStatus)
        XCTAssertTrue(eval(c, window([(10, .playing, 5.0), (11.5, .playing, 5.6)])).passed)
        let frozen = eval(c, window([(10, .playing, 5.0), (11.5, .playing, 5.0)]))
        XCTAssertFalse(frozen.passed)
        XCTAssertEqual(frozen.actual, "playing, but the position is not moving")
        XCTAssertFalse(eval(c, window([(10, .playing, 5.0)])).passed)
        // Movement older than 1.5 s before the last sample does not count.
        XCTAssertFalse(eval(c, window([(0, .playing, 1), (10, .playing, 5), (11, .playing, 5)])).passed)
    }

    func testPlayingIgnoresAnotherPlayerOrItem() {
        let c = valid(.playerStatus)
        var player = window([(10, .playing, 40), (11, .playing, 0), (11.5, .playing, 0)])
        player.samples[1].player = 2
        player.samples[2].player = 2
        XCTAssertFalse(eval(c, player).passed)
        var item = window([(10, .playing, 40), (11, .playing, 0), (11.5, .playing, 0)])
        item.samples[1].item = 2
        item.samples[2].item = 2
        XCTAssertFalse(eval(c, item).passed)
    }

    /// A skip moves the position without playing. The jump carries the time of the first sample after it.
    func testPlayingCountsFromTheLastJump() {
        let c = valid(.playerStatus)
        var jump = event(.jump, from: 10, to: 20)
        jump.ts = 10.5
        let frozen: [Tuple] = [(10, .playing, 10), (10.5, .playing, 20), (11, .playing, 20)]
        XCTAssertFalse(eval(c, window(frozen, events: [jump])).passed)
        XCTAssertTrue(eval(c, window(frozen + [(11.25, .playing, 20.6)], events: [jump])).passed)
        XCTAssertTrue(eval(c, window([(10.5, .playing, 20), (11, .playing, 20.6)], events: [jump])).passed)
        // Another player's jump says nothing about this one.
        jump.player = 2
        XCTAssertTrue(eval(c, window(frozen, events: [jump])).passed)
    }

    /// A window may carry one sample from before the press, for the current state. It is not "since the press".
    func testTheCarriedSampleIsNotSinceThePress() {
        var at = valid(.playerPosition)
        at.seconds = 30
        let text = check(.playerSubtitleText) { $0.text = "hello" }
        func pressed(_ tuples: [Tuple]) -> PlayerWindow {
            var w = window(tuples) { $0.subtitleText = "hello" }
            w.from = 5
            return w
        }
        var old = pressed([(4, .paused, 30)])
        XCTAssertFalse(eval(at, old).passed)
        XCTAssertFalse(eval(text, old).passed)
        XCTAssertEqual(eval(text, old).actual, "no subtitle shown")
        XCTAssertTrue(eval(check(.playerStatus) { $0.status = .paused }, old).passed)
        old = pressed([(4, .paused, 30), (5, .paused, 30)])
        XCTAssertTrue(eval(at, old).passed)
        XCTAssertTrue(eval(text, old).passed)
    }

    /// The probe sends samples only while a player lives, so an old one says nothing about now.
    func testChecksAboutNowFailOnceThePlayerIsGone() {
        let now = [valid(.playerStatus), check(.playerStatus) { $0.status = .ended }, valid(.playerAudio),
                   check(.playerSubtitles), valid(.playerPicture),
                   check(.playerPosition) { $0.seconds = 1; $0.compare = .atLeast }]
        func played(to: Double) -> PlayerWindow {
            window([(0.5, .playing, 0.5), (1.5, .playing, 1.5)], to: to) {
                $0.audio = english; $0.audioOptions = [english]; $0.videoHeight = 720
            }
        }
        for c in now {
            let gone = eval(c, played(to: 2.6))
            XCTAssertFalse(gone.passed, c.describe)
            XCTAssertEqual(gone.actual, "No player now", c.describe)
            XCTAssertEqual(eval(c, played(to: 2.5)).passed, c.status != .ended, c.describe)
        }
    }

    /// A press that closes the player at once leaves no sample after it.
    func testAPlayerClosedByThePressIsGone() {
        var w = window(to: 10)
        w.previous = PlayerSample(ts: -0.1, player: 1, item: 1, state: PlayerState(status: .playing, position: 1, rate: 1, muted: false))
        for kind in kinds {
            let c = valid(kind)
            XCTAssertFalse(eval(c, w).passed, "\(kind)")
            XCTAssertEqual(eval(c, w).actual, c.sticks || c.isAtEnd ? "No AVPlayer found in the app" : "No player now", "\(kind)")
        }
    }

    /// Apps close the player when the video ends.
    func testEndedStaysTrueOnceThePlayerIsGone() {
        let ended = check(.playerStatus) { $0.status = .ended }
        XCTAssertTrue(eval(ended, window([(0, .playing, 59), (1, .ended, 60)], to: 10)).passed)
        XCTAssertEqual(eval(valid(.playerStatus), window([(0, .playing, 59), (1, .ended, 60)], to: 10)).actual, "No player now")
    }

    func testWhatHappenedStaysTrueOnceThePlayerIsGone() {
        let events = [event(.jump, from: 0, to: 10), event(.load), event(.error, http: 404)]
        let w = window([(1, .playing, 30)], events: events, to: 10) { $0.subtitleText = "hello" }
        for c in [valid(.playerPosition), check(.playerSkipped) { $0.seconds = 10 }, check(.playerSubtitleText) { $0.text = "hello" },
                  check(.playerLoads) { $0.number = 1; $0.compare = .exactly }, check(.playerError)] {
            XCTAssertTrue(eval(c, w).passed, c.describe)
        }
        XCTAssertTrue(eval(check(.playerNoErrors), window([(1, .playing, 30)], to: 10)).passed)
    }

    /// While the app's main thread is blocked no samples are taken. The same player's next one shows that it lived.
    func testAPlayerWithALaterSampleIsNotGone() {
        var w = window([(0, .playing, 0), (1, .playing, 1)], to: 3) { $0.audio = english; $0.audioOptions = [english] }
        w.next = PlayerSample(ts: 3.5, player: 1, item: 1, state: w.samples[1].state)
        XCTAssertTrue(eval(valid(.playerAudio), w).passed)
        XCTAssertTrue(eval(valid(.playerStatus), w).passed)
        w.next?.player = 2
        XCTAssertEqual(eval(valid(.playerAudio), w).actual, "No player now")
    }

    func testStatusReadsTheLastState() {
        let c = check(.playerStatus) { $0.status = .paused }
        let r = eval(c, window([(0, .paused, 1), (1, .playing, 2)]))
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.expected, "paused")
        XCTAssertEqual(r.actual, "playing")
        XCTAssertTrue(eval(c, window([(0, .playing, 1), (1, .paused, 2)])).passed)
    }

    func testPositionAt() {
        let c = valid(.playerPosition)
        for p in [28.0, 30, 32] { XCTAssertTrue(eval(c, window([(0, .playing, p)])).passed, "\(p)") }
        let late = eval(c, window([(0, .playing, 32.5)]))
        XCTAssertFalse(late.passed)
        XCTAssertEqual(late.expected, "position at 0:30")
        XCTAssertEqual(late.actual, "0:32")
        XCTAssertTrue(eval(c, window([(0, .playing, 30), (20, .playing, 50)])).passed)
        var wide = c
        wide.tolerance = 3
        XCTAssertTrue(eval(wide, window([(0, .playing, 32.5)])).passed)
    }

    func testPositionAtLeast() {
        let c = check(.playerPosition) { $0.seconds = 30; $0.compare = .atLeast }
        XCTAssertTrue(eval(c, window([(0, .playing, 30)])).passed)
        XCTAssertFalse(eval(c, window([(0, .playing, 40), (1, .playing, 10)])).passed)
    }

    func testSkippedAddsUpJumps() {
        let twice = window(events: [event(.jump, from: 0, to: 10), event(.jump, from: 11, to: 21)])
        XCTAssertTrue(eval(check(.playerSkipped) { $0.seconds = 20 }, twice).passed)
        let back = window(events: [event(.jump, from: 0, to: 10), event(.jump, from: 11, to: 1)])
        XCTAssertFalse(eval(check(.playerSkipped) { $0.seconds = 10 }, back).passed)
        let played = window([(0, .playing, 0), (12, .playing, 12)])
        let r = eval(check(.playerSkipped) { $0.seconds = 10 }, played)
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.expected, "skipped by +10 s")
        XCTAssertEqual(r.actual, "no skip")
        // A skip smaller than the tolerance still needs a jump.
        XCTAssertFalse(eval(check(.playerSkipped) { $0.seconds = 1 }, played).passed)
    }

    func testAudioMatchesLanguage() {
        func playing(_ audio: PlayerOption?, _ options: [PlayerOption]) -> PlayerWindow {
            window([(0, .playing, 1)]) { $0.audio = audio; $0.audioOptions = options }
        }
        let c = valid(.playerAudio)
        let anglais = PlayerOption(name: "Anglais", language: "en")
        XCTAssertTrue(eval(c, playing(anglais, [anglais, french])).passed)
        // Two options share `en`: the name decides.
        let commentary = PlayerOption(name: "Commentary", language: "en")
        XCTAssertFalse(eval(c, playing(commentary, [english, commentary])).passed)
        XCTAssertTrue(eval(c, playing(english, [english, commentary])).passed)
        let byName = check(.playerAudio) { $0.option = PlayerOption(name: "English") }
        XCTAssertTrue(eval(byName, playing(PlayerOption(name: "English"), [])).passed)
        XCTAssertFalse(eval(byName, playing(PlayerOption(name: "Anglais"), [])).passed)
        let r = eval(c, playing(french, [english, french]))
        XCTAssertEqual(r.expected, "audio English")
        XCTAssertEqual(r.actual, "French (available: English, French)")
    }

    func testSubtitles() {
        func playing(_ subtitle: PlayerOption?) -> PlayerWindow {
            window([(0, .playing, 1)]) { $0.subtitle = subtitle; $0.subtitleOptions = [english, french] }
        }
        let off = check(.playerSubtitles)
        XCTAssertTrue(eval(off, playing(nil)).passed)
        XCTAssertFalse(eval(off, playing(english)).passed)
        let on = check(.playerSubtitles) { $0.option = english }
        XCTAssertTrue(eval(on, playing(english)).passed)
        let r = eval(on, playing(nil))
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.expected, "subtitles English")
        XCTAssertEqual(r.actual, "off (available: English, French)")
    }

    /// "Subtitles off" must not pass only because the lists are not there yet.
    func testAudioAndSubtitlesFailUntilTheTracksAreKnown() {
        func state(_ status: PlayerStatus, known: Bool?) -> PlayerWindow {
            window([(0, status, 1)]) {
                $0.audio = english; $0.audioOptions = [english]; $0.tracksKnown = known
            }
        }
        for c in [valid(.playerAudio), check(.playerSubtitles)] {
            for w in [state(.playing, known: false), state(.loading, known: true), state(.loading, known: nil)] {
                let r = eval(c, w)
                XCTAssertFalse(r.passed, "\(c.kind)")
                XCTAssertEqual(r.actual, "audio and subtitles are not loaded yet", "\(c.kind)")
            }
            XCTAssertTrue(eval(c, state(.playing, known: true)).passed, "\(c.kind)")
            // Old data does not say.
            XCTAssertTrue(eval(c, state(.playing, known: nil)).passed, "\(c.kind)")
        }
    }

    func testSubtitleTextLooksAtTheWholeWindow() {
        var w = window([(0, .playing, 1), (1, .playing, 2)])
        w.samples[0].state.subtitleText = "Oh, hello there"
        let c = check(.playerSubtitleText) { $0.text = "hello" }
        XCTAssertTrue(eval(c, w).passed)
        let r = eval(check(.playerSubtitleText) { $0.text = "bye" }, w)
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.actual, "\"Oh, hello there\"")
        XCTAssertEqual(eval(c, window([(0, .playing, 1)])).actual, "no subtitle shown")
    }

    func testPicture() {
        func playing(_ height: Int?) -> PlayerWindow { window([(0, .playing, 1)]) { $0.videoHeight = height } }
        let atMost = check(.playerPicture) { $0.number = 720; $0.compare = .atMost }
        XCTAssertTrue(eval(atMost, playing(720)).passed)
        XCTAssertFalse(eval(atMost, playing(1080)).passed)
        XCTAssertFalse(eval(atMost, playing(nil)).passed)
        let atLeast = check(.playerPicture) { $0.number = 720; $0.compare = .atLeast }
        XCTAssertTrue(eval(atLeast, playing(1080)).passed)
        let r = eval(atLeast, playing(480))
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.expected, "picture at least 720 lines")
        XCTAssertEqual(r.actual, "480 lines")
    }

    func testLoads() {
        let w = window(events: [event(.load), event(.load), event(.load)])
        func passed(_ compare: CheckCompare, _ n: Int) -> Bool {
            eval(check(.playerLoads) { $0.number = n; $0.compare = compare }, w).passed
        }
        XCTAssertEqual([2, 3, 4].map { passed(.exactly, $0) }, [false, true, false])
        XCTAssertEqual([2, 3, 4].map { passed(.atLeast, $0) }, [true, true, false])
        XCTAssertEqual([2, 3, 4].map { passed(.atMost, $0) }, [false, true, true])
        let r = eval(check(.playerLoads) { $0.number = 1; $0.compare = .exactly }, w)
        XCTAssertEqual(r.expected, "exactly 1 load")
        XCTAssertEqual(r.actual, "3 loads")
    }

    func testErrorMatchesCodeOrHTTP() {
        let c404 = check(.playerError) { $0.code = 404 }
        XCTAssertTrue(eval(c404, window(events: [event(.error, http: 404)])).passed)
        XCTAssertTrue(eval(c404, window(events: [event(.error, code: 404)])).passed)
        let other = eval(c404, window(events: [event(.error, domain: "NSURLErrorDomain", code: -1100)]))
        XCTAssertFalse(other.passed)
        XCTAssertEqual(other.actual, "NSURLErrorDomain -1100")
        let any = check(.playerError)
        XCTAssertTrue(eval(any, window(events: [event(.error, code: -1)])).passed)
        let none = eval(any, window([(0, .playing, 1)]))
        XCTAssertFalse(none.passed)
        XCTAssertEqual(none.expected, "player error")
        XCTAssertEqual(none.actual, "no error (playing)")
        XCTAssertEqual(eval(any, window([(0, .playing, 1)], to: 10)).actual, "no error (no player now)")
    }

    func testNoErrors() {
        let c = check(.playerNoErrors)
        XCTAssertTrue(eval(c, window([(0, .playing, 1)])).passed)
        let r = eval(c, window([(0, .playing, 1)], events: [event(.error, http: 500), event(.stall)]))
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.actual, "HTTP 500, stall")
    }

    func testErrorAfterThePlayerIsGone() {
        let w = window(events: [event(.load), event(.error, http: 404)])
        XCTAssertTrue(eval(check(.playerError), w).passed)
        XCTAssertTrue(eval(check(.playerLoads) { $0.number = 1; $0.compare = .exactly }, w).passed)
        let r = eval(valid(.playerStatus), w)
        XCTAssertFalse(r.passed)
        XCTAssertEqual(r.actual, "No player now")
        for kind in [CheckKind.playerAudio, .playerSubtitles, .playerPicture] {
            XCTAssertEqual(eval(valid(kind), w).actual, "No player now", "\(kind)")
        }
        XCTAssertEqual(eval(check(.playerPosition) { $0.seconds = 0; $0.compare = .atLeast }, w).actual,
                       "No player now")
    }

    func testAtEndAndSticks() {
        let compares: [CheckCompare?] = [nil, .at, .atLeast, .atMost, .exactly]
        let others: [CheckKind] = [.textIs, .textContains, .visible, .focusIs, .apiCalled, .noApiErrors, .eventSent,
                                   .apiMatchesRecording]
        for kind in kinds + others {
            for compare in compares {
                let c = check(kind) { $0.compare = compare }
                let atEnd = kind == .playerNoErrors
                    || (kind == .playerLoads && (compare == .exactly || compare == .atMost))
                let sticks = kind == .playerSkipped || kind == .playerSubtitleText || kind == .playerError
                    || (kind == .playerPosition && compare == .at) || (kind == .playerLoads && compare == .atLeast)
                XCTAssertEqual(c.isAtEnd, atEnd, "\(kind) \(String(describing: compare))")
                XCTAssertEqual(c.sticks, sticks, "\(kind) \(String(describing: compare))")
                XCTAssertEqual(c.isPlayer, kinds.contains(kind), "\(kind)")
            }
        }
    }

    func testValidation() {
        let invalid: [CheckKind: (inout Check) -> Void] = [
            .playerStatus: { $0.status = .buffering },
            .playerPosition: { $0.seconds = -1 },
            .playerSkipped: { $0.seconds = 0 },
            .playerAudio: { $0.option = nil },
            .playerSubtitleText: { $0.text = "" },
            .playerPicture: { $0.number = 0 },
            .playerLoads: { $0.number = -1 },
        ]
        for kind in kinds {
            XCTAssertNil(valid(kind).validationError, "\(kind)")
            guard let breakIt = invalid[kind] else { continue }
            var c = valid(kind)
            breakIt(&c)
            XCTAssertNotNil(c.validationError, "\(kind)")
        }
        // Every subtitle choice is valid (nil = off) and so is any code; neither has an invalid case of its own.
        XCTAssertNil(check(.playerSubtitles) { $0.option = english }.validationError)
        XCTAssertNil(check(.playerError) { $0.code = 404 }.validationError)

        func error(_ kind: CheckKind, _ edit: (inout Check) -> Void) -> String? {
            var c = valid(kind)
            edit(&c)
            return c.validationError
        }
        XCTAssertNotNil(error(.playerStatus) { $0.status = nil })
        XCTAssertNotNil(error(.playerPosition) { $0.compare = .exactly })
        XCTAssertNotNil(error(.playerPosition) { $0.seconds = nil })
        XCTAssertNotNil(error(.playerSkipped) { $0.seconds = nil })
        XCTAssertNotNil(error(.playerPicture) { $0.compare = .exactly })
        XCTAssertNotNil(error(.playerLoads) { $0.number = nil })
        XCTAssertNotNil(error(.playerLoads) { $0.compare = .at })
        XCTAssertNotNil(error(.playerPosition) { $0.tolerance = -1 })
        XCTAssertNil(error(.playerPosition) { $0.tolerance = 0 })
        XCTAssertNil(error(.playerStatus) { $0.within = 1 })
        XCTAssertNil(error(.playerStatus) { $0.within = 600 })
        XCTAssertNotNil(error(.playerStatus) { $0.within = 0 })
        XCTAssertNotNil(error(.playerStatus) { $0.within = 601 })
    }

    func testDescribe() {
        XCTAssertEqual(valid(.playerStatus).describe, "Player is playing")
        XCTAssertEqual(valid(.playerPosition).describe, "Position is at 0:30")
        XCTAssertEqual(valid(.playerSkipped).describe, "Skipped by -10 s")
        XCTAssertEqual(valid(.playerAudio).describe, "Audio is English")
        XCTAssertEqual(valid(.playerSubtitles).describe, "Subtitles are off")
        XCTAssertEqual(valid(.playerSubtitleText).describe, "Subtitle text contains \"Hello\"")
        XCTAssertEqual(valid(.playerPicture).describe, "Picture is at most 720 lines")
        XCTAssertEqual(valid(.playerLoads).describe, "Stream loads at most 0 times")
        XCTAssertEqual(valid(.playerError).describe, "Player error")
        XCTAssertEqual(check(.playerError) { $0.code = 404 }.describe, "Player error 404")
        XCTAssertEqual(valid(.playerNoErrors).describe, "No player errors or stalls")
    }

    func testOldCheckDecodes() throws {
        let json = #"{"id":"c-00000001","kind":"textIs","onFocus":false,"text":"Play"}"#
        let c = try JSONDecoder().decode(Check.self, from: Data(json.utf8))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(String(decoding: try encoder.encode(c), as: UTF8.self), json)
    }

    func testNewFieldsRoundTrip() throws {
        let c = check(.playerAudio) {
            $0.status = .paused; $0.seconds = 1.5; $0.tolerance = 3; $0.number = 4; $0.compare = .atLeast
            $0.option = english; $0.code = 404; $0.within = 60
        }
        XCTAssertEqual(try JSONDecoder().decode(Check.self, from: JSONEncoder().encode(c)), c)
    }
}
