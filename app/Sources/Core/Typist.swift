// What to do with each key: let it through, swallow it, or swallow it and change the text on screen to the decoder's reading.
import Foundation

enum Outcome: Equatable {
    case pass
    case swallow
    case edit(deleteCount: Int, text: String)
    case editThenPass(deleteCount: Int, text: String)
}

struct TypistSettings {
    var forwardDeleteNext = true
    var rewriteWords = 2
    var maxRewriteChars = 48
    var contextChars = 2000
    var decodeWait: TimeInterval = 0.04
    var finalWait: TimeInterval = 0.1
    var alternativesWait: TimeInterval = 0.3
    var alternativesCount = 12
    var maxRunChars = 2000
    var slips = false
    var recentWords = 300
    var finalDeadline: TimeInterval = 0.25
    var exactShift = false
    var capsLockCapitals: Bool? = nil
    var pauseHold: TimeInterval = 0
    var learn = true
    var wordDeleteByField = false
    var pauseLine = true
}

struct Part: Equatable {
    var keys: Range<Int>
    var shown: [Character]
    var whole: Bool
}

final class Typist {
    let decoder: DecoderClient
    var settings: TypistSettings
    var onCount: ((StaticString) -> Void)?
    var onCorrection: ((Int, String) -> Bool)?
    var mayCorrect: (() -> Bool)?
    var onLatePick: ((Bool) -> Void)?
    var onRecord: ((Note) -> Void)?
    struct ListNote {
        var kind: String
        var press: String
        var entries: [String]
        var index: Int
    }
    struct Note {
        enum Kind: String { case key, late, pause, end, list }
        var kind: Kind
        var run: Int
        var keys: Int
        var screen: [Character]
        var how: String
        var ms: Double?
        var by: String?
        var list: ListNote? = nil
        var input: KeyInput? = nil
        var press: String? = nil
        var asked: Asked? = nil
        var target: Range<Int>? = nil
        var state: CaseState? = nil
    }
    struct Asked {
        var request: Int?
        var words: [String]? = nil
        var runs: [RunNextEntry]? = nil
    }
    struct CaseState {
        var typed: String
        var parts: [(keys: Range<Int>, shown: String, whole: Bool)]
        var fixed: [Int: String]
        var frozen: Int
        var wall: Int
        var unseen: Int
        var chosen: [(range: Range<Int>, exact: Bool)]
        var fromFinal: [Range<Int>]
        var fromSequence: [Range<Int>]
        var pinned: [Int]
        var toHold: [Range<Int>]
        var pausedLast: Range<Int>?
        var selected: Range<Int>?
    }
    var caseDetail = false
    var onPinned: ((Int) -> Void)?
    private var lastAsked: Asked?
    private var keyHow: String?
    private var endHow: String?
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var holding: () -> Bool = { false }
    var spaceRule: () -> SpaceRule = { .open }
    var fieldText: () -> (before: [Character], after: [Character])? = { nil }
    var onEnded: (([Character]) -> Void)?
    var unseen: () -> Int = { 0 }

    private(set) var typed: [Character] = []
    private(set) var parts: [Part] = []
    private(set) var screen: [Character] = []
    private(set) var frozen = 0
    private(set) var runsEnded = 0
    private(set) var lastWasLate = false
    private(set) var beforeFirstAnswer = false
    static let loadingReach = 300
    static let longestWord = 120
    var longWait: TimeInterval?
    var splits = true
    private var asksSplit: Bool { settings.slips && splits && spaceRule() == .open }
    private var longMissed = 0
    static let longMisses = 2
    var nextByShifts = false
    var nextSequence = false
    var backByShifts = false
    var selectKeys: [Character]?
    var selectFresh = true
    var selectLetters: [Int: Character] = [:]
    var selectHands: [Hand?] = []
    var selectReach = 400
    private(set) var selected: Range<Int>?
    private var pickStands = false
    private(set) var selectMissed = false
    private(set) var allowed: [Int: String] = [:]
    private(set) var chosen: [(range: Range<Int>, text: [Character], exact: Bool)] = []
    private(set) var recent: [String] = []
    var holdsLine = false
    private(set) var line: [String] = []

    func dropLine() {
        if !line.isEmpty { onCount?("line-dropped") }
        line = []
    }

    func lineToRecent() {
        guard !line.isEmpty else { return }
        recent += line
        line = []
        if recent.count > settings.recentWords { recent.removeFirst(recent.count - settings.recentWords) }
    }
    private var cycle: (range: Range<Int>, keys: [Character], options: [[Character]], index: Int)?
    private struct RunCycle {
        var keys: [Character]
        var stamps: [Int]
        var frozen: Int
        var base: [Part]
        var baseChosen: [(range: Range<Int>, text: [Character], exact: Bool)]
        var baseFromFinal: Set<WordID>
        var baseFromSequence: Set<WordID>
        var baseUnpicked: Set<Int>
        var entries: [[Part]]
        var index: Int
        var showing: [Part]
    }
    private var runCycle: RunCycle?
    private enum ShiftStep {
        case word(range: Range<Int>, keys: [Character], options: [[Character]], index: Int, alone: Bool)
        case run(index: Int)
        case late(id: Int)
    }
    private var shiftStep: ShiftStep? {
        didSet { if shiftStep != nil { listMoves += 1 } }
    }
    private var listMoves = 0
    private struct LatePick {
        enum Kind: Equatable {
            case word(Range<Int>, earlier: Bool)
            case run
        }
        var id: Int
        var kind: Kind
        var typed: [Character]
        var stamps: [Int]
        var request: DecodeRequest
        var current: [Character] = []
        var shown: String = ""
        var pinned: [Range<Int>] = []
        var at: TimeInterval
        var presses = 1
        var requestID: Int? = nil
    }
    private var latePick: LatePick?
    private var latePicks = 0
    static let latePickKept: TimeInterval = 3
    private enum LateList { case words([String]), run([RunNextEntry]) }
    private var postFirst: ((Int, String) -> Bool)?
    private var carrying = false
    private var carriedOut = false
    private var fromFinal: Set<WordID> = []
    private var fromSequence: Set<WordID> = []
    private var decoderFirst: [WordID: Set<[Character]>] = [:]
    private(set) var stamps: [Int] = []
    private var nextStamp = 0
    struct WordID: Hashable { var first: Int; var last: Int }
    private var learnShown: [WordID: [Character]] = [:]
    private var pins: [Int: String] = [:]
    private var learnDeleted: [Int: (shown: [Character], keys: [Character], hands: [Hand?])] = [:]
    private var settledIDs: Set<WordID> = []
    private var onTheWay: [Int: [[Character]]] = [:]
    struct FixStart: Equatable { var after: Int; var from: Int }
    private var fixDeleted: [Int: FixStart] = [:]
    private var fixShown: [WordID: FixStart] = [:]
    private var deleteTop: Int?
    private var stretch = 0
    private var stretchOf: [Int: Int] = [:]
    private var stretchFirst: [Int: Int] = [:]
    private var reached: Set<Int> = []
    private var toHold: Set<WordID> = []
    private var readFrom: [Int: Int] = [:]
    private var lineEnding = false
    private var pausedLast: Range<Int>?
    private(set) var pauseShown = false
    private var lineShown = false
    var looksForPause: () -> Bool = { false }
    private var heldPause: ([FinalWord], Plan)?
    var keyTime: TimeInterval?
    var pauseHolds = true
    var after: (TimeInterval, @escaping () -> Void) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    private var earlyPause: (words: [FinalWord], plan: Plan, id: Int)?
    private var earlyPauses = 0
    var pauseWaits: Bool { heldPause != nil }
    private var adoptedShown = false
    private(set) var capsStamps: Set<Int> = []
    private var shiftedMarks: [Int: Character] = [:]
    private(set) var handStamps: [Int: Hand] = [:]
    private var keyHand: Hand?
    private var pressing: KeyInput?
    private var halfRun: Int?
    private var halfKeys: [Int: KeyInput] = [:]
    private var retyping = false
    private var leading: [KeyInput] = []
    private var leadWith: (hand: Hand, run: Int)?
    var takesLead = true
    private(set) var tookIn: [Character] = []
    private var recognisedIn = -1

    private func lead(ofRun r: Int) -> KeyInput? {
        guard takesLead, leading.count == 1, let k = leading.first, k.run == r, k.character != nil else { return nil }
        return k
    }
    var leads: Bool { !isComposing && !leading.isEmpty }
    func forgetLead() { leading = [] }
    private var unpicked: Set<Int> = []

    func hand(at i: Int) -> Hand? { handStamps.isEmpty ? nil : handStamps[stamps[i]] }

    func handsOf(_ r: Range<Int>) -> [Hand?]? { handStamps.isEmpty ? nil : r.map { handStamps[stamps[$0]] } }

    private func keyMap(_ i: Int) -> KeyMap { handStamps.isEmpty ? Keys.map : HandAlone.map(handStamps[stamps[i]]) }

    private func commonHand(_ r: Range<Int>) -> Hand? {
        guard !handStamps.isEmpty, let first = r.first, let h = handStamps[stamps[first]] else { return nil }
        return r.allSatisfy { handStamps[stamps[$0]] == h } ? h : nil
    }
    var capsLockCapitals: Bool { settings.capsLockCapitals ?? decoder.readsCapsLock }
    struct Waiting { var range: Range<Int>; var id: WordID; var since: TimeInterval }
    private(set) var waiting: [Waiting] = []
    private(set) var waitOver: Set<WordID> = []
    private var generation = 0
    private var newestAsked = 0
    private var deletedAt = -1
    private var heldFinals: [([FinalWord], Plan)] = []
    private var heldAtWall: [([FinalWord], Plan)] = []
    private var heldByWall = false
    private var tailHeld: Int?
    private(set) var crossed = 0
    private(set) var firstWordChanges = 0
    private var limitedByWall = false

    init(decoder: DecoderClient, settings: TypistSettings = TypistSettings()) {
        self.decoder = decoder
        self.settings = settings
    }

    var isComposing: Bool { !typed.isEmpty }

    var frozenOnScreen: Int { screenIndex(frozen) }

    func key(_ k: KeyInput) -> Outcome {
        guard onRecord != nil else { return keyWalled(k) }
        let run = runsEnded
        keyHow = nil
        let press = k.keyCode != Keys.forwardDelete ? "" : !nextByShifts ? (selectKeys != nil ? "selection" : "forward-delete")
            : backByShifts ? "back" : selectKeys != nil ? "selection" : nextSequence ? "right-first" : "left-first"
        let moves = listMoves
        if caseDetail { lastAsked = nil }
        let o = keyWalled(k)
        if isComposing && runsEnded == run {
            note(.key, keyHow ?? "none", answered: keyHow == "answer", list: listMoves != moves ? listNote(press) : nil,
                 input: k, press: press)
        }
        return o
    }

    private func listNote(_ press: String) -> ListNote? {
        switch shiftStep {
        case let .word(_, _, options, index, alone)?:
            return ListNote(kind: alone ? "earlier" : "word", press: press, entries: options.map { String($0) }, index: index)
        case let .run(index)?:
            let entries = runCycle?.entries.map { e in e.map { String($0.shown) }.joined(separator: " ") } ?? []
            return ListNote(kind: "run", press: press, entries: entries, index: index)
        case .late?:
            return ListNote(kind: "late", press: press, entries: [], index: 0)
        case nil:
            return nil
        }
    }

    private func keyWalled(_ k: KeyInput) -> Outcome {
        let ownDelete = k.keyCode == Keys.backspace && k.modifiers.intersection(.shortcut).isEmpty
        let w = wall, u = ownDelete ? 0 : unseenWall
        guard w > 0 || u > 0 else { return keyInner(k) }
        let limit = screen.count - max(w > 0 ? wallOnScreen(w) : 0, screenIndex(u))
        let o = keyInner(k)
        switch o {
        case let .edit(d, _), let .editThenPass(d, _):
            if d > limit { onCount?("change-past-space") }
        default:
            break
        }
        return o
    }

    private func note(_ kind: Note.Kind, _ how: String, answered: Bool = false, list: ListNote? = nil,
                      input: KeyInput? = nil, press: String = "") {
        guard let r = onRecord else { return }
        var n = Note(kind: kind, run: runsEnded, keys: typed.count, screen: screen, how: how,
                     ms: answered ? decoder.lastDecodeMs : nil, by: answered ? decoder.lastDecodeBy : nil, list: list)
        if caseDetail {
            n.input = input
            if !press.isEmpty { n.press = press }
            n.asked = lastAsked
            lastAsked = nil
            if let l = list, l.kind != "run", case let .word(range, _, _, _, _)? = shiftStep { n.target = range }
            if let l = list, l.kind == "late", case let .word(range, _)? = latePick?.kind { n.target = range }
            if !press.isEmpty || kind == .end || kind == .list { n.state = caseState() }
        }
        r(n)
    }

    func caseState() -> CaseState {
        func range(_ id: WordID) -> Range<Int>? {
            guard let a = stamps.firstIndex(of: id.first), let b = stamps.lastIndex(of: id.last), a <= b else { return nil }
            return a..<(b + 1)
        }
        return CaseState(typed: String(typed), parts: parts.map { ($0.keys, String($0.shown), $0.whole) }, fixed: allowed,
                         frozen: frozen, wall: wall, unseen: unseenWall, chosen: chosen.map { ($0.range, $0.exact) },
                         fromFinal: fromFinal.compactMap(range).sorted { $0.lowerBound < $1.lowerBound },
                         fromSequence: fromSequence.compactMap(range).sorted { $0.lowerBound < $1.lowerBound },
                         pinned: pins.keys.compactMap { stamps.lastIndex(of: $0) }.sorted(),
                         toHold: toHold.compactMap(range).sorted { $0.lowerBound < $1.lowerBound },
                         pausedLast: pausedLast, selected: selected)
    }

    var pauseAtEnd: String { pauseShown ? "shown" : earlyPause != nil ? "held" : heldPause != nil ? "looking" : pauseCame ?? "none" }
    private var pauseCame: String?

    private var wall: Int { wall(spaceRule()) }

    private func wall(_ rule: SpaceRule) -> Int {
        guard rule != .open, let l = parts.lastIndex(where: { $0.shown.contains(" ") }) else { return 0 }
        let last = parts[l].keys.upperBound
        if rule == .fixed, let held = tailHeld, held == last, let from = heldFrom(l) { return from }
        return last
    }

    private var unseenWall: Int {
        let u = unseen()
        guard u > 0 else { return 0 }
        var n = 0
        for p in parts {
            if u <= n { return p.keys.lowerBound }
            if u < n + p.shown.count { return p.whole ? p.keys.upperBound : p.keys.lowerBound + u - n }
            n += p.shown.count
        }
        return parts.last?.keys.upperBound ?? 0
    }

    private func wallOnScreen(_ w: Int) -> Int {
        guard let p = parts.last(where: { $0.keys.upperBound == w }), let s = p.shown.lastIndex(of: " ") else { return screenIndex(w) }
        return screenIndex(w) - (p.shown.count - 1 - s)
    }

    private func heldFrom(_ l: Int) -> Int? {
        guard l >= 1, parts[l].shown.allSatisfy({ $0 == " " }) else { return nil }
        let w = parts[l - 1]
        guard !w.shown.isEmpty, !w.shown.contains(" ") else { return nil }
        if l >= 2 && !(parts[l - 2].shown.allSatisfy({ $0 == " " }) && !parts[l - 2].shown.isEmpty) { return nil }
        return w.keys.lowerBound
    }

    func fieldHoldsTail(word: Int, crossed c: Int) {
        guard isComposing, spaceRule() == .fixed, c == crossed, FieldWords.expectation(screen)?.word == word,
              let l = parts.lastIndex(where: { $0.shown.contains(" ") }), heldFrom(l) != nil else { return }
        let last = parts[l].keys.upperBound
        guard tailHeld != last else { return }
        tailHeld = last
        onCount?("tail-held")
        guard limitedByWall else { return }
        limitedByWall = false
        lastWasLate = true
        cycle = nil
        runCycle = nil
        catchUp()
    }

    private func reach(_ from: Int? = nil) -> Int {
        let f = from ?? frozen
        let rule = spaceRule()
        let w = wall(rule)
        if w > f && rule == .wait { heldByWall = true }
        if w > f && rule == .fixed { limitedByWall = true }
        return max(f, w)
    }

    private var atWall: Bool {
        let w = wall
        return w > 0 && w >= typed.count
    }

    private func crosses(_ target: [Part], _ w: Int) -> Bool {
        guard w > 0 else { return false }
        let (d, _) = diff(target)
        return screen.count - d < screenIndex(w)
    }

    func spaceRuleChanged(keepCycle: Bool = false) {
        let held = heldAtWall
        heldAtWall = []
        let again = heldByWall
        heldByWall = false
        tailHeld = nil
        limitedByWall = false
        if !keepCycle || !held.isEmpty || again {
            cycle = nil
            runCycle = nil
        }
        guard isComposing else { return }
        if spaceRule() == .open {
            for (words, plan) in held where isComposing { finalsArrived(words, plan) }
            if again && isComposing {
                onCount?("read-again-at-open")
                lastWasLate = true
            }
        } else if !held.isEmpty {
            onCount?("finals-dropped-at-space")
        }
        catchUp()
    }

    func spaceRuleReset() {
        if !heldAtWall.isEmpty { onCount?("finals-dropped-at-space") }
        heldAtWall = []
        heldByWall = false
        tailHeld = nil
        limitedByWall = false
        cycle = nil
        runCycle = nil
    }

    func pauseLooked(held: Bool) {
        guard let (words, plan) = heldPause else { return }
        heldPause = nil
        guard held else {
            onCount?("pause-word-not-held")
            return
        }
        finalsArrived(words, plan, looked: true)
    }

