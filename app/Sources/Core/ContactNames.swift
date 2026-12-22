// When macOS's question about the contacts comes (never while a line is being typed, and not again once it was answered),
// when the names are read, and the list handed to the decoder. In memory only; the log gets counts.
import Foundation

protocol NameBook: AnyObject {
    var access: ContactNames.Access { get }
    func ask(_ answered: @escaping (Bool) -> Void)
    func read() -> [ContactNames.Entry]?
    func watch(_ changed: @escaping () -> Void)
}

final class ContactNames {
    enum Access: Equatable { case notAsked, notAllowed, restricted, allowed }

    struct Entry: Equatable {
        var given = "", family = "", nickname = ""
    }

    enum State: String {
        case off, notAsked = "not asked", notAllowed = "not allowed", empty = "none", read
    }

    static let nameLimit = 80, listLimit = 20_000
    static let accessEvery: TimeInterval = 30, retryAfter: TimeInterval = 60
    static let settle: TimeInterval = 5, settleAtMost: TimeInterval = 60
    static let waitAtMost: TimeInterval = 1800

    private let book: NameBook
    private let isOn: () -> Bool
    private let wasAnswered: () -> Bool
    private let noteAnswered: (Bool) -> Void
    private let give: ([String]) -> Void
    var onEvent: ((StaticString, [(String, Double)]) -> Void)?
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    private let queue = DispatchQueue(label: "homerow.contacts", qos: .utility)
    private var names: [String]?
    private var access: Access?
    private var accessAt = -TimeInterval.infinity
    private var asking = false, asked = false
    private var watching = false, reading = false
    private var triedAt = -TimeInterval.infinity
    private var failed = false
    private var wait: TimeInterval = 0
    private var changed: (first: TimeInterval, last: TimeInterval)?
    private var turn = 0

    init(book: NameBook, isOn: @escaping () -> Bool, wasAnswered: @escaping () -> Bool, noteAnswered: @escaping (Bool) -> Void,
         give: @escaping ([String]) -> Void) {
        self.book = book
        self.isOn = isOn
        self.wasAnswered = wasAnswered
        self.noteAnswered = noteAnswered
        self.give = give
    }

    func look(takes: Bool, quiet: () -> Bool) {
        guard isOn() else { return takeAway() }
        let now = clock()
        if now - accessAt >= Self.accessEvery && !asking { lookAtAccess(now) }
        guard takes, let access else { return }
        switch access {
        case .notAsked:
            takeAway()
            if !asking, !asked, !wasAnswered(), quiet() { ask() }
        case .notAllowed, .restricted:
            takeAway()
        case .allowed:
            let due = names == nil || failed ? now - triedAt >= Self.retryAfter
                : changed.map { now - $0.last >= Self.settle || now - $0.first >= Self.settleAtMost } ?? false
            if due && now - triedAt >= wait && !reading { read(now) }
        }
    }

    private func lookAtAccess(_ now: TimeInterval) {
        accessAt = now
        let book = book
        queue.async { [weak self] in
            let a = book.access
            DispatchQueue.main.async {
                guard let self, !self.asking else { return }
                self.now(a)
            }
        }
    }

    private func now(_ a: Access) {
        access = a
        switch a {
        case .allowed, .notAllowed: if !wasAnswered() { noteAnswered(true) }
        case .restricted: if wasAnswered() { noteAnswered(false) }
        case .notAsked: break
        }
    }

    func request() -> Bool {
        guard isOn(), !asking, book.access == .notAsked else { return false }
        ask()
        return true
    }

    var state: State {
        guard isOn() else { return .off }
        switch book.access {
        case .notAsked: return .notAsked
        case .notAllowed, .restricted: return .notAllowed
        case .allowed: return names?.isEmpty == true ? .empty : .read
        }
    }

    private func ask() {
        asking = true
        asked = true
        onEvent?("contacts-asked", [])
        let book = book
        book.ask { [weak self] allowed in
            let a = allowed ? .allowed : book.access
            DispatchQueue.main.async {
                guard let self else { return }
                self.asking = false
                self.now(a)
                if a == .allowed || a == .notAllowed { self.onEvent?("contacts-answered", [("allowed", a == .allowed ? 1 : 0)]) }
                else { self.onEvent?("contacts-not-answered", []) }
            }
        }
    }

    private func noteChange() {
        let now = clock()
        changed = (changed?.first ?? now, now)
    }

    private func read(_ now: TimeInterval) {
        reading = true
        changed = nil
        triedAt = now
        let turn = turn, book = book, watch = !watching
        queue.async { [weak self] in
            let a = book.access
            if a == .allowed && watch { book.watch { self?.noteChange() } }
            let list = a == .allowed ? book.read().map { Self.list($0) } : nil
            DispatchQueue.main.async { self?.have(list, a, turn) }
        }
    }

