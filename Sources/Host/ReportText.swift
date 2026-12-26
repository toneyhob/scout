import UITest

enum ReportLang: String, Codable, Sendable { case en, th }

/// Every text of a report but those that come from the app or the Host, which stay as they are.
struct ReportText: Sendable {
    typealias Count = @Sendable (Int) -> String
    typealias Value = @Sendable (String) -> String

    // Top lines
    let tests, countPassed, countFailed, countErrors, countStopped: Count
    let steps, failedAtStep, weakened, screensDiffer, unsettled, missed: Count
    let failedAtOpening, failedAtGoneStep, noChecks, unknownVersion: String

    // Results
    let passed, failed, error, stopped, running, notPlayed, notJudged: String
    let notSettled, stillBusy, stillMoving: String

    // One test
    let mayHaveChanged, goneStep: String
    let setUp, mocked, video, videoApp, videoScout, videoUrl: String
    let failsAlways, minutes, seconds: Value
    let failsFirst: @Sendable (_ status: String, _ loads: Int) -> String

    // Changes
    let changes, hides, page, ai, defaults: String
    let otherChanges: Count
    let checkAdded, checkChanged, checkRemoved, stepDeleted, rerecorded: String
    let mockOn, mockOff, answerEdited, answerRemoved, videoChanged, settingChanged: String
    let ignoreAdded, ignoreRemoved, screenAccepted: String
    let sameStatus: Value
    let stepTimeout, launchTimeout, focusRecheck, screenMaxDiff, screenMinSpot, quiet: String
    let selectGap, stableFor, idleHorizon, excludeHosts, volatileParams: String

    // One step
    let stepsHeading, openingScreen, noImage, details, expected, found, goneCheck: String
    let step: Count
    let press: Value
    let pressOn: @Sendable (_ key: String, _ element: String) -> String
    let up, down, left, right, select, menu, playPause: String
    let checks, calls, mockedCall, events, screen, dataMiss, otherMoment: String

    // Screen comparison
    let screenMatches, screenDiffers, differsInSize, skipEdited, skipRenamed, skipNotPlayed, skipOtherMoment, skipVideo: String
    let noBaseline, newBaseline, realApi: String
    let differsBy, marked: Value

    // Player
    let player, fromPress, fromLaunch: String
    let playerNone, loading, playing, paused, buffering, ended, playerFailed: String
    let audio, subtitles, load, otherPlayer: Value
    let subtitlesOff, stalled, playedToEnd, playerError: String
    let players: Count
    let answered, skippedBy: @Sendable (String, String) -> String

    let madeWith: @Sendable (_ version: String, _ date: String) -> String

    static func of(_ lang: ReportLang) -> ReportText { lang == .th ? th : en }