    private func keyInner(_ k: KeyInput) -> Outcome {
        let m = k.modifiers
        let hand = k.hand != nil && decoder.takesHands ? k.hand : nil
        let map = HandAlone.map(hand)
        if let l = leadWith {
            leadWith = nil
            beginWithLead(l.hand, run: l.run)
        }
        keyHand = hand
        pressing = k
        var stays = false
        defer {
            keyHand = nil
            pressing = nil
            if !isComposing && !stays { leading = [] }
        }
        let asShown: StaticString? = pauseShown ? "pause-word-kept" : adoptedShown ? "adopted-kept" : lastWasLate ? nil
            : pickStands ? "select-kept-at-end" : deletedAt == generation ? "delete-kept-at-end" : nil
        pauseShown = false
        pauseCame = nil
        if heldPause != nil {
            heldPause = nil
            onCount?("final-pause-dropped")
        }
        if earlyPause != nil {
            earlyPause = nil
            onCount?("pause-word-early-dropped")
        }
        adoptedShown = false
        lineEnding = k.keyCode == Keys.returnKey || k.keyCode == Keys.keypadEnter
        defer { lineEnding = false }
        if let o = pausedLast {
            pausedLast = nil
            let letter = m.intersection(.shortcut).isEmpty && !m.contains(.function)
                && (map.home[k.keyCode] != nil || (k.character?.isLetter ?? false))
            if letter && o.upperBound == typed.count && chosen.contains(where: { $0.range == o }) {
                chosen.removeAll { $0.range == o }
                onCount?("final-pause-reopened")
            }
        }
        if k.keyCode == Keys.backspace && m.contains(.option) && m.intersection([.command, .control]).isEmpty {
            guard isComposing else { return .pass }
            if atWall {
                onCount?("word-delete-at-space-passed")
                endRun()
                return .pass
            }
            if settings.wordDeleteByField && lastWordHasMark {
                onCount?("word-delete-mark-passed")
                endRun()
                return .pass
            }
            stays = true
            return deleteWord()
        }
        if !m.intersection(.shortcut).isEmpty { return endByKey(asShown: asShown) }
        switch k.keyCode {
        case Keys.backspace:
            stays = true
            guard isComposing else {
                _ = leading.popLast()
                return .pass
            }
            if atWall {
                onCount?("delete-at-space-passed")
                endRun()
                return .pass
            }
            return deleteLast()
        case Keys.forwardDelete:
            let byShifts = nextByShifts
            nextByShifts = false
            let sequence = nextSequence
            nextSequence = false
            let back = backByShifts && byShifts
            backByShifts = false
            if byShifts && !back { shiftStep = nil }
            let sel = selectKeys
            selectKeys = nil
            let letters = selectLetters
            selectLetters = [:]
            let selHands = selectHands
            selectHands = []
            selectMissed = false
            guard isComposing else {
                if sel != nil {
                    selectMissed = true
                    onCount?("select-no-match")
                }
                return .pass
            }
            if !byShifts && !settings.forwardDeleteNext {
                onCount?("forward-delete-ended-run")
                endRun()
                return .pass
            }
            if holding() {
                onCount?("alternative-held-back")
                return .swallow
            }
            if back { return stepBack(sequence: sequence, selecting: sel != nil) }
            if let sel { return select(sel, fresh: selectFresh, letters: letters, hands: selHands) }
            if byShifts && sequence && decoder.givesRunNext {
                onCount?("next-run-by-shifts")
                return nextRun()
            }
            onCount?(byShifts ? "next-by-shifts" : "next-by-forward-delete")
            return nextAlternative()
        case Keys.space:
            return isComposing ? add(" ", allowed: nil, hand: hand) : .pass
        default:
            break
        }
        if m.contains(.function) { return endByKey(asShown: asShown) }
        if let h = map.home[k.keyCode] {
            guard decoder.isReady || decoder.isStarting else { return downPass() }
            let caps = m.contains(.capsLock) && capsLockCapitals
            if caps { capsStamps.insert(nextStamp) }
            if m.contains(.capsLock) { onCount?(caps ? "caps-lock-key" : "caps-lock-key-plain") }
            if m.contains(.shift), !map.marksUnshifted.isEmpty, !h.isLetter { shiftedMarks[nextStamp] = Keys.shift(h) }
            return add(h, allowed: m.contains(.shift) ? map.shiftedColumns[h] : caps ? map.capsColumns[h] : nil, hand: hand)
        }
        guard let typedCharacter = k.character else { return endByKey(asShown: asShown) }
        let c = m.contains(.capsLock) && capsLockCapitals && typedCharacter.isLetter ? Keys.shift(typedCharacter)
            : typedCharacter
        if !isComposing && !retyping && !c.isLetter {
            if k.run != nil && HandAlone.half(k.keyCode) != nil {
                leading.append(k)
                stays = true
            }
            return .pass
        }
        guard decoder.isReady || decoder.isStarting else { return downPass() }
        if let h = map.keyOf[c] { return add(h, allowed: String(c), hand: hand) }
        return add(c, allowed: nil, hand: hand)
    }

    func endRun() { finish(keep: true) }

    func drop() {
        dropping = true
        defer { dropping = false }
        finish(keep: false)
    }
    private var dropping = false

    var keysAsTyped: String { String(typed.indices.map { shiftedMarks[stamps[$0]] ?? allowed[$0]?.first ?? keyMap($0).own[typed[$0]] ?? Keys.own(typed[$0]) }) }

    func finishRun() -> (Int, String)? {
        guard isComposing else {
            forgetLead()
            return nil
        }
        let fix = finalFix(lineEnds: false)
        endRun()
        return fix
    }

    func forgetRecent() {
        recent = []
        line = []
    }

    func resync(to text: [Character]) {
        guard isComposing, text != screen else { return }
        if latePick != nil {
            latePick = nil
            onCount?("pick-late-dropped-resync")
        }
        guard !text.isEmpty else {
            finish(keep: false)
            return
        }
        var common = 0
        while common < min(text.count, screen.count) && text[common] == screen[common] { common += 1 }
        var kept: [Part] = []
        var n = 0
        for p in parts {
            if n + p.shown.count <= common {
                kept.append(p)
                n += p.shown.count
                continue
            }
            if !p.whole && common > n {
                let c = common - n
                kept.append(Part(keys: p.keys.lowerBound..<(p.keys.lowerBound + c), shown: Array(p.shown[..<c]),
                                 whole: false))
                n = common
            }
            break
        }
        if let last = kept.last, last.whole, n < text.count, text[n] != " " {
            kept.removeLast()
            n -= last.shown.count
        }
        let keys = kept.last?.keys.upperBound ?? 0
        let ownFrom = max(keys, parts.last(where: { $0.whole })?.keys.upperBound ?? 0)
        let limit = min(typed.count - ownFrom, text.count - n, screen.count - n)
        var tail = 0
        while tail < limit, text[text.count - 1 - tail] == screen[screen.count - 1 - tail],
              screen[screen.count - 1 - tail] == echo(typed.count - 1 - tail) {
            tail += 1
        }
        let tailKeys = Array(typed[(typed.count - tail)...])
        let tailAllowed = ((typed.count - tail)..<typed.count).map { allowed[$0] }
        let tailCaps = ((typed.count - tail)..<typed.count).map { capsStamps.contains(stamps[$0]) }
        let tailHands = ((typed.count - tail)..<typed.count).map { hand(at: $0) }
        let goneHand = commonHand(keys..<(typed.count - tail))
        let tailStamps = Array(stamps[(typed.count - tail)...])
        for i in keys..<typed.count { allowed[i] = nil }
        typed.removeSubrange(keys...)
        stamps.removeSubrange(keys...)
        chosen = chosen.compactMap { ch in
            if ch.range.upperBound <= keys { return ch }
            guard ch.exact, ch.range.lowerBound < keys else { return nil }
            return (ch.range.lowerBound..<keys, Array(ch.text[..<(keys - ch.range.lowerBound)]), true)
        }
        if let c = cycle, c.range.upperBound > keys { cycle = nil }
        for c in text[n..<(text.count - tail)] { appendFixed(c, hand: goneHand) }
        for (j, (k, a)) in zip(tailKeys, tailAllowed).enumerated() {
            if let a { allowed[typed.count] = a }
            if tailCaps[j] { capsStamps.insert(nextStamp) }
            if let h = tailHands[j] { handStamps[nextStamp] = h }
            typed.append(k)
            stamps.append(nextStamp)
            carryWatch(tailStamps[j], to: nextStamp)
            if let w = onTheWay.removeValue(forKey: tailStamps[j]) { onTheWay[nextStamp] = w }
            nextStamp += 1
        }
        parts = kept
        for r in Self.pieces(typed) where r.upperBound > keys {
            let from = max(r.lowerBound, keys)
            let shown = Array(text[(n + from - keys)..<(n + r.upperBound - keys)])
            if from > r.lowerBound, let last = parts.last, !last.whole, last.keys.upperBound == from {
                parts[parts.count - 1] = Part(keys: last.keys.lowerBound..<r.upperBound, shown: last.shown + shown,
                                              whole: false)
            } else {
                parts.append(Part(keys: from..<r.upperBound, shown: shown, whole: false))
            }
        }
        screen = text
        crossed += 1
        firstWordChanges += 1
        tailHeld = nil
        if tail > 0 { lastWasLate = true }
        frozen = settle(min(frozen, keys))
        generation += 1
    }

    func adopt(_ text: [Character]) {
        guard isComposing, text != screen else { return }
        guard !text.isEmpty else {
            finish(keep: false)
            return
        }
        let (p, q) = LineCheck.shared(screen, text)
        if p == screen.count && p == text.count { return }
        if !adoptWord(text, p, screen.count - q) { splice(text, p, q) }
        guard isComposing else { return }
        cycle = nil
        runCycle = nil
        tailHeld = nil
        crossed += 1
        firstWordChanges += 1
        generation += 1
        adoptedShown = !lastWasLate
    }

    private func adoptWord(_ text: [Character], _ from: Int, _ to: Int) -> Bool {
        var n = 0
        for (j, part) in parts.enumerated() {
            let a = n, b = n + part.shown.count
            n = b
            guard a <= from && to <= b, part.shown.first != " ", isPiece(part.keys) else { continue }
            let word = Array(text[a..<(b + text.count - screen.count)])
            guard !word.isEmpty, !word.contains(where: { LineCheck.unmarked($0) == " " }) else { return false }
            let saved = chosen
            chosen.removeAll { $0.range.overlaps(part.keys) }
            let exact = keyForKey(part.keys, word)
            guard exact || slipReading(part.keys, word) else {
                chosen = saved
                return false
            }
            let id = wordID(part.keys)
            chosen.append((part.keys, word, exact))
            fromFinal.insert(id)
            unpicked.insert(id.first)
            fromSequence.remove(id)
            learnShown[id] = nil
            decoderFirst[id] = nil
            waiting.removeAll { $0.id == id }
            parts[j] = Part(keys: part.keys, shown: word, whole: !exact)
            screen = parts.flatMap(\.shown)
            return true
        }
        return false
    }

    private func splice(_ text: [Character], _ p: Int, _ q: Int) {
        var from = p, to = screen.count - q
        func middle() -> [Character] {
            Array(screen[min(from, p)..<p]) + text[p..<(text.count - q)] + screen[(screen.count - q)..<max(to, screen.count - q)]
        }
        var grown = true
        while grown {
            grown = false
            var n = 0
            for part in parts {
                let a = n, b = n + part.shown.count
                n = b
                guard part.whole, a < from || b > to else { continue }
                let m = middle()
                let goesOn = b == from && (m.first ?? (to < screen.count ? screen[to] : " ")) != " "
                let goesInto = a == to && (m.last ?? (from > 0 ? screen[from - 1] : " ")) != " "
                guard a < to && b > from || goesOn || goesInto else { continue }
                (from, to) = (min(from, a), max(to, b))
                grown = true
            }
        }
        let new = middle().map { LineCheck.unmarked($0) == " " ? " " : $0 }
        let a = keyAt(from), b = keyAt(to), delta = new.count - (b - a)
        let touched = Self.pieces(typed).filter { $0.upperBound >= a && $0.lowerBound <= b && typed[$0.lowerBound] != " " }
        for r in touched {
            let id = wordID(r)
            learnShown[id] = nil
            decoderFirst[id] = nil
            fromFinal.remove(id)
            fromSequence.remove(id)
            for i in r { pins[stamps[i]] = nil }
        }
        let wordsBefore = Composer.words(typed).count
        var chars = [Character?](repeating: nil, count: typed.count)
        for part in parts where !part.whole { for (j, i) in part.keys.enumerated() { chars[i] = part.shown[j] } }
        func moved(_ r: Range<Int>) -> Range<Int>? {
            r.upperBound <= a ? r : r.lowerBound >= b ? (r.lowerBound + delta)..<(r.upperBound + delta) : nil
        }
        let wholes = parts.filter(\.whole).compactMap { part in moved(part.keys).map { Part(keys: $0, shown: part.shown, whole: true) } }
        chars.replaceSubrange(a..<b, with: new)
        let goneHand = commonHand(a..<b), map = HandAlone.map(goneHand)
        typed.replaceSubrange(a..<b, with: new.map { c in c == " " ? c : map.keyOf[Self.plain(c)] ?? Self.plain(c) })
        stamps.replaceSubrange(a..<b, with: new.indices.map { nextStamp + $0 })
        if let goneHand { for j in new.indices { handStamps[nextStamp + j] = goneHand } }
        nextStamp += new.count
        var fixed: [Int: String] = [:]
        for (i, s) in allowed where i < a || i >= b { fixed[i < a ? i : i + delta] = s }
        for (j, c) in new.enumerated() where c != " " && typed[a + j] != c || map.homeKeys.contains(c) { fixed[a + j] = String(c) }
        allowed = fixed
        chosen = chosen.flatMap { ch -> [(range: Range<Int>, text: [Character], exact: Bool)] in
            if let r = moved(ch.range) { return [(r, ch.text, ch.exact)] }
            guard ch.exact else { return [] }
            var out: [(range: Range<Int>, text: [Character], exact: Bool)] = []
            if ch.range.lowerBound < a { out.append((ch.range.lowerBound..<a, Array(ch.text[..<(a - ch.range.lowerBound)]), true)) }
            if ch.range.upperBound > b {
                out.append(((b + delta)..<(ch.range.upperBound + delta), Array(ch.text[(b - ch.range.lowerBound)...]), true))
            }
            return out
        }
        selected = selected.flatMap(moved)
        pausedLast = pausedLast.flatMap(moved)
        waiting = waiting.compactMap { w in moved(w.range).map { Waiting(range: $0, id: w.id, since: w.since) } }
        if Composer.words(typed).count != wordsBefore { learnDeleted = [:] }
        var rebuilt: [Part] = []
        for r in Self.pieces(typed) {
            if let w = wholes.first(where: { $0.keys == r }) {
                rebuilt.append(w)
                continue
            }
            let shown = r.compactMap { chars[$0] }
            guard shown.count == r.count else {
                onCount?("screen-model-lost")
                endRun()
                return
            }
            rebuilt.append(Part(keys: r, shown: shown, whole: false))
        }
        parts = rebuilt
        screen = parts.flatMap(\.shown)
        frozen = settle(frozen <= a ? frozen : frozen >= b ? frozen + delta : a)
    }

    private func keyAt(_ s: Int) -> Int {
        var n = 0
        for p in parts {
            if s <= n { return p.keys.lowerBound }
            if s < n + p.shown.count { return p.whole ? p.keys.lowerBound : p.keys.lowerBound + s - n }
            n += p.shown.count
        }
        return parts.last?.keys.upperBound ?? 0
    }

    static func plain(_ c: Character) -> Character {
        if c.isASCII { return c }
        let u = LineCheck.unmarked(c)
        if u.isASCII { return u }
        switch c {
        case "\u{2010}"..."\u{2015}", "\u{2212}": return "-"
        case "\u{2026}": return "."
        default: break
        }
        let bare = String(c).decomposedStringWithCanonicalMapping.unicodeScalars.first
        return bare.flatMap { $0.isASCII ? Character($0) : nil } ?? "*"
    }

    static func plain(_ s: String) -> String { s.allSatisfy(\.isASCII) ? s : String(s.map(plain)) }

    func decoderReady() {
        if Keys.map.hand == .all, !decoder.takesAllKeys {
            onCount?("hand-all-not-taken")
            if isComposing { endRun() }
            Keys.map = KeyMap.ten
        }
        if isComposing, !handStamps.isEmpty, !decoder.takesHands {
            onCount?("run-ended-hands-not-taken")
            endRun()
        }
        beforeFirstAnswer = isComposing
        catchUp()
    }

    func release() {
        let held = heldFinals
        heldFinals = []
        for (words, plan) in held where isComposing { finalsArrived(words, plan) }
        catchUp()
    }

    private func catchUp() {
        guard isComposing, lastWasLate, decoder.isReady else { return }
        pickStands = false
        generation += 1
        let gen = generation
        let plan = makeRequest(from: reach())
        if plan.request.typed.isEmpty {
            if wall >= typed.count && wall > 0 { lastWasLate = false }
            return
        }
        let final = finalTaker(plan)
        if final != nil && decoder.givesFinals { startWaiting(plan) }
        let text = decoder.decode(plan.request, wait: settings.decodeWait,
                                  late: { [weak self] text in self?.arrived(text, gen, plan) }, final: final)
        newestAsked = text == nil ? gen : 0
        if let text { arrived(text, gen, plan) }
    }

    private func finish(keep: Bool) {
        if latePick != nil {
            latePick = nil
            onCount?("pick-late-dropped-run-ended")
        }
        if keep { selectionEnded() } else { selected = nil }
        let left = keep ? screen : []
        let ended = isComposing || !keep
        defer { if ended { onEnded?(left) } }
        if !watched.isEmpty {
            let w = watched.sorted()
            watched = []
            for s in w { onOwnLetter?(watchedAs[s] ?? s, (keep ? ownLetter(at: s) : nil).map { $0 ? .yes : .no } ?? .gone) }
        }
        watchedAs = [:]
        if isComposing {
            if keep && settings.learn {
                if let r = Composer.words(typed).last { learnSettle(r, last: true) }
                for _ in learnDeleted { learnCount("deleted-not-retyped") }
                if lineEnding {
                    var line = String(screen)
                    if let nl = line.lastIndex(where: { $0.isNewline }) { line = String(line[line.index(after: nl)...]) }
                    if line.contains(where: { !$0.isWhitespace }) { sendLearn(line, [], ended: true) }
                }
            }
            let kept = dropping ? forgetHeld(runsEnded) : holdLearning || heldRun != nil ? decideHeld(runsEnded) : true
            if onRecord != nil { note(.end, endHow ?? (keep ? "other" : "dropped"), answered: endAnswered) }
            runsEnded += 1
            if keep && kept {
                if holdsLine && !lineEnding { hold(screen) } else { lineToRecent(); remember(screen) }
            }
        }
        endHow = nil
        endAnswered = false
        longMissed = 0
        learnShown = [:]
        pins = [:]
        learnDeleted = [:]
        toHold = []
        settledIDs = []
        onTheWay = [:]
        fixShown = [:]
        fixDeleted = [:]
        readFrom = [:]
        closeStretch()
        stretchOf = [:]
        stretchFirst = [:]
        deleteTop = nil
        pausedLast = nil
        pauseShown = false
        lineShown = false
        pauseCame = nil
        pickStands = false
        heldPause = nil
        earlyPause = nil
        adoptedShown = false
        capsStamps = []
        shiftedMarks = [:]
        handStamps = [:]
        halfRun = nil
        halfKeys = [:]
        leading = []
        leadWith = nil
        unpicked = []
        typed = []
        stamps = []
        parts = []
        screen = []
        frozen = 0
        allowed = [:]
        chosen = []
        fromFinal = []
        fromSequence = []
        decoderFirst = [:]
        cycle = nil
        runCycle = nil
        waiting = []
        waitOver = []
        heldFinals = []
        heldAtWall = []
        heldByWall = false
        tailHeld = nil
        limitedByWall = false
        crossed += 1
        firstWordChanges += 1
        lastWasLate = false
        beforeFirstAnswer = false
        newestAsked = 0
        generation += 1
    }

