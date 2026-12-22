// The keyboard while it is on: the key tap, the decoder process and the typist, all on the main thread.
import Carbon
import Cocoa

final class Engine {
    private let layout = Layout()
    private let decoder: ServerDecoder
    var onDecoderFailed: (() -> Void)?
    var onModel: ((Bool) -> Void)?
    var onTrustLost: (() -> Void)?
    var onHandOff: (() -> Void)?
    var modelUp: Bool { decoder.isReady }
    var handState: String { decoder.handState?.rawValue ?? "" }
    var takesNames: Bool { decoder.takesNames }
    func giveNames(_ names: [String]) { decoder.giveNames(names) }
    private let typist: Typist
    private var tap: KeyTap?
    private let watch = FieldWatch()
    private var field = SuggestingField()
    private var nextByShiftsOn = true
    private let edit = ShiftEdit<HeldKey>()
    struct HeldKey { let key: TapKey; let hand: Hand? }
    private var alone = HandAlone()
    private var recognised: Hand?
    private var markAt: (at: TimeInterval, place: FrontGate.Front)?
    private var markBefore: (at: TimeInterval, place: FrontGate.Front)?
    private var handCountsKept: HandOdds.Counts?
    private static let keptCounts = UserDefaults(suiteName: "com.jacknaimer.naimer-keyboard.counts")
    private var lastGesture: (bin: String, kind: String)?
    private var lastPinAt: TimeInterval?
    private var selectReachLong = 400
    private var lastKeyTime: TimeInterval?
    private var lastRunKey: (time: TimeInterval, home: Bool, run: Int)?
    private var homeDown: [UInt16: (at: TimeInterval, next: UInt16?)] = [:]
    private var longHoldUp = false
    private var router = Router(typesOver: UserDefaults.standard.bool(forKey: "typeOverSelection"))
    private let routing = Log.Latency(every: 50, event: "tail-routing")
    private var timer: Timer?
    private var lastKeyAt: TimeInterval = 0
    private var counts: [String: Int] = [:]
    private let changedWords = Log.Changed()
    private var deletes = DeleteWatch()
    private var runCheck = RunCheck()
    private let resyncOn: Bool
    private let readQueue = DispatchQueue(label: "homerow.runcheck.read", qos: .userInteractive)
    private var readTimer: DispatchWorkItem?
    private var putOff: (since: TimeInterval, run: Int, items: Int)?
    private var readTimes = ResyncTimes(event: "resync-read-times")
    private var checkTimes = ResyncTimes(event: "resync-check-times")
    private var putOffTimes = ResyncTimes(event: "resync-put-off-times")
    private var dueSince: TimeInterval?
    private var repairs = 0
    static let maxRepairs = 3
    private var keys = 0
    private var countsPace = CountsPace()
    private let latency = Log.Latency(every: 200)
    private let keyWait = KeyWait()
    private var memoryBefore: (system: Memory.System, childPageins: UInt64?, finalsPageins: UInt64?)?
    private var activity: NSObjectProtocol?
    private var norman = true
    private var sourceObserver: NSObjectProtocol?
    private var offSince: TimeInterval?
    private var frontApp: String?
    private let wordWatch = WordWatch()
    private var frontPid: pid_t = 0
    private var appObserver: NSObjectProtocol?
    private var lockObservers: [NSObjectProtocol] = []
    private var sleepObservers: [NSObjectProtocol] = []
    private var authCheck: DispatchWorkItem?
    private var lockedSeen = false
    private var scrollMonitor: Any?
    private var barFocus = BarFocus()
    private var mouseUpMonitor: Any?
    private var kindlessRun = -1
    private var ahead = AheadOnce()
    private var clicksSeen = 0
    private var scrollAt: TimeInterval = 0
    private var scrollCheck: DispatchWorkItem?
    private let fieldLine = FieldLine()
    private var fieldLineLook: DispatchWorkItem?
    private var fieldLineNext: (on: Bool, readable: Bool)?
    private var lastDown: (at: TimeInterval, x: Double, y: Double) = (-10, 0, 0)
    private var lastAbove: (send: AboveSend, app: String, kind: String?)?
    private var selectAt: TimeInterval = 0
    private var selectCheck: DispatchWorkItem?
    static let selectQuiet: TimeInterval = 0.06
    static let scrollQuiet: TimeInterval = 0.4
    private var aboveSent = false
    private var abovePace = AbovePace()
    private let frontGate = FrontGate(windowId: { pid in
        let until = ProcessInfo.processInfo.systemUptime + 0.05
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        var v: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &v)
        guard e == .success, let w = v, CFGetTypeID(w) == AXUIElementGetTypeID() else {
            return e == .cannotComplete ? nil : ""
        }
        return AXAboveNode.documentId(ofWindow: w as! AXUIElement, until: until)
    }, askRole: { pid in
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &role) == .success
    }, field: { pid in Engine.fieldNow(pid) })
    private var appOfPid: [pid_t: String] = [:]
    private let focus = FocusKind()
    private let words = WordsCheck()
    private let fieldWordsOn: Bool
    private let wordsQueue = DispatchQueue(label: "homerow.words-look", qos: .userInitiated)
    private var wordsLookPending = false
    private var wordsGen = 0
    private var wordsTimes = ResyncTimes(event: "words-look-times")
    private var wordsScreens: [[Character]] = []
    private var wordsScreensRun = -1
    private var wordsAgain = 0
    private let line = LineCheck()
    private let lineCheckOn: Bool
    private let lineQueue = DispatchQueue(label: "homerow.line-look", qos: .userInitiated)
    private var lineTimer: DispatchWorkItem?
    private var lineLooking = false
    private var lineGen = 0
    private var lineTimes = ResyncTimes(event: "line-look-times")
    private var lineApp: String?
    private let barText = BarText()
    private let barLooker = BarLooker()
    private let readBarOn: Bool
    private var barTimer: DispatchWorkItem?
    private var barLooking = false
    private var barClicked = false
    private var barEmptied = false
    private var barAnswers: Bool?
    private var barTimes = ResyncTimes(event: "bar-look-times")
    private let readBoxOn: Bool
    private let boxResyncOn: Bool
    private let boxAheadOn: Bool
    private var boxAheadSent: (run: Int, before: [Character], after: [Character])?
    private var boxLeftByOwner = false
    private let boxClient = TermBoxClient()
    private let boxFollow = BoxFollow()
    private var boxCause = "focus"
    private var boxStarted = false
    private var boxTimes = ResyncTimes(event: "box-look-times")
    private let fieldKindOn: Bool
    private let focusGateOn: Bool
    private let readAboveOn: Bool
    private var hosts = PageHosts()
    private var sites: SiteWatch?
    private let readSitesOn: Bool
    private var siteTimes = ResyncTimes(event: "site-look-times")
    private var barWord: String?
    static let focusKeys: Set<UInt16> = [48, 97, 123, 124, 125, 126]
    static let notFocusKeys: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
    static func selects(_ code: UInt16, _ flags: CGEventFlags) -> Bool {
        if code == 0 { return flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]) == .maskCommand }
        return flags.contains(.maskShift) && [115, 116, 119, 121, 123, 124, 125, 126].contains(code)
    }
    static let idleEnd: TimeInterval = 20
    static let maxRewriteLimit = 400
    static let finalWaitLimitMs: Double = 150
    static let forgetAfter: TimeInterval = 600
    private var holds: HoldWatch
    private var holdTimer: DispatchWorkItem?
    private let holdOn: Bool
    static let holdDefaultMs: Double = 200
    static let pauseHoldDefaultMs: Double = 100
    private let holdTimes = HoldTimes(every: 200)
    private var longPresses = LongPresses()

    init() {
        let d = UserDefaults.standard
        let info = Bundle.main.infoDictionary ?? [:]
        func setting(_ key: String, _ infoKey: String, _ fallback: String) -> String {
            d.string(forKey: key) ?? (info[infoKey] as? String) ?? fallback
        }
        decoder = ServerDecoder(config: Engine.decoderConfig())
        var s = TypistSettings()
        let k = d.integer(forKey: "rewriteWords")
        if k > 0 { s.rewriteWords = k }
        let mr = d.integer(forKey: "maxRewriteChars")
        if mr > 0 { s.maxRewriteChars = min(mr, Engine.maxRewriteLimit) }
        let fw = d.double(forKey: "finalWaitMs")
        if fw > 0 { s.finalWait = min(fw, Engine.finalWaitLimitMs) / 1000 }
        fieldKindOn = d.object(forKey: "fieldKind") == nil || d.bool(forKey: "fieldKind")
        fieldWordsOn = d.object(forKey: "fieldWords") == nil || d.bool(forKey: "fieldWords")
        lineCheckOn = d.object(forKey: "lineCheck") == nil || d.bool(forKey: "lineCheck")
        focusGateOn = d.object(forKey: "focusGate") == nil || d.bool(forKey: "focusGate")
        frontGate.focusOn = focusGateOn
        frontGate.alwaysActive = Set(d.stringArray(forKey: "alwaysActiveApps") ?? [])
        focus.gecko = d.object(forKey: "focusGateGecko") == nil || d.bool(forKey: "focusGateGecko")
        focus.electronApps = Set(d.stringArray(forKey: "electronApps") ?? ElectronFocus.defaultApps + ElectronFocus.chromeLike)
        frontGate.electron = focus.electronApps
        frontGate.keepOnFocus = d.object(forKey: "frontFocus") == nil || d.bool(forKey: "frontFocus")
        frontGate.focusedApp = Engine.keyboardFocusPid
        readAboveOn = d.object(forKey: "readAbove") == nil || d.bool(forKey: "readAbove")
        focus.readAbove = readAboveOn
        readBarOn = d.object(forKey: "readBar") == nil || d.bool(forKey: "readBar")
        readBoxOn = false
        boxResyncOn = false
        boxAheadOn = false
        focus.barApps = readBarOn ? BarField.apps : []
        focus.neverRead = Set(d.stringArray(forKey: "neverReadApps") ?? AboveText.defaultNever)
        readSitesOn = false
        focus.readPageKind = false
        focus.readChatNames = d.bool(forKey: "chatNames")
        focus.readFileNames = d.object(forKey: "fileNames") == nil || d.bool(forKey: "fileNames")
        let hp = d.object(forKey: "holdPinMs") == nil ? Engine.holdDefaultMs : d.double(forKey: "holdPinMs")
        holdOn = hp > 0
        holds = HoldWatch(holdTime: min(max(hp, 150), 2000) / 1000)
        s.capsLockCapitals = d.object(forKey: "capsLockCapitals") == nil ? nil : d.bool(forKey: "capsLockCapitals")
        s.learn = d.object(forKey: "learnEvents") == nil || d.bool(forKey: "learnEvents")
        s.slips = d.bool(forKey: "slips")
        s.wordDeleteByField = d.bool(forKey: "wordDeleteByField")
        s.pauseLine = d.object(forKey: "pauseLine") == nil || d.bool(forKey: "pauseLine")
        s.exactShift = d.object(forKey: "exactShift") == nil || d.bool(forKey: "exactShift")
        resyncOn = d.object(forKey: "panelResync") == nil || d.bool(forKey: "panelResync")
        let fd = d.double(forKey: "finalDeadlineMs")
        if fd > 0 { s.finalDeadline = fd / 1000 }
        s.pauseHold = (d.object(forKey: "pauseHoldMs") == nil ? Engine.pauseHoldDefaultMs : min(max(d.double(forKey: "pauseHoldMs"), 0), 1000)) / 1000
        typist = Typist(decoder: decoder, settings: s)
        decoder.onEvent = { [weak self] name, fields in
            Log.event(name, fields)
            if "\(name)" == "decoder-died" {
                DispatchQueue.main.async {
                    self?.onModel?(false)
                    self?.aloneDecoder()
                }
            }
        }
        decoder.hosts = { [weak self] in self?.hosts }
        typist.holding = { [weak self] in
            guard let self else { return false }
            return self.resyncOn && self.runCheck.isDue(run: self.typist.runsEnded)
        }
        decoder.onNotReady = { [weak self] in self?.onDecoderFailed?() }
        decoder.onReady = { [weak self] in
            self?.onModel?(true)
            self?.aloneDecoder()
            self?.typist.decoderReady()
            self?.aboveSent = false
            if self?.readAboveOn == true { self?.focus.refresh(after: 0, again: true) }
        }
        typist.onCount = { [weak self] name in
            guard let self else { return }
            let n = "\(name)"
            self.count(n)
            if Self.byRun.contains(n) { self.count("\(n)-\(self.runFront)") }
        }
        typist.onRecord = { [weak self] n in
            guard let self else { return }
            self.wordWatch.note(n, typed: self.typist.typed, now: ProcessInfo.processInfo.systemUptime)
        }
        typist.onOwnLetter = { [weak self] stamp, end in
            guard let self, let name = self.longPresses.ended(stamp, end) else { return }
            self.count(name)
        }
        typist.spaceRule = { [weak self] in
            guard let self, !self.field.spotlightShown else { return .open }
            return self.words.rule(changes: self.typist.firstWordChanges)
        }
        typist.fieldText = { [weak self] in
            guard let self, !self.field.spotlightShown else { return nil }
            return self.barText.on ? self.barText.forRequest : self.fieldLine.forRequest
        }
        typist.onEnded = { [weak self] screen in
            guard let self else { return }
            self.applyLine(self.fieldLine.ended(screen))
            self.runOver()
            self.barEmptied = screen.isEmpty
            guard self.barText.on else { return }
            self.boxCause = "run-ended"
            self.barText.ended(screen, now: ProcessInfo.processInfo.systemUptime)
            self.barTextLookSoon()
        }
        typist.looksForPause = { [weak self] in
            guard let self, self.tap != nil, !self.field.spotlightShown, self.words.looksForPause else { return false }
            self.wordsLookSoon(after: 0)
            return true
        }
        frontGate.onCount = { [weak self] name in self?.count(name) }
        focus.onCount = { [weak self] name in self?.count(name) }
        line.count = { [weak self] name in self?.count(name) }
        typist.unseen = { [weak self] in
            guard let self, !self.field.spotlightShown else { return 0 }
            return self.line.unseen(run: self.typist.runsEnded)
        }
        focus.onWindow = { [weak self] pid, frame in
            guard let self, pid == self.frontPid else { return }
            self.count(frame == nil ? "window-told-no-frame" : "window-told")
            guard self.typist.isComposing else { return }
            let now = self.frontNow()
            self.frontGate.windowTold(now, focused: frame.flatMap { self.watch.window(framed: $0) })
        }
        focus.onHeard = { [weak self] pid, frame in
            guard let self, pid == self.frontPid, self.typist.isComposing else { return }
            let now = self.frontNow()
            self.frontGate.heard(now, focused: frame.flatMap { self.watch.window(framed: $0) }, self.typist)
        }
        focus.onFocus = { [weak self] pid, text, role, moved, newField, bar, holds, began in
            guard let self else { return }
            if pid == self.frontPid, self.focus.secureField, self.typist.isComposing { self.dropRunInSecureField() }
            let app = pid == self.frontPid ? self.frontApp : nil
            self.frontGate.focusRead(.init(pid: pid, app: app, text: text, role: role), moved: moved, newField: newField,
                                     holds: holds, began: began, self.typist)
            self.wordsFocus(pid: pid, text: text, role: role, moved: moved, newField: newField)
            if let bar { self.barRead(pid: pid, bar, newField: newField) }
            self.barTextFocus(pid: pid, text: text, role: role, newField: newField)
            self.lineFocus(pid: pid, text: text, role: role, moved: moved, newField: newField)
            self.fieldLineFocus(pid: pid, text: text, newField: newField)
        }
        focus.onLineRead = { [weak self] pid, at, found in
            guard let self, pid == self.frontPid else { return }
            guard let f = found else {
                self.fieldLine.unread(at: at)
                return
            }
            if f.typedDuring { return }
            self.applyLine(self.fieldLine.found(at: at, before: Array(f.before), after: Array(f.after), selected: f.selected,
                                                count: f.count))
            self.lineAhead(box: f.box)
        }
        focus.onAboveRead = { [weak self] pid, inPage, timedOut, began in
            guard let self, pid == self.frontPid else { return }
            self.abovePace.read(inPage: inPage, timedOut: timedOut, began: began)
        }
        focus.onAbove = { [weak self] pid, send, box in
            guard let self else { return }
            if send == nil { self.abovePace.left() }
            if let send, !send.isDrop {
                guard pid == self.frontPid, let app = self.frontApp, self.tap != nil else { self.count("above-stale"); return }
                let kind = self.fieldKindOn ? self.focus.kind : nil, page = self.fieldKindOn ? self.focus.page.held : nil
                let placeKind = PlaceKind.of(launcher: false, bar: false, box: self.boxed(box), field: kind, app: app,
                                             terminal: false) ?? page
                self.decoder.above(send, app: app, kind: placeKind)
                self.lastAbove = (send, app, placeKind)
                if !send.keepBox { self.fieldLine.landed(box: !send.before.isEmpty || !send.after.isEmpty) }
                self.aboveSent = true
                self.abovePace.sent(found: !send.text.isEmpty)
                self.count("above-sent")
                if !send.before.isEmpty || !send.after.isEmpty { self.count("above-sent-box") }
                if send.keepBox { self.count("above-sent-keep-box") }
                if !send.files.isEmpty { self.count("above-sent-files") }
            } else {
                self.abovePace.sent(found: false)
                guard self.aboveSent else { return }
                self.decoder.above(.drop, app: nil, kind: nil)
                self.lastAbove = nil
                self.aboveSent = false
                self.count("above-dropped")
            }
        }
        typist.onCorrection = { [weak self] d, t in
            guard let self, let tap = self.tap else { return false }
            guard tap.isRunning else {
                self.count("change-dropped-tap-off")
                return false
            }
            guard self.authReason() == nil else {
                self.count("change-dropped-auth")
                return false
            }
            guard self.frontGate.changeAllowed(self.frontNow()) else {
                self.count("change-dropped-front")
                return false
            }
            self.post(before: self.typist.screen, d, t, tap: tap)
            return true
        }
        typist.keepLine = { [weak self] in self.map { $0.linePrivacy.kept($0.focus.windowOrdinary) } ?? false }
        typist.mayCorrect = { [weak self] in
            guard let self, self.tap?.isRunning == true, self.authReason() == nil else { return false }
            return self.frontGate.changeAllowed(self.frontNow())
        }
        typist.onLatePick = { [weak self] earlier in
            guard let self, earlier else { return }
            if !self.edit.pickArrived() { self.typist.selectionEnded() }
        }
        latency.onFlush = { [weak self] late, keys in self?.windowEnded(late: late, keys: keys) }
        Log.event("engine", [("rewrite_words", Double(s.rewriteWords)), ("max_rewrite_chars", Double(s.maxRewriteChars)),
                             ("final_wait_ms", s.finalWait * 1000),
                             ("field_kind", fieldKindOn ? 1 : 0), ("slips", s.slips ? 1 : 0),
                             ("read_above", readAboveOn ? 1 : 0), ("read_bar", readBarOn ? 1 : 0), ("read_box", readBoxOn ? 1 : 0), ("box_resync", boxResyncOn ? 1 : 0), ("box_ahead", boxAheadOn ? 1 : 0), ("front_focus", frontGate.keepOnFocus ? 1 : 0), ("line_check", lineCheckOn ? 1 : 0), ("never_read_apps", Double(focus.neverRead.count)),
                             ("read_sites", readSitesOn ? 1 : 0), ("read_page_kind", focus.readPageKind ? 1 : 0),
                             ("chat_names", focus.readChatNames ? 1 : 0), ("file_names", focus.readFileNames ? 1 : 0),
                             ("electron_apps", Double(focus.electronApps.count)),
                             ("exact_shift", s.exactShift ? 1 : 0), ("type_over", router.typesOver ? 1 : 0),
                             ("panel_resync", resyncOn ? 1 : 0),
                             ("hold_pin_ms", holdOn ? holds.holdTime * 1000 : 0),
                             ("caps_lock_capitals", s.capsLockCapitals.map { $0 ? 1 : 0 } ?? -1),
                             ("learn_events", s.learn ? 1 : 0),
                             ("layout_installed", layout.fromInstalledLayout ? 1 : 0),
                             ("layout_differs", Double(layout.differences))])
    }

    var isRunning: Bool { tap != nil }

    static func decoderConfig() -> ServerDecoder.Config {
        let d = UserDefaults.standard
        let info = Bundle.main.infoDictionary ?? [:]
        func setting(_ key: String, _ infoKey: String, _ fallback: String) -> String {
            d.string(forKey: key) ?? (info[infoKey] as? String) ?? fallback
        }
        let python = ("~/Library/Application Support/Naimer Keyboard/venv/bin/python" as NSString).expandingTildeInPath
        let repo = ("~/Library/Application Support/Naimer Keyboard" as NSString).expandingTildeInPath
        return .init(python: python, repo: repo, decoder: "sent")
    }

    func shutdown() {
        decoder.stop()
    }

    func start() -> Bool {
        if tap != nil { return true }
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        let offFor = offSince.map { ProcessInfo.processInfo.systemUptime - $0 } ?? -1
        let (atOn, pingMs) = decoder.ensure(Engine.decoderConfig())
        Log.event("decoder-at-on", [("kept", atOn == .kept || atOn == .stillLoading ? 1 : 0), ("why", Double(atOn.rawValue)),
                                    ("ping_ms", pingMs), ("off_s", offFor), ("learn_kept", Double(decoder.learnKeptCount))])
        let t = KeyTap(onKey: { [weak self] k in
                           self.map { e in
                               e.frontGate.event(FrontGate.keyMove(code: k.keyCode, command: k.flags.contains(.maskCommand),
                                                                   control: k.flags.contains(.maskControl),
                                                                   shift: k.flags.contains(.maskShift),
                                                                   option: k.flags.contains(.maskAlternate))) { e.key(k) }
                           } ?? .pass
                       },
                       onBreak: { [weak self] reason in self?.breakRun(reason) })
        t.onKeyUp = { [weak self] code, time in self?.keyUp(code, at: time) }
        t.remap = { [weak self] code, flags in self?.leftKey(code, flags) }
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        let nk = UserDefaults.standard.string(forKey: "nextKey") ?? "shifts"
        nextByShiftsOn = nk != "forward-delete"
        typist.settings.forwardDeleteNext = !nextByShiftsOn
        edit.reset()
        wireEdit()
        lastGesture = nil
        let sr = UserDefaults.standard.integer(forKey: "selectReachChars")
        selectReachLong = sr > 0 ? min(sr, 2000) : 400
        if nextByShiftsOn { t.onModifier = { [weak self] code, flags, time in self?.modifier(code, flags, time) } }
        Log.event("next-key", [("shifts", nextByShiftsOn ? 1 : 0),
                               ("select_reach_chars", Double(selectReachLong)),
                               ("alternatives_n", Double(typist.settings.alternativesCount)),
                               ("alternatives_wait_ms", typist.settings.alternativesWait * 1000)])
        holds.reset()
        guard t.start() else { return false }
        tap = t
        let ah = UserDefaults.standard
        alone.odds.on = ah.object(forKey: "autoHand") == nil || ah.bool(forKey: "autoHand")
        if alone.odds.on && handCountsKept == nil {
            alone.odds.counts = HandOdds.Counts(kept: Self.keptCounts?.array(forKey: "autoHand") as? [Int]) ?? .start
            handCountsKept = alone.odds.counts
        }
        aloneEvent(alone.homeRow(on: true))
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Naimer Keyboard is on: every key typed goes through it")
        norman = Layout.layoutSelected()
        sourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged"),
            object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.norman = Layout.layoutSelected()
            if !self.norman { self.typist.endRun() }
        }
        typist.endRun()
        field = SuggestingField()
        field.spotlightShortcut = SuggestingField.spotlightShortcut(hotKey: Self.spotlightHotKey())
        runCheck = RunCheck()
        wordsReset(checked: false)
        lineOff()
        barTextLeave()
        let ws = NSWorkspace.shared
        frontApp = ws.frontmostApplication?.bundleIdentifier
        frontPid = ws.frontmostApplication?.processIdentifier ?? 0
        moment.on(app: frontApp, now: ProcessInfo.processInfo.systemUptime, sinceKey: Self.since([.keyDown]),
                  off: offSince.map { ProcessInfo.processInfo.systemUptime - $0 })
        barFocus = BarFocus()
        barFocus.front(frontPid, now: ProcessInfo.processInfo.systemUptime)
        appObserver = ws.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                        object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self.frontApp = app?.bundleIdentifier
            self.frontPid = app?.processIdentifier ?? 0
            self.moment.front(self.frontApp)
            self.frontGate.focusUnknown(pid: self.frontPid)
            self.field.spotlightShortcut = SuggestingField.spotlightShortcut(hotKey: Self.spotlightHotKey())
            self.ahead.left()
            self.wordsReset(checked: false)
            self.lineOff()
            self.barTextLeave()
            self.barAnswers = nil
            self.barFocus.front(self.frontPid, now: ProcessInfo.processInfo.systemUptime)
            self.checkAuth(named: app?.bundleIdentifier.map(AuthGuard.apps.contains) == true ? 8 : 0)
            if self.fieldKindOn || self.focusGateOn || self.readAboveOn { self.focus.activated(app) }
            self.sites?.front(self.frontPid, self.pageBrowser(self.frontApp))
            if AddressBar.browsers[self.frontApp ?? ""] != nil,
               let c = self.barFocus.clicked(now: ProcessInfo.processInfo.systemUptime) {
                self.focus.refresh(after: 0.08, click: CGPoint(x: c.x, y: c.y))
            }
        }
        frontGate.focusUnknown(pid: frontPid)
        let dc = DistributedNotificationCenter.default()
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            lockObservers.append(dc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.checkAuth(named: 8)
            })
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            sleepObservers.append(ws.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.breakRun("sleep")
            })
        }
        checkAuth(named: 0)
        if fieldKindOn || focusGateOn || readAboveOn { focus.start(front: ws.frontmostApplication) }
        if readSitesOn { watchSites() }
        if readAboveOn {
            scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] _ in self?.scrolled() }
        }
        let reads = fieldKindOn || readAboveOn || readBarOn
        mouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp, .otherMouseUp]) {
            [weak self] e in
            guard let self else { return }
            self.frontGate.mayHaveMoved()
            guard reads, e.type == .leftMouseUp else { return }
            if self.fieldKindOn || self.readAboveOn { self.mouseUp() }
            self.barTextMoved("click")
        }
        if let off = offSince, ProcessInfo.processInfo.systemUptime - off > Self.forgetAfter { typist.forgetRecent() }
        offSince = nil
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        return true
    }

    static func spotlightHotKey() -> Any? {
        let domain = "com.apple.symbolichotkeys" as CFString
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any])?["64"]
    }

    func stop() {
        passwordLine = false
        passwordLines.dropped()
        aloneEvent(alone.homeRow(on: false))
        markAt = nil
        edit.end("off")
        edit.pair.reset()
        homeDown = [:]
        longHoldUp = false
        let pending = checkPending
        let before = typist.screen
        let allowed = typist.isComposing && tap?.isRunning == true && frontGate.changeAllowed(frontNow()) && authReason() == nil
        if let (d, t) = typist.finishRun(), let tap {
            if !allowed {
                count("change-dropped-front")
            } else {
                if pending && d > 0 { count("final-fix-unchecked") }
                post(before: before, d, t, tap: tap)
            }
        }
        runEnded()
        typist.lineToRecent()
        fieldLine.reset(on: false, readable: false)
        typist.holdsLine = false
        fieldLineNext = nil
        fieldLineLook?.cancel()
        fieldLineLook = nil
        readTimer?.cancel()
        readTimer = nil
        holdTimer?.cancel()
        holdTimer = nil
        holds.reset()
        longPresses.reset()
        field.reset()
        tap?.stop()
        tap = nil
        offSince = ProcessInfo.processInfo.systemUptime
        if let o = sourceObserver { DistributedNotificationCenter.default().removeObserver(o) }
        sourceObserver = nil
        timer?.invalidate()
        timer = nil
        if let o = appObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        appObserver = nil
        for o in lockObservers { DistributedNotificationCenter.default().removeObserver(o) }
        lockObservers = []
        for o in sleepObservers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        sleepObservers = []
        authCheck?.cancel()
        authCheck = nil
        focus.stop()
        sites?.stop()
        sites = nil
        barWord = nil
        if let m = scrollMonitor { NSEvent.removeMonitor(m) }
        scrollMonitor = nil
        if let m = mouseUpMonitor { NSEvent.removeMonitor(m) }
        mouseUpMonitor = nil
        scrollCheck?.cancel()
        scrollCheck = nil
        selectCheck?.cancel()
        selectCheck = nil
        if aboveSent {
            decoder.above(.drop, app: nil, kind: nil)
            aboveSent = false
            count("above-dropped")
        }
        decoder.contextApp = nil
        decoder.contextKind = nil
        decoder.windowTold = nil
        decoder.pageKind = nil
        decoder.keyTime = nil
        typist.endRun()
        barTextLeave()
        latency.flush()
        keyWait.flush()
        routing.flush()
        holdTimes.flush()
        readTimes.flush()
        siteTimes.flush()
        checkTimes.flush()
        putOffTimes.flush()
        wordsTimes.flush()
        wordsReset(checked: false)
        lineOff()
        barTimes.flush()
        boxTimes.flush()
        flushCounts()
        if let a = activity { ProcessInfo.processInfo.endActivity(a) }
        activity = nil
    }

    private func windowEnded(late: Int, keys: Int) {
        let sys = Memory.system()
        let child = decoder.pid.flatMap { Memory.process($0) }
        let own = decoder.childProcesses().compactMap { Memory.process($0.pid) }
        let finals = own.isEmpty ? nil : own.dropFirst().reduce(own[0]) {
            Memory.Process(footprintMB: $0.footprintMB + $1.footprintMB, residentMB: $0.residentMB + $1.residentMB,
                           pageins: $0.pageins + $1.pageins)
        }
        defer { memoryBefore = (sys, child?.pageins, finals?.pageins) }
        guard late > 2 else { return }
        var f: [(String, Double)] = [("late", Double(late)), ("keys", Double(keys))]
        if let c = child {
            f += [("child_footprint_mb", c.footprintMB), ("child_resident_mb", c.residentMB),
                  ("child_not_resident_mb", c.notResidentMB)]
            if c.footprintMB > 0 { f.append(("child_resident_share", (min(1, c.residentMB / c.footprintMB) * 1000).rounded() / 1000)) }
            if let p = memoryBefore?.childPageins, c.pageins >= p { f.append(("child_pageins", Double(c.pageins - p))) }
        }
        if let c = finals {
            f += [("finals_processes", Double(own.count)), ("finals_footprint_mb", c.footprintMB),
                  ("finals_resident_mb", c.residentMB), ("finals_not_resident_mb", c.notResidentMB)]
            if let p = memoryBefore?.finalsPageins, c.pageins >= p { f.append(("finals_pageins", Double(c.pageins - p))) }
        }
        f += [("swap_used_mb", sys.swapUsedMB), ("pressure", Double(sys.pressure))]
        if let b = memoryBefore?.system {
            f += [("swapins", Double(sys.swapins &- b.swapins)), ("decompressions", Double(sys.decompressions &- b.decompressions))]
        }
        Log.event("late-answers", f)
    }

    private var passwordLine = false
    private var passwordLineKey: TimeInterval = 0
    private var passwordLines = PasswordLines()
    private var linePrivacy = LinePrivacy()
    private static let emacsApps: Set<String> = ["org.gnu.Emacs", "org.gnu.Aquamacs"]

    private func terminalPassword(_ k: TapKey) -> Bool {
        let isReturn = k.keyCode == Keys.returnKey || k.keyCode == Keys.keypadEnter
        if passwordLine && k.time - passwordLineKey <= Self.idleEnd {
            passwordLineKey = k.time
            if isReturn {
                passwordLine = false
                passwordLines.lineEnded()
            } else if k.flags.contains(.maskControl) {
                passwordLine = false
                passwordLines.dropped()
            }
            return true
        }
        passwordLine = false
        if isReturn {
            if !k.isRepeat { passwordLines.lineEnded() }
            return false
        }
        guard !typist.isComposing, !k.isRepeat, frontPid > 0, let app = frontApp, !Self.emacsApps.contains(app),
              k.flags.intersection([.maskCommand, .maskControl]).isEmpty else { return false }
        let found = PasswordTTY.looks(under: FieldWatch.terminals.contains(app) ? nil : frontPid, watched: passwordLines.watched)
        guard passwordLines.first(waiting: found.waiting, looks: found.looks) else { return false }
        passwordLine = true
        passwordLineKey = k.time
        return true
    }

    private func key(_ k: TapKey) -> TapAction {
        alone.anyKey()
        if let a = spaceAsShift(k) {
            alone.held(Keys.space, at: k.time)
            return a
        }
        if !k.isRepeat { keyInPanel = false }
        let forMoment = layout.input(keyCode: k.keyCode, flags: k.flags), sure = HandAlone.map(alone.now).single(k.keyCode)
        defer { moment.key(forMoment, sure: sure, panel: keyInPanel, at: ProcessInfo.processInfo.systemUptime) }
        markBefore = markAt
        markAt = nil
        if !(k.keyCode == Keys.forwardDelete && typist.settings.forwardDeleteNext) { typist.dropLatePick(.key) }
        if let r = authReason() {
            barTextMoved()
            return authPass(r)
        }
        if terminalPassword(k) {
            barTextMoved()
            return authPass(.terminalPassword)
        }
        let hand = aloneKey(k)
        if !k.isRepeat { keyWait.took(pressed: k.time, at: ProcessInfo.processInfo.systemUptime).forEach { count($0) } }
        sites?.key(at: ProcessInfo.processInfo.systemUptime)
        if readAboveOn { focus.typed(text: k.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty) }
        if readAboveOn && !fieldLine.on && Self.selects(k.keyCode, k.flags) { selected() }
        if Self.focusKeys.contains(k.keyCode) && k.flags.intersection(Self.notFocusKeys).isEmpty { focus.navigated() }
        if edit.pair.noCapital && !k.flags.contains(.maskShift) && !(edit.pair.spaceShift != nil && Self.spaceIsDown()) {
            count("shifts-release-missed")
            edit.end("off")
            edit.pair.reset()
        }
        let gesture = edit.noteKey()
        let previousRunKey = k.isRepeat ? nil : lastRunKey
        if !k.isRepeat { lastRunKey = nil }
        if gesture && !k.isRepeat { count("both-shift-key-down") }
        if !k.isRepeat && k.keyCode == Keys.backspace, let p = lastPinAt {
            if ProcessInfo.processInfo.systemUptime - p < 2 { count("hold-pinned-then-backspace-2s") }
            lastPinAt = nil
        }
        if !k.isRepeat, let g = lastGesture {
            count("shift-gap-\(g.bin)-\(g.kind)-then-\(k.keyCode == Keys.backspace ? "backspace" : "key")")
            count("shift-order-\(g.kind)-then-\(k.keyCode == Keys.backspace ? "backspace" : "key")")
            lastGesture = nil
        }
        if !k.isRepeat {
            if longHoldUp {
                if k.keyCode == Keys.space { count("home-hold-over-200-last-key") }
                longHoldUp = false
            }
            for c in Array(homeDown.keys) where homeDown[c]?.next == nil { homeDown[c]?.next = k.keyCode }
            if HandAlone.map(hand).home[k.keyCode] != nil { homeDown[k.keyCode] = (k.time, nil) }
        }
        if !k.isRepeat {
            if (k.keyCode == Keys.returnKey || k.keyCode == Keys.keypadEnter) && typist.isComposing, let l = lastKeyTime {
                let ms = (k.time - l) * 1000
                let gap = ms < 100 ? "under-100" : ms < 200 ? "100-200" : ms < 300 ? "200-300" : ms < 500 ? "300-500"
                    : ms < 1000 ? "500-1000" : "over-1000"
                count("return-gap-\(gap)")
                runReturn = true
                let p = typist.pauseAtEnd
                count("return-pause-\(p)-gap-\(gap)")
                count("return-pause-\(p)")
            }
            lastKeyTime = k.time
        }
        if nextByShiftsOn, let a = selectionKey(k, hand: hand, gesture: gesture) { return a }
        if k.isRepeat && holds.isHeld(k.keyCode) {
            count("home-repeat-swallowed")
            return .swallow
        }
        let before = (run: typist.runsEnded, stamp: typist.stamps.last)
        barEmptied = false
        recognised = nil
        let action = keyDown(k, hand: hand)
        runReturn = false
        barTextKey(k, action)
        if !k.isRepeat {
            let shortcut: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]
            let took = HandAlone.map(recognised ?? hand).home[k.keyCode] != nil && k.flags.intersection(shortcut).isEmpty && typist.isComposing
                && typist.stamps.last != nil && (typist.runsEnded != before.run || typist.stamps.last != before.stamp)
            holds.keyDown(k.keyCode, stamp: took ? typist.stamps.last : nil, at: k.time)
            if took, let s = typist.stamps.last { typist.watchOwnLetter(s) }
            scheduleHold()
            let space = k.keyCode == Keys.space && k.flags.intersection(shortcut).isEmpty && typist.isComposing
                && typist.runsEnded == before.run && typist.stamps.last != before.stamp
            noteKeyGap(k.time, home: took, space: space, previous: previousRunKey)
        }
        return action
    }

    private func noteKeyGap(_ time: TimeInterval, home: Bool, space: Bool,
                            previous: (time: TimeInterval, home: Bool, run: Int)?) {
        guard home || space else { return }
        if let l = previous, l.run == typist.runsEnded, l.home || home {
            let ms = (time - l.time) * 1000
            let bin = ms < 100 ? "under-100" : ms < 150 ? "100-150" : ms < 200 ? "150-200" : ms < 300 ? "200-300"
                : ms < 500 ? "300-500" : "over-500"
            count(l.home && home ? "home-gap-\(bin)" : "space-gap-\(bin)")
        }
        lastRunKey = (time, home, typist.runsEnded)
    }

    private func modifier(_ code: UInt16, _ flags: UInt64, _ time: TimeInterval) {
        aloneEvent(alone.modifier(code, flags: flags, at: time, password: self.authReason() != nil || self.passwordLine,
                                  takes: self.decoder.takesHands))
        guard code == Keys.leftShift || code == Keys.rightShift else { return }
        shiftEvent(code, down: ShiftPair.isDown(code, flags: flags), at: time)
    }

    private func leftKey(_ code: UInt16, _ flags: CGEventFlags) -> UInt16? {
        guard alone.now == .left,
              let to = Keys.leftAlone(code, shortcut: !flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty)
        else { return nil }
        count(to == Keys.returnKey ? "left-tab-return" : "left-tilde-tab")
        return to
    }

    private func aloneKey(_ k: TapKey) -> Hand? {
        if let s = alone.ended { recognisedOver(s, back: false) }
        let r = alone.key(k.keyCode, shortcut: !k.flags.intersection([.maskCommand, .maskControl]).isEmpty, at: k.time,
                          takes: self.decoder.takesHands)
        aloneEvent(r.event)
        return r.mark
    }

    private func recognise(_ k: TapKey, _ input: inout KeyInput) {
        guard alone.odds.on else { return }
        if let s = alone.ended { recognisedOver(s) }
        if !k.isRepeat, case let .recognised(h)? = alone.goesIn(
            k.keyCode, shortcut: !k.flags.intersection([.maskCommand, .maskControl]).isEmpty, takes: self.decoder.takesHands,
            standing: self.typist.standing(ofRun:), ofOneHand: self.typist.wordIsOf) {
            let again = typist.handAlone(h, run: alone.odds.run)
            if !typist.tookIn.isEmpty { markTakenIn(typist.tookIn) }
            count("hand-recognised-\(h.rawValue)")
            Log.event("hand-recognised", [("left", h == .left ? 1 : 0), ("keys", Double(alone.odds.keys)),
                                          ("off_row", Double(alone.odds.offRow)), ("log_odds", alone.odds.logOdds),
                                          ("typed_again", Double(again))])
            input.hand = h
            recognised = h
        }
        input.run = alone.run
    }

    private func recognisedOver(_ s: HandAlone.Stretch, back: Bool = true) {
        alone.endTold()
        let keys = typist.standing(ofRun: s.run), odds = alone.odds
        let again = back ? typist.bothHands(run: s.run) { odds.stays(s.hand, whole: $0, begun: $1) } : 0
        if again > 0 && s.lines == 0 { alone.odds.over(both: keys) }
        count("hand-recognised-over-\(again > 0 ? "taken-back" : "held")")
        Log.event("hand-recognised-over", [("left", s.hand == .left ? 1 : 0), ("lasted", Double(s.lasted)), ("keys", Double(s.keys)),
                                           ("off_row", Double(s.offRow)), ("returns", Double(s.lines)), ("typed_again", Double(again))])
    }

    private func markTakenIn(_ c: [Character]) {
        let now = ProcessInfo.processInfo.systemUptime
        fieldLine.tookIn(c)
        if barText.on { barText.tookIn(c, now: now) }
        if typist.isComposing { line.tookIn(typist.screen, run: typist.runsEnded, now: now) }
    }

    private func keepHandCounts() {
        let c = alone.odds.counts
        guard alone.odds.on, c != handCountsKept else { return }
        handCountsKept = c
        Self.keptCounts?.set(c.kept, forKey: "autoHand")
        Log.event("hand-odds", [("runs", Double(c.runs)), ("tapped", Double(c.tapped)), ("keys", Double(c.keys)),
                                ("off_row", Double(c.offRow))])
    }

    private func aloneDecoder() { aloneEvent(alone.decoder(takes: decoder.takesHands)) }

    private func aloneEvent(_ e: HandAlone.Event?) {
        guard let e else { return }
        switch e {
        case let .on(hand, was):
            count("hand-alone-on-\(hand.rawValue)")
            Log.event("hand-alone-on", [("left", hand == .left ? 1 : 0), ("other_before", was == nil ? 0 : 1)])
        case .recognised:
            break
        case let .off(why):
            count("hand-alone-off-\(why.rawValue)")
            Log.event("hand-alone-off", [("other_half_key", why == .otherHalfKey ? 1 : 0),
                                         ("home_row_off", why == .homeRowOff ? 1 : 0), ("decoder", why == .decoder ? 1 : 0)])
            if why != .otherHalfKey, let s = alone.ended { recognisedOver(s, back: false) }
        case .same:
            count("triple-tap-same-hand")
        case .notTaken:
            count("triple-tap-decoder-takes-no-hands")
        case .handSet:
            count("triple-tap-hand-set")
        case .switchOff:
            count("hand-alone-left-option-off")
            DispatchQueue.main.async { [weak self] in self?.onHandOff?() }
        }
    }

    private func spaceAsShift(_ k: TapKey) -> TapAction? {
        guard k.keyCode == Keys.space, alone.now != nil, nextByShiftsOn else { return nil }
        if k.isRepeat { return edit.pair.spaceShift != nil ? .swallow : nil }
        guard k.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty,
              typist.isComposing, edit.pair.spaceFor() != nil, authReason() == nil, !passwordLine,
              frontGate.allows(frontNow()), let code = edit.pair.spaceDown() else { return nil }
        count("space-as-shift")
        shiftEvent(code, down: true, at: k.time)
        return .swallow
    }

    private static func spaceIsDown() -> Bool { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(Keys.space)) }

    private func shiftEvent(_ code: UInt16, down: Bool, at time: TimeInterval) {
        if authReason() != nil || passwordLine {
            edit.pair.reset()
            return
        }
        let wasBoth = edit.pair.gesture
        let gesture = edit.shift(code, down: down, at: time)
        if !wasBoth && edit.pair.gesture { lineFresh() }
        if gesture != nil, let d = edit.pair.lastBoth { count(ShiftPair.bin(d)) }
        guard let g = gesture else { return }
        if !frontGate.allows(frontNow()) {
            count("dormant-shifts")
            edit.end("dormant")
            return
        }
        noteGesture(g)
        if g == .hold { typist.dropLatePick(.hold) }
        edit.act(g)
    }

    private func selectionKey(_ k: TapKey, hand: Hand?, gesture: Bool) -> TapAction? {
        let held = TapKey(keyCode: k.keyCode, flags: edit.pair.noCapital ? k.flags.subtracting(.maskShift) : k.flags,
                          isRepeat: false, time: k.time)
        var input = layout.input(keyCode: k.keyCode, flags: held.flags)
        input.hand = hand
        return edit.key(input, held: HeldKey(key: held, hand: hand), isRepeat: k.isRepeat, gesture: gesture) ? .swallow : nil
    }

    private func wireEdit() {
        edit.count = { [weak self] in self?.count($0) }
        edit.log = { Log.event("selection", $0) }
        edit.fit = { [weak self] keys in
            guard let self else { return .noWord }
            return self.typist.selectFit(keys, reach: self.selectReachNow(), hands: self.edit.asked)
        }
        edit.pick = { [weak self] keys, letters, fresh in self?.selectTap(keys, letters, fresh) ?? .none }
        edit.next = { [weak self] sequence in self?.nextByShifts(sequence: sequence) }
        edit.typeAgain = { [weak self] keys in self?.typeAgain(keys) }
        edit.ended = { [weak self] in self?.typist.selectionEnded() }
        edit.canOpen = { [weak self] in
            guard let self, self.tap != nil else { return false }
            return self.frontGate.allows(self.frontNow())
        }
    }

    private func selectReachNow() -> Int {
        let longReach = !field.spotlightShown && FieldWatch.terminals.contains(frontApp ?? "")
        return longReach ? selectReachLong : typist.settings.maxRewriteChars
    }

    private func noteGesture(_ g: ShiftPair.Gesture) {
        let kind: String
        switch g {
        case .leftFirst: kind = "left-first"
        case .rightFirst: kind = "right-first"
        case .typed: kind = "typed"
        case .hold: kind = "hold"
        }
        let bin = ShiftPair.gapBin(edit.pair.lastGap ?? 0)
        lastRunKey = nil
        if let last = lastGesture {
            count("shift-gap-\(last.bin)-\(last.kind)-then-\(last.kind == kind ? "same" : "other")")
            count("shift-order-\(last.kind)-then-\(last.kind == kind ? "same" : "other")")
        }
        count("shift-gap-\(bin)-\(kind)")
        count("shift-order-\(kind)")
        lastGesture = (bin, kind)
    }

    private func typeAgain(_ keys: [HeldKey]) {
        guard let tap else { return }
        for held in keys {
            let k = held.key
            let shift = k.flags.contains(.maskShift) || k.flags.contains(.maskAlphaShift)
            let ch = layout.character(keyCode: k.keyCode, shift: shift).map { String($0) } ?? ""
            barEmptied = false
            let action = keyDown(k, hand: held.hand)
            barTextKey(k, action)
            switch action {
            case .swallow:
                break
            case .pass:
                if !ch.isEmpty { tap.correct(deleteCount: 0, text: ch) }
            case let .replace(d, t):
                tap.correct(deleteCount: d, text: t)
            case let .replaceThenPass(d, t):
                tap.correct(deleteCount: d, text: t + ch)
            case let .replaceClearingSuggestion(d, t):
                tap.correct(deleteCount: d, text: t, clearingSuggestion: true)
            case let .replaceClearingSuggestionThenPass(d, t):
                tap.correct(deleteCount: d, text: t + ch, clearingSuggestion: true)
            }
            count("select-key-typed-again")
        }
    }

    private func selectTap(_ sel: [Character], _ letters: [Int: Character], _ fresh: Bool) -> ShiftEdit<HeldKey>.Pick {
        typist.selectKeys = sel
        typist.selectLetters = letters
        typist.selectHands = edit.asked
        typist.selectFresh = fresh
        typist.selectReach = selectReachNow()
        defer {
            typist.selectKeys = nil
            typist.selectLetters = [:]
            typist.selectHands = []
        }
        nextByShifts()
        return typist.selected != nil ? .changed : typist.selectMissed ? .none : .same
    }

    private func nextByShifts(sequence: Bool = false) {
        guard let tap else { return }
        typist.nextByShifts = true
        typist.nextSequence = sequence
        typist.backByShifts = edit.backing
        if sequence { typist.selectReach = selectReachNow() }
        defer {
            typist.nextByShifts = false
            typist.nextSequence = false
            typist.backByShifts = false
        }
        if typist.isComposing && line.unseen(run: typist.runsEnded) > 0 {
            count(line.waitsFresh ? "shifts-line-look-out" : "shifts-line-unseen")
        }
        let fd = TapKey(keyCode: Keys.forwardDelete, flags: .maskSecondaryFn, isRepeat: false)
        let action = keyDown(fd)
        switch action {
        case .pass:
            count("shifts-no-run")
        case .swallow:
            count("shifts-no-change")
        case let .replace(d, t), let .replaceThenPass(d, t):
            count(d == 0 && t.isEmpty ? "shifts-no-change" : "shifts-changed")
            tap.correct(deleteCount: d, text: t)
        case let .replaceClearingSuggestion(d, t), let .replaceClearingSuggestionThenPass(d, t):
            count(d == 0 && t.isEmpty ? "shifts-no-change" : "shifts-changed")
            tap.correct(deleteCount: d, text: t, clearingSuggestion: true)
        }
    }

    static func endKind(_ k: KeyInput) -> String {
        if !k.modifiers.intersection([.command, .control]).isEmpty { return "shortcut" }
        switch k.keyCode {
        case Keys.returnKey, Keys.keypadEnter: return "return"
        case Keys.escape: return "escape"
        case 48: return "tab"
        case 123, 124, 125, 126: return "arrow"
        default: return k.modifiers.contains(.option) && k.character == nil ? "shortcut" : "other"
        }
    }

    private func keyUp(_ code: UInt16, at t: TimeInterval) {
        alone.keyUp(code)
        if code == Keys.space, let shift = edit.pair.spaceUp() {
            shiftEvent(shift, down: false, at: t)
            return
        }
        if authReason() != nil {
            homeDown.removeValue(forKey: code)
            if let r = holds.keyUp(code, at: t) { typist.unwatchOwnLetter(r.stamp) }
            return
        }
        if let h = homeDown.removeValue(forKey: code), t - h.at >= 0.2 {
            if let n = h.next {
                count("home-hold-over-200-with-rollover")
                if n == Keys.space { count("home-hold-over-200-last-key") }
            } else {
                count("home-hold-over-200-alone")
                longHoldUp = true
            }
        }
        if let r = holds.keyUp(code, at: t) {
            holdTimes.add(r.duration * 1000)
            switch r.notPinned {
            case .previousDown?: count("hold-not-pinned-previous-down")
            case .newKey?: count("hold-not-pinned-new-key")
            case .late?: count("hold-not-pinned-late")
            case nil: break
            }
            let (name, unwatch) = longPresses.up(r, shows: typist.ownLetterShows(stamp: r.stamp),
                                                 watched: typist.watchesOwnLetter(r.stamp))
            if unwatch { typist.unwatchOwnLetter(r.stamp) }
            if let name { count(name) }
        }
        if holds.dueAt == nil {
            holdTimer?.cancel()
            holdTimer = nil
        } else if holdTimer == nil {
            scheduleHold()
        }
    }

    private func scheduleHold() {
        holdTimer?.cancel()
        holdTimer = nil
        guard holdOn, let at = holds.dueAt else { return }
        let w = DispatchWorkItem { [weak self] in
            self?.holdTimer = nil
            self?.holdDue()
        }
        holdTimer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, at - ProcessInfo.processInfo.systemUptime), execute: w)
    }

    private func holdDue() {
        guard tap != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let at = holds.dueAt else { return }
        if at > now {
            scheduleHold()
            return
        }
        guard let h = holds.due(at: now) else {
            count("hold-overlapping")
            return
        }
        if !CGEventSource.keyState(.hidSystemState, key: CGKeyCode(h.keyCode)) { count("hold-hid-up") }
        if typist.pin(stamp: h.stamp) {
            holds.pinned(h.keyCode)
            holdTimes.addPinned()
            count("hold-pinned")
            lastPinAt = now
        } else {
            count("hold-not-pinned")
        }
    }

    private func keyDown(_ k: TapKey, hand: Hand? = nil) -> TapAction {
        let t0 = ProcessInfo.processInfo.systemUptime
        let inPanel = field.on && field.spotlight
        defer { if inPanel && !(field.on && field.spotlight) { flushCounts() } }
        let (window, spotlight) = watch.frontWindowAndSpotlight(coming: field.panelComing)
        keyInPanel = spotlight
        if watch.authUp { return authPass(.window) }
        if barText.on, let o = watch.frontOwner, o != frontPid {
            barTextLeave()
            if TermBox.apps.contains(frontApp ?? "") {
                boxLeftByOwner = true
                count("box-left")
            }
        } else if boxLeftByOwner, !barText.on, watch.frontOwner == frontPid, TermBox.apps.contains(frontApp ?? "") {
            boxLeftByOwner = false
            count("box-back-front-owner")
            boxFocus(text: true, newField: false)
        }
        let mayMoveFocus = [48, 53, Keys.returnKey, Keys.keypadEnter].contains(k.keyCode)
            || k.flags.contains(.maskCommand) || k.flags.contains(.maskControl)
        if mayMoveFocus { focus.refresh(after: 0.08) }
        let place = gateFront(window, panel: spotlight)
        if !frontGate.takes(place, typist) {
            lastKeyAt = t0
            runEnded()
            return .pass
        }
        if spotlight != field.spotlightShown {
            if typist.isComposing && spotlight && field.panelComing {
                count("run-kept-spotlight-shown")
                frontGate.runMoved(place)
            } else if typist.isComposing {
                count(spotlight ? "run-ended-spotlight-shown" : "run-ended-spotlight-gone")
                typist.endRun()
            }
            barTextMoved()
        }
        field.setSpotlightShown(spotlight, whole: watch.panelWhole)
        if typist.isComposing && !sameRun(t0, place) { typist.endRun() }
        lastKeyAt = t0
        let wasComposing = typist.isComposing
        let front = frontApp
        var input = layout.input(keyCode: k.keyCode, flags: edit.pair.noCapital ? k.flags.subtracting(.maskShift) : k.flags)
        if input.keyCode == Keys.w && input.modifiers.intersection([.control, .command, .option, .shift]) == .control
            && front == "com.apple.Terminal" {
            input = KeyInput(keyCode: Keys.backspace, modifiers: .option, character: nil)
        }
        input.hand = hand
        typist.takesLead = !spotlight
        if typist.leads, markBefore.map({ t0 - $0.at > Self.idleEnd || !FrontGate.same($0.place, place) }) ?? true { typist.forgetLead() }
        if wasComposing || norman { recognise(k, &input) }
        field.inBar = !spotlight && fieldKindOn && focus.kind == "address"
        let found = field
        decoder.contextApp = front
        decoder.keyTime = k.time
        decoder.contextKind = PlaceKind.of(launcher: spotlight, bar: found.on && !found.spotlight,
                                           box: boxed(frontGate.boxKind), field: fieldKindOn ? focus.kind : nil, app: front,
                                           terminal: FieldWatch.terminals.contains(front ?? ""))
        decoder.pageKind = fieldKindOn ? focus.page.kind : nil
        typist.longWait = decoder.contextKind == "address" ? AddressBar.wait : nil
        typist.splits = decoder.contextKind != "address"
        typist.keyTime = k.time
        typist.pauseHolds = decoder.contextKind != "address"
        field.note(input, app: front)
        noteBarWord(input, at: t0)
        typist.holdLearning = PageBrowser.all[front ?? ""] != nil
        if !typist.isComposing { linePrivacy.began() }
        if typist.holdLearning { linePrivacy.seen(focus.windowOrdinary) }
        decoder.windowTold = !typist.holdLearning ? nil : focus.windowOrdinary.map { $0 ? "ordinary" : "other" } ?? "unknown"
        let marked = barFocus.marked
        if AddressBar.browsers[front ?? ""] != nil, barFocus.key(input, now: t0) {
            if marked && !barFocus.marked { focus.lookForMark(false) }
            focus.kindUnknown()
            if !mayMoveFocus { focus.refresh(after: 0.08) }
            ahead.left()
            if field.on && !field.spotlight { DispatchQueue.main.async { [weak self] in self?.barAhead() } }
        }
        let lineKind = lineKey(input)
        if !wasComposing && !norman {
            count("not-layout-passed")
            if lineKind == .types { applyLine(fieldLine.passed(nil)) }
            return .pass
        }
        let pending = checkPending
        let snap = DeleteWatch.Snap(typist)
        let runsBefore = typist.runsEnded
        let routed = router.key(input, typist: typist, found: found, env)
        if lineKind == .types && !typist.isComposing {
            applyLine(fieldLine.passed(input.modifiers.contains(.option) ? nil : input.character))
        }
        markAt = typist.leads ? (t0, place) : nil
        let way = routed.way
        let started = routed.started
        if pending && input.keyCode != Keys.backspace && (!typist.isComposing || typist.runsEnded != runsBefore) {
            count("run-ended-check-pending-\(Self.endKind(input))")
        }
        if pending, case let .deliver(dl, thenPass) = way {
            if input.keyCode == Keys.backspace && input.modifiers.contains(.option) && dl.text.isEmpty && !thenPass {
                count("word-delete-own-check-pending")
            } else if dl.deleteCount > 0 && input.keyCode != Keys.backspace {
                count(started || !typist.isComposing ? "final-fix-unchecked" : "held-key-deleted")
            }
        }
        var emptied = false
        if !typist.isComposing {
            var own = false
            if case let .deliver(dl, thenPass) = way, !thenPass, dl.deleteCount > 0 { own = true }
            emptied = own && wasComposing && typist.runsEnded == runsBefore && found.on && found.spotlight && resyncOn
            if emptied { runCheck.runEmptied() } else { runCheck.runGone() }
        }
        for n in deletes.key(input, before: snap, after: DeleteWatch.Snap(typist), panel: found.on && found.spotlight) {
            count(n)
        }
        if started { runCheck.runStarted(clear: found.on && found.spotlight && found.clear, run: typist.runsEnded) }
        if started && resyncOn && found.on && found.spotlight {
            runCheck.placeNow(run: typist.runsEnded)
            if runCheck.isDue(run: typist.runsEnded) {
                count("resync-place-at-start")
                if dueSince == nil { dueSince = t0 }
                repairs = 0
            }
        }
        if case let .deliver(dl, _) = way, typist.isComposing || emptied {
            sent(dl, swallowing: found.on && found.spotlight)
        }
        runEnded()
        if started { frontGate.runStarted(place) }
        tellRun(typist.isComposing ? typist.screen : nil)
        keys += 1
        if countsPace.due(keys) { flushCounts() }
        tap?.clearEachBackspace = found.inSpotlightPanel
        tap?.mark = nil
        if case let .deliver(dl, _) = way, dl.markFirst {
            tap?.mark = SuggestingField.mark(in: front)
            markSent()
        }
        if started && runCheck.isDue(run: typist.runsEnded) { scheduleRead(after: RunCheck.settle) }
        if started && typist.isComposing { runStarted() }
        if typist.isComposing {
            runKeys += 1
            kindNote(started: started)
        }
        if started { barTextStarted() }
        if typist.isComposing { wordsNote(); wordsLookSoon(); barTextTyped() }
        if started && readAboveOn && abovePace.dueAtStart(abovePlace, kind: decoder.contextKind, now: t0) {
            count("above-first-key-read")
            focus.aboveAgain(after: BarFocus.afterKey)
        }
        switch way {
        case .pass:
            return .pass
        case .swallow:
            return .swallow
        case let .deliver(dl, thenPass: false):
            latency.add((ProcessInfo.processInfo.systemUptime - t0) * 1000,
                        late: typist.lastWasLate && input.keyCode != Keys.backspace && !pending)
            if dl.forwardDeleteFirst || dl.markFirst {
                if dl.forwardDeleteFirst && !dl.overSelection { count("suggestion-cleared") }
                return .replaceClearingSuggestion(deleteCount: dl.deleteCount, text: dl.text)
            }
            return .replace(deleteCount: dl.deleteCount, text: dl.text)
        case let .deliver(dl, thenPass: true):
            if dl.forwardDeleteFirst || dl.markFirst {
                return .replaceClearingSuggestionThenPass(deleteCount: dl.deleteCount, text: dl.text)
            }
            return .replaceThenPass(deleteCount: dl.deleteCount, text: dl.text)
        }
    }

    private var env: RouteEnv {
        RouteEnv(field: watch, inFlight: { [unowned self] in self.tap?.ownInFlight ?? 0 },
                 count: { [unowned self] in self.count($0) }, emptied: { [unowned self] in self.field.cleared() },
                 took: { [unowned self] ms, old in self.routing.add(ms, late: old) })
    }

    private func post(before: [Character], _ d: Int, _ text: String, tap: KeyTap) {
        if !field.spotlightShown && fieldKindOn && focus.kind == "address" { field.inBar = true }
        let dl = router.route(before: before, deleteCount: d, text: text, first: field.first(deleteCount: d), env)
        tap.clearEachBackspace = field.inSpotlightPanel
        tap.mark = dl.markFirst ? SuggestingField.mark(in: frontApp) : nil
        if dl.markFirst { markSent() }
        tap.correct(deleteCount: dl.deleteCount, text: dl.text, clearingSuggestion: dl.forwardDeleteFirst || dl.markFirst)
        if typist.isComposing { sent(dl, swallowing: field.on && field.spotlight) }
        if typist.isComposing {
            wordsNote()
            wordsLookSoon()
            barTextTyped(Array(before.dropLast(d)) + Array(text))
        }
        tellRun(typist.isComposing ? Array(before.dropLast(d)) + Array(text) : nil)
    }

    private func tellRun(_ text: [Character]?) {
        focus.noteRun(text)
        sites?.typing(text != nil)
        lineNote(text)
    }

    private func markSent() {
        barFocus.markSent()
        focus.lookForMark(barFocus.marked)
        count("suggestion-marked")
    }

    private func barRead(pid: pid_t, _ b: BarFocus.Reading, newField: Bool) {
        guard pid == frontPid, fieldKindOn else { return }
        let was = field.on
        let came = barFocus.take(b, field: &field, app: frontApp, newField: newField,
                                 buttonDown: CGEventSource.buttonState(.combinedSessionState, button: .left),
                                 lastKeyAt: lastKeyAt)
        if field.on != was { count(field.on ? "address-entered" : "address-left") }
        if b.mark != nil, let tap, tap.isRunning {
            switch barFocus.markBack(b, composing: typist.isComposing, lastKeyAt: lastKeyAt, ownInFlight: tap.ownInFlight,
                                     buttonDown: CGEventSource.buttonState(.combinedSessionState, button: .left)) {
            case .lookAgain?:
                count("suggestion-mark-seen")
                focus.refresh(after: BarFocus.markStays)
            case .backspace?:
                count("suggestion-mark-taken-back")
                tap.mark = nil
                tap.clearEachBackspace = false
                tap.correct(deleteCount: 1, text: "", clearingSuggestion: false)
            case let .replace(at, was)?:
                count(focus.takeMark(at: at, was: was) ? "suggestion-mark-taken-out" : "suggestion-mark-stays")
            case nil:
                break
            }
        }
        if b.place == .bar { barAhead() } else if b.place == .elsewhere { ahead.left() }
        if came == .readAgain { focus.refresh(after: BarFocus.again, again: readAboveOn && b.place == .bar) }
    }

    private func barAhead() {
        guard ahead.due(composing: typist.isComposing), tap != nil, let app = frontApp, authReason() == nil,
              AboveText.allowed(app, never: focus.neverRead), let r = typist.requestAhead() else { return }
        if decoder.ahead(r, kind: "address", app: app) { count("address-ahead") }
    }

    private func watchSites() {
        let w = SiteWatch()
        w.onPage = { [weak self] host, typed in
            self?.hosts.opened(host, typed: typed)
            self?.count(typed == nil ? "site-page-opened" : "site-page-typed")
        }
        w.onCount = { [weak self] name in self?.count(name) }
        w.onTime = { [weak self] ms in self?.siteTimes.add(ms) }
        sites = w
        w.front(frontPid, pageBrowser(frontApp))
    }

    private func pageBrowser(_ app: String?) -> PageBrowser? {
        guard let app, let b = PageBrowser.all[app], AboveText.allowed(app, never: focus.neverRead) else { return nil }
        return (b == .firefox ? focus.gecko : focus.electronApps.contains(app)) ? b : nil
    }

    private func noteBarWord(_ input: KeyInput, at now: TimeInterval) {
        guard sites != nil, decoder.contextKind == "address" else { barWord = nil; return }
        if typist.isComposing { barWord = PageHost.word(typist.screen) }
        guard input.keyCode == Keys.returnKey || input.keyCode == Keys.keypadEnter else { return }
        sites?.returned(barWord, at: now)
        barWord = nil
    }

    private func mouseUp() {
        guard let p = CGEvent(source: nil)?.location else { return }
        let dragged = barFocus.mouseUp(x: Double(p.x), y: Double(p.y), now: ProcessInfo.processInfo.systemUptime)
        if dragged && tap != nil && fieldLine.on { applyLine(fieldLine.click(selecting: true)) }
        let browser = AddressBar.browsers[frontApp ?? ""] != nil
        guard browser || dragged && readAboveOn else { return }
        focus.refresh(after: BarFocus.afterClick, again: readAboveOn, click: browser ? p : nil)
        guard browser else { return }
        let click = clicksSeen, up = ProcessInfo.processInfo.systemUptime
        for s in BarFocus.afterClickAgain {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
                guard let self, self.tap != nil, self.clicksSeen == click, self.lastKeyAt < up else { return }
                self.focus.refresh(after: 0)
            }
        }
    }

    private func fieldLineFocus(pid: pid_t, text: Bool?, newField: Bool) {
        guard newField, pid == frontPid, let app = frontApp else { return }
        let bar = barText.on || field.on && !field.spotlight || focus.kind == "address"
        let on = text != false && !field.spotlightShown
            && FieldLine.applies(bar: bar, termBox: TermBox.apps.contains(app), terminal: FieldWatch.terminals.contains(app))
        let readable = on && readAboveOn && AboveText.allowed(app, never: focus.neverRead) && !OfficeAbove.apps.contains(app)
        fieldLineNext = (on, readable)
        if !typist.isComposing { fieldLineTake() }
    }

    private func fieldLineTake() {
        guard let n = fieldLineNext else { return }
        fieldLineNext = nil
        typist.lineToRecent()
        fieldLine.reset(on: n.on, readable: n.readable)
        typist.holdsLine = fieldLine.on
        fieldLineLook?.cancel()
        fieldLineLook = nil
        count(n.on ? (n.readable ? "line-field-read" : "line-field-unread") : "line-field-off")
    }

    private func lineKey(_ input: KeyInput) -> FieldKey? {
        guard FieldLine.hears(byShifts: typist.nextByShifts, composing: typist.isComposing) else { return nil }
        fieldLineTake()
        guard fieldLine.on else { return nil }
        let k = FieldKey.of(keyCode: input.keyCode, modifiers: input.modifiers, character: input.character)
        applyLine(fieldLine.key(k, composing: typist.isComposing))
        return k
    }

    private func lineClick() {
        let now = ProcessInfo.processInfo.systemUptime
        let p = CGEvent(source: nil)?.location ?? .zero
        let double = now - lastDown.at < NSEvent.doubleClickInterval && abs(Double(p.x) - lastDown.x) < 5
            && abs(Double(p.y) - lastDown.y) < 5
        lastDown = (now, Double(p.x), Double(p.y))
        fieldLineTake()
        guard fieldLine.on else { return }
        applyLine(fieldLine.click(selecting: double || NSEvent.modifierFlags.contains(.shift)))
    }

    private func applyLine(_ s: FieldLine.Step) {
        if s.drop { typist.dropLine() }
        if s.finish {
            typist.lineToRecent()
            count("line-finished-emptied")
        }
        if s.box { dropAboveBox() }
        if s.read { fieldLineLookSoon() }
    }

    private func fieldLineLookSoon() {
        fieldLineLook?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.tap != nil, self.fieldLine.readable else { return }
            self.fieldLineLook = nil
            self.focus.refresh(after: 0, again: true, line: self.fieldLine.moment)
        }
        fieldLineLook = w
        DispatchQueue.main.asyncAfter(deadline: .now() + FieldLine.quiet, execute: w)
    }

    private func boxed(_ box: PlaceKind.Box?) -> PlaceKind.Box? { fieldKindOn ? box : box?.unnamed }

    private func lineAhead(box: PlaceKind.Box?) {
        guard boxAheadOn, fieldLine.readable, !typist.isComposing, tap != nil, let app = frontApp, authReason() == nil,
              AboveText.allowed(app, never: focus.neverRead), !field.spotlightShown,
              let f = fieldLine.forRequest, !f.before.isEmpty, let r = typist.requestAhead(field: f) else { return }
        let kind = PlaceKind.of(launcher: false, bar: false, box: boxed(box), field: fieldKindOn ? focus.kind : nil, app: app,
                                terminal: FieldWatch.terminals.contains(app)) ?? (fieldKindOn ? focus.page.kind : nil)
        if decoder.aheadText(r, kind: kind, app: app) { count("line-ahead") }
    }

    private func dropAboveBox() {
        guard var l = lastAbove, !l.send.before.isEmpty || !l.send.after.isEmpty else { return }
        l.send.before = ""
        l.send.after = ""
        l.send.keepBox = false
        decoder.above(l.send, app: l.app, kind: l.kind)
        lastAbove = l
        count("line-box-dropped")
    }

    private func selected() {
        selectAt = ProcessInfo.processInfo.systemUptime
        if selectCheck == nil { selectLook(after: Self.selectQuiet) }
    }

    private func selectLook(after: TimeInterval) {
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.selectCheck = nil
            let quiet = ProcessInfo.processInfo.systemUptime - self.selectAt
            if quiet < Self.selectQuiet { return self.selectLook(after: Self.selectQuiet - quiet) }
            if self.tap != nil { self.focus.refresh(after: 0, again: true) }
        }
        selectCheck = w
        DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: w)
    }

    private var runApp = "none"
    private var runFront = "unread"
    private var runKeys = 0
    private var runReturn = false
    private var runCause = "other"
    private var cutBefore: (app: String, keys: Int)?
    private static let byRun: Set<String> = ["retyped-same-keys", "word-changed-retyped", "word-changed-rotated",
                                             "word-changed-both", "fix-retype", "fix-rotate", "fix-pin"]

    private func runStarted() {
        runApp = field.spotlightShown ? "spotlight" : frontApp ?? "none"
        let own = barText.on && !field.spotlightShown ? barText.forRequest?.before : nil
        runFront = own.map { $0.isEmpty ? "empty" : "own" } ?? "unread"
        runKeys = 0
        runCause = "other"
        count("run-start-\(runFront)")
        if decoder.contextKind == nil { count("run-start-kindless") }
        if let c = cutBefore, c.app == runApp {
            count("cut-then-\(runFront)")
            counts["cut-then-\(runFront)-keys", default: 0] += c.keys
        }
        cutBefore = nil
    }

    private func runOver() {
        let how = runReturn ? "return" : runCause
        count("run-end-\(how)")
        counts["run-keys-\(how)", default: 0] += runKeys
        cutBefore = runReturn ? nil : (runApp, runKeys)
        runCause = "other"
    }

    private func kindNote(started: Bool) {
        let kind = decoder.contextKind
        if started {
            let browser = AddressBar.browsers[frontApp ?? ""] != nil
            let unknown = kind == nil && browser && barFocus.place == .unknown
            let text = frontGate.focus.flatMap { $0.pid == frontPid ? $0.text : nil }
            count("kind-start-\(kind ?? (unknown ? "unknown" : "none"))")
            kindlessRun = kind == nil ? typist.runsEnded : -1
            if unknown || kind == nil && browser && text != true { focus.refresh(after: BarFocus.afterKey) }
        } else if kind != nil && kindlessRun == typist.runsEnded {
            count("kind-late-\(kind!)")
            kindlessRun = -1
        }
    }

    private func wordsFocus(pid: pid_t, text: Bool?, role: String?, moved: Bool, newField: Bool) {
        guard pid == frontPid, let text else { return }
        let app = frontApp ?? ""
        let want = fieldWordsOn && text && FieldWords.roles.contains(role ?? "") && FieldWords.browsers.contains(app)
            && AboveText.allowed(app, never: focus.neverRead)
        guard moved || newField || want != words.checked else { return }
        wordsReset(checked: want)
        if want { count("words-check") }
    }

    private func wordsReset(checked: Bool) {
        wordsGen += 1
        wordsScreens = []
        typist.pauseLooked(held: false)
        if words.reset(checked: checked) { typist.spaceRuleReset() }
    }

    private func wordsNote() {
        guard words.wantsLook, typist.isComposing else { return }
        if wordsScreensRun != typist.runsEnded {
            wordsScreens = []
            wordsScreensRun = typist.runsEnded
        }
        let s = typist.screen
        guard wordsScreens.last != s else { return }
        wordsScreens.append(s)
        if wordsScreens.count > 4 { wordsScreens.removeFirst() }
        wordsAgain = 0
    }

    private func wordsLookSoon(after delay: TimeInterval = FieldWords.settle) {
        guard words.wantsLook, !wordsLookPending, tap != nil else { return }
        wordsLookPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.wordsLookPending = false
            self.wordsLook()
            if !self.wordsLookPending { self.typist.pauseLooked(held: false) }
        }
    }

    private func wordsLook() {
        guard let tap, words.wantsLook, typist.isComposing, !field.spotlightShown, authReason() == nil,
              let app = frontApp, FieldWords.browsers.contains(app), AboveText.allowed(app, never: focus.neverRead)
        else { return }
        if tap.ownInFlight > 0 { wordsLookSoon(after: 0.005); return }
        let quiet = tap.sinceOwn
        if quiet < FieldWords.settle { wordsLookSoon(after: FieldWords.settle - quiet); return }
        wordsNote()
        let screen = typist.screen
        let es = wordsScreens.reversed().compactMap { FieldWords.expectation($0) }
        guard !es.isEmpty else { return }
        let pid = frontPid, gen = wordsGen, run = typist.runsEnded, crossed = typist.crossed
        let changes = typist.firstWordChanges, pause = typist.pauseWaits
        wordsLookPending = true
        wordsQueue.async { [weak self] in
            let t0 = ProcessInfo.processInfo.systemUptime
            ReadsOut.shared.begin(.words)
            let r = Engine.lookAtField(pid: pid, es)
            ReadsOut.shared.end(.words)
            let ms = (ProcessInfo.processInfo.systemUptime - t0) * 1000
            DispatchQueue.main.async {
                self?.wordsAnswered(r, gen: gen, run: run, screen: screen, app: app, ms: ms, crossed: crossed,
                                    changes: changes, pause: pause)
            }
        }
    }

    private static func lookAtField(pid: pid_t, _ es: [FieldWords.Expectation])
        -> (look: WordsLook, timedOut: Bool, word: Int, at: Int, held: Bool, what: String) {
        let word = es.first?.word ?? 0
        if IsSecureEventInputEnabled() { return (.unread, false, word, -1, false, "secure-input") }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Float(FieldWords.askWait))
        var f: CFTypeRef?
        let fe = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &f)
        guard fe == .success, let f, CFGetTypeID(f) == AXUIElementGetTypeID() else {
            return (.unread, fe == .cannotComplete, word, -1, false, "no-focus")
        }
        let el = f as! AXUIElement
        AXUIElementSetMessagingTimeout(el, Float(FieldWords.askWait))
        var out: CFArray?
        let names = [kAXRoleAttribute, kAXSubroleAttribute] as CFArray
        let re = AXUIElementCopyMultipleAttributeValues(el, names, AXCopyMultipleAttributeOptions(rawValue: 0), &out)
        guard re == .success, let a = out as? [AnyObject], a.count == 2, let role = a[0] as? String else {
            return (.unread, re == .cannotComplete, word, -1, false, "no-role")
        }
        if AboveText.secure(role: role, subrole: a[1] as? String) { return (.unread, false, word, -1, false, "secure") }
        guard FieldWords.roles.contains(role) else { return (.unclear, false, word, -1, false, "not-text") }
        let r = FieldWords.look(AXAboveNode(el), es)
        return (r.look, r.timedOut, r.word, r.at, r.held, "looked")
    }

    private func wordsAnswered(_ r: (look: WordsLook, timedOut: Bool, word: Int, at: Int, held: Bool, what: String), gen: Int,
                               run: Int, screen: [Character], app: String, ms: Double, crossed: Int, changes: Int, pause: Bool) {
        wordsLookPending = false
        wordsTimes.add(ms)
        if r.timedOut { count("words-look-timed-out") }
        if r.what != "looked" { count("words-look-\(r.what)") }
        guard gen == wordsGen, words.wantsLook else {
            count("words-look-stale")
            typist.pauseLooked(held: false)
            return
        }
        if r.look == .unclear && (run != typist.runsEnded || screen != typist.screen) {
            count("words-look-moved-on")
            if typist.isComposing { wordsLookSoon() }
            return
        }
        count("words-look-\(r.look.rawValue)")
        let was = words.verdict
        let before = words.rule(changes: typist.firstWordChanges)
        words.observe(r.look, word: r.word, changes: r.at == 0 ? changes : nil)
        if r.look == .keeps && !r.held { count("words-look-keeps-not-held") }
        let after = words.rule(changes: typist.firstWordChanges)
        if words.verdict != was {
            count("words-verdict-\(words.verdict.rawValue)")
            if after != before { typist.spaceRuleChanged() }
        } else if after != before {
            count("words-\(after == .open ? "open" : "held")-again")
            if after == .open { typist.spaceRuleChanged(keepCycle: true) }
        } else if words.holdsTail(r.look) {
            typist.fieldHoldsTail(word: r.word, crossed: crossed)
        } else if words.wantsLook && (r.look == .unclear || r.look == .unread) && (!words.watching || wordsAgain < FieldWords.agains) {
            wordsAgain += 1
            wordsLookSoon(after: FieldWords.again)
        }
        if pause && screen == typist.screen || !words.looksForPause {
            typist.pauseLooked(held: WordsCheck.letsPause(r.look, at: r.at))
        } else if typist.pauseWaits {
            wordsLookSoon(after: 0)
        }
        if typist.isComposing && (screen != typist.screen || changes != typist.firstWordChanges) { wordsLookSoon() }
    }

    private func lineFocus(pid: pid_t, text: Bool?, role: String?, moved: Bool, newField: Bool) {
        guard pid == frontPid, let text else { return }
        let app = frontApp ?? ""
        let want = lineCheckOn && text && FieldWords.roles.contains(role ?? "") && focus.native
            && !FieldWords.browsers.contains(app) && AboveText.allowed(app, never: focus.neverRead)
        guard moved || newField || want != line.on else { return }
        lineGen += 1
        lineTimer?.cancel()
        lineTimer = nil
        if line.reset(on: want) { typist.spaceRuleReset() }
        lineApp = want ? app : nil
        guard want else { return }
        count("line-check")
        if typist.isComposing { lineNote(typist.screen) }
    }

    private func lineNote(_ text: [Character]?) {
        guard line.on else { return }
        line.note(field.spotlightShown ? [] : text ?? [], run: typist.runsEnded, now: ProcessInfo.processInfo.systemUptime)
        lineLookSoon()
    }

    private func lineOff() {
        lineGen += 1
        lineTimer?.cancel()
        lineTimer = nil
        lineApp = nil
        if line.reset(on: false) { typist.spaceRuleReset() }
    }

    private func lineFresh() {
        guard line.on, typist.isComposing, line.wantFresh() else { return }
        count("line-fresh")
        lineLookSoon()
    }

    private func lineLookSoon() {
        lineTimer?.cancel()
        lineTimer = nil
        guard line.on, tap != nil, !lineLooking, let due = line.due(now: ProcessInfo.processInfo.systemUptime) else { return }
        let w = DispatchWorkItem { [weak self] in self?.lineLook() }
        lineTimer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(due, LineCheck.settle), execute: w)
    }

    private func lineLook() {
        lineTimer = nil
        guard let tap, line.on, !lineLooking, typist.isComposing, !field.spotlightShown, authReason() == nil,
              let app = frontApp, app == lineApp, focus.native, AboveText.allowed(app, never: focus.neverRead) else { return }
        if tap.ownInFlight > 0 || tap.sinceOwn < LineCheck.settle {
            let w = DispatchWorkItem { [weak self] in self?.lineLook() }
            lineTimer = w
            let after = tap.ownInFlight > 0 ? 0.005 : LineCheck.settle - tap.sinceOwn
            DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: w)
            return
        }
        guard let a = line.ask() else { return }
        let pid = frontPid, gen = lineGen
        lineLooking = true
        lineQueue.async { [weak self] in
            let t0 = ProcessInfo.processInfo.systemUptime
            ReadsOut.shared.begin(.line)
            let r = Engine.lookAtLine(pid: pid, a)
            ReadsOut.shared.end(.line)
            let ms = (ProcessInfo.processInfo.systemUptime - t0) * 1000
            DispatchQueue.main.async { self?.lineAnswered(r, a, gen: gen, ms: ms) }
        }
    }

    private static func lookAtLine(pid: pid_t, _ a: LineCheck.Ask) -> (seen: LineCheck.Seen, timedOut: Bool, what: String) {
        if IsSecureEventInputEnabled() { return (.silent, false, "secure-input") }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Float(LineCheck.askWait))
        var f: CFTypeRef?
        let fe = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &f)
        guard fe == .success, let f, CFGetTypeID(f) == AXUIElementGetTypeID() else {
            return (.silent, fe == .cannotComplete, "no-focus")
        }
        let el = f as! AXUIElement
        AXUIElementSetMessagingTimeout(el, Float(LineCheck.askWait))
        var out: CFArray?
        let names = [kAXRoleAttribute, kAXSubroleAttribute] as CFArray
        let re = AXUIElementCopyMultipleAttributeValues(el, names, AXCopyMultipleAttributeOptions(rawValue: 0), &out)
        guard re == .success, let a2 = out as? [AnyObject], a2.count == 2, let role = a2[0] as? String else {
            return (.silent, re == .cannotComplete, "no-role")
        }
        if AboveText.secure(role: role, subrole: a2[1] as? String) { return (.silent, false, "secure") }
        guard FieldWords.roles.contains(role) else { return (.silent, false, "not-text") }
        let r = LineCheck.look(AXAboveNode(el), a)
        return (r.seen, r.timedOut, "looked")
    }

    private func lineAnswered(_ r: (seen: LineCheck.Seen, timedOut: Bool, what: String), _ a: LineCheck.Ask, gen: Int,
                              ms: Double) {
        lineLooking = false
        defer { lineLookSoon() }
        lineTimes.add(ms)
        if r.timedOut { count("line-look-timed-out") }
        if r.what != "looked" { count("line-look-\(r.what)") }
        guard gen == lineGen, line.on else {
            count("line-look-stale")
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        switch line.answered(r.seen, a, now: now) {
        case .none:
            break
        case .seen:
            typist.spaceRuleChanged(keepCycle: true)
        case let .adopt(text):
            let run = typist.runsEnded
            typist.adopt(text)
            let ended = !typist.isComposing || typist.runsEnded != run
            count(ended ? "line-adopted-ended" : "line-adopted")
            line.adopted(ended ? [] : typist.screen, run: typist.runsEnded, now: now)
            if ended {
                runEnded()
            } else {
                focus.noteRun(typist.screen)
                typist.spaceRuleChanged()
            }
        }
    }

    private func barTextFocus(pid: pid_t, text: Bool?, role: String?, newField: Bool) {
        guard pid == frontPid else { return }
        if TermBox.apps.contains(frontApp ?? "") {
            boxFocus(text: text, newField: newField)
            return
        }
        guard readBarOn else { return }
        if let role { barAnswers = role != "AXWindow" && role != "AXApplication" }
        guard let text else { return }
        let app = frontApp ?? ""
        guard text, BarField.roles.contains(role ?? ""), BarField.apps.contains(app),
              AboveText.allowed(app, never: focus.neverRead) else {
            barTextLeave()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if newField || !barText.on {
            barText.enter(now: now)
            count("bar-entered")
            if typist.isComposing { barText.typed(run: typist.runsEnded, typist.screen, now: now) }
        } else {
            barText.check(now: now)
        }
        barTextLookSoon()
    }

    private func barTextLeave() {
        boxFollow.leave()
        boxAheadSent = nil
        boxLeftByOwner = false
        guard barText.on else { return }
        barText.leave()
        barTimer?.cancel()
        barTimer = nil
        barLooker.forget()
        boxClient.forget()
        barClicked = false
    }

    private func barTextMoved(_ cause: String = "moved") {
        guard barText.on else { return }
        boxFollow.shifted()
        boxCause = cause
        barText.moved(now: ProcessInfo.processInfo.systemUptime)
        barTextLookSoon()
    }

    private func barTextStarted() {
        boxStarted = true
        if readBoxOn, TermBox.apps.contains(frontApp ?? "") {
            let t = barText.on ? barText.forRequest : nil
            count("box-run-\(!barText.on ? "not-on" : t == nil ? "unknown" : t!.before.isEmpty ? "at-start" : "after-text")")
            return
        }
        guard readBarOn, !field.spotlightShown, BarField.apps.contains(frontApp ?? "") else { return }
        guard barText.on else {
            count(barAnswers == true ? "bar-run-no-bar" : "bar-run-no-answer")
            return
        }
        let t = barText.forRequest
        count("bar-run-\(t == nil ? "unknown" : t!.before.isEmpty ? "at-start" : "after-text")")
        if t?.after.isEmpty == false { count("bar-run-before-text") }
    }

    private func barTextTyped(_ screen: [Character]? = nil) {
        guard barText.on, !field.spotlightShown else { return }
        boxCause = screen != nil ? "correction" : boxStarted ? "run-first-key" : "run-key"
        boxStarted = false
        barText.typed(run: typist.runsEnded, screen ?? typist.screen, now: ProcessInfo.processInfo.systemUptime)
        barTextLookSoon()
    }

    private func barTextKey(_ k: TapKey, _ action: TapAction) {
        guard barText.on, !typist.isComposing, !field.spotlightShown else { return }
        switch action {
        case .pass, .replaceThenPass, .replaceClearingSuggestionThenPass: break
        default: return
        }
        let i = layout.input(keyCode: k.keyCode, flags: k.flags)
        let plain = i.modifiers.intersection([.command, .control, .option, .function]).isEmpty
        boxFollow.shifted()
        boxCause = Self.boxKeyCause(k.keyCode, i.modifiers, i.character)
        barText.key(norman && plain && !i.modifiers.contains(.capsLock) ? i.character : nil,
                emptied: barEmptied && plain && k.keyCode == Keys.backspace, now: ProcessInfo.processInfo.systemUptime)
        barTextLookSoon()
    }

    static func boxKeyCause(_ code: UInt16, _ m: Modifiers, _ c: Character?) -> String {
        switch code {
        case Keys.backspace: return m.contains(.command) ? "line-delete" : m.contains(.option) ? "word-delete"
            : m.contains(.control) ? "control-delete" : "backspace"
        case Keys.forwardDelete: return "forward-delete"
        case 123, 124, 125, 126, 115, 116, 119, 121: return "arrow"
        case Keys.returnKey, Keys.keypadEnter: return "return"
        case 53: return "escape"
        case 48: return "tab"
        default: break
        }
        if m.contains(.command) { return c == "v" || c == "V" ? "paste" : "command" }
        if m.contains(.control) { return "control" }
        if m.contains(.option) { return "option" }
        return "char"
    }

    private func barTextLookSoon() {
        barTimer?.cancel()
        barTimer = nil
        guard tap != nil, !barLooking, let due = barText.nextLook else { return }
        let w = DispatchWorkItem { [weak self] in self?.barTextLook() }
        barTimer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due - ProcessInfo.processInfo.systemUptime), execute: w)
    }

    private func barTextLook() {
        barTimer = nil
        guard let tap, barText.on, !barLooking, let app = frontApp,
              BarField.apps.contains(app) || TermBox.apps.contains(app) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let quiet = tap.sinceOwn
        if tap.ownInFlight > 0 || quiet < BarText.settle {
            barText.putOff(until: now + (tap.ownInFlight > 0 ? 0.005 : BarText.settle - quiet))
            barTextLookSoon()
            return
        }
        guard !field.spotlightShown, authReason() == nil else {
            _ = barText.begins(now: now)
            return
        }
        if typist.isComposing { barText.typed(run: typist.runsEnded, typist.screen, now: now) }
        barLooking = true
        if TermBox.apps.contains(app) {
            let start = boxFollow.begins(bar: barText, run: typist.isComposing ? typist.runsEnded : nil,
                                         screen: typist.isComposing ? typist.screen : [], now: now)
            boxClient.look { [weak self] a, ms in self?.boxAnswered(a, ms: ms, look: start) }
            return
        }
        let stamp = barText.begins(now: now)
        barLooker.look(pid: frontPid, suggestions: !barClicked) { [weak self] a in
            self?.barTextAnswered(a, stamp: stamp)
        }
    }

    private func boxFocus(text: Bool?, newField: Bool) {
        guard let text else { return }
        guard readBoxOn, text, AboveText.allowed(frontApp ?? "", never: focus.neverRead) else {
            barTextLeave()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        boxFollow.shifted()
        boxCause = "focus"
        if newField || !barText.on {
            barText.enter(now: now)
            count("box-entered")
            if typist.isComposing { barText.typed(run: typist.runsEnded, typist.screen, now: now) }
        } else {
            barText.check(now: now)
        }
        barTextLookSoon()
    }

    private func boxAnswered(_ a: TermBox.Answer, ms: Double, look: BoxFollow.LookStart) {
        barLooking = false
        defer { barTextLookSoon() }
        boxTimes.add(ms)
        guard barText.on, TermBox.apps.contains(frontApp ?? "") else { return }
        let composing = typist.isComposing
        let o = boxFollow.answered(a, bar: barText, look: look, run: composing ? typist.runsEnded : nil,
                                   screen: composing ? typist.screen : [], now: ProcessInfo.processInfo.systemUptime)
        count("box-\(o.seen)-after-\(boxCause)")
        if o.otherPane { count("box-other-pane") }
        guard case let .resync(text) = o.step, let why = o.why else {
            if !composing { boxAhead() }
            return
        }
        guard boxResyncOn, composing, typist.isComposing else {
            count("box-would-resync-\(why)")
            return
        }
        count("box-resync-\(why)")
        typist.resync(to: text)
        if typist.isComposing {
            tellRun(typist.screen)
            barTextTyped()
            boxCause = "resync"
            typist.release()
        } else {
            runEnded()
        }
    }

    private func boxAhead() {
        guard boxAheadOn, readBoxOn, !typist.isComposing, tap != nil, let app = frontApp, TermBox.apps.contains(app),
              authReason() == nil, AboveText.allowed(app, never: focus.neverRead), !field.spotlightShown,
              let f = barText.forRequest, !f.before.isEmpty, let r = typist.requestAhead(field: f) else { return }
        if let s = boxAheadSent, s.run == r.run, s.before == f.before, s.after == f.after { return }
        boxAheadSent = (r.run, f.before, f.after)
        let kind = PlaceKind.of(launcher: false, bar: field.on && !field.spotlight, field: fieldKindOn ? focus.kind : nil,
                                app: app, terminal: FieldWatch.terminals.contains(app)) ?? (fieldKindOn ? focus.page.kind : nil)
        if decoder.aheadText(r, kind: kind, app: app) { count("box-ahead") }
    }

    private func barTextAnswered(_ a: BarLooker.Answer, stamp: Int) {
        barLooking = false
        defer { barTextLookSoon() }
        barTimes.add(a.ms)
        if a.timedOut { count("bar-timed-out") }
        guard barText.on else { return }
        if a.secure {
            count("bar-\(a.what)")
            barTextLeave()
            return
        }
        if a.elsewhere {
            count("bar-\(a.what)")
            barText.nowhere(stamp: stamp, now: ProcessInfo.processInfo.systemUptime)
            return
        }
        guard let kind = a.kind else {
            count("bar-\(a.what)")
            _ = barText.answered(nil, stamp: stamp, other: false, now: ProcessInfo.processInfo.systemUptime)
            return
        }
        if a.what == "looked" { barClicked = false } else { count("bar-\(a.what)") }
        let seen = barText.answered(a.read, stamp: stamp, other: a.other, now: ProcessInfo.processInfo.systemUptime)
        count("bar-\(seen.rawValue)-\(kind.rawValue)")
    }

    private var checkable: Bool { typist.isComposing || runCheck.isDue(run: typist.runsEnded) }

    private var checkPending: Bool { resyncOn && typist.isComposing && runCheck.isDue(run: typist.runsEnded) }

    private func sent(_ dl: Delivery, swallowing: Bool) {
        guard resyncOn else { return }
        let deleting = dl.deleteCount > 0 || dl.overSelection || dl.forwardDeleteFirst
        let was = runCheck.isDue(run: typist.runsEnded)
        runCheck.sent(deleting: deleting, swallowing: swallowing, run: typist.runsEnded)
        if deleting && swallowing && !was { dueSince = ProcessInfo.processInfo.systemUptime }
        scheduleRead(after: RunCheck.settle)
    }

    private func scheduleRead(after delay: TimeInterval) {
        guard resyncOn, tap != nil, readTimer == nil, checkable, runCheck.wantsRead(run: typist.runsEnded)
        else { return }
        let w = DispatchWorkItem { [weak self] in
            self?.readTimer = nil
            self?.startRead()
        }
        readTimer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    private func startRead() {
        guard let tap, resyncOn, checkable, runCheck.wantsRead(run: typist.runsEnded) else { return }
        if tap.ownInFlight > 0 { scheduleRead(after: 0.005); return }
        let quiet = tap.sinceOwn
        if quiet < RunCheck.settle { scheduleRead(after: RunCheck.settle - quiet); return }
        guard let pid = watch.panelPid else {
            finishCheck(.end("resync-no-panel"))
            return
        }
        let read = runCheck.readStarted(model: typist.screen, now: ProcessInfo.processInfo.systemUptime)
        readQueue.async { [weak self] in
            let t0 = ProcessInfo.processInfo.systemUptime
            let r = FieldWatch.readText(pid: pid, timeout: RunCheck.readTimeout)
            let ms = (ProcessInfo.processInfo.systemUptime - t0) * 1000
            DispatchQueue.main.async { self?.answered(r, read: read, ms: ms) }
        }
    }

    private func answered(_ r: FieldText?, read: Int, ms: Double) {
        readTimes.add(ms)
        finishCheck(runCheck.answered(r, read: read, model: typist.screen, run: typist.runsEnded,
                                      now: ProcessInfo.processInfo.systemUptime))
    }

    private func finishCheck(_ step: RunCheck.Step) {
        var ending = false
        switch step {
        case .stale:
            return
        case .again:
            count("resync-read-again")
            scheduleRead(after: RunCheck.between)
            return
        case .same:
            count("resync-same")
        case .differs(let text):
            count("resync-differs")
            count(text.count > typist.screen.count ? "resync-differs-longer" : text.count < typist.screen.count
                  ? "resync-differs-shorter" : "resync-differs-same-length")
            if repair(from: text) { return }
            count("resync-repair-gave-up")
            ending = true
        case .end(let why):
            count(why)
            ending = true
        }
        repairs = 0
        if let d = dueSince { checkTimes.add((ProcessInfo.processInfo.systemUptime - d) * 1000) }
        dueSince = nil
        if ending {
            typist.endRun()
            runEnded()
            return
        }
        closePutOff("put-off-released")
        typist.release()
    }

    private func repair(from shown: [Character]) -> Bool {
        guard let tap, tap.isRunning, repairs < Self.maxRepairs, field.on && field.spotlight, checkable else { return false }
        let model = typist.screen
        let (d, text) = PanelRepair.edit(field: shown, model: model)
        repairs += 1
        count("resync-repaired")
        tap.clearEachBackspace = true
        tap.mark = nil
        tap.correct(deleteCount: d, text: text, clearingSuggestion: true)
        sent(Delivery(deleteCount: d, text: text, forwardDeleteFirst: true, overSelection: false), swallowing: true)
        return true
    }

    private func authReason() -> AuthGuard.Reason? {
        if let a = frontApp, !AboveText.allowed(a, never: focus.neverRead) { return .passwordManager }
        return AuthGuard.why(secureInput: IsSecureEventInputEnabled(), locked: lockedSeen, authWindow: watch.authUp,
                             secureField: focus.secureField)
    }

    var mayAsk: Bool {
        guard let tap, tap.isRunning, !passwordLine, let any = CGEventType(rawValue: ~0),
              moment.quiet(ProcessInfo.processInfo.systemUptime, composing: typist.isComposing, sinceOwn: tap.sinceOwn,
                           sinceKey: Self.since([.keyDown]),
                           sinceClick: Self.since([.leftMouseDown, .rightMouseDown, .otherMouseDown]),
                           sinceAny: Self.since([any])) else { return false }
        guard !frontNow().panel, authReason() == nil, !Self.sessionLocked() else { return false }
        let terminal = frontPid <= 0 || frontApp.map(FieldWatch.terminals.contains) == true
        return !PasswordTTY.waiting(under: terminal ? nil : frontPid)
    }
    private var moment = ContactNames.Moment()
    private var keyInPanel = false

    private static func since(_ types: [CGEventType]) -> TimeInterval {
        var least = TimeInterval.infinity
        for state in [CGEventSourceStateID.hidSystemState, .combinedSessionState] {
            for t in types { least = min(least, CGEventSource.secondsSinceLastEventType(state, eventType: t)) }
        }
        return least
    }

    private func dropRunInSecureField() {
        count("run-dropped-secure-field")
        let mayType = frontGate.changeAllowed(frontNow())
        let shown = typist.screen.count, typed = typist.keysAsTyped
        typist.drop()
        edit.end("auth")
        runEnded()
        guard mayType, let tap, tap.isRunning, shown > 0 || !typed.isEmpty else { return }
        tap.mark = nil
        tap.clearEachBackspace = false
        tap.correct(deleteCount: shown, text: typed)
    }

    private static func sessionLocked() -> Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if (d["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true { return true }
        if let on = d[kCGSessionOnConsoleKey as String] as? NSNumber, !on.boolValue { return true }
        return false
    }

    private func authPass(_ r: AuthGuard.Reason) -> TapAction {
        count("auth-passed-\(r.rawValue)")
        if r == .secureField { focus.refresh(after: 0.08) }
        if typist.isComposing {
            count("run-ended-auth")
            typist.endRun()
        }
        edit.end("auth")
        runEnded()
        if authCheck == nil {
            let w = DispatchWorkItem { [weak self] in self?.checkAuth(named: 0) }
            authCheck = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
        }
        return .pass
    }

    private func checkAuth(named: Int) {
        authCheck?.cancel()
        authCheck = nil
        guard tap != nil else { return }
        lockedSeen = Self.sessionLocked()
        watch.readAuth()
        guard watch.authUp || lockedSeen || named > 0 else { return }
        let w = DispatchWorkItem { [weak self] in self?.checkAuth(named: max(0, named - 1)) }
        authCheck = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    private func runEnded() {
        if !typist.isComposing { tellRun(nil) }
        guard let p = putOff, !typist.isComposing || typist.runsEnded != p.run else { return }
        closePutOff("put-off-run-ended")
    }

    private func closePutOff(_ why: String) {
        guard let p = putOff else { return }
        putOffTimes.add((ProcessInfo.processInfo.systemUptime - p.since) * 1000)
        count(why)
        putOff = nil
    }

    private func gateFront(_ window: Int?, panel: Bool) -> FrontGate.Front {
        if !FrontGate.isGuarded(frontApp), let o = watch.frontOwner, o != frontPid {
            if appOfPid[o] == nil { appOfPid[o] = NSRunningApplication(processIdentifier: o)?.bundleIdentifier ?? "" }
            if let id = appOfPid[o], FrontGate.isGuarded(id) {
                return .init(app: id, pid: o, window: window, panel: panel)
            }
        }
        let own = watch.frontOwner == frontPid, heard: (told: Int?, asked: Bool) = own ? focus.windows(frontPid) : (nil, false)
        return .init(app: frontApp, pid: frontPid, window: window, panel: panel, under: own ? watch.frontUnder : [],
                     windowsTold: heard.told, asked: heard.asked, ownWindow: own)
    }

    static func fieldNow(_ pid: pid_t) -> FrontGate.FieldRead? {
        let until = ProcessInfo.processInfo.systemUptime + 0.05
        func left() -> Float? {
            let l = until - ProcessInfo.processInfo.systemUptime
            return l > 0.002 ? Float(l) : nil
        }
        func unknown(_ e: AnyHashable) -> FrontGate.FieldRead {
            FrontGate.field(role: nil, subrole: nil, names: [], valueSettable: false, element: e)
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        var v: CFTypeRef?
        let found = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &v)
        if found == .cannotComplete { return nil }
        guard found == .success, let f = v, CFGetTypeID(f) == AXUIElementGetTypeID() else { return unknown(NoElement()) }
        let e = f as! AXUIElement, same = AnyHashable(SameElement(e))
        guard let w1 = left() else { return nil }
        AXUIElementSetMessagingTimeout(e, w1)
        var r: CFTypeRef?
        let gotRole = AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &r)
        if gotRole == .cannotComplete { return nil }
        guard gotRole == .success, let role = r as? String else { return unknown(same) }
        guard let w2 = left() else { return nil }
        AXUIElementSetMessagingTimeout(e, w2)
        var n: CFArray?
        let gotNames = AXUIElementCopyAttributeNames(e, &n)
        if gotNames == .cannotComplete { return nil }
        let names = gotNames == .success ? n as? [String] ?? [] : []
        guard names.contains(kAXSelectedTextRangeAttribute as String) else {
            return ProcessInfo.processInfo.systemUptime <= until
                ? FrontGate.field(role: role, subrole: nil, names: names, valueSettable: false, element: same) : nil
        }
        guard let w3 = left() else { return nil }
        AXUIElementSetMessagingTimeout(e, w3)
        var settable: DarwinBoolean = false
        let s = AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &settable)
        if s == .cannotComplete { return nil }
        guard let w4 = left() else { return nil }
        AXUIElementSetMessagingTimeout(e, w4)
        var sub: CFTypeRef?
        if AXUIElementCopyAttributeValue(e, kAXSubroleAttribute as CFString, &sub) == .cannotComplete { return nil }
        guard ProcessInfo.processInfo.systemUptime <= until else { return nil }
        return FrontGate.field(role: role, subrole: sub as? String, names: names,
                               valueSettable: s == .success && settable.boolValue, element: same)
    }

    struct SameElement: Hashable {
        let element: AXUIElement
        init(_ e: AXUIElement) { element = e }
        static func == (a: SameElement, b: SameElement) -> Bool { CFEqual(a.element, b.element) }
        func hash(into h: inout Hasher) { h.combine(CFHash(element)) }
    }
    struct NoElement: Hashable {}

    private static let systemWide: AXUIElement = {
        let s = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(s, 0.05)
        return s
    }()
    static func keyboardFocusPid() -> Int32? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &v) == .success,
              let e = v, CFGetTypeID(e) == AXUIElementGetTypeID() else { return nil }
        var pid: pid_t = 0
        return AXUIElementGetPid(e as! AXUIElement, &pid) == .success ? pid : nil
    }

    private func frontCame(_ run: FrontGate.Front, _ place: FrontGate.Front) -> String {
        if run.app != place.app || run.pid != place.pid { return "app" }
        if run.panel != place.panel { return "panel" }
        guard place.window != nil else { return "none" }
        if !place.ownWindow, watch.frontOwner != nil { return "other" }
        return run.ownWindow ? "own" : "back"
    }

    private func frontNow() -> FrontGate.Front {
        let (window, spotlight) = watch.frontWindowAndSpotlight(coming: field.panelComing)
        return gateFront(window, panel: spotlight)
    }

    private func sameRun(_ now: TimeInterval, _ place: FrontGate.Front) -> Bool {
        if now - lastKeyAt > Self.idleEnd { count("run-ended-idle"); return false }
        if IsSecureEventInputEnabled() { count("run-ended-secure-input"); return false }
        guard let run = frontGate.runFront else { count("run-ended-window"); return false }
        let same = FrontGate.same(run, place)
        guard same || frontGate.runGoesOn(place) else {
            count("run-ended-window")
            count("run-ended-window-\(frontCame(run, place))")
            return false
        }
        if !same {
            count("run-kept-window-focus-\(frontCame(run, place))")
        } else if run.window != place.window {
            count(place.asked ? "run-kept-window-not-heard" : "run-kept-window")
        }
        return true
    }

    private func breakRun(_ reason: String) {
        defer { runEnded() }
        frontGate.mayHaveMoved()
        passwordLine = false
        passwordLines.dropped()
        if reason == "mouse" { typist.dropLatePick(.click) }
        barWord = nil
        edit.end("run-ended")
        if reason == "tap-reenabled" { edit.pair.reset() }
        if reason == "mouse" {
            let p = CGEvent(source: nil)?.location
            barFocus.mouseDown(x: Double(p?.x ?? 0), y: Double(p?.y ?? 0), now: ProcessInfo.processInfo.systemUptime)
            focus.clicked()
            clicksSeen += 1
            ahead.left()
            let browser = AddressBar.browsers[frontApp ?? ""] != nil
            if browser { focus.kindUnknown() }
            focus.refresh(after: 0.08, again: readAboveOn && !browser, click: browser ? p : nil)
        }
        if typist.isComposing {
            if checkPending { count("run-ended-check-pending-\(reason == "mouse" ? "click" : reason)") }
            switch reason {
            case "mouse": count("run-ended-mouse")
            case "app": count("run-ended-app")
            case "tap-reenabled": count("run-ended-tap-reenabled")
            case "trust-lost": count("run-ended-trust-lost")
            case "sleep": count("run-ended-sleep")
            default: count("run-ended-other")
            }
        }
        if reason == "tap-reenabled" || reason == "trust-lost" || reason == "sleep" {
            Log.event(reason == "trust-lost" ? "tap-off-not-trusted" : reason == "sleep" ? "run-broken-sleep" : "tap-reenabled")
            holds.reset()
            holdTimer?.cancel()
            holdTimer = nil
            edit.pair.reset()
        }
        if reason == "trust-lost" { DispatchQueue.main.async { [weak self] in self?.onTrustLost?() } }
        let inPanel = field.on && field.spotlight
        field.reset()
        typist.endRun()
        if reason == "mouse" {
            barClicked = true
            lineClick()
        } else {
            applyLine(fieldLine.lost())
        }
        barTextMoved()
        if inPanel { flushCounts() }
    }

    private func tick() {
        defer { runEnded() }
        aboveIdle()
        guard typist.isComposing else { return }
        if IsSecureEventInputEnabled() {
            count("run-ended-secure-input")
            typist.endRun()
        } else if ProcessInfo.processInfo.systemUptime - lastKeyAt > Self.idleEnd {
            count("run-ended-idle")
            typist.endRun()
        }
    }

    private func aboveIdle() {
        guard readAboveOn, tap != nil, frontApp != nil else { return }
        if authReason() != nil {
            count("auth-idle-skipped")
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let at = abovePlace
        guard let why = abovePace.due(at, now: now, sinceKey: now - lastKeyAt, sinceInput: {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        }) else { return }
        count(why == .soon ? "above-soon-read" : at.electron ? "electron-above-idle-read" : "above-idle-read")
        focus.refresh(after: 0, again: true)
    }

    private var abovePlace: AbovePace.Place {
        let app = frontApp ?? ""
        let f = frontGate.focus.flatMap { $0.pid == frontPid ? $0 : nil }
        return .init(electron: focus.electronApps.contains(app), browser: AddressBar.browsers[app] != nil,
                     guarded: FrontGate.isGuarded(app), text: f?.text, role: f?.role, held: focus.aboveHeld)
    }

    static func frontWindow() -> Int? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for w in list where (w[kCGWindowLayer as String] as? Int) == 0 { return w[kCGWindowNumber as String] as? Int }
        return nil
    }

    private func scrolled() {
        scrollAt = ProcessInfo.processInfo.systemUptime
        guard scrollCheck == nil else { return }
        let w = DispatchWorkItem { [weak self] in self?.scrollSettled() }
        scrollCheck = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.scrollQuiet, execute: w)
    }

    private func scrollSettled() {
        let quiet = ProcessInfo.processInfo.systemUptime - scrollAt
        if quiet < Self.scrollQuiet {
            let w = DispatchWorkItem { [weak self] in self?.scrollSettled() }
            scrollCheck = w
            DispatchQueue.main.asyncAfter(deadline: .now() + (Self.scrollQuiet - quiet), execute: w)
            return
        }
        scrollCheck = nil
        guard tap != nil else { return }
        let held = frontGate.focus.flatMap { $0.pid == frontPid ? $0 : nil }
        let electron = frontApp.map { focus.electronApps.contains($0) } ?? false
        guard AboveText.scrollField(electron: electron, guarded: frontApp.map { FrontGate.isGuarded($0) } ?? false,
                                    text: held?.text, role: held?.role, foundAbove: abovePace.found) else {
            count("above-scroll-not-field")
            return
        }
        count("above-after-scroll")
        focus.refresh(after: 0, again: true, scroll: true)
    }

    private func count(_ name: String) {
        counts[name, default: 0] += 1
        if name.hasPrefix("run-ended-") { runCause = String(name.dropFirst(10)) }
        changedWords.note(name)
        if name.hasSuffix("-held") || name.hasSuffix("-held-back") {
            if putOff == nil { putOff = (ProcessInfo.processInfo.systemUptime, typist.runsEnded, 0) }
            putOff?.items += 1
        }
    }

    struct ResyncTimes {
        static let every = 50
        let event: StaticString
        private var ms: [Double] = []
        init(event: StaticString) { self.event = event }
        mutating func add(_ v: Double) {
            ms.append(v)
            if ms.count >= Self.every { flush() }
        }
        mutating func flush() {
            guard !ms.isEmpty else { return }
            let s = ms.sorted()
            Log.event(event, [("n", Double(s.count)), ("p50_ms", s[s.count / 2]),
                                       ("p95_ms", s[min(s.count - 1, s.count * 95 / 100)]), ("max_ms", s.last!),
                                       ("over_20ms", Double(s.filter { $0 > 20 }.count)),
                                       ("over_50ms", Double(s.filter { $0 > 50 }.count))])
            ms = []
        }
    }

    private func flushCounts() {
        let (kinds, _) = decoder.takeHinted()
        for (k, n) in kinds { counts["requests-\(k)-hint", default: 0] += n }
        for (k, n) in decoder.takeFronts() { counts[k, default: 0] += n }
        for (k, n) in decoder.takeErrors() { counts[k, default: 0] += n }
        for (k, n) in wordWatch.take() { counts[k, default: 0] += n }
        keepHandCounts()
        guard !counts.isEmpty || keys > 0 else { return }
        var fields: [(String, Double)] = [("keys", Double(keys))]
        for (k, v) in counts.sorted(by: { $0.key < $1.key }) { fields.append((k, Double(v))) }
        Log.event("counts", fields)
        counts = [:]
        keys = 0
    }
}