    private static func plural(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    static let en = ReportText(
        tests: { plural($0, "test") }, countPassed: { "\($0) passed" }, countFailed: { "\($0) failed" },
        countErrors: { plural($0, "error") }, countStopped: { "\($0) stopped" },
        steps: { plural($0, "step") }, failedAtStep: { "step \($0)" },
        weakened: { "\(plural($0, "change")) can hide a failure" },
        screensDiffer: { $0 == 1 ? "1 screen differs" : "\($0) screens differ" },
        unsettled: { "\(plural($0, "screen")) did not settle" }, missed: { "\(plural($0, "call")) missing from the recorded data" },
        failedAtOpening: "opening screen", failedAtGoneStep: "at a step no longer in the test",
        noChecks: "no checks: only that the steps could be played", unknownVersion: "app version unknown",
        passed: "Passed", failed: "Failed", error: "Error", stopped: "Stopped", running: "Running",
        notPlayed: "Not played", notJudged: "Not judged",
        notSettled: "Not settled", stillBusy: "Not settled: app still busy", stillMoving: "Not settled: screen kept moving",
        mayHaveChanged: "This run was made before SCOUT kept a copy of the test with each run. The steps, checks and set-up below are from the test as it was when this report was made, and may have changed since the run.",
        goneStep: "The step that failed is no longer in the test, so it is not in the list below.",
        setUp: "Set up for this test", mocked: "Mocked answers", video: "Video",
        videoApp: "App's own video", videoScout: "SCOUT test video", videoUrl: "Video at",
        failsAlways: { "HTTP \($0) for every load" }, minutes: { "\($0) min" }, seconds: { "\($0) s" },
        failsFirst: { "HTTP \($0) for the first \(plural($1, "load"))" },
        changes: "Changes since the recording", hides: "Can hide a failure", page: "page", ai: "AI", defaults: "defaults",
        otherChanges: { plural($0, "other change") },
        checkAdded: "Check added", checkChanged: "Check changed", checkRemoved: "Check removed",
        stepDeleted: "Step deleted", rerecorded: "Recorded again from here",
        mockOn: "Mock turned on", mockOff: "Mock turned off",
        answerEdited: "Mocked answer edited", answerRemoved: "Mocked answer removed",
        videoChanged: "Video changed", settingChanged: "Setting changed",
        ignoreAdded: "Ignored address added", ignoreRemoved: "Ignored address removed",
        screenAccepted: "Screen accepted as the new baseline",
        sameStatus: { "status \($0)" },
        stepTimeout: "Wait for the screen to settle per step", launchTimeout: "Wait for the app to open",
        focusRecheck: "Longest wait for the screen to reach its recorded state",
        screenMaxDiff: "Most of the picture that may differ", screenMinSpot: "Smallest spot that counts as different",
        quiet: "Stillness needed to count as settled", selectGap: "Pause before pressing Select",
        stableFor: "Time the screen must stay unchanged", idleHorizon: "Look-ahead for app timers",
        excludeHosts: "Hosts that never use recorded data", volatileParams: "Query parameters ignored when matching",
        stepsHeading: "Steps", openingScreen: "Opening screen", noImage: "No image", details: "Details",
        expected: "Expected", found: "Found", goneCheck: "A check no longer in the test",
        step: { "Step \($0)" }, press: { "Press \($0)" }, pressOn: { "Press \($0) on \($1)" },
        up: "Up", down: "Down", left: "Left", right: "Right", select: "Select", menu: "Menu", playPause: "Play/Pause",
        checks: "Checks", calls: "API calls", mockedCall: "Mocked", events: "Firebase events", screen: "Screen",
        dataMiss: "Not in the recorded data, and the real call failed",
        otherMoment: "A screen from another moment of this run, not what this press led to",
        screenMatches: "Screen matches the baseline", screenDiffers: "Screen differs from the baseline",
        differsInSize: "Screen differs from the baseline: different screen size",
        skipEdited: "Screen not compared: data was edited", skipRenamed: "Screen not compared: a text check changes it",
        skipNotPlayed: "Screen not compared: no picture from this run",
        skipOtherMoment: "Screen not compared: the picture is from another moment of this run",
        skipVideo: "Screen not compared: the video fills the screen",
        noBaseline: "Screen not compared: no baseline for this device yet",
        newBaseline: "Screen not compared: this run's picture is the new baseline",
        realApi: "This step used the real API; its data may have changed",
        differsBy: { "Screen differs from the baseline: \($0)% of the picture" }, marked: { "\($0), differences marked in red" },
        player: "Video player", fromPress: "times count from the press", fromLaunch: "times count from the launch",
        playerNone: "No video", loading: "Loading", playing: "Playing", paused: "Paused", buffering: "Buffering",
        ended: "Ended", playerFailed: "Failed",
        audio: { "Audio \($0)" }, subtitles: { "Subtitles \($0)" }, load: { "Load \($0)" },
        otherPlayer: { "Another player: \($0)" },
        subtitlesOff: "Subtitles off", stalled: "Stalled", playedToEnd: "Played to the end", playerError: "Error",
        players: { plural($0, "player") }, answered: { "\($0) answered \($1)" }, skippedBy: { "Skipped \($0) s, \($1)" },
        madeWith: { "Made with SCOUT \($0) on \($1)" })

    static let th = ReportText(
        tests: { "\($0) test" }, countPassed: { "ผ่าน \($0)" }, countFailed: { "ไม่ผ่าน \($0)" },
        countErrors: { "ผิดพลาด \($0)" }, countStopped: { "ถูกหยุด \($0)" },
        steps: { "\($0) step" }, failedAtStep: { "step \($0)" },
        weakened: { "มีการแก้ไข \($0) อย่างที่อาจทำให้มองไม่เห็นข้อผิดพลาด" },
        screensDiffer: { "หน้าจอต่าง \($0) จอ" },
        unsettled: { "หน้าจอยังไม่นิ่ง \($0) จอ" }, missed: { "การเรียก API ที่ไม่มีในข้อมูลที่บันทึกไว้ \($0) ครั้ง" },
        failedAtOpening: "หน้าเปิดแอป", failedAtGoneStep: "ที่ step ซึ่งไม่มีใน test แล้ว",
        noChecks: "ไม่มี check: ดูแค่ว่าเล่นแต่ละ step ได้หรือไม่", unknownVersion: "ไม่ทราบเวอร์ชันแอป",
        passed: "ผ่าน", failed: "ไม่ผ่าน", error: "ผิดพลาด", stopped: "ถูกหยุด", running: "กำลังเล่น",
        notPlayed: "ไม่ได้เล่น", notJudged: "ไม่ได้ตรวจ",
        notSettled: "ยังไม่นิ่ง", stillBusy: "ยังไม่นิ่ง: แอปยังทำงานอยู่", stillMoving: "ยังไม่นิ่ง: หน้าจอยังขยับอยู่",
        mayHaveChanged: "run นี้เกิดก่อนที่ SCOUT จะเก็บสำเนา test ไว้กับแต่ละ run ส่วน step, check และการตั้งค่าด้านล่างมาจาก test ตอนที่ทำรายงาน ซึ่งอาจถูกแก้ไขหลัง run นี้",
        goneStep: "step ที่ไม่ผ่านไม่มีใน test แล้ว จึงไม่อยู่ในรายการด้านล่าง",
        setUp: "การตั้งค่าของ test นี้", mocked: "คำตอบที่ mock", video: "วิดีโอ",
        videoApp: "วิดีโอของแอป", videoScout: "วิดีโอทดสอบของ SCOUT", videoUrl: "วิดีโอที่",
        failsAlways: { "HTTP \($0) ทุกครั้งที่โหลด" }, minutes: { "\($0) นาที" }, seconds: { "\($0) วินาที" },
        failsFirst: { "HTTP \($0) ในการโหลด \($1) ครั้งแรก" },
        changes: "การแก้ไขหลังบันทึก", hides: "อาจทำให้มองไม่เห็นข้อผิดพลาด", page: "หน้าเว็บ", ai: "AI", defaults: "ค่าเริ่มต้น",
        otherChanges: { "การแก้ไขอื่น \($0) อย่าง" },
        checkAdded: "เพิ่ม check", checkChanged: "แก้ check", checkRemoved: "ลบ check",
        stepDeleted: "ลบ step", rerecorded: "บันทึกใหม่ตั้งแต่ตรงนี้",
        mockOn: "เปิด mock", mockOff: "ปิด mock",
        answerEdited: "แก้คำตอบที่ mock", answerRemoved: "ลบคำตอบที่ mock",
        videoChanged: "เปลี่ยนวิดีโอ", settingChanged: "เปลี่ยนการตั้งค่า",
        ignoreAdded: "เพิ่มที่อยู่ที่ไม่สนใจ", ignoreRemoved: "ลบที่อยู่ที่ไม่สนใจ",
        screenAccepted: "ยอมรับหน้าจอเป็นภาพต้นแบบใหม่",
        sameStatus: { "status \($0)" },
        stepTimeout: "รอหน้าจอนิ่งต่อ step", launchTimeout: "รอแอปเปิด",
        focusRecheck: "รอหน้าจอถึงสภาพที่บันทึกไว้ได้นานสุด",
        screenMaxDiff: "ส่วนของภาพที่ต่างได้มากที่สุด", screenMinSpot: "จุดต่างที่เล็กที่สุดที่นับ",
        quiet: "ถือว่านิ่งเมื่อไม่ขยับ", selectGap: "เว้นก่อนกด Select",
        stableFor: "เวลาที่หน้าจอต้องไม่เปลี่ยน", idleHorizon: "นับ timer ของแอปที่จะทำงานภายใน",
        excludeHosts: "host ที่ไม่ใช้ข้อมูลที่บันทึก", volatileParams: "query parameter ที่ไม่สนใจตอนจับคู่",
        stepsHeading: "Step", openingScreen: "หน้าเปิดแอป", noImage: "ไม่มีภาพ", details: "รายละเอียด",
        expected: "ควรเป็น", found: "ที่พบ", goneCheck: "check ที่ไม่มีใน test แล้ว",
        step: { "Step \($0)" }, press: { "กด \($0)" }, pressOn: { "กด \($0) ที่ \($1)" },
        up: "ขึ้น", down: "ลง", left: "ซ้าย", right: "ขวา", select: "Select", menu: "Menu", playPause: "Play/Pause",
        checks: "Check", calls: "การเรียก API", mockedCall: "Mock", events: "Firebase event", screen: "หน้าจอ",
        dataMiss: "ไม่มีในข้อมูลที่บันทึกไว้ และเรียกจริงไม่สำเร็จ",
        otherMoment: "หน้าจอจากช่วงอื่นของ run นี้ ไม่ใช่ผลของการกดครั้งนี้",
        screenMatches: "หน้าจอตรงกับภาพต้นแบบ", screenDiffers: "หน้าจอต่างจากภาพต้นแบบ",
        differsInSize: "หน้าจอต่างจากภาพต้นแบบ: ขนาดจอไม่เท่ากัน",
        skipEdited: "ไม่เทียบหน้าจอ: ข้อมูลถูกแก้", skipRenamed: "ไม่เทียบหน้าจอ: มี text check ที่เปลี่ยนข้อความ",
        skipNotPlayed: "ไม่เทียบหน้าจอ: run นี้ไม่มีภาพ",
        skipOtherMoment: "ไม่เทียบหน้าจอ: ภาพมาจากช่วงอื่นของ run นี้", skipVideo: "ไม่เทียบหน้าจอ: วิดีโอเต็มจอ",
        noBaseline: "ไม่เทียบหน้าจอ: ยังไม่มีภาพต้นแบบของเครื่องนี้",
        newBaseline: "ไม่เทียบหน้าจอ: ภาพจาก run นี้เป็นภาพต้นแบบใหม่",
        realApi: "step นี้ใช้ API จริง ข้อมูลอาจเปลี่ยนเอง",
        differsBy: { "หน้าจอต่างจากภาพต้นแบบ: \($0)% ของภาพ" }, marked: { "\($0) จุดที่ต่างเป็นสีแดง" },
        player: "ตัวเล่นวิดีโอ", fromPress: "นับเวลาจากตอนกดปุ่ม", fromLaunch: "นับเวลาจากตอนเปิดแอป",
        playerNone: "ไม่มีวิดีโอ", loading: "กำลังโหลด", playing: "เล่นอยู่", paused: "หยุดชั่วคราว",
        buffering: "รอข้อมูลวิดีโอ", ended: "เล่นจบแล้ว", playerFailed: "เล่นไม่ได้",
        audio: { "เสียง \($0)" }, subtitles: { "คำบรรยาย \($0)" }, load: { "โหลด \($0)" },
        otherPlayer: { "ตัวเล่นอื่น: \($0)" },
        subtitlesOff: "ปิดคำบรรยาย", stalled: "สะดุด", playedToEnd: "เล่นจนจบ", playerError: "Error",
        players: { "มีตัวเล่น \($0) ตัว" }, answered: { "\($0) ตอบ \($1)" }, skippedBy: { "ข้ามไป \($0) วินาที, \($1)" },
        madeWith: { "สร้างด้วย SCOUT \($0) เมื่อ \($1)" })
}

extension ReportText {
    func result(_ status: RunStatus) -> String {
        switch status {
        case .running: return running
        case .passed: return passed
        case .failed: return failed
        case .error: return error
        case .stopped: return stopped
        }
    }