    private func remember(_ s: [Character]) {
        guard settings.recentWords > 0 else { return }
        for w in s.split(separator: " ") where !w.isEmpty { recent.append(Self.plain(String(w))) }
        if recent.count > settings.recentWords { recent.removeFirst(recent.count - settings.recentWords) }
    }

    private func hold(_ s: [Character]) {
        guard settings.recentWords > 0 else { return }
        for w in s.split(separator: " ") where !w.isEmpty { line.append(Self.plain(String(w))) }
        if line.count > settings.recentWords { line.removeFirst(line.count - settings.recentWords) }
    }

    private func endByKey(asShown: StaticString? = nil) -> Outcome {
        guard isComposing else { return .pass }
        onCount?("run-ended-by-key")
        let by = lineEnding ? "return" : "key"
        if let asShown {
            onCount?(asShown)
            if onRecord != nil { endHow = "\(by)-as-shown-\(asShown)" }
            endRun()
            return .pass
        }
        var o = Outcome.pass
        let before = screen
        if let (d, t) = finalFix(lineEnds: true) { o = .editThenPass(deleteCount: d, text: t) }
        if onRecord != nil {
            endHow = by + (!decoder.isReady ? "-decoder-down" : lastWasLate ? "-no-answer"
                           : screen != before ? "-answer-changed" : "-answer-same")
            endAnswered = !lastWasLate && decoder.isReady
        }
        endRun()
        return o
    }
    private var endAnswered = false

    private func finalFix(lineEnds: Bool) -> (Int, String)? {
        guard decoder.isReady, lineEnds || lastWasLate,
              case let .edit(d, t) = sync(wait: settings.finalWait, lateFix: false, lineEnds: lineEnds)
        else { return nil }
        return (d, t)
    }

    private func downPass() -> Outcome {
        onCount?(decoder.handUnfit ? "decoder-hand-unfit-key-passed" : "decoder-down-key-passed")
        endRun()
        return .pass
    }

    private func append(_ c: Character, allowed a: String?, hand: Hand?) {
        if let k = pressing, let r = k.run {
            beginHalfRun(r)
            halfKeys[nextStamp] = k
        }
        if let a, !a.isEmpty { allowed[typed.count] = a }
        typed.append(c)
        stamps.append(nextStamp)
        if let hand { handStamps[nextStamp] = hand }
        nextStamp += 1
    }

    private func add(_ c: Character, allowed a: String?, hand: Hand? = nil) -> Outcome {
        if retyping {
            append(c, allowed: a, hand: hand)
            return .swallow
        }
        if deleteTop != nil { closeStretch() }
        deleteTop = nil
        if typed.count >= settings.maxRunChars {
            onCount?("run-ended-long")
            endRun()
        }
        if c != " " && typed.last == " ", let r = Composer.words(typed).last { holdIfFixed(r) }
        if settings.learn && c != " " && typed.last == " ", let r = Composer.words(typed).last {
            learnSettle(r)
            onTheWay = [:]
        }
        holdDue()
        let old = typed.count
        append(c, allowed: a, hand: hand)
        chosen.removeAll { !$0.exact && !isPiece($0.range) }
        var f = frozen
        let waits = firstWaiting()
        if beforeFirstAnswer || !decoder.isReady {
            f = max(f, typed.count - Self.loadingReach)
        } else {
            let spans = Composer.words(typed)
            let k = max(1, settings.rewriteWords)
            if spans.count > k { f = max(f, spans[spans.count - k].lowerBound) }
            if let w = waits { f = max(frozen, min(f, w)) }
            let limit = typed.count - max(1, settings.maxRewriteChars)
            if limit > f {
                let word = spans.first { $0.contains(limit) }
                let open = word.map { $0.upperBound < typed.count && limit - $0.lowerBound <= Self.longestWord } ?? false
                f = max(f, open ? word!.lowerBound : limit)
            }
        }
        frozen = settle(min(f, old))
        return sync()
    }

    private func beginWithLead(_ hand: Hand, run r: Int) {
        guard !isComposing, leading.count == 1, var k = leading.first, let c = k.character, decoder.takesHands,
              decoder.isReady || decoder.isStarting else { return }
        leading = []
        k.hand = hand
        k.run = r
        retyping = true
        _ = keyInner(k)
        retyping = false
        guard typed.count == 1 else { return }
        parts = [Part(keys: 0..<1, shown: [c], whole: false)]
        screen = [c]
        beforeFirstAnswer = true
        onCount?("hand-recognised-mark-taken-in")
    }

    private func beginHalfRun(_ r: Int) {
        guard halfRun != r else { return }
        halfRun = r
        let last = halfKeys.filter { HandAlone.half($0.value.keyCode) != nil }.keys.max() ?? -1
        halfKeys = halfKeys.filter { $0.key > last }
    }

    func standing(ofRun r: Int) -> [Bool] {
        func home(_ k: KeyInput) -> Bool { KeyMap.codes[1].contains(k.keyCode) }
        let first = lead(ofRun: r).map { [home($0)] } ?? []
        guard halfRun == r else { return first }
        return first + stamps.compactMap {
            guard let k = halfKeys[$0], HandAlone.half(k.keyCode) != nil else { return nil }
            return home(k)
        }
    }

    func wordIsOf(_ hand: Hand) -> Bool {
        for i in typed.indices.reversed() {
            if typed[i] == " " { break }
            guard let k = halfKeys[stamps[i]], HandAlone.half(k.keyCode).map({ $0 == hand }) ?? true else { return false }
        }
        return true
    }

    @discardableResult
    func handAlone(_ hand: Hand, run r: Int) -> Int {
        tookIn = []
        beginHalfRun(r)
        let presses = halfKeys
        halfRun = nil
        halfKeys = [:]
        guard decoder.takesHands else { return 0 }
        recognisedIn = runsEnded
        let mark = lead(ofRun: r)
        guard isComposing else {
            guard let c = mark?.character else { return 0 }
            leadWith = (hand, r)
            tookIn = [c]
            return 1
        }
        let picked = chosen.map(\.range).filter { !unpicked.contains(stamps[$0.lowerBound]) }
        let due = Composer.words(typed).filter { toHold.contains(wordID($0)) }
        func press(_ i: Int) -> KeyInput? { picked.contains { $0.contains(i) } ? nil : presses[stamps[i]] }
        guard let f = typed.indices.first(where: { press($0).map { HandAlone.half($0.keyCode) != nil } ?? false }) else { return 0 }
        var a = f
        while a > 0 && typed[a - 1] != " " { a -= 1 }
        if (a..<f).contains(where: { press($0) == nil }) {
            guard let space = typed[f...].firstIndex(of: " "), let next = typed[space...].firstIndex(where: { $0 != " " }) else { return 0 }
            a = next
        }
        var old = (a..<typed.count).map { i in (stamp: stamps[i], key: press(i), name: typed[i], allowed: allowed[i]) }
        chosen.removeAll { $0.range.upperBound > a && !picked.contains($0.range) }
        let lead = a == 0 ? mark : nil
        if let k = lead, let c = k.character {
            leading = []
            tookIn = [c]
            old.insert((-1, k, c, nil), at: 0)
            func on(_ r: Range<Int>) -> Range<Int> { r.lowerBound + 1..<r.upperBound + 1 }
            chosen = chosen.map { (on($0.range), $0.text, $0.exact) }
            selected = selected.map(on)
            parts = parts.map { Part(keys: on($0.keys), shown: $0.shown, whole: $0.whole) }
            if let p = parts.first, p.keys.lowerBound == 1, p.shown.first != " " {
                parts[0] = Part(keys: 0..<p.keys.upperBound, shown: [c] + p.shown, whole: p.whole)
            } else {
                parts.insert(Part(keys: 0..<1, shown: [c], whole: false), at: 0)
            }
            screen = parts.flatMap(\.shown)
            onCount?("hand-recognised-mark-taken-in")
        }
        let due1 = lead == nil ? due : due.map { $0.lowerBound + 1..<$0.upperBound + 1 }
        guard typeAgain(old, from: a, as: hand, run: r, due: due1) else { return 0 }
        onCount?("hand-recognised-read-again")
        return old.reduce(0) { $0 + ($1.key == nil ? 0 : 1) }
    }

    private func typeAgain(_ old: [(stamp: Int, key: KeyInput?, name: Character, allowed: String?)], from a: Int, as hand: Hand?, run r: Int,
                           due: [Range<Int>]) -> Bool {
        let n = a + old.count, ended = runsEnded
        for i in allowed.keys where i >= a { allowed[i] = nil }
        let given = old.map { o -> String? in
            let map = HandAlone.map(handStamps[o.stamp])
            guard let k = o.key, let h = map.home[k.keyCode] else { return nil }
            return k.modifiers.contains(.shift) ? map.shiftedColumns[h] : capsStamps.contains(o.stamp) ? map.capsColumns[h] : nil
        }
        for o in old where o.key != nil { handStamps[o.stamp] = nil }
        typed.removeSubrange(a...)
        stamps.removeSubrange(a...)
        let count = onCount
        onCount = nil
        retyping = true
        for (o, given) in zip(old, given) {
            let i = typed.count, s = nextStamp
            guard var k = o.key else {
                typed.append(o.name)
                stamps.append(o.stamp)
                if let held = o.allowed { allowed[i] = held }
                continue
            }
            k.hand = hand
            k.run = hand == nil ? nil : r
            _ = keyInner(k)
            guard runsEnded == ended, typed.count == i + 1 else { break }
            if let held = o.allowed, held.count == 1, held != given, Keys.map.home[k.keyCode] != nil {
                if pins[o.stamp] != nil { pins[s] = allowed[i] ?? "" }
                allowed[i] = held
            }
            carryWatch(o.stamp, to: s)
            if let w = onTheWay.removeValue(forKey: o.stamp) { onTheWay[s] = w }
        }
        retyping = false
        onCount = count
        guard runsEnded == ended, typed.count == n else { return false }
        for w in due { toHold.insert(wordID(w)) }
        cycle = nil
        runCycle = nil
        frozen = settle(min(frozen, a))
        beforeFirstAnswer = true
        lastWasLate = true
        pickStands = false
        generation += 1
        return true
    }

    @discardableResult
    func bothHands(run r: Int, stays: ([Bool], Bool) -> Bool) -> Int {
        guard isComposing, halfRun == r, decoder.takesHands else { return 0 }
        let presses = halfKeys
        func its(_ i: Int) -> KeyInput? { handStamps[stamps[i]] == nil ? nil : presses[stamps[i]] }
        var going = typed.count
        while going > 0 && typed[going - 1] != " " { going -= 1 }
        let whole = (0..<going).compactMap(its).filter { HandAlone.half($0.keyCode) != nil }.map { KeyMap.codes[1].contains($0.keyCode) }
        let picked = chosen.map(\.range).filter { !unpicked.contains(stamps[$0.lowerBound]) }
        func press(_ i: Int) -> KeyInput? { picked.contains { $0.contains(i) } ? nil : its(i) }
        guard let a = typed.indices.first(where: { press($0) != nil }), !stays(whole, recognisedIn == runsEnded) else { return 0 }
        let due = Composer.words(typed).filter { toHold.contains(wordID($0)) }
        let old = (a..<typed.count).map { i in (stamp: stamps[i], key: press(i), name: typed[i], allowed: allowed[i]) }
        chosen.removeAll { $0.range.upperBound > a && !picked.contains($0.range) }
        halfRun = nil
        halfKeys = [:]
        guard typeAgain(old, from: a, as: nil, run: r, due: due) else { return 0 }
        onCount?("hand-recognised-taken-back")
        return old.reduce(0) { $0 + ($1.key == nil ? 0 : 1) }
    }

    private func deleteLast() -> Outcome {
        guard let last = parts.last, last.keys.upperBound == typed.count, !last.shown.isEmpty else {
            return deleteLastDecoding()
        }
        noteDeleted(from: typed.count - 1)
        let had = screen.count
        let firstEnd = screen.firstIndex(of: " ") ?? screen.count
        if last.shown.last == " " { tailHeld = nil }
        let p = typed.count - 1
        let allFrozen = frozen >= typed.count
        if let c = cycle, c.range.upperBound > p { cycle = nil }
        parts.removeLast()
        if last.whole {
            let left = Array(last.shown.dropLast())
            let a = last.keys.lowerBound
            let carried = watched.isEmpty ? [] : (a..<typed.count).compactMap { i -> (Int, Int)? in
                guard watched.contains(stamps[i]), let k = shownOffset(i, in: last), k < left.count else { return nil }
                return (stamps[i], k)
            }
            if let c = cycle, c.range.upperBound > a { cycle = nil }
            let goneHand = commonHand(a..<typed.count)
            for i in a..<typed.count { allowed[i] = nil }
            typed.removeSubrange(a...)
            stamps.removeSubrange(a...)
            chosen.removeAll { $0.range.upperBound > a }
            typeOut(left, hand: goneHand)
            for (s, k) in carried { carryWatch(s, to: stamps[a + k]) }
        } else {
            typed.removeLast()
            stamps.removeLast()
            allowed[p] = nil
            chosen = chosen.compactMap { ch in
                guard ch.range.contains(p) else { return ch }
                guard ch.exact, ch.range.count > 1 else { return nil }
                return (ch.range.lowerBound..<p, Array(ch.text.dropLast()), true)
            }
            if last.keys.count > 1 {
                parts.append(Part(keys: last.keys.lowerBound..<p, shown: Array(last.shown.dropLast()), whole: false))
            }
        }
        screen = parts.flatMap(\.shown)
        if screen.count <= firstEnd { firstWordChanges += 1 }
        let d = had - screen.count
        generation += 1
        deletedAt = generation
        if typed.isEmpty {
            finishDeleted()
        } else {
            frozen = allFrozen ? typed.count : settle(min(frozen, typed.count))
        }
        return .edit(deleteCount: d, text: "")
    }

    private func typeOut(_ text: [Character], hand: Hand? = nil) {
        let a = typed.count
        for c in text { appendFixed(c, hand: hand) }
        for r in Self.pieces(text) {
            parts.append(Part(keys: (a + r.lowerBound)..<(a + r.upperBound), shown: Array(text[r]), whole: false))
        }
    }

    private func appendFixed(_ c: Character, hand: Hand? = nil) {
        let i = typed.count
        if let h = HandAlone.map(hand).keyOf[c] {
            typed.append(h)
            allowed[i] = String(c)
        } else {
            typed.append(c)
        }
        stamps.append(nextStamp)
        if let hand { handStamps[nextStamp] = hand }
        nextStamp += 1
    }

    private func deleteLastDecoding() -> Outcome {
        onCount?("delete-decoded-again")
        noteDeleted(from: typed.count - 1)
        let p = typed.count - 1
        typed.removeLast()
        stamps.removeLast()
        allowed[p] = nil
        chosen.removeAll { $0.range.contains(p) }
        if let c = cycle, c.range.upperBound > p { cycle = nil }
        frozen = settle(min(frozen, typed.count))
        if typed.isEmpty {
            let n = screen.count
            finishDeleted()
            return .edit(deleteCount: n, text: "")
        }
        return sync()
    }

    private var lastWordHasMark: Bool {
        var e = screen.count
        while e > 0 && screen[e - 1] == " " { e -= 1 }
        var b = e
        while b > 0 && screen[b - 1] != " " { b -= 1 }
        guard b < e else { return false }
        let w = screen[b..<e], plain = { (c: Character) in c.isLetter || c.isNumber }
        guard let last = w.lastIndex(where: plain) else { return true }
        return w[..<last].contains { !plain($0) }
    }

    private func deleteWord() -> Outcome {
        var n = typed.count
        while n > 0 && typed[n - 1] == " " { n -= 1 }
        while n > 0 && typed[n - 1] != " " { n -= 1 }
        if n < unseenWall {
            onCount?("word-delete-unseen-passed")
            endRun()
            return .pass
        }
        onCount?("word-deleted")
        noteDeleted(from: n)
        let cut = n == 0 || parts.contains { $0.keys.upperBound == n }
        let had = screen.count
        let firstEnd = screen.firstIndex(of: " ") ?? screen.count
        if typed[n...].contains(" ") { tailHeld = nil }
        let goneHand = parts.first(where: { $0.keys.lowerBound == n && $0.whole && $0.keys.upperBound <= typed.count })
            .flatMap { commonHand($0.keys) }
        for p in n..<typed.count { allowed[p] = nil }
        typed.removeSubrange(n...)
        stamps.removeSubrange(n...)
        chosen.removeAll { $0.range.upperBound > n }
        cycle = nil
        runCycle = nil
        if cut, let p = parts.first(where: { $0.keys.lowerBound == n && $0.whole }), let i = Self.splitAt(p.shown) {
            parts.removeAll { $0.keys.lowerBound >= n }
            typeOut(Array(p.shown[...i]), hand: goneHand)
            screen = parts.flatMap(\.shown)
            if screen.count <= firstEnd { firstWordChanges += 1 }
            frozen = settle(min(frozen, n))
            generation += 1
            deletedAt = generation
            return .edit(deleteCount: had - screen.count, text: "")
        }
        if typed.isEmpty {
            finishDeleted()
            return .edit(deleteCount: had, text: "")
        }
        guard cut else {
            onCount?("delete-decoded-again")
            frozen = min(frozen, n)
            return sync()
        }
        parts.removeAll { $0.keys.lowerBound >= n }
        screen = parts.flatMap(\.shown)
        if screen.count <= firstEnd { firstWordChanges += 1 }
        frozen = settle(min(frozen, n))
        generation += 1
        deletedAt = generation
        return .edit(deleteCount: had - screen.count, text: "")
    }