    private func have(_ list: [String]?, _ a: Access, _ t: Int) {
        reading = false
        now(a)
        if a == .allowed { watching = true }
        guard t == turn else { return }
        guard a == .allowed else { return takeAway() }
        failed = list == nil
        guard let list else {
            onEvent?("contacts-not-read", [])
            return
        }
        let new = list != names
        wait = new ? 0 : min(max(Self.retryAfter, wait * 2), Self.waitAtMost)
        onEvent?("contacts-read", [("names", Double(list.count)), ("new", new ? 1 : 0)])
        guard new else { return }
        names = list
        give(list)
    }

    private func takeAway() {
        guard names != nil || reading else { return }
        turn += 1
        let had = names?.isEmpty == false
        names = nil
        changed = nil
        failed = false
        wait = 0
        triedAt = -.infinity
        if had { onEvent?("contacts-taken-away", []) }
        give([])
    }

    static func list(_ entries: [Entry]) -> [String] {
        var all = Set<String>()
        for e in entries {
            for s in [plain(e.given + " " + e.family), plain(e.nickname)] where !s.isEmpty { all.insert(s) }
        }
        return Array(all.sorted().prefix(listLimit))
    }

    static func plain(_ s: String) -> String {
        let words = s.split { $0.isWhitespace || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }
        var out = "", n = 0
        for c in words.joined(separator: " ") {
            n += c.unicodeScalars.count
            if n > nameLimit { break }
            out.append(c)
        }
        return out.last == " " ? String(out.dropLast()) : out
    }

    static func parts(_ names: [String], limit: Int) -> [[String]] {
        let room = limit - 128
        var out: [[String]] = [[]], size = 0
        for n in names {
            let s = jsonSize(n)
            if size + s > room && !out[out.count - 1].isEmpty {
                out.append([])
                size = 0
            }
            out[out.count - 1].append(n)
            size += s
        }
        return out
    }

    static func jsonSize(_ s: String) -> Int {
        s.unicodeScalars.reduce(3) { n, u in
            n + (u == "\"" || u == "\\" || u == "/" ? 2 : u.value < 0x20 || u.value == 0x7F ? 6 : UTF8.width(u))
        }
    }

    static let still: TimeInterval = 3, rest: TimeInterval = 1, there: TimeInterval = 60, away: TimeInterval = 300

    struct Moment {
        private(set) var keyAt = -TimeInterval.infinity
        private(set) var keyIn: String?
        private(set) var open = Set<String>()
        private(set) var app = ""
        private var inWord = false, listed = false

        init() {}

        mutating func on(app: String?, now: TimeInterval, sinceKey: TimeInterval, off: TimeInterval?) {
            if off.map({ $0 >= away }) ?? true { open = [] }
            front(app)
            if sinceKey < there {
                keyIn = self.app
                if let off, sinceKey < off { open.insert(self.app) }
            }
            keyAt = max(keyAt, now - sinceKey)
        }

        mutating func front(_ app: String?) {
            self.app = app ?? ""
            wordEnds()
        }

        mutating func key(_ k: KeyInput, sure: Bool, panel: Bool, at now: TimeInterval) {
            keyAt = now
            guard !panel else { return }
            keyIn = app
            let m = k.modifiers, command = m.contains(.command) || m.contains(.control)
            switch k.keyCode {
            case Keys.returnKey, Keys.keypadEnter:
                if m.contains(.shift) || m.contains(.option) || !command && listed { open.insert(app) } else { open.remove(app) }
                wordEnds()
            case Keys.escape, 48:
                wordEnds()
            case 9 where command:
                open.insert(app)
            case _ where command || m.contains(.function) && !Self.inText.contains(k.keyCode):
                break
            case Keys.space:
                open.insert(app)
                wordEnds()
            default:
                if let c = k.character, !inWord {
                    inWord = true
                    listed = sure && (c == "@" || c == "#" || c == ":" || c == "/" && !open.contains(app))
                }
                open.insert(app)
            }
        }
        private static let inText: Set<UInt16> = [117, 115, 116, 119, 121, 123, 124, 125, 126]

        private mutating func wordEnds() {
            inWord = false
            listed = false
        }

        func quiet(_ now: TimeInterval, composing: Bool, sinceOwn: TimeInterval, sinceKey: TimeInterval, sinceClick: TimeInterval,
                   sinceAny: TimeInterval) -> Bool {
            let key = min(now - keyAt, sinceKey)
            return !composing && !open.contains(app) && key >= (keyIn == app ? away : still)
                && min(sinceOwn, sinceClick) >= still && sinceAny >= rest && sinceAny <= there
        }
    }
}