    func unsettled(_ reason: SettleReason?) -> String {
        switch reason {
        case .appBusy: return stillBusy
        case .screenMoving: return stillMoving
        case nil: return notSettled
        }
    }

    func key(_ key: RemoteKey) -> String {
        switch key {
        case .up: return up
        case .down: return down
        case .left: return left
        case .right: return right
        case .select: return select
        case .menu: return menu
        case .playPause: return playPause
        }
    }

    func change(_ kind: TestChange.Kind) -> String {
        switch kind {
        case .checkAdded: return checkAdded
        case .checkChanged: return checkChanged
        case .checkRemoved: return checkRemoved
        case .stepDeleted: return stepDeleted
        case .rerecorded: return rerecorded
        case .mockOn: return mockOn
        case .mockOff: return mockOff
        case .answerEdited: return answerEdited
        case .answerRemoved: return answerRemoved
        case .videoChanged: return videoChanged
        case .settingChanged: return settingChanged
        case .ignoreAdded: return ignoreAdded
        case .ignoreRemoved: return ignoreRemoved
        case .screenAccepted: return screenAccepted
        }
    }

    /// The name of a `TestSettings` key, and how its values read.
    func setting(_ key: String) -> (name: String, value: Value) {
        let percent: Value = { "\($0)%" }
        let defaults = defaults
        let list: Value = { $0.isEmpty ? defaults : $0 }
        switch key {
        case "stepTimeout": return (stepTimeout, seconds)
        case "launchTimeout": return (launchTimeout, seconds)
        case "focusRecheck": return (focusRecheck, seconds)
        case "quiet": return (quiet, seconds)
        case "selectGap": return (selectGap, seconds)
        case "stableFor": return (stableFor, seconds)
        case "idleHorizon": return (idleHorizon, seconds)
        case "screenMaxDiffPercent": return (screenMaxDiff, percent)
        case "screenMinSpotPercent": return (screenMinSpot, percent)
        case "dataExcludeHosts": return (excludeHosts, list)
        case "volatileParams": return (volatileParams, list)
        default: return (key, { $0 })
        }
    }

    func video(_ video: PlayerSettings.Video) -> String {
        switch video {
        case .app: return videoApp
        case .scout: return videoScout
        case .url: return videoUrl
        }
    }

    func player(_ status: PlayerStatus) -> String {
        switch status {
        case .none: return playerNone
        case .loading: return loading
        case .playing: return playing
        case .paused: return paused
        case .buffering: return buffering
        case .ended: return ended
        case .failed: return playerFailed
        }
    }

    func skipped(_ reason: ScreenSkipReason) -> String {
        switch reason {
        case .editedData: return skipEdited
        case .renamed: return skipRenamed
        case .notPlayed: return skipNotPlayed
        case .video: return skipVideo
        }
    }
}