    enum OwnLetter: String { case yes, no, gone }
    var onOwnLetter: ((Int, OwnLetter) -> Void)?
    private var watched: Set<Int> = []
    private var watchedAs: [Int: Int] = [:]

    func watchOwnLetter(_ stamp: Int) { if isComposing { watched.insert(stamp) } }
    func unwatchOwnLetter(_ stamp: Int) {
        watched.remove(stamp)
        for (n, s) in watchedAs where s == stamp {
            watched.remove(n)
            watchedAs[n] = nil
        }
    }
    func watchesOwnLetter(_ stamp: Int) -> Bool { watched.contains(stamp) || watchedAs.values.contains(stamp) }

    func ownLetterShows(stamp: Int) -> Bool? {
        ownLetter(at: watchedAs.first(where: { $0.value == stamp })?.key ?? stamp)
    }

    private func ownLetter(at stamp: Int) -> Bool? {
        guard isComposing, let i = stamps.lastIndex(of: stamp) else { return nil }
        return shownAt(i).map { String($0).lowercased() == String(typed[i]) } ?? false
    }

    private func carryWatch(_ old: Int, to new: Int) {
        guard watched.remove(old) != nil else { return }
        watched.insert(new)
        watchedAs[new] = watchedAs.removeValue(forKey: old) ?? old
    }

    private func shownAt(_ i: Int) -> Character? {
        guard let p = parts.last(where: { $0.keys.lowerBound <= i }), p.keys.contains(i),
              let k = shownOffset(i, in: p) else { return nil }
        return p.shown[k]
    }

    private func shownOffset(_ i: Int, in p: Part) -> Int? {
        let s = p.shown, k = i - p.keys.lowerBound
        guard p.whole else { return k < s.count ? k : nil }
        let n = min(p.keys.count, s.count)
        var head = 0
        while head < n && hold(s[head], at: p.keys.lowerBound + head) == s[head] { head += 1 }
        if k < head { return k }
        let back = p.keys.upperBound - 1 - i
        var tail = 0
        while tail < n && hold(s[s.count - 1 - tail], at: p.keys.upperBound - 1 - tail) == s[s.count - 1 - tail] { tail += 1 }
        return back < tail ? s.count - 1 - back : nil
    }

    @discardableResult
    func pin(stamp: Int) -> Bool {
        guard isComposing, let i = stamps.lastIndex(of: stamp), i >= reach(), keyMap(i).homeKeys.contains(typed[i]) else {
            return false
        }
        let h = typed[i]
        let a = allowed[i]
        let map = keyMap(i)
        if let a, !Self.isShiftSet(a) && !map.capitalSets.contains(a) { return false }
        if h == "h", map.hand == nil, let a, Self.isShiftSet(a), i > 0, typed[i - 1] != " " {
            onCount?("hold-shift-h-in-word-not-pinned")
            return false
        }
        pins[stamp] = a ?? ""
        allowed[i] = String(a == nil ? map.own[h] ?? Keys.own(h) : Keys.shift(map.own[h] ?? Keys.own(h)))
        if caseDetail { onPinned?(i) }
        chosen.removeAll { $0.range.contains(i) }
        if let c = cycle, c.range.contains(i) { cycle = nil }
        runCycle = nil
        onCount?("key-pinned")
        pickStands = false
        generation += 1
        guard decoder.isReady else { return true }
        if holding() {
            onCount?("decoding-held")
            lastWasLate = true
            return true
        }
        let gen = generation
        let plan = makeRequest(from: reach())
        guard !plan.request.typed.isEmpty else { return true }
        let final = finalTaker(plan)
        if final != nil && decoder.givesFinals { startWaiting(plan) }
        let text = decoder.decode(plan.request, wait: settings.decodeWait,
                                  late: { [weak self] text in self?.arrived(text, gen, plan) }, final: final)
        newestAsked = text == nil ? gen : 0
        if let text {
            arrived(text, gen, plan)
        } else {
            onCount?("decoding-late")
            lastWasLate = true
        }
        return true
    }

    private func finishDeleted() {
        let deleted = learnDeleted, fixes = fixDeleted, of = stretchOf, first = stretchFirst, led = leading
        finish(keep: false)
        leading = led
        learnDeleted = deleted
        fixDeleted = fixes
        stretchOf = of
        stretchFirst = first
    }

    private func noteDeleted(from n: Int) {
        guard settings.learn else { return }
        if deleteTop == nil { stretch += 1 }
        let top = max(deleteTop ?? typed.count, typed.count)
        deleteTop = top
        for (i, r) in Composer.words(typed).enumerated() where r.upperBound > n {
            reached.insert(i)
            stretchFirst[stretch] = min(stretchFirst[stretch] ?? i, i)
            guard learnDeleted[i] == nil, let shown = shownFor(r)?.shown else { continue }
            learnDeleted[i] = (shown, Array(typed[r]), r.map { hand(at: $0) })
            fixDeleted[i] = FixStart(after: top - r.upperBound, from: readSource(r))
            stretchOf[i] = stretch
        }
    }

    private func closeStretch() {
        guard !reached.isEmpty else { return }
        onCount?(Self.stretchWordsNames[min(reached.count, Self.stretchWordsNames.count) - 1])
        reached = []
    }

    private func holdIfFixed(_ r: Range<Int>) {
        guard r.contains(where: { pins[stamps[$0]] != nil }) else { return }
        toHold.insert(wordID(r))
    }

    private func holdDue() {
        guard !toHold.isEmpty, !lastWasLate else { return }
        let due = toHold
        toHold = []
        for r in Composer.words(typed) where r.lowerBound >= frozen && due.contains(wordID(r)) {
            let id = wordID(r)
            guard let p = shownFor(r), !p.shown.isEmpty else { continue }
            if chosen.contains(where: { $0.range == r && $0.text == p.shown }) && !fromFinal.contains(id) { continue }
            if !chosen.contains(where: { $0.range.overlaps(r) && !unpicked.contains(stamps[$0.range.lowerBound]) }) { unpicked.insert(id.first) }
            chosen.removeAll { $0.range.overlaps(r) }
            chosen.append((r, p.shown, keyForKey(r, p.shown)))
            fromFinal.remove(id)
            onCount?("word-held")
        }
    }

    private func learnLine(upTo r: Range<Int>, word: [Character]) -> (line: String, index: Int)? {
        var line = String(screen[..<min(screen.count, screenIndex(r.upperBound))])
        if let nl = line.lastIndex(where: { $0.isNewline }) { line = String(line[line.index(after: nl)...]) }
        let words = line.split(whereSeparator: { $0.isWhitespace })
        guard let last = words.last, String(last) == String(word) else { return nil }
        return (line, words.count - 1)
    }

    private func learnSettle(_ r: Range<Int>, last: Bool = false) {
        guard settings.learn, let ended = shownFor(r)?.shown, !ended.isEmpty, ended.allSatisfy(\.isASCII) else { return }
        let id = wordID(r)
        let keys = Array(typed[r])
        let place = Composer.words(typed).firstIndex(of: r)
        if !settledIDs.contains(id) {
            let rotated = learnShown[id].map { $0 != ended } ?? false
            let retyped = place.map { learnDeleted[$0] != nil } ?? false
            if rotated || retyped {
                learnCount(rotated && retyped ? "word-changed-both" : rotated ? "word-changed-rotated" : "word-changed-retyped")
            }
        }
        if settledIDs.insert(id).inserted {
            learnCount("word-settled")
            if !(place.map { learnDeleted[$0] != nil } ?? false) {
                let wrong = r.filter { i in onTheWay[stamps[i]]?.contains { !ended.starts(with: $0) } ?? false }.count
                learnCount(Self.wrongOnTheWayNames[min(wrong, Self.wrongOnTheWayNames.count - 1)])
            }
        }
        if let place, let d = learnDeleted[place] {
            learnCount(d.keys == keys ? "retyped-same-keys" : Self.retyped(d.keys, keys))
            for n in Self.whyChanged(deleted: d.keys, shown: d.shown, keys: keys, ended: ended) { learnCount(n) }
            let first = stretchOf[place].flatMap { stretchFirst[$0] }
            for n in Self.retypeCounts(deleted: d.keys, shown: d.shown, keys: keys, ended: ended,
                                       after: first.map { place > $0 } ?? false, began: fixDeleted[place]?.after) {
                learnCount(n)
            }
        }
        if fromSequence.remove(id) != nil {
            learnShown[id] = nil
            fixShown[id] = nil
            decoderFirst[id] = nil
            if let place {
                learnDeleted.removeValue(forKey: place)
                fixDeleted.removeValue(forKey: place)
            }
            for i in r { pins[stamps[i]] = nil }
            learnCount("learn-sequence-not-taught")
            return
        }
        var shown: [Character]?
        var fix: (kind: Int, start: FixStart?, shown: [Character])?
        if let place, let d = learnDeleted.removeValue(forKey: place) {
            let start = fixDeleted.removeValue(forKey: place)
            if d.keys != keys || d.hands != r.map({ hand(at: $0) }) {
                learnCount("learn-retyped-other-keys")
            } else if d.shown != ended {
                shown = d.shown
                fix = (0, start, d.shown)
            }
        }
        if shown == nil, let s = learnShown[id], s != ended {
            fix = (1, fixShown[id], s)
            if decoderFirst[id]?.contains(ended) == true {
                learnCount("learn-to-first-reading-not-sent")
            } else {
                shown = s
            }
        }
        learnShown[id] = nil
        fixShown[id] = nil
        decoderFirst[id] = nil
        let end = !last ? 0 : lineEnding ? 1 : 2
        if let fix {
            for n in Self.fixCounts(kind: fix.kind, start: fix.start, end: end, shown: fix.shown, ended: ended, keys: keys.count) {
                learnCount(n)
            }
        }
        let pinned = r.filter { pins[stamps[$0]] != nil }
        defer { for i in r { pins[stamps[i]] = nil } }
        guard shown != nil || !pinned.isEmpty else { return }
        guard let (line, index) = learnLine(upTo: r, word: ended) else {
            learnCount("learn-misaligned")
            return
        }
        if let shown {
            sendLearn(line, [(index, String(shown))], ended: false)
            return
        }
        let saved = allowed
        for i in pinned {
            let before = pins[stamps[i]] ?? ""
            allowed[i] = before.isEmpty ? nil : before
        }
        let plan = makeRequest()
        allowed = saved
        guard let f = plan.free.first(where: { $0.keys == r && $0.from == r.lowerBound && !$0.asText }) else {
            learnCount("learn-pinned-frozen")
            return
        }
        let kept = String(ended)
        let run = runsEnded
        DispatchQueue.main.async { [weak self] in
            self?.decoder.firstReading(plan.request, start: f.at.lowerBound, end: f.at.upperBound) { [weak self] reading in
            guard let self else { return }
            guard let reading, !reading.isEmpty else {
                self.learnCount(run: run, "learn-pinned-no-reading")
                return
            }
            if reading == kept {
                self.learnCount(run: run, "learn-pinned-same")
                return
            }
            for n in Self.fixCounts(kind: 2, start: nil, end: end, shown: Array(reading), ended: ended, keys: keys.count) {
                self.learnCount(run: run, n)
            }
            self.sendLearn(line, [(index, reading)], ended: false, run: run)
            }
        }
    }

    static func retyped(_ old: [Character], _ new: [Character]) -> StaticString {
        func oneMore(_ a: [Character], _ b: [Character]) -> Bool {
            guard b.count == a.count + 1 else { return false }
            var i = 0
            while i < a.count && a[i] == b[i] { i += 1 }
            return Array(b[(i + 1)...]) == Array(a[i...])
        }
        if oneMore(old, new) { return "slip-missed-key" }
        if oneMore(new, old) { return "slip-extra-key" }
        if old.count == new.count {
            let d = old.indices.filter { old[$0] != new[$0] }
            if d.count == 1 { return "slip-wrong-key" }
            if d.count == 2 && d[1] == d[0] + 1 && old[d[0]] == new[d[1]] && old[d[1]] == new[d[0]] { return "slip-swapped-keys" }
        }
        return "retyped-other-keys"
    }

    enum Why: Int, CaseIterable { case sameKeys, beganRight, beganOneSlip, other }

    static func why(deleted d: [Character], keys: [Character]) -> Why {
        if d == keys { return .sameKeys }
        if keys.count > d.count && keys.starts(with: d) { return .beganRight }
        func oneMore(_ a: [Character], _ b: [Character]) -> Bool {
            guard b.count == a.count + 1 else { return false }
            var i = 0
            while i < a.count && a[i] == b[i] { i += 1 }
            return Array(b[(i + 1)...]) == Array(a[i...])
        }
        if keys.count >= d.count {
            let k = Array(keys.prefix(d.count))
            let w = d.indices.filter { d[$0] != k[$0] }
            if w.count == 1 { return .beganOneSlip }
            if w.count == 2 && w[1] == w[0] + 1 && d[w[0]] == k[w[1]] && d[w[1]] == k[w[0]] { return .beganOneSlip }
        }
        if keys.count > d.count && oneMore(d, Array(keys.prefix(d.count + 1))) { return .beganOneSlip }
        if !d.isEmpty && keys.count >= d.count - 1 && oneMore(Array(keys.prefix(d.count - 1)), d) { return .beganOneSlip }
        return .other
    }

    enum RetypeKeys: Int, CaseIterable { case same, right, missed, extra, wrong, swapped, other }

    static func retypeKeys(deleted d: [Character], keys: [Character]) -> RetypeKeys {
        if d == keys { return .same }
        if keys.count > d.count && keys.starts(with: d) { return .right }
        func oneMore(_ a: [Character], _ b: [Character]) -> Bool {
            guard b.count == a.count + 1 else { return false }
            var i = 0
            while i < a.count && a[i] == b[i] { i += 1 }
            return Array(b[(i + 1)...]) == Array(a[i...])
        }
        func oneChange(_ a: [Character], _ b: [Character]) -> RetypeKeys? {
            let w = a.indices.filter { a[$0] != b[$0] }
            if w.count == 1 { return .wrong }
            if w.count == 2 && w[1] == w[0] + 1 && a[w[0]] == b[w[1]] && a[w[1]] == b[w[0]] { return .swapped }
            return nil
        }
        if oneMore(d, keys) { return .missed }
        if oneMore(keys, d) { return .extra }
        if d.count == keys.count, let c = oneChange(d, keys) { return c }
        if keys.count > d.count {
            if let c = oneChange(d, Array(keys.prefix(d.count))) { return c }
            if oneMore(d, Array(keys.prefix(d.count + 1))) { return .missed }
        }
        if !d.isEmpty && keys.count >= d.count - 1 && keys.count > 0 && oneMore(Array(keys.prefix(d.count - 1)), d) {
            return .extra
        }
        return .other
    }

    static func retypeCounts(deleted d: [Character], shown: [Character], keys: [Character], ended: [Character], after: Bool,
                             began: Int?) -> [StaticString] {
        let k = retypeKeys(deleted: d, keys: keys)
        let seen = shown == ended ? 0 : ended.starts(with: shown) ? 1 : 2
        var out = [retypeNames[(after ? 1 : 0) * 21 + k.rawValue * 3 + seen]]
        if !after, let b = began {
            let coarse = k == .same ? 0 : k == .right ? 1 : k == .other ? 3 : 2
            out.append(retypeWhereNames[min(b, 2) * 4 + coarse])
        }
        return out
    }

    static let retypeNames: [StaticString] = [
        "retype-target-same-already", "retype-target-same-beginning", "retype-target-same-else",
        "retype-target-right-already", "retype-target-right-beginning", "retype-target-right-else",
        "retype-target-missed-already", "retype-target-missed-beginning", "retype-target-missed-else",
        "retype-target-extra-already", "retype-target-extra-beginning", "retype-target-extra-else",
        "retype-target-wrong-already", "retype-target-wrong-beginning", "retype-target-wrong-else",
        "retype-target-swapped-already", "retype-target-swapped-beginning", "retype-target-swapped-else",
        "retype-target-other-already", "retype-target-other-beginning", "retype-target-other-else",
        "retype-after-same-already", "retype-after-same-beginning", "retype-after-same-else",
        "retype-after-right-already", "retype-after-right-beginning", "retype-after-right-else",
        "retype-after-missed-already", "retype-after-missed-beginning", "retype-after-missed-else",
        "retype-after-extra-already", "retype-after-extra-beginning", "retype-after-extra-else",
        "retype-after-wrong-already", "retype-after-wrong-beginning", "retype-after-wrong-else",
        "retype-after-swapped-already", "retype-after-swapped-beginning", "retype-after-swapped-else",
        "retype-after-other-already", "retype-after-other-beginning", "retype-after-other-else"]
    static let retypeWhereNames: [StaticString] = [
        "retype-target-mid-same", "retype-target-mid-right", "retype-target-mid-slip", "retype-target-mid-other",
        "retype-target-space-same", "retype-target-space-right", "retype-target-space-slip", "retype-target-space-other",
        "retype-target-later-same", "retype-target-later-right", "retype-target-later-slip", "retype-target-later-other"]
    static let stretchWordsNames: [StaticString] = ["delete-stretch-words-1", "delete-stretch-words-2", "delete-stretch-words-3plus"]

    static func whyChanged(deleted: [Character], shown: [Character], keys: [Character], ended: [Character]) -> [StaticString] {
        let w = why(deleted: deleted, keys: keys), wrong = ended.starts(with: shown) ? 0 : 1
        var out = [whyNames[w.rawValue * 2 + wrong]]
        if w == .sameKeys || w == .beganRight {
            out.append(whyKeysNames[w.rawValue * 10 + wrong * 5 + min(max(deleted.count, 1), 5) - 1])
        }
        return out
    }

    static let whyNames: [StaticString] = [
        "changed-same-keys-looked-right", "changed-same-keys-looked-wrong",
        "changed-began-right-looked-right", "changed-began-right-looked-wrong",
        "changed-began-one-slip-looked-right", "changed-began-one-slip-looked-wrong",
        "changed-other-looked-right", "changed-other-looked-wrong"]
    static let whyKeysNames: [StaticString] = [
        "changed-same-keys-looked-right-keys-1", "changed-same-keys-looked-right-keys-2", "changed-same-keys-looked-right-keys-3",
        "changed-same-keys-looked-right-keys-4", "changed-same-keys-looked-right-keys-5plus",
        "changed-same-keys-looked-wrong-keys-1", "changed-same-keys-looked-wrong-keys-2", "changed-same-keys-looked-wrong-keys-3",
        "changed-same-keys-looked-wrong-keys-4", "changed-same-keys-looked-wrong-keys-5plus",
        "changed-began-right-looked-right-keys-1", "changed-began-right-looked-right-keys-2",
        "changed-began-right-looked-right-keys-3", "changed-began-right-looked-right-keys-4",
        "changed-began-right-looked-right-keys-5plus",
        "changed-began-right-looked-wrong-keys-1", "changed-began-right-looked-wrong-keys-2",
        "changed-began-right-looked-wrong-keys-3", "changed-began-right-looked-wrong-keys-4",
        "changed-began-right-looked-wrong-keys-5plus"]
    static let readTyped = 0, readPause = 1, readFinal = 2, readChosen = 3, readAnswer = 4, readLate = 5, readLimit = 6,
               readUnknown = 7
    static let limitMs = 120.0

    private func noteRead(_ plan: Plan, late: Bool) {
        guard settings.learn else { return }
        let from = decoder.lastDecodeMs.map { $0 >= Self.limitMs ? Self.readLimit : late ? Self.readLate : Self.readAnswer }
            ?? Self.readUnknown
        for f in plan.free where f.keys.lowerBound < f.keys.upperBound && f.keys.upperBound <= typed.count
            && typed[f.keys.lowerBound] != " " {
            if f.from == f.keys.lowerBound && chosen.contains(where: { $0.range == f.keys }) { continue }
            noteFrom(f.from..<f.keys.upperBound, from)
        }
    }

    private func noteFrom(_ r: Range<Int>, _ from: Int) {
        guard settings.learn else { return }
        for i in r where i >= 0 && i < stamps.count { readFrom[stamps[i]] = from }
    }

    private func readSource(_ r: Range<Int>) -> Int {
        var have: Set<Int> = []
        for i in r where i >= 0 && i < stamps.count {
            guard let s = readFrom[stamps[i]] else { return Self.readTyped }
            have.insert(s)
        }
        for s in [Self.readChosen, Self.readPause, Self.readFinal, Self.readLimit, Self.readLate, Self.readUnknown]
            where have.contains(s) { return s }
        return have.isEmpty ? Self.readTyped : Self.readAnswer
    }

    static func fixCounts(kind: Int, start: FixStart?, end: Int, shown: [Character], ended: [Character],
                          keys: Int) -> [StaticString] {
        var out: [StaticString] = [fixKindNames[kind]]
        if kind < 2 {
            if let s = start, s.after >= 0, (0..<8).contains(s.from) {
                out.append(fixStartNames[kind * 32 + min(s.after, 3) * 8 + s.from])
            } else {
                out.append(fixStartUnknownNames[kind])
            }
        }
        out.append(fixEndNames[kind * 3 + end])
        out.append(fixDiffersNames[kind * 3 + differs(shown, ended)])
        out.append(fixKeysNames[kind * 7 + min(max(keys, 1), 7) - 1])
        return out
    }

    static func differs(_ a: [Character], _ b: [Character]) -> Int {
        func core(_ w: [Character]) -> String { String(w.filter { $0.isLetter || $0.isNumber }).lowercased() }
        if core(a) != core(b) { return 0 }
        return String(a).lowercased() != String(b).lowercased() ? 1 : 2
    }

    static let fixKindNames: [StaticString] = ["fix-retype", "fix-rotate", "fix-pin"]
    static let fixStartUnknownNames: [StaticString] = ["fix-retype-start-unknown", "fix-rotate-start-unknown"]
    static let fixStartNames: [StaticString] = [
        "fix-retype-after-0-typed", "fix-retype-after-0-pause", "fix-retype-after-0-final",
        "fix-retype-after-0-chosen", "fix-retype-after-0-answer", "fix-retype-after-0-late",
        "fix-retype-after-0-limit", "fix-retype-after-0-unknown", "fix-retype-after-1-typed",
        "fix-retype-after-1-pause", "fix-retype-after-1-final", "fix-retype-after-1-chosen",
        "fix-retype-after-1-answer", "fix-retype-after-1-late", "fix-retype-after-1-limit",
        "fix-retype-after-1-unknown", "fix-retype-after-2-typed", "fix-retype-after-2-pause",
        "fix-retype-after-2-final", "fix-retype-after-2-chosen", "fix-retype-after-2-answer",
        "fix-retype-after-2-late", "fix-retype-after-2-limit", "fix-retype-after-2-unknown",
        "fix-retype-after-3plus-typed", "fix-retype-after-3plus-pause", "fix-retype-after-3plus-final",
        "fix-retype-after-3plus-chosen", "fix-retype-after-3plus-answer", "fix-retype-after-3plus-late",
        "fix-retype-after-3plus-limit", "fix-retype-after-3plus-unknown", "fix-rotate-after-0-typed",
        "fix-rotate-after-0-pause", "fix-rotate-after-0-final", "fix-rotate-after-0-chosen",
        "fix-rotate-after-0-answer", "fix-rotate-after-0-late", "fix-rotate-after-0-limit",
        "fix-rotate-after-0-unknown", "fix-rotate-after-1-typed", "fix-rotate-after-1-pause",
        "fix-rotate-after-1-final", "fix-rotate-after-1-chosen", "fix-rotate-after-1-answer",
        "fix-rotate-after-1-late", "fix-rotate-after-1-limit", "fix-rotate-after-1-unknown",
        "fix-rotate-after-2-typed", "fix-rotate-after-2-pause", "fix-rotate-after-2-final",
        "fix-rotate-after-2-chosen", "fix-rotate-after-2-answer", "fix-rotate-after-2-late",
        "fix-rotate-after-2-limit", "fix-rotate-after-2-unknown", "fix-rotate-after-3plus-typed",
        "fix-rotate-after-3plus-pause", "fix-rotate-after-3plus-final", "fix-rotate-after-3plus-chosen",
        "fix-rotate-after-3plus-answer", "fix-rotate-after-3plus-late", "fix-rotate-after-3plus-limit",
        "fix-rotate-after-3plus-unknown"]
    static let fixEndNames: [StaticString] = [
        "fix-retype-end-inside", "fix-retype-end-return", "fix-retype-end-other",
        "fix-rotate-end-inside", "fix-rotate-end-return", "fix-rotate-end-other",
        "fix-pin-end-inside", "fix-pin-end-return", "fix-pin-end-other"]
    static let fixDiffersNames: [StaticString] = [
        "fix-retype-differs-letters", "fix-retype-differs-marks", "fix-retype-differs-case",
        "fix-rotate-differs-letters", "fix-rotate-differs-marks", "fix-rotate-differs-case",
        "fix-pin-differs-letters", "fix-pin-differs-marks", "fix-pin-differs-case"]
    static let fixKeysNames: [StaticString] = [
        "fix-retype-keys-1", "fix-retype-keys-2", "fix-retype-keys-3", "fix-retype-keys-4",
        "fix-retype-keys-5", "fix-retype-keys-6", "fix-retype-keys-7plus", "fix-rotate-keys-1",
        "fix-rotate-keys-2", "fix-rotate-keys-3", "fix-rotate-keys-4", "fix-rotate-keys-5",
        "fix-rotate-keys-6", "fix-rotate-keys-7plus", "fix-pin-keys-1", "fix-pin-keys-2",
        "fix-pin-keys-3", "fix-pin-keys-4", "fix-pin-keys-5", "fix-pin-keys-6",
        "fix-pin-keys-7plus"]
    static let wrongOnTheWayNames: [StaticString] = [
        "no-delete-wrong-beginnings-0", "no-delete-wrong-beginnings-1", "no-delete-wrong-beginnings-2",
        "no-delete-wrong-beginnings-3plus"]

    var holdLearning = false
    var keepLine: () -> Bool = { true }
    private var held: [() -> Void] = []
    private var heldRun: Int?
    private var keptRuns: [Int: Bool] = [:]

    private func learnOut(_ run: Int, _ out: @escaping () -> Void) {
        if let k = keptRuns[run] { if k { out() }; return }
        guard run == runsEnded && isComposing && holdLearning || heldRun == run else { out(); return }
        if heldRun != run { held = [] }
        heldRun = run
        held.append(out)
    }

    private func decideHeld(_ run: Int) -> Bool {
        let k = keepLine()
        keptRuns[run] = k
        if keptRuns.count > 16, let old = keptRuns.keys.min() { keptRuns[old] = nil }
        let h = heldRun == run ? held : []
        held = []
        heldRun = nil
        if k { h.forEach { $0() } }
        return k
    }

    private func forgetHeld(_ run: Int) -> Bool {
        keptRuns[run] = false
        if keptRuns.count > 16, let old = keptRuns.keys.min() { keptRuns[old] = nil }
        if heldRun == run {
            held = []
            heldRun = nil
        }
        return false
    }

    private func learnCount(_ name: StaticString) { learnCount(run: runsEnded, name) }
    private func learnCount(run: Int, _ name: StaticString) { learnOut(run) { [weak self] in self?.onCount?(name) } }

    private func sendLearn(_ line: String, _ corrected: [(Int, String)], ended: Bool, run: Int? = nil) {
        learnOut(run ?? runsEnded) { [weak self] in self?.learnNow(line, corrected, ended: ended) }
    }

    private func learnNow(_ line: String, _ corrected: [(Int, String)], ended: Bool) {
        let sent = decoder.learn(text: Self.plain(line), corrected: corrected, ended: ended) { [weak self] added in
            guard let self else { return }
            guard let added else {
                self.onCount?("learn-refused")
                return
            }
            self.onCount?("learn-answered")
            for _ in 0..<min(max(added, 0), 50) { self.onCount?("learn-word-added") }
        }
        if !sent {
            onCount?("learn-not-sent")
        } else if ended {
            onCount?("learn-line-sent")
        } else {
            onCount?("learn-correction-sent")
        }
    }

    private func nextAlternative(_ target: Range<Int>? = nil, carry: ([String], LatePick)? = nil) -> Outcome {
        let r: Range<Int>
        if let target {
            r = target
        } else {
            guard let last = Composer.words(typed).last, last.lowerBound >= frozen else { return .swallow }
            guard last.lowerBound >= wall else {
                onCount?("alternative-at-space")
                return .swallow
            }
            guard last.lowerBound >= unseenWall else {
                onCount?("next-line-unseen")
                return .swallow
            }
            r = last
        }
        let keys = Array(typed[r])
        let kind = LatePick.Kind.word(r, earlier: target != nil)
        if carry == nil && pressWhileOut(kind) { return .swallow }
        if carry == nil, var c = cycle, c.range == r, c.keys == keys, shownFor(r)?.shown == c.options[c.index] {
            c.index = (c.index + 1) % c.options.count
            cycle = c
            shiftStep = .word(range: r, keys: keys, options: c.options, index: c.index, alone: target != nil)
            return choose(r, c.options[c.index], alone: target != nil)
        }
        guard let current = carry?.1.current ?? shownFor(r)?.shown else { return .swallow }
        if settings.learn && learnShown[wordID(r)] == nil {
            learnShown[wordID(r)] = current
            fixShown[wordID(r)] = FixStart(after: typed.count - r.upperBound, from: readSource(r))
        }
        let saved = chosen
        chosen.removeAll { $0.range.overlaps(r) }
        let plan = makeRequest(from: min(frozen, r.lowerBound))
        guard let f = plan.free.first(where: { $0.keys == r && $0.from == r.lowerBound }) else {
            chosen = saved
            return .swallow
        }
        let found: [String]
        if let carry {
            guard carry.1.request == plan.request else {
                chosen = saved
                onCount?("pick-late-dropped-changed")
                return .swallow
            }
            found = carry.0
            if caseDetail { lastAsked = Asked(request: carry.1.requestID, words: carry.0) }
        } else {
            latePicks += 1
            let id = latePicks
            guard let list = decoder.alternatives(plan.request, start: f.at.lowerBound, end: f.at.upperBound,
                                                  n: settings.alternativesCount, wait: settings.alternativesWait,
                                                  late: { [weak self] in self?.lateList(.words($0), id) }) else {
                chosen = saved
                onCount?("next-late")
                var p = LatePick(id: id, kind: kind, typed: typed, stamps: stamps, request: plan.request, current: current,
                                 at: clock())
                if caseDetail {
                    p.requestID = decoder.lastListRequestID
                    lastAsked = Asked(request: p.requestID)
                }
                waitFor(p)
                return .swallow
            }
            found = list
            if caseDetail { lastAsked = Asked(request: decoder.lastListRequestID, words: list) }
        }
        noteFirst(found, r, current)
        var options: [[Character]] = [current]
        for a in found {
            guard let p = fromDecoder(Array(a), r, r.lowerBound) else { onCount?("alternative-unusable"); continue }
            if !options.contains(p.shown) { options.append(p.shown) }
        }
        guard options.count > 1 else {
            chosen = saved
            onCount?(carry == nil ? "no-alternative" : "pick-late-no-reading")
            return .swallow
        }
        let n = options.count
        let i = ((carry?.1.presses ?? 1) % n + n) % n
        if carry != nil { carriedOut = true }
        cycle = (r, keys, options, i)
        shiftStep = .word(range: r, keys: keys, options: options, index: i, alone: target != nil)
        return choose(r, options[i], alone: target != nil)
    }

    private func nextRun(carry: ([RunNextEntry], LatePick)? = nil) -> Outcome {
        if carry == nil, var c = runCycle, c.keys == typed, c.stamps == stamps, c.frozen == frozen, c.showing == parts {
            c.index = c.index + 1 >= c.entries.count ? -1 : c.index + 1
            return showRun(c)
        }
        runCycle = nil
        if lastWasLate {
            if carry != nil {
                onCount?("pick-late-dropped-changed")
                return .swallow
            }
            onCount?("run-next-while-late")
            return nextAlternative()
        }
        if carry == nil && pressWhileOut(.run) { return .swallow }
        let mine = chosen.filter { !fromFinal.contains(wordID($0.range)) }
        let saved = chosen
        chosen = mine
        let from = reach(runNextStart())
        let plan = makeRequest(from: from)
        chosen = saved
        if mine.count < saved.count { onCount?("run-next-finals-freed") }
        if from < frozen { onCount?("run-next-before-boundary") }
        var shown: [Character] = []
        var pinned: [Range<Int>] = []
        for f in plan.free {
            guard let p = shownFor(f.from..<f.keys.upperBound) else {
                onCount?("run-next-unshowable")
                return carry == nil ? nextAlternative() : .swallow
            }
            let space = typed[f.keys.lowerBound] == " "
            guard space ? p.shown == Array(typed[f.from..<f.keys.upperBound]) : !p.shown.contains(" ") && !p.shown.isEmpty else {
                onCount?("run-next-unshowable")
                return carry == nil ? nextAlternative() : .swallow
            }
            shown += p.shown
            if !space && mine.contains(where: { $0.range == f.keys }) { pinned.append(f.at) }
        }
        let found: [RunNextEntry]
        if let carry {
            guard carry.1.request == plan.request, carry.1.shown == String(shown), carry.1.pinned == pinned else {
                onCount?("pick-late-dropped-changed")
                return .swallow
            }
            found = carry.0
            if caseDetail { lastAsked = Asked(request: carry.1.requestID, runs: carry.0) }
        } else {
            latePicks += 1
            let id = latePicks
            guard !plan.request.typed.isEmpty,
                  let list = decoder.runNext(plan.request, shown: Self.plain(String(shown)), pinned: pinned,
                                             n: settings.alternativesCount, wait: settings.alternativesWait,
                                             late: { [weak self] in self?.lateList(.run($0), id) }) else {
                onCount?("run-next-late")
                if !plan.request.typed.isEmpty {
                    var p = LatePick(id: id, kind: .run, typed: typed, stamps: stamps, request: plan.request,
                                     shown: String(shown), pinned: pinned, at: clock())
                    if caseDetail {
                        p.requestID = decoder.lastListRequestID
                        lastAsked = Asked(request: p.requestID)
                    }
                    waitFor(p)
                }
                return .swallow
            }
            found = list
            if caseDetail { lastAsked = Asked(request: decoder.lastListRequestID, runs: list) }
        }
        var entries: [[Part]] = []
        chosen = mine
        for e in found {
            var ps: [Part] = []
            var usable = true
            for w in e.words {
                guard let f = plan.free.first(where: { $0.at == w.at }), !f.asText, f.from == f.keys.lowerBound,
                      typed[f.keys.lowerBound] != " ", !w.text.isEmpty, !w.text.contains(" "),
                      let now = parts.first(where: { $0.keys == f.keys }),
                      let p = fromDecoder(Array(w.text), f.keys, f.from) else {
                    usable = false
                    break
                }
                if p.shown != now.shown { ps.append(p) }
            }
            guard usable else {
                onCount?("run-next-entry-unusable")
                continue
            }
            if ps.isEmpty || entries.contains(ps) { continue }
            entries.append(ps)
        }
        chosen = saved
        guard !entries.isEmpty else {
            if carry != nil {
                onCount?("pick-late-no-reading")
                return .swallow
            }
            onCount?("run-next-none")
            return nextAlternative()
        }
        var index = 0
        if let carry {
            let n = entries.count + 1
            let k = ((carry.1.presses - 1) % n + n) % n
            index = k == entries.count ? -1 : k
            carriedOut = true
        }
        return showRun(RunCycle(keys: typed, stamps: stamps, frozen: frozen, base: parts, baseChosen: chosen,
                                baseFromFinal: fromFinal, baseFromSequence: fromSequence, baseUnpicked: unpicked, entries: entries, index: index,
                                showing: parts))
    }

    private func stepBack(sequence: Bool, selecting: Bool) -> Outcome {
        var by = 2
        var step = shiftStep
        shiftStep = nil
        if step == nil {
            by = 1
            step = showingStep(sequence: sequence, selecting: selecting)
        }
        switch step {
        case let .word(r, keys, options, index, alone)?:
            guard var c = cycle, c.range == r, c.keys == keys, c.options == options, c.index == index,
                  r.upperBound <= typed.count, Array(typed[r]) == keys, shownFor(r)?.shown == options[index] else {
                onCount?("shift-back-changed")
                return .swallow
            }
            guard r.lowerBound >= wall, alone || r.lowerBound >= frozen else {
                onCount?("shift-back-at-space")
                return .swallow
            }
            let n = options.count
            c.index = ((index - by) % n + n) % n
            cycle = c
            shiftStep = .word(range: r, keys: keys, options: options, index: c.index, alone: alone)
            onCount?(by == 2 ? "shift-back-word" : "shift-back-word-one")
            return choose(r, options[c.index], alone: alone)
        case let .run(index)?:
            guard var c = runCycle, c.keys == typed, c.stamps == stamps, c.frozen == frozen, c.showing == parts,
                  c.index == index else {
                onCount?("shift-back-changed")
                return .swallow
            }
            let n = c.entries.count + 1
            c.index = ((index + 1 - by) % n + n) % n - 1
            onCount?(by == 2 ? "shift-back-run" : "shift-back-run-one")
            return showRun(c)
        case let .late(id)?:
            guard latePick?.id == id else {
                onCount?("shift-back-changed")
                return .swallow
            }
            latePick?.presses -= by
            shiftStep = .late(id: id)
            onCount?("shift-back-while-out")
            return .swallow
        case nil:
            onCount?("shift-back-none")
            return .swallow
        }
    }

    private func showingStep(sequence: Bool, selecting: Bool) -> ShiftStep? {
        if sequence, let c = runCycle, c.keys == typed, c.stamps == stamps, c.frozen == frozen, c.showing == parts {
            return .run(index: c.index)
        }
        guard let c = cycle, c.range.upperBound <= typed.count, Array(typed[c.range]) == c.keys,
              shownFor(c.range)?.shown == c.options[c.index] else { return nil }
        if selecting {
            guard c.range == selected else { return nil }
        } else {
            guard c.range == Composer.words(typed).last else { return nil }
        }
        return .word(range: c.range, keys: c.keys, options: c.options, index: c.index, alone: selecting)
    }

    private func pressWhileOut(_ kind: LatePick.Kind) -> Bool {
        guard let p = latePick else { return false }
        let fresh = clock() - p.at <= Self.latePickKept
        if fresh && p.kind == kind && p.typed == typed && p.stamps == stamps {
            latePick?.presses += 1
            shiftStep = .late(id: p.id)
            onCount?("pick-press-while-out")
            return true
        }
        latePick = nil
        onCount?(fresh ? "pick-late-dropped-replaced" : "pick-late-dropped-old")
        return false
    }

    private func waitFor(_ p: LatePick) {
        if latePick != nil { onCount?("pick-late-dropped-replaced") }
        latePick = p
        shiftStep = .late(id: p.id)
        onCount?("pick-late-out")
    }

    private func lateList(_ list: LateList, _ id: Int) {
        guard let p = latePick, p.id == id else {
            onCount?("pick-late-list-unused")
            return
        }
        latePick = nil
        guard isComposing, p.typed == typed, p.stamps == stamps else {
            onCount?("pick-late-dropped-changed")
            return
        }
        guard clock() - p.at <= Self.latePickKept else {
            onCount?("pick-late-dropped-old")
            return
        }
        guard !holding() else {
            onCount?("pick-late-dropped-held")
            return
        }
        guard let fix = onCorrection, mayCorrect?() ?? true else {
            onCount?("pick-late-dropped-refused")
            return
        }
        var refusedAt: Int?
        postFirst = { [unowned self] d, t in
            if fix(d, t) { return true }
            refusedAt = self.generation
            return false
        }
        carrying = true
        carriedOut = false
        if caseDetail { lastAsked = nil }
        var earlier = false
        let o: Outcome
        switch (p.kind, list) {
        case let (.word(r, e), .words(l)):
            earlier = e
            if e && r.lowerBound < wall {
                onCount?("pick-late-dropped-wall")
                o = .swallow
            } else {
                o = nextAlternative(e ? r : nil, carry: (l, p))
            }
        case let (.run, .run(entries)):
            o = nextRun(carry: (entries, p))
        default:
            o = .swallow
        }
        carrying = false
        postFirst = nil
        let carried = carriedOut
        carriedOut = false
        if let g = refusedAt {
            onCount?("pick-late-refused")
            refused(since: g)
            return
        }
        guard carried else {
            onCount?("pick-late-not-carried")
            return
        }
        onCount?("pick-late-carried")
        if onRecord != nil && isComposing { note(.list, "late-carried", list: listNote("late-carried")) }
        for _ in 0..<max(0, p.presses) { onCount?("pick-late-press-carried") }
        guard case .edit = o else {
            onCount?("pick-late-carried-no-change")
            return
        }
        if earlier, case let .word(r, _) = p.kind {
            if let s = selected, s != r { learnSettle(s) }
            selected = r
            onCount?("select-applied")
        }
        onLatePick?(earlier)
    }

    enum LateDrop { case key, click, hold }

    func dropLatePick(_ why: LateDrop) {
        guard latePick != nil else { return }
        latePick = nil
        switch why {
        case .key: onCount?("pick-late-dropped-key")
        case .click: onCount?("pick-late-dropped-click")
        case .hold: onCount?("pick-late-dropped-hold")
        }
    }

    private func runNextStart() -> Int {
        for r in Composer.words(typed) where screen.count - screenIndex(r.lowerBound) <= selectReach {
            return min(r.lowerBound, frozen)
        }
        return frozen
    }

    private func showRun(_ c: RunCycle) -> Outcome {
        let w = wall, u = unseenWall
        if w > 0 && c.index >= 0 || u > 0 {
            var t = c.base
            for p in c.index >= 0 ? c.entries[c.index] : [] {
                if let i = t.firstIndex(where: { $0.keys == p.keys }) { t[i] = p }
            }
            if c.index >= 0 && crosses(t, w) {
                onCount?("run-next-at-space")
                return .swallow
            }
            if crosses(t, u) {
                onCount?("next-line-unseen")
                return .swallow
            }
        }
        var c = c
        var target = c.base
        chosen = c.baseChosen
        fromFinal = c.baseFromFinal
        unpicked = c.baseUnpicked
        fromSequence = c.baseFromSequence
        if c.index >= 0 {
            for p in c.entries[c.index] {
                fromFinal.remove(wordID(p.keys))
                unpicked.remove(stamps[p.keys.lowerBound])
                fromSequence.insert(wordID(p.keys))
                guard let i = target.firstIndex(where: { $0.keys == p.keys }) else { continue }
                if settings.learn && learnShown[wordID(p.keys)] == nil {
                    learnShown[wordID(p.keys)] = target[i].shown
                    fixShown[wordID(p.keys)] = FixStart(after: typed.count - p.keys.upperBound, from: readSource(p.keys))
                }
                target[i] = p
                chosen.removeAll { $0.range.overlaps(p.keys) }
                chosen.append((p.keys, p.shown, keyForKey(p.keys, p.shown)))
                noteFrom(p.keys, Self.readChosen)
            }
        }
        generation += 1
        cycle = nil
        let (d, s) = apply(target)
        frozen = settle(frozen)
        pickStands = true
        c.showing = parts
        c.frozen = frozen
        runCycle = c
        shiftStep = .run(index: c.index)
        if d == 0 && s.isEmpty { return .swallow }
        return .edit(deleteCount: d, text: s)
    }

    private func choose(_ r: Range<Int>, _ text: [Character], alone: Bool) -> Outcome {
        fromFinal.remove(wordID(r))
        unpicked.remove(stamps[r.lowerBound])
        fromSequence.remove(wordID(r))
        chosen.removeAll { $0.range.overlaps(r) }
        chosen.append((r, text, keyForKey(r, text)))
        noteFrom(r, Self.readChosen)
        return alone ? showEarlier(r, text) : sync()
    }

    private func showEarlier(_ r: Range<Int>, _ text: [Character]) -> Outcome {
        fromFinal.remove(wordID(r))
        unpicked.remove(stamps[r.lowerBound])
        fromSequence.remove(wordID(r))
        var t: [Part] = []
        var placed = false
        for p in parts {
            if p.keys.upperBound <= r.lowerBound || p.keys.lowerBound >= r.upperBound {
                t.append(p)
                continue
            }
            guard r.lowerBound <= p.keys.lowerBound && p.keys.upperBound <= r.upperBound else {
                onCount?("select-unplaced")
                return .swallow
            }
            if !placed {
                t.append(Part(keys: r, shown: text, whole: !keyForKey(r, text)))
                placed = true
            }
        }
        guard placed else {
            onCount?("select-unplaced")
            return .swallow
        }
        let (d, s) = apply(t)
        frozen = settle(frozen)
        pickStands = true
        if d == 0 && s.isEmpty { return .swallow }
        return .edit(deleteCount: d, text: s)
    }

    private func select(_ keys: [Character], fresh: Bool, letters: [Int: Character] = [:], hands: [Hand?] = []) -> Outcome {
        selectMissed = true
        let earlier = Composer.words(typed).dropLast().filter { Array(typed[$0]) == keys && typedBy($0, keys.count, hands) }
        guard let r = earlier.last else {
            onCount?("select-no-match")
            return .swallow
        }
        guard r.lowerBound >= wall else {
            onCount?("select-at-space")
            return .swallow
        }
        guard r.lowerBound >= unseenWall else {
            onCount?("select-line-unseen")
            return .swallow
        }
        if fresh && earlier.count > 1 { onCount?("select-ambiguous") }
        guard screen.count - screenIndex(r.lowerBound) <= selectReach else {
            onCount?("select-out-of-reach")
            return .swallow
        }
        selectMissed = false
        if fresh && cycle?.range == r { cycle = nil }
        let o = fresh && !letters.isEmpty ? pickLetters(r, letters) : nextAlternative(r)
        if case .edit = o {
            if let s = selected, s != r { learnSettle(s) }
            selected = r
            onCount?(fresh ? "select-applied" : "select-next")
        }
        return o
    }

    private func pickLetters(_ r: Range<Int>, _ typedLetters: [Int: Character]) -> Outcome {
        guard let current = shownFor(r)?.shown, current.count == r.count,
              typedLetters.keys.allSatisfy({ $0 >= 0 && $0 < r.count }) else { return .swallow }
        var letters: [Int: Character] = [:]
        for (i, c) in typedLetters {
            let cased = current[i].isUppercase ? c.uppercased() : c.lowercased()
            let l = cased.count == 1 ? Character(cased) : c
            if let a = allowed[r.lowerBound + i], !a.contains(l) {
                onCount?("select-letters-not-allowed")
                continue
            }
            if let h = hand(at: r.lowerBound + i), !Self.stands(l, for: typed[r.lowerBound + i], hand: h) {
                onCount?("select-letters-not-allowed")
                continue
            }
            letters[i] = l
        }
        guard !letters.isEmpty else { return nextAlternative(r) }
        func has(_ w: [Character]) -> Bool {
            w.count == r.count && letters.allSatisfy { w[$0.key].lowercased() == $0.value.lowercased() }
        }
        func put(into w: [Character]) -> [Character] {
            var o = w
            for (i, c) in letters { o[i] = c }
            return o
        }
        if letters.count < r.count && has(current) {
            onCount?("select-letters-shown")
            return .swallow
        }
        if settings.learn && learnShown[wordID(r)] == nil {
            learnShown[wordID(r)] = current
            fixShown[wordID(r)] = FixStart(after: typed.count - r.upperBound, from: readSource(r))
        }
        let saved = chosen
        chosen.removeAll { $0.range.overlaps(r) }
        var target: [Character]?
        if letters.count < r.count {
            let plan = makeRequest(from: min(frozen, r.lowerBound))
            if let f = plan.free.first(where: { $0.keys == r && $0.from == r.lowerBound }),
               let found = decoder.alternatives(plan.request, start: f.at.lowerBound, end: f.at.upperBound,
                                                n: settings.alternativesCount, wait: settings.alternativesWait) {
                if caseDetail { lastAsked = Asked(request: decoder.lastListRequestID, words: found) }
                noteFirst(found, r, current)
                for a in found {
                    if let p = fromDecoder(Array(a), r, r.lowerBound), has(p.shown) {
                        target = p.shown
                        break
                    }
                }
            } else {
                onCount?("select-letters-list-late")
            }
        }
        let t = target ?? put(into: current)
        guard t != current else {
            chosen = saved
            onCount?("select-letters-shown")
            return .swallow
        }
        onCount?(target != nil ? "select-letters-read" : "select-letters-put")
        cycle = nil
        return choose(r, t, alone: true)
    }

    private func noteFirst(_ found: [String], _ r: Range<Int>, _ current: [Character]) {
        guard settings.learn, let a = found.first, let p = fromDecoder(Array(a), r, r.lowerBound), p.shown != current else {
            return
        }
        decoderFirst[wordID(r), default: []].insert(p.shown)
    }

    enum SelectFit { case fits, tooLong, noWord }
    func selectFit(_ keys: [Character], reach: Int, hands: [Hand?] = []) -> SelectFit {
        guard isComposing else { return .noWord }
        var longest = 0
        let w = wall
        for r in Composer.words(typed).dropLast() where r.lowerBound >= w && screen.count - screenIndex(r.lowerBound) <= reach {
            longest = max(longest, r.count)
            if typed[r].starts(with: keys) && typedBy(r, keys.count, hands) { return .fits }
        }
        return longest > 0 && keys.count > longest ? .tooLong : .noWord
    }

    private func typedBy(_ r: Range<Int>, _ n: Int, _ hands: [Hand?]) -> Bool {
        if handStamps.isEmpty && !hands.contains(where: { $0 != nil }) { return true }
        return (0..<min(n, r.count)).allSatisfy { j in hand(at: r.lowerBound + j) == (j < hands.count ? hands[j] : nil) }
    }

    func selectionEnded() {
        guard let r = selected else { return }
        selected = nil
        if isComposing && r.upperBound <= typed.count && Composer.words(typed).contains(r) { learnSettle(r) }
    }

    static func pieces(_ s: [Character]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var i = 0
        while i < s.count {
            let space = s[i] == " "
            var j = i + 1
            while j < s.count && (s[j] == " ") == space { j += 1 }
            out.append(i..<j)
            i = j
        }
        return out
    }

    static func pieces(_ shown: [Character], for typed: [[Character]], hands: [[Hand?]]? = nil) -> [Range<Int>]? {
        let ps = pieces(shown)
        if ps.count == typed.count { return ps }
        guard let c = counts(typed.filter { $0.first != " " }, ps.map { Array(shown[$0]) }.filter { $0.first != " " },
                             hands: hands.map { h in typed.indices.filter { typed[$0].first != " " }.map { h[$0] } })
        else { return nil }
        var out: [Range<Int>] = [], i = 0, n = 0
        while i < ps.count {
            var last = i
            if shown[ps[i].lowerBound] != " " {
                last += 2 * (c[n] - 1)
                n += 1
            }
            out.append(ps[i].lowerBound..<ps[last].upperBound)
            i = last + 1
        }
        return out.count == typed.count ? out : nil
    }

    static func allPieces(_ shown: [Character], for typed: [[Character]], hands: [[Hand?]]? = nil) -> [[Range<Int>]] {
        let ps = pieces(shown)
        if ps.count == typed.count { return [ps] }
        var out: [[Range<Int>]] = []
        for c in allCounts(typed.filter { $0.first != " " }, ps.map { Array(shown[$0]) }.filter { $0.first != " " },
                           hands: hands.map { h in typed.indices.filter { typed[$0].first != " " }.map { h[$0] } }) {
            var rs: [Range<Int>] = [], i = 0, n = 0
            while i < ps.count {
                var last = i
                if shown[ps[i].lowerBound] != " " {
                    guard n < c.count else { break }
                    last += 2 * (c[n] - 1)
                    n += 1
                }
                guard last < ps.count else { break }
                rs.append(ps[i].lowerBound..<ps[last].upperBound)
                i = last + 1
            }
            if i == ps.count && rs.count == typed.count { out.append(rs) }
        }
        return out
    }

    private func isPiece(_ r: Range<Int>) -> Bool {
        guard !r.isEmpty, r.upperBound <= typed.count else { return false }
        let space = typed[r.lowerBound] == " "
        if r.contains(where: { (typed[$0] == " ") != space }) { return false }
        if r.lowerBound > 0 && (typed[r.lowerBound - 1] == " ") == space { return false }
        if r.upperBound < typed.count && (typed[r.upperBound] == " ") == space { return false }
        return true
    }

    private func shownFor(_ r: Range<Int>) -> Part? {
        guard !r.isEmpty else { return nil }
        for p in parts {
            if p.keys == r { return p }
            if !p.whole && p.keys.lowerBound <= r.lowerBound && r.upperBound <= p.keys.upperBound {
                let s = r.lowerBound - p.keys.lowerBound
                return Part(keys: r, shown: Array(p.shown[s..<(s + r.count)]), whole: false)
            }
        }
        return nil
    }

    private func screenIndex(_ p: Int) -> Int {
        var n = 0
        for part in parts {
            if p <= part.keys.lowerBound { return n }
            if p < part.keys.upperBound { return part.whole ? n : n + p - part.keys.lowerBound }
            n += part.shown.count
        }
        return n
    }

    private func settle(_ f: Int) -> Int {
        for p in parts where p.keys.lowerBound < f && f < p.keys.upperBound { return p.whole ? p.keys.lowerBound : f }
        return f
    }

    private func frozenParts(_ f: Int) -> [Part]? {
        var out: [Part] = []
        for p in parts {
            if p.keys.upperBound <= f {
                out.append(p)
            } else {
                if p.keys.lowerBound < f {
                    guard !p.whole else { return nil }
                    out.append(Part(keys: p.keys.lowerBound..<f, shown: Array(p.shown[..<(f - p.keys.lowerBound)]),
                                    whole: false))
                }
                break
            }
        }
        return (out.last?.keys.upperBound ?? 0) == f ? out : nil
    }

    private func keyForKey(_ r: Range<Int>, _ text: [Character]) -> Bool {
        text.count == r.count && r.allSatisfy { hold(text[$0 - r.lowerBound], at: $0) == text[$0 - r.lowerBound] }
    }

    private func hasFixed(_ r: Range<Int>) -> Bool {
        r.contains { allowed[$0] != nil } || chosen.contains { $0.exact && $0.range.overlaps(r) }
    }

    private func slipReading(_ r: Range<Int>, _ text: [Character]) -> Bool {
        let keys = Array(typed[r])
        let hands = handsOf(r)
        guard settings.slips, Self.slipOK(keys: keys, text: text, hands: hands) else { return false }
        guard settings.exactShift else { return !hasFixed(r) }
        var fixed = Dictionary(uniqueKeysWithValues: r.compactMap { i in allowed[i].map { (i - r.lowerBound, $0) } })
        for ch in chosen where ch.exact && ch.range.overlaps(r) {
            if ch.range == r { return false }
            for (i, c) in zip(ch.range, ch.text) where r.contains(i) { fixed[i - r.lowerBound] = String(c) }
        }
        let picked = chosen.contains { $0.exact && $0.range.overlaps(r) }
        let shiftFirst = fixed.count == 1 && !picked && pins[stamps[r.lowerBound]] == nil
            && fixed[0].map { Self.isShiftSet($0, on: keys[0], hand: hands?[0]) } == true
        let sets = Keys.map.hand == .all && (shiftFirst || !picked && capsWord(r))
        if !sets && fixed.count == keys.count && fixed.values.allSatisfy({ $0.count == 1 }) { return false }
        if capsWord(r), !picked, !text.contains(where: \.isLowercase),
           Self.exactCase(keys: keys, text: text.map { Character($0.lowercased()) }, shiftFirst: false, hands: hands) { return true }
        if (fixed.isEmpty || shiftFirst) && Self.exactCase(keys: keys, text: text, shiftFirst: shiftFirst, hands: hands) { return true }
        return Self.shiftKept(keys: keys, shifted: fixed, text: text, marks: true, hands: hands)
    }

    func capsWord(_ r: Range<Int>) -> Bool {
        r.allSatisfy { capsStamps.contains(stamps[$0]) && pins[stamps[$0]] == nil && allowed[$0] == keyMap($0).capsColumns[typed[$0]] }
    }

    static func stands(_ c: Character, for key: Character, hand: Hand?) -> Bool {
        (HandAlone.map(hand).keyOf[c] ?? c) == key
    }

    static func stands(_ text: [Character], for keys: [Character], hands: [Hand?]) -> Bool {
        text.count == keys.count && text.indices.allSatisfy { stands(text[$0], for: keys[$0], hand: hands[$0]) }
    }

    private static func marked<T>(_ hands: [T]?, _ any: (T) -> Bool) -> [T]? {
        guard let hands, hands.contains(where: any) else { return nil }
        return hands
    }

    private func splitReading(_ r: Range<Int>, _ text: [Character]) -> Bool {
        settings.slips && splits && spaceRule() != .fixed && Self.splitAt(text) != nil && keyForKey(r, Self.unsplit(text))
    }

    static func splitAt(_ text: [Character]) -> Int? {
        guard let i = text.firstIndex(of: " "), i > 0, i + 1 < text.count, text.lastIndex(of: " ") == i else { return nil }
        return i
    }

    static func unsplit(_ text: [Character]) -> [Character] {
        splitAt(text).map { Array(text[..<$0] + text[($0 + 1)...]) } ?? text
    }

    static func counts(_ typed: [[Character]], _ shown: [[Character]], hands hands0: [[Hand?]]? = nil) -> [Int]? {
        let d = shown.count - typed.count
        guard d > 0 else { return d == 0 ? typed.map { _ in 1 } : nil }
        guard d <= typed.count else { return nil }
        let hands = marked(hands0) { $0.contains { $0 != nil } }
        let keys = hands == nil ? shown.map { $0.map { Keys.map.keyOf[$0] ?? $0 } } : []
        func one(_ i: Int, _ j: Int) -> Bool {
            if let hands { return stands(shown[i], for: typed[j], hands: hands[j]) }
            return keys[i] == typed[j]
        }
        func two(_ i: Int, _ j: Int) -> Bool {
            if let hands { return stands(shown[i] + shown[i + 1], for: typed[j], hands: hands[j]) }
            return keys[i] + keys[i + 1] == typed[j]
        }
        var best: [Int: (miss: Int, counts: [Int])] = [0: (0, [])]
        for j in typed.indices {
            var new: [Int: (miss: Int, counts: [Int])] = [:]
            func put(_ e: Int, _ miss: Int, _ c: [Int]) {
                if let o = new[e], (o.miss, 0) < (miss, 0) || o.miss == miss && !c.lexicographicallyPrecedes(o.counts) { return }
                new[e] = (miss, c)
            }
            for (e, b) in best {
                let i = j + e
                if i < shown.count { put(e, b.miss + (one(i, j) ? 0 : 1), b.counts + [1]) }
                if e < d, i + 1 < shown.count, two(i, j) { put(e + 1, b.miss, b.counts + [2]) }
            }
            best = new
        }
        return best[d]?.counts
    }

    static func allCounts(_ typed: [[Character]], _ shown: [[Character]], cap: Int = 8, hands hands0: [[Hand?]]? = nil) -> [[Int]] {
        let d = shown.count - typed.count
        guard d > 0 else { return d == 0 ? [typed.map { _ in 1 }] : [] }
        guard d <= typed.count else { return [] }
        let hands = marked(hands0) { $0.contains { $0 != nil } }
        let keys = hands == nil ? shown.map { $0.map { Keys.map.keyOf[$0] ?? $0 } } : []
        func one(_ i: Int, _ j: Int) -> Bool {
            if let hands { return stands(shown[i], for: typed[j], hands: hands[j]) }
            return keys[i] == typed[j]
        }
        func two(_ i: Int, _ j: Int) -> Bool {
            if let hands { return stands(shown[i] + shown[i + 1], for: typed[j], hands: hands[j]) }
            return keys[i] + keys[i + 1] == typed[j]
        }
        var found: [(miss: Int, counts: [Int])] = []
        var c: [Int] = []
        func go(_ j: Int, _ e: Int, _ miss: Int) {
            guard found.count < 256 else { return }
            if j == typed.count {
                if e == d { found.append((miss, c)) }
                return
            }
            let i = j + e
            if i < shown.count {
                c.append(1)
                go(j + 1, e, miss + (one(i, j) ? 0 : 1))
                c.removeLast()
            }
            if e < d, i + 1 < shown.count, two(i, j) {
                c.append(2)
                go(j + 1, e + 1, miss)
                c.removeLast()
            }
        }
        go(0, 0, 0)
        found.sort { $0.miss != $1.miss ? $0.miss < $1.miss : $0.counts.lexicographicallyPrecedes($1.counts) }
        var out: [[Int]] = []
        if let first = counts(typed, shown, hands: hands) { out.append(first) }
        for f in found where out.count < cap && !out.contains(f.counts) { out.append(f.counts) }
        return out
    }

    static func isShifted(_ c: Character) -> Bool {
        Keys.shifted[c] != nil || (c.isLetter && c.isUppercase)
    }

    static func unshifted(_ c: Character) -> Character {
        if let u = Keys.shifted[c] { return u }
        let low = c.lowercased()
        return low.count == 1 ? Character(low) : c
    }

    static func isShiftSet(_ a: String) -> Bool { a.count > 1 && a.allSatisfy(isShifted) }

    static func isShiftSet(_ a: String, on key: Character, hand: Hand?) -> Bool {
        let map = HandAlone.map(hand)
        return isShiftSet(a) || (!map.marksUnshifted.isEmpty || map.hand == .all) && a == map.shiftedColumns[key]
    }

    static func marksUnshifted(_ hands: [Hand?]?) -> Set<Character> {
        guard let hands = marked(hands, { $0 != nil }) else { return Keys.map.marksUnshifted }
        return hands.reduce(into: []) { $0.formUnion(HandAlone.map($1).marksUnshifted) }
    }

    static func isMark(_ a: String) -> Bool {
        guard a.count == 1, let c = a.first else { return false }
        return !isShifted(c) && !c.isLetter && !c.isNumber
    }

    static func exactCase(keys: [Character], text: [Character], shiftFirst: Bool, hands: [Hand?]? = nil) -> Bool {
        let free = marksUnshifted(hands)
        var rest = text[...]
        if shiftFirst {
            guard let f = text.first, isShifted(f), !free.contains(f) else { return false }
            rest = text.dropFirst()
        }
        return rest.allSatisfy { !isShifted($0) || free.contains($0) || keys.contains($0) }
    }

    static func shiftKept(keys: [Character], shifted held0: [Int: String], text: [Character], marks: Bool = false,
                          hands hands0: [Hand?]? = nil) -> Bool {
        guard !held0.isEmpty, held0.values.allSatisfy({ !$0.isEmpty && ($0.allSatisfy(isShifted) || marks && isMark($0)) })
        else { return false }
        var shifted = held0
        let free = marksUnshifted(hands0)
        let lone = marks && held0.count > 1 && held0[0].map { isShiftSet($0, on: keys[0], hand: hands0?[0]) } == true
            && held0.allSatisfy { $0.key == 0 || isMark($0.value) } && text.first.map { isShifted($0) && !free.contains($0) } == true
        if lone { shifted[0] = nil }
        let n = keys.count, m = text.count, no = 3
        let plain = text.enumerated().map {
            !isShifted($0.element) || free.contains($0.element) || keys.contains($0.element) || lone && $0.offset == 0
        }
        let hands = marked(hands0) { $0 != nil }
        let own = hands == nil ? text.map { Keys.map.keyOf[$0] ?? $0 } : []
        func same(_ j: Int, _ i: Int) -> Bool {
            if let hands { return stands(text[j], for: keys[i], hand: hands[i]) }
            return own[j] == keys[i]
        }
        var d = [[Int]](repeating: [Int](repeating: no, count: m + 1), count: n + 1)
        for i in 0...n {
            for j in 0...m {
                var v = i == 0 && j == 0 ? 0 : no
                let held = i > 0 ? shifted[i - 1] : nil
                if i > 0, j > 0 {
                    if let held {
                        if held.contains(text[j - 1]) { v = d[i - 1][j - 1] }
                    } else if plain[j - 1] {
                        v = d[i - 1][j - 1] + (same(j - 1, i - 1) ? 0 : 1)
                    }
                }
                if j > 0, plain[j - 1] { v = min(v, d[i][j - 1] + 1) }
                if i > 0, held == nil {
                    v = min(v, d[i - 1][j] + 1)
                    if i > 1, j > 1, shifted[i - 2] == nil, plain[j - 1], plain[j - 2],
                       same(j - 1, i - 2), same(j - 2, i - 1) { v = min(v, d[i - 2][j - 2] + 1) }
                }
                d[i][j] = min(v, no)
            }
        }
        return d[n][m] < no
    }

    static func slipOK(keys: [Character], text: [Character], hands hands0: [Hand?]? = nil) -> Bool {
        guard !text.isEmpty, keys.count <= 40, abs(text.count - keys.count) <= 2,
              !text.contains(where: { $0 == " " || $0 == "\n" || $0 == "\t" }),
              text.allSatisfy({ Keys.typeable.contains($0) || keys.contains($0) }) else { return false }
        guard let hands = marked(hands0, { $0 != nil }) else {
            return distance(text.map { Keys.map.keyOf[$0] ?? $0 }, keys) <= 2
        }
        return distance(text.count, keys.count) { stands(text[$0], for: keys[$1], hand: hands[$1]) } <= 2
    }

    static func distance(_ n: Int, _ m: Int, same: (Int, Int) -> Bool) -> Int {
        if n == 0 { return m }
        if m == 0 { return n }
        var d = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { d[i][0] = i }
        for j in 0...m { d[0][j] = j }
        for i in 1...n {
            for j in 1...m {
                var v = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (same(i - 1, j - 1) ? 0 : 1))
                if i > 1 && j > 1 && same(i - 1, j - 2) && same(i - 2, j - 1) { v = min(v, d[i - 2][j - 2] + 1) }
                d[i][j] = v
            }
        }
        return d[n][m]
    }

    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        let n = a.count, m = b.count
        if n == 0 { return m }
        if m == 0 { return n }
        var d = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { d[i][0] = i }
        for j in 0...m { d[0][j] = j }
        for i in 1...n {
            for j in 1...m {
                var v = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] { v = min(v, d[i - 2][j - 2] + 1) }
                d[i][j] = v
            }
        }
        return d[n][m]
    }

    struct Plan {
        struct Free {
            var keys: Range<Int>; var from: Int; var at: Range<Int>
            var asText = false
            var held: [Character]?
        }
        var request: DecodeRequest
        var frozen: Int
        var pieces: [Range<Int>]
        var free: [Free]
        var stamps: [Int]
        var keyTime: TimeInterval?
    }

    func makeRequest(lineEnds: Bool = false, from: Int? = nil) -> Plan {
        let pieces = Self.pieces(typed)
        let f = from ?? frozen
        let fs = screenIndex(f)
        var cs = max(0, fs - max(1, settings.contextChars))
        if cs > 0 { cs = contextStart(cs, fs) }
        var keys: [Character] = []
        var fixed: [Int: String] = [:]
        var free: [Plan.Free] = []
        var caps: [Int] = []
        var hands: [Int: Hand] = [:]
        for r in pieces where r.upperBound > f {
            let a = max(r.lowerBound, f)
            let start = keys.count
            if a == r.lowerBound, let ch = chosen.first(where: { $0.range == r && !$0.exact }) {
                let hand = commonHand(r), map = HandAlone.map(hand)
                for c in Self.unsplit(ch.text).map(Self.plain) {
                    fixed[keys.count] = String(c)
                    if let hand { hands[keys.count] = hand }
                    keys.append(map.keyOf[c] ?? c)
                }
                free.append(.init(keys: r, from: a, at: start..<keys.count, asText: true, held: ch.text))
                continue
            }
            for i in a..<r.upperBound {
                if !capsStamps.isEmpty && capsStamps.contains(stamps[i]) { caps.append(keys.count) }
                if let ch = chosen.first(where: { $0.exact && $0.range.contains(i) }) {
                    fixed[keys.count] = String(Self.plain(ch.text[i - ch.range.lowerBound]))
                } else if let al = allowed[i] {
                    fixed[keys.count] = Self.plain(keyMap(i).sent(al, for: typed[i]))
                }
                if !handStamps.isEmpty, let h = handStamps[stamps[i]] { hands[keys.count] = h }
                keys.append(typed[i])
            }
            free.append(.init(keys: r, from: a, at: start..<keys.count, held: chosen.first { $0.range == r }?.text))
        }
        if lineEnds && !keys.isEmpty {
            fixed[keys.count] = "\n"
            if let keyHand { hands[keys.count] = keyHand }
            keys.append("\n")
        }
        let own = fieldText()
        let before = cs == 0 ? own?.before ?? [] : []
        let req = DecodeRequest(context: before + screen[cs..<fs].map(Self.plain), typed: keys, fixed: fixed, slips: settings.slips,
                                split: asksSplit, run: runsEnded, recent: recent, exactShift: settings.exactShift, capsLock: caps,
                                runOffset: f, fieldBefore: before.count, after: own?.after ?? [], hands: hands,
                                pauseLine: settings.pauseLine && decoder.givesPauseFinals && !lineEnds, pauseShown: lineShown)
        return Plan(request: req, frozen: f, pieces: pieces, free: free, stamps: stamps, keyTime: keyTime)
    }

    func requestAhead(field: (before: [Character], after: [Character])) -> DecodeRequest? {
        guard !isComposing else { return nil }
        return DecodeRequest(context: field.before, typed: [], fixed: [:], slips: settings.slips, run: runsEnded,
                             recent: recent, exactShift: settings.exactShift, capsLock: [], runOffset: 0,
                             fieldBefore: field.before.count, after: field.after)
    }

    func requestAhead() -> DecodeRequest? {
        guard !isComposing else { return nil }
        return DecodeRequest(context: [], typed: [], fixed: [:], slips: settings.slips, run: runsEnded, recent: recent,
                             exactShift: settings.exactShift, capsLock: [], runOffset: 0)
    }

    private func contextStart(_ from: Int, _ end: Int) -> Int {
        let wordStart = { (j: Int) in j == 0 || (self.screen[j] != " " && self.screen[j - 1] == " ") }
        var j = from
        while j < end {
            if j > 0 && wordStart(j) {
                var k = j - 1
                while k > 0 && screen[k] == " " { k -= 1 }
                if ".?!".contains(screen[k]) { return j }
            }
            j += 1
        }
        j = from
        while j < end && !wordStart(j) { j += 1 }
        if j < end { return j }
        j = min(from, end)
        while j > 0 && !wordStart(j) { j -= 1 }
        return j
    }

    static func splits(_ text: String, like plan: Plan) -> [[[Character]]] {
        let t = Array(text)
        var out: [[[Character]]] = []
        let marks = plan.request.hands
        for ps in allPieces(t, for: plan.free.map { Array(plan.request.typed[$0.at]) },
                            hands: marks.isEmpty ? nil : plan.free.map { $0.at.map { marks[$0] } }) {
            var words: [[Character]] = []
            for (p, f) in zip(ps, plan.free) {
                let o = Array(t[p])
                let wantSpace = plan.request.typed[f.at.lowerBound] == " "
                guard (o[0] == " ") == wantSpace, !wantSpace || o.count == f.at.count else { break }
                words.append(o)
            }
            if words.count == plan.free.count { out.append(words) }
        }
        return out
    }

    private func screenFor(_ text: String, _ plan: Plan) -> [Part]? {
        for (n, words) in Self.splits(text, like: plan).enumerated() {
            guard let target = build(plan, words) else { continue }
            if n > 0 { onCount?("decoding-lined-up-again") }
            return target
        }
        return nil
    }

    private func hold(_ c: Character, at i: Int) -> Character {
        for ch in chosen where ch.exact && ch.range.contains(i) { return ch.text[i - ch.range.lowerBound] }
        if let a = allowed[i] {
            let p = Composer.pick(c, from: a)
            guard a.count > 1, p == a.first, !p.isLetter, !p.isNumber, !a.contains(c), !a.contains(Keys.shift(c)),
                  let l = a.first(where: { $0.isLetter }) else { return p }
            return l
        }
        let map = keyMap(i)
        if settings.exactShift, let set = map.unshifted[typed[i]] {
            if set.contains(c) { return c }
            let u = Self.unshifted(c)
            return set.contains(u) ? u : unheld(i)
        }
        if let set = map.candidates[typed[i]] { return set.contains(c) ? c : unheld(i) }
        return unheld(i)
    }

    private func unheld(_ i: Int) -> Character {
        let map = keyMap(i)
        let o = map.own[typed[i]] ?? Keys.own(typed[i])
        guard !o.isLetter, !o.isNumber else { return o }
        return map.columns[typed[i]]?.first(where: { $0.isLetter }) ?? o
    }

    private func own(_ i: Int) -> Character { hold(allowed[i]?.first ?? keyMap(i).own[typed[i]] ?? Keys.own(typed[i]), at: i) }

    private func echo(_ i: Int) -> Character {
        let c = own(i)
        guard !c.isLetter, !c.isNumber, !chosen.contains(where: { $0.exact && $0.range.contains(i) }) else { return c }
        if let a = allowed[i], a.count < 2 { return c }
        return (allowed[i] ?? keyMap(i).columns[typed[i]])?.first(where: { $0.isLetter }) ?? c
    }

    private func fromDecoder(_ o: [Character], _ r: Range<Int>, _ a: Int) -> Part? {
        let free = a..<r.upperBound
        if keyForKey(free, o) { return Part(keys: free, shown: o, whole: false) }
        if a == r.lowerBound && (slipReading(r, o) || splitReading(r, o)) {
            return Part(keys: free, shown: o, whole: true)
        }
        guard o.count == free.count else { return nil }
        return Part(keys: free, shown: free.map { hold(o[$0 - a], at: $0) }, whole: false)
    }

    private func lateShown(_ r: Range<Int>) -> Part {
        if let p = shownFor(r) { return p }
        if let q = parts.first(where: { $0.keys.lowerBound == r.lowerBound }), q.keys.upperBound < r.upperBound {
            let added = q.keys.upperBound..<r.upperBound, shown = q.shown + added.map { echo($0) }
            if !q.whole || (!hasFixed(added) && r.count <= 40) || slipReading(r, shown) {
                return Part(keys: r, shown: shown, whole: q.whole)
            }
        }
        return Part(keys: r, shown: r.map { echo($0) }, whole: false)
    }

    private func build(_ plan: Plan, _ out: [[Character]]?) -> [Part]? {
        guard var result = frozenParts(plan.frozen) else { return nil }
        for (j, f) in plan.free.enumerated() {
            let r = f.keys, a = f.from
            let o = out?[j]
            if typed[r.lowerBound] == " " {
                result.append(Part(keys: a..<r.upperBound, shown: Array(typed[a..<r.upperBound]), whole: false))
                continue
            }
            if a == r.lowerBound, let ch = chosen.first(where: { $0.range == r }) {
                if let o, let held = f.held, Self.unsplit(o) != Self.unsplit(held).map(Self.plain) { return nil }
                result.append(Part(keys: r, shown: ch.text, whole: !ch.exact))
                continue
            }
            if let o {
                guard let p = fromDecoder(o, r, a) else { return nil }
                result.append(p)
            } else {
                result.append(lateShown(a..<r.upperBound))
            }
        }
        return result
    }

    private func diff(_ target: [Part]) -> (Int, String) {
        let t = target.flatMap(\.shown)
        var p = 0
        let n = min(screen.count, t.count)
        while p < n && screen[p] == t[p] { p += 1 }
        return (screen.count - p, String(t[p...]))
    }

    private func apply(_ target: [Part]) -> (Int, String) {
        let change = diff(target)
        if let post = postFirst {
            postFirst = nil
            if !(change.0 == 0 && change.1.isEmpty) && !post(change.0, change.1) { return (0, "") }
        }
        if change.0 > 0, let l = parts.lastIndex(where: { $0.shown.contains(" ") }),
           change.0 > screen.count - parts[...l].reduce(0, { $0 + $1.shown.count }) {
            crossed += 1
            tailHeld = nil
        }
        if change.0 > 0 && screen.count - change.0 <= (screen.firstIndex(of: " ") ?? screen.count) { firstWordChanges += 1 }
        parts = target
        screen = target.flatMap(\.shown)
        noteOnTheWay()
        return change
    }

    private func noteOnTheWay() {
        guard settings.learn, let s = stamps.last, let c = typed.last, c != " ", let p = parts.last,
              p.keys.upperBound == typed.count else { return }
        var a = typed.count - 1
        while a > 0 && typed[a - 1] != " " { a -= 1 }
        guard p.keys.lowerBound == a || (p.keys.lowerBound < a && !p.whole && a - p.keys.lowerBound <= p.shown.count)
        else { return }
        let shown = Array(p.shown[(a - p.keys.lowerBound)...])
        if onTheWay[s]?.last != shown { onTheWay[s, default: []].append(shown) }
    }

    private func sync(wait: TimeInterval? = nil, lateFix: Bool = true, lineEnds: Bool = false) -> Outcome {
        pickStands = false
        generation += 1
        let gen = generation
        let plan = makeRequest(lineEnds: lineEnds, from: reach())
        lineShown = false
        var target: [Part]?
        var read = false
        if plan.request.typed.isEmpty {
            target = build(plan, [])
            lastWasLate = false
        } else if lateFix && holding() {
            onCount?("decoding-held")
            target = build(plan, nil)
            lastWasLate = true
            keyHow = "held"
        } else {
            let late: ((String) -> Void)? = lateFix ? { [weak self] text in self?.arrived(text, gen, plan) } : nil
            let final = lateFix ? finalTaker(plan) : nil
            if final != nil && decoder.givesFinals { startWaiting(plan) }
            let long = wait == nil && !carrying && longMissed < Self.longMisses ? longWait : nil
            let answer = decoder.decode(plan.request, wait: wait ?? (carrying ? TimeInterval(0) : nil) ?? long ?? settings.decodeWait,
                                        late: late, final: final)
            if answer != nil {
                longMissed = 0
            } else if long != nil {
                longMissed += 1
                onCount?("long-wait-ran-out")
            }
            newestAsked = late != nil && answer == nil ? gen : 0
            if let answer {
                let text: String? = plan.request.typed.last != "\n" ? answer
                    : answer.last == "\n" ? String(answer.dropLast()) : nil
                target = text.flatMap { screenFor($0, plan) }
                if target == nil { onCount?("decoding-unusable") }
            }
            if let t = target, crosses(t, unseenWall) {
                onCount?("decoding-waits-for-line")
                target = build(plan, nil)
                lastWasLate = true
                heldByWall = true
            } else if target != nil {
                lastWasLate = false
                beforeFirstAnswer = false
                read = true
                keyHow = "answer"
            } else {
                onCount?(carrying ? "pick-late-read-after" : "decoding-late")
                target = build(plan, nil)
                lastWasLate = true
                keyHow = "typed"
            }
        }
        guard let t = target else {
            onCount?("screen-model-lost")
            endRun()
            return .pass
        }
        let (d, text) = apply(t)
        if read { noteRead(plan, late: false) }
        if d == 0 && text.isEmpty { return .swallow }
        return .edit(deleteCount: d, text: text)
    }

    private func arrived(_ text: String, _ gen: Int, _ plan: Plan) {
        let newest = gen == newestAsked
        if newest { newestAsked = 0 }
        guard let fix = onCorrection, isComposing else { return }
        let ours = plan.request.run == runsEnded
        guard gen == generation else {
            if ours { note(.late, "dropped", answered: true) }
            if newest { lateDropped(since: gen) }
            return
        }
        if holding() {
            onCount?("late-held")
            lastWasLate = true
            if ours { note(.late, "held", answered: true) }
            return
        }
        guard let target = screenFor(text, plan) else {
            onCount?("decoding-unusable")
            if ours { note(.late, "unusable", answered: true) }
            return
        }
        let rule = spaceRule()
        if rule != .open && crosses(target, wall(rule)) {
            lastWasLate = true
            if rule == .wait {
                onCount?("late-held-at-space")
                return
            }
            onCount?("late-dropped-at-space")
            catchUp()
            return
        }
        if crosses(target, unseenWall) {
            onCount?("late-waits-for-line")
            lastWasLate = true
            heldByWall = true
            return
        }
        generation += 1
        lastWasLate = false
        beforeFirstAnswer = false
        let (d, t) = diff(target)
        if d == 0 && t.isEmpty {
            _ = apply(target)
            noteRead(plan, late: true)
            if ours { note(.late, "same", answered: true) }
            return
        }
        let g = generation
        guard fix(d, t) else {
            refused(since: g)
            return
        }
        _ = apply(target)
        noteRead(plan, late: true)
        onCount?("late-correction")
        if ours { note(.late, "taken", answered: true) }
    }

    private func lateDropped(since gen: Int) {
        guard lastWasLate else { return }
        if deletedAt > gen {
            onCount?("late-dropped-after-delete")
        } else if holding() {
            onCount?("late-dropped-held")
        } else {
            onCount?("late-dropped-re-asked")
            catchUp()
        }
    }

    private func wordID(_ r: Range<Int>) -> WordID { WordID(first: stamps[r.lowerBound], last: stamps[r.upperBound - 1]) }

    private func stillThere(_ w: Waiting) -> Bool {
        w.range.upperBound <= typed.count && wordID(w.range) == w.id && isPiece(w.range)
    }

    private func firstWaiting() -> Int? {
        guard !waiting.isEmpty else { return nil }
        let now = clock()
        var keep: [Waiting] = []
        for w in waiting where stillThere(w) {
            if now - w.since >= settings.finalDeadline { waitOver.insert(w.id) } else { keep.append(w) }
        }
        waiting = keep
        return keep.filter { w in w.range.lowerBound >= frozen && !chosen.contains { $0.range.overlaps(w.range) } }
            .map(\.range.lowerBound).min()
    }

    private func finalTaker(_ plan: Plan) -> (([FinalWord]) -> Void)? {
        guard decoder.givesPauseFinals || (decoder.givesFinals && spaceRule() != .fixed) else { return nil }
        return { [weak self] words in self?.finalsArrived(words, plan) }
    }

    private func startWaiting(_ plan: Plan) {
        guard let last = plan.free.last(where: { typed[$0.keys.lowerBound] != " " && $0.keys.upperBound < typed.count })
        else { return }
        let now = clock()
        for f in plan.free where !f.asText && f.from == f.keys.lowerBound && f.keys.upperBound <= last.keys.lowerBound {
            let r = f.keys
            guard typed[r.lowerBound] != " ", !chosen.contains(where: { $0.range.overlaps(r) }) else { continue }
            let id = wordID(r)
            if waitOver.contains(id) || waiting.contains(where: { $0.id == id }) { continue }
            waiting.append(Waiting(range: r, id: id, since: now))
        }
    }

    private func refused(since g: Int) {
        if generation != g && isComposing {
            onCount?("late-correction-after-resync")
            lastWasLate = true
            return
        }
        onCount?("late-correction-dropped")
        endRun()
    }

    private func pausedWord(_ words: [FinalWord], _ plan: Plan, looked: Bool) {
        guard spaceRule() != .fixed else {
            onCount?("pause-word-box")
            pauseUnused()
            return
        }
        guard let fix = onCorrection, !lastWasLate, words.count == 1, let w = words.first, w.start < w.end,
              let f = plan.free.first(where: { $0.at == w.start..<w.end }), !f.asText, f.from == f.keys.lowerBound,
              f.keys.upperBound == typed.count, plan.request.typed[f.at.lowerBound] != " " else {
            onCount?("pause-word-unmatched")
            pauseUnused()
            return
        }
        let r = f.keys, o = Array(w.text)
        guard isPiece(r), r.lowerBound >= frozen, !chosen.contains(where: { $0.range.overlaps(r) }),
              let j = parts.firstIndex(where: { $0.keys == r }) else {
            onCount?("pause-word-out-of-date")
            pauseUnused()
            return
        }
        let whole = !keyForKey(r, o)
        guard !whole || slipReading(r, o) else {
            onCount?("pause-word-unusable")
            pauseUnused()
            return
        }
        guard parts[j].shown != o else {
            pauseCame = "same"
            note(.pause, "same")
            return
        }
        if !looked && looksForPause() {
            onCount?("pause-word-looked-for")
            heldPause = (words, plan)
            note(.pause, "looking")
            return
        }
        var target = parts
        target[j] = Part(keys: r, shown: o, whole: whole)
        let (d, t) = diff(target)
        let g = generation
        guard fix(d, t) else {
            refused(since: g)
            return
        }
        onCount?("pause-word-shown")
        _ = apply(target)
        noteFrom(r, Self.readPause)
        generation += 1
        pauseShown = true
        note(.pause, "shown")
    }

    private func pausedLine(_ words: [FinalWord], _ plan: Plan, looked: Bool) {
        guard settings.pauseLine, spaceRule() == .open, let fix = onCorrection, !lastWasLate, !words.isEmpty else {
            onCount?("pause-line-unused")
            return
        }
        var target = parts, changed: [Range<Int>] = []
        for w in words {
            guard w.start < w.end, let f = plan.free.first(where: { $0.at == w.start..<w.end }), !f.asText,
                  f.from == f.keys.lowerBound, plan.request.typed[f.at.lowerBound] != " ", f.keys.upperBound <= typed.count,
                  isPiece(f.keys), f.keys.lowerBound >= frozen, !chosen.contains(where: { $0.range.overlaps(f.keys) }),
                  let j = target.firstIndex(where: { $0.keys == f.keys }) else {
                onCount?("pause-line-unmatched")
                return
            }
            let o = Array(w.text), whole = !keyForKey(f.keys, o)
            guard !whole || slipReading(f.keys, o) || splitReading(f.keys, o) else {
                onCount?("pause-line-unusable")
                return
            }
            if target[j].shown != o { changed.append(f.keys) }
            target[j] = Part(keys: f.keys, shown: o, whole: whole)
        }
        guard !changed.isEmpty, !crosses(target, unseenWall) else {
            note(.pause, "same")
            return
        }
        if !looked && looksForPause() {
            onCount?("pause-word-looked-for")
            heldPause = (words, plan)
            note(.pause, "looking")
            return
        }
        let (d, t) = diff(target)
        let g = generation
        guard fix(d, t) else {
            refused(since: g)
            return
        }
        onCount?("pause-line-shown")
        _ = apply(target)
        for r in changed { noteFrom(r, Self.readPause) }
        generation += 1
        pauseShown = true
        lineShown = changed.contains { $0.upperBound < typed.count }
        note(.pause, "shown")
    }

    private func pauseUnused() {
        pauseCame = "unused"
        note(.pause, "unused")
    }

    private func finalsArrived(_ words: [FinalWord], _ plan: Plan, looked: Bool = false, due: Bool = false) {
        guard let fix = onCorrection, plan.request.run == runsEnded, isComposing else {
            if plan.request.run < runsEnded && words.contains(where: { $0.pause }) { onCount?("final-pause-after-end") }
            return
        }
        if words.contains(where: { $0.pause }) && stamps != plan.stamps {
            onCount?("final-pause-dropped")
            return
        }
        if !due && !looked, pauseHolds, decoder.givesPauseFinals, words.contains(where: { $0.pause }), let pressed = plan.keyTime {
            let left = pressed + settings.pauseHold - clock()
            if left > 0 {
                onCount?("pause-word-early")
                earlyPauses += 1
                let id = earlyPauses
                earlyPause = (words, plan, id)
                after(left) { [weak self] in
                    guard let self, let e = self.earlyPause, e.id == id else { return }
                    self.earlyPause = nil
                    self.finalsArrived(e.words, e.plan, due: true)
                }
                return
            }
        }
        if holding() {
            onCount?("finals-held")
            heldFinals.append((words, plan))
            return
        }
        let uw = unseenWall
        if uw > 0 && words.contains(where: { w in
            plan.free.first(where: { $0.at == w.start..<w.end }).map { $0.keys.lowerBound < uw } ?? false
        }) {
            onCount?("finals-wait-for-line")
            heldAtWall.append((words, plan))
            return
        }
        if decoder.givesPauseFinals && words.contains(where: { $0.pause }) {
            if words.contains(where: { $0.line }) { pausedLine(words, plan, looked: looked) } else { pausedWord(words, plan, looked: looked) }
            return
        }
        let rule = spaceRule()
        let wl = wall(rule)
        if rule == .wait && wl > 0 && words.contains(where: { w in
            plan.free.first(where: { $0.at == w.start..<w.end }).map { $0.keys.lowerBound < wl } ?? false
        }) {
            onCount?("finals-held-at-space")
            heldAtWall.append((words, plan))
            return
        }
        var target = parts
        var took: [(range: Range<Int>, text: [Character], exact: Bool)] = []
        var changed = false
        let keysThere = plan.stamps.count <= stamps.count && stamps[..<plan.stamps.count].elementsEqual(plan.stamps)
        for w in words {
            guard w.start < w.end, let f = plan.free.first(where: { $0.at == w.start..<w.end }), !f.asText,
                  f.from == f.keys.lowerBound, plan.request.typed[f.at.lowerBound] != " " else {
                onCount?("final-unmatched")
                continue
            }
            let r = f.keys
            let then = WordID(first: plan.stamps[r.lowerBound], last: plan.stamps[r.upperBound - 1])
            waiting.removeAll { $0.id == then }
            waitOver.insert(then)
            if rule == .fixed && r.lowerBound < wl {
                onCount?("final-at-space")
                continue
            }
            let lastAtPause = w.pause && r.upperBound == typed.count
            guard keysThere, r.upperBound < typed.count || lastAtPause, wordID(r) == then, isPiece(r), r.lowerBound >= frozen,
                  !chosen.contains(where: { $0.range.overlaps(r) }), !took.contains(where: { $0.range == r }),
                  let j = target.firstIndex(where: { $0.keys == r }) else {
                onCount?("final-out-of-date")
                continue
            }
            let o = Array(w.text)
            let p: Part
            if keyForKey(r, o) {
                p = Part(keys: r, shown: o, whole: false)
            } else if slipReading(r, o) {
                p = Part(keys: r, shown: o, whole: true)
            } else {
                onCount?("final-unusable")
                continue
            }
            if target[j].shown != o {
                changed = true
                onCount?("final-changed-word")
            } else {
                onCount?("final-same-word")
            }
            target[j] = p
            took.append((r, o, !p.whole))
        }
        guard !took.isEmpty else { return }
        if changed {
            let (d, t) = diff(target)
            let g = generation
            guard fix(d, t) else {
                refused(since: g)
                return
            }
        }
        chosen.append(contentsOf: took)
        for t in took {
            fromFinal.insert(wordID(t.range))
            unpicked.insert(stamps[t.range.lowerBound])
        }
        if let last = took.first(where: { $0.range.upperBound == typed.count }) { pausedLast = last.range }
        _ = apply(target)
        for t in took { noteFrom(t.range, Self.readFinal) }
        generation += 1
        catchUp()
    }
}
