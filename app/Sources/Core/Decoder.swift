// The decoder process: started with the settings, asked one JSON line a request, its answers read on a thread of their own.
import Foundation

struct DecodeRequest: Equatable {
    var context: [Character] = []
    var typed: [Character]
    var fixed: [Int: String]
    var slips = false
    var split = false
    var run = 0
    var recent: [String] = []
    var exactShift = false
    var capsLock: [Int] = []
    var runOffset = 0
    var fieldBefore = 0
    var after: [Character] = []
    var against: [Against] = []
    var hands: [Int: Hand] = [:]
    var pauseLine = false
    var pauseShown = false
}

struct Against: Equatable {
    var at: Range<Int>
    var text: String
}

struct FinalWord: Equatable {
    var start: Int
    var end: Int
    var text: String
    var pause = false
    var line = false
}

struct RunNextWord: Equatable {
    var at: Range<Int>
    var text: String
}

struct RunNextEntry: Equatable {
    var words: [RunNextWord]
    var gap: Double
}

protocol DecoderClient: AnyObject {
    var isReady: Bool { get }
    var isStarting: Bool { get }
    var handUnfit: Bool { get }
    var givesFinals: Bool { get }
    var givesPauseFinals: Bool { get }
    var readsCapsLock: Bool { get }
    var lastDecodeMs: Double? { get }
    var lastDecodeBy: String? { get }
    func decode(_ request: DecodeRequest, wait: TimeInterval, late: ((String) -> Void)?) -> String?
    func decode(_ request: DecodeRequest, wait: TimeInterval, late: ((String) -> Void)?,
                final: (([FinalWord]) -> Void)?) -> String?
    func alternatives(_ request: DecodeRequest, start: Int, end: Int, n: Int, wait: TimeInterval) -> [String]?
    func alternatives(_ request: DecodeRequest, start: Int, end: Int, n: Int, wait: TimeInterval,
                      late: (([String]) -> Void)?) -> [String]?
    var givesRunNext: Bool { get }
    func runNext(_ request: DecodeRequest, shown: String, pinned: [Range<Int>], n: Int, wait: TimeInterval) -> [RunNextEntry]?
    func runNext(_ request: DecodeRequest, shown: String, pinned: [Range<Int>], n: Int, wait: TimeInterval,
                 late: (([RunNextEntry]) -> Void)?) -> [RunNextEntry]?
    func firstReading(_ request: DecodeRequest, start: Int, end: Int, done: @escaping (String?) -> Void)
    func learn(text: String, corrected: [(Int, String)], ended: Bool, answered: @escaping (Int?) -> Void) -> Bool
    func above(_ send: AboveSend, app: String?, kind: String?)
    func ahead(_ request: DecodeRequest, kind: String, app: String?) -> Bool
    func aheadText(_ request: DecodeRequest, kind: String?, app: String?) -> Bool
    var lastListRequestID: Int? { get }
    var keepsCases: Bool { get }
    var takesHands: Bool { get }
    var takesAllKeys: Bool { get }
    func sendCase(_ body: [String: Any]) -> Bool
}

extension DecoderClient {
    var lastListRequestID: Int? { nil }
    var keepsCases: Bool { false }
    var takesHands: Bool { false }
    var takesAllKeys: Bool { false }
    func sendCase(_ body: [String: Any]) -> Bool { false }
    var handUnfit: Bool { false }
    func above(_ send: AboveSend, app: String?, kind: String?) {}
    func ahead(_ request: DecodeRequest, kind: String, app: String?) -> Bool { false }
    func aheadText(_ request: DecodeRequest, kind: String?, app: String?) -> Bool { false }
    var isStarting: Bool { false }
    var givesFinals: Bool { false }
    var givesPauseFinals: Bool { false }
    var readsCapsLock: Bool { false }
    var lastDecodeMs: Double? { nil }
    var lastDecodeBy: String? { nil }
    var givesRunNext: Bool { false }
    func runNext(_ request: DecodeRequest, shown: String, pinned: [Range<Int>], n: Int, wait: TimeInterval) -> [RunNextEntry]? {
        nil
    }
    func alternatives(_ request: DecodeRequest, start: Int, end: Int, n: Int, wait: TimeInterval,
                      late: (([String]) -> Void)?) -> [String]? {
        alternatives(request, start: start, end: end, n: n, wait: wait)
    }
    func runNext(_ request: DecodeRequest, shown: String, pinned: [Range<Int>], n: Int, wait: TimeInterval,
                 late: (([RunNextEntry]) -> Void)?) -> [RunNextEntry]? {
        runNext(request, shown: shown, pinned: pinned, n: n, wait: wait)
    }
    func firstReading(_ request: DecodeRequest, start: Int, end: Int, done: @escaping (String?) -> Void) {
        done(alternatives(request, start: start, end: end, n: 1, wait: 0.05)?.first)
    }
    func learn(text: String, corrected: [(Int, String)], ended: Bool, answered: @escaping (Int?) -> Void) -> Bool {
        false
    }
    func decode(_ request: DecodeRequest, wait: TimeInterval, late: ((String) -> Void)?,
                final: (([FinalWord]) -> Void)?) -> String? {
        decode(request, wait: wait, late: late)
    }
}

final class ServerDecoder: DecoderClient {
    static let bootstrap = "import ctypes, sys; c = ctypes.CDLL(None); getattr(c, 'setpriority', lambda *a: 0)(6, 0, 2); "
        + "getattr(c, 'pthread_set_qos_class_self_np', lambda *a: 0)(0x19, 0); from homerow.server import main; main(sys.argv[1:])"
    static var launcher: String?

    enum HandFit: String, Equatable {
        case fits
        case noHand = "no-hand"
        case otherHand = "other-hand"
        case otherKeys = "other-keys"
        case unasked
    }

    static func handFit(app: Hand?, keys: Set<Character>, line: [String: Any]) -> HandFit {
        let said = line["hand"] as? [String: Any]
        guard let app else { return said == nil ? .fits : .unasked }
        guard let said else { return .noHand }
        guard said["hand"] as? String == app.rawValue else { return .otherHand }
        guard let k = said["keys"] as? String, Set(k) == keys else { return .otherKeys }
        return .fits
    }

    static func environment(hand: Hand?) -> [String: String] {
        var e = [
            "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8",
            "PYTHONDONTWRITEBYTECODE": "1", "PYTHONUNBUFFERED": "1",
        ]
        if let hand { e["HOMEROW_HAND"] = hand.rawValue }
        return e
    }
    static let launchFailedStatus: Int32 = 127
    static var readersRunning: Int { readersLock.lock(); defer { readersLock.unlock() }; return readers }
    private static var readers = 0
    private static let readersLock = NSLock()

    struct Config: Equatable {
        var python: String
        var repo: String
        var decoder: String
    }

    private(set) var config: Config
    private var runningFingerprint: String?
    private var startedHand: Hand?
    private var learnKept: [(text: String, corrected: [(Int, String)], ended: Bool, filed: Bool)] = []
    static let learnKeep = 500
    private var learnFromFile = false
    var onReady: (() -> Void)?
    var onNotReady: (() -> Void)?
    var onEvent: ((StaticString, [(String, Double)]) -> Void)?
    private(set) var lastDecodeMs: Double?
    private(set) var lastDecodeBy: String?
    var keyTime: Double?

    private final class Waiter {
        let sem = DispatchSemaphore(value: 0)
        var reply: [String: Any]?
        var late: (([String: Any]) -> Void)?
        var answer: (([String: Any]) -> Void)?
        var timedOut = false
        var sentAt: TimeInterval = 0
        var wait: TimeInterval = 0
        var readAt: TimeInterval = 0
        var first: FirstKey?
    }

    enum FirstKey: Int { case box, bar, none }
    private var firsts: [FirstKey: (round: [Double], server: [Double], late: Int)] = [:]
    static let firstEvery = 40

    private var times: (round: [Double], server: [Double], rest: [Double], wake: [Double]) = ([], [], [], [])
    private var timesLate = 0
    static let timesEvery = 200

    private let lock = NSLock()
    private var process: Process?
    private var input: FileHandle?
    private let writer = DispatchQueue(label: "homerow.decoder-requests", qos: .userInteractive)
    private var unwritten = 0
    static let writeLimit = 256 * 1024
    static let caseLimit = 16 * 1024
    static let caseWait: TimeInterval = 5
    private var ready = false
    private var errTail = Data()
    private var waiting: [Int: Waiter] = [:]
    private var finals: [Int: (take: ([FinalWord]) -> Void, at: TimeInterval)] = [:]
    private var finalsOn = false
    private var pauseFinalsOn = false
    private var capsLockOn = false
    private var runNextOn = false
    private var readyContextOn = false
    private var casesOn = false
    private var handsOn = false
    private var allOn = false
    private var lastListID: Int?
    private var caseOut = false
    private var names: [String] = []
    private var namesOn = false
    private var namesHad = false
    private var namesTurn = 0
    private var namesLeft: (parts: [[String]], next: Int, again: Bool)?
    private var namesOut = false
    private(set) var namesLooks = 0
    private let namesQueue = DispatchQueue(label: "homerow.decoder-names", qos: .utility)
    static var lostAfter: TimeInterval = 20
    static let finalsKept: TimeInterval = 10
    private var nextID = 1
    private var learnOff = false
    private var aboveOff = false
    private var stopping = false
    private var failures: [TimeInterval] = []
    static let failLimit = 5
    static let notReadyStatus: Int32 = 4
    private var notReady = false
    private var handSaid: HandFit?
    private var handRestarted = false
    private var startedAt: TimeInterval = 0
    private var heard: TimeInterval = 0
    private var hungEnded = false
    static let hangLimit: TimeInterval = 20
    static let loadingLimit: TimeInterval = 120
    var contextKind: String?
    var pageKind: String?
    var contextApp: String?
    var windowTold: String?
    var hosts: (() -> PageHosts?)?
    private var hostsHad = 0
    private var hintedKinds: [String: Int] = [:]
    private var hintedApps: [String: Int] = [:]
    private var serverChildren: [(pid: Int32, start: UInt64)] = []

    init(config: Config) { self.config = config }

    var isReady: Bool { lock.lock(); defer { lock.unlock() }; return ready }
    var lastListRequestID: Int? { lock.lock(); defer { lock.unlock() }; return lastListID }
    var keepsCases: Bool { lock.lock(); defer { lock.unlock() }; return ready && casesOn }
    var takesHands: Bool { lock.lock(); defer { lock.unlock() }; return ready && handsOn }
    var takesAllKeys: Bool { lock.lock(); defer { lock.unlock() }; return ready && allOn }
    var takesNames: Bool { lock.lock(); defer { lock.unlock() }; return ready && namesOn }

    func sendCase(_ body: [String: Any]) -> Bool {
        var b = body
        b["op"] = "case"
        guard keepsCases, let size = try? JSONSerialization.data(withJSONObject: b).count, size <= Self.caseLimit else {
            return false
        }
        let until = ProcessInfo.processInfo.systemUptime + Self.caseWait
        while true {
            lock.lock()
            let idle = ready && casesOn && waiting.isEmpty && unwritten == 0 && !caseOut
            if idle { caseOut = true }
            lock.unlock()
            if idle { return writeCase(b) }
            if ProcessInfo.processInfo.systemUptime >= until { return false }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    private func writeCase(_ body: [String: Any], answer: @escaping ([String: Any]) -> Void = { _ in }) -> Bool {
        lock.lock()
        guard ready, let h = input else { caseOut = false; lock.unlock(); return false }
        let id = nextID
        nextID += 1
        let w = Waiter()
        w.answer = answer
        w.sentAt = ProcessInfo.processInfo.systemUptime
        waiting[id] = w
        lock.unlock()
        var obj = body
        obj["id"] = id
        guard var data = try? JSONSerialization.data(withJSONObject: obj) else {
            lock.lock(); waiting[id] = nil; caseOut = false; lock.unlock()
            return false
        }
        data.append(0x0A)
        writer.async { [weak self] in
            let ok = (try? h.write(contentsOf: data)) != nil
            guard let self else { return }
            self.lock.lock()
            self.caseOut = false
            if !ok { self.waiting[id] = nil }
            self.partsTurn()
            self.lock.unlock()
        }
        return true
    }

    func giveNames(_ list: [String]) {
        lock.lock()
        names = list
        lock.unlock()
        sendNames()
    }

    private func sendNames(again: Bool = false) {
        lock.lock()
        namesTurn += 1
        namesLeft = nil
        namesOut = false
        let turn = namesTurn, list = names, go = ready && namesOn && (namesHad || !list.isEmpty)
        lock.unlock()
        guard go else { return }
        namesQueue.async { [weak self] in
            let parts = ContactNames.parts(list, limit: Self.caseLimit)
            guard let self else { return }
            self.lock.lock()
            if turn == self.namesTurn { self.namesLeft = (parts, 0, again) }
            self.lock.unlock()
            self.sendPart()
        }
    }

    private func sendPart() {
        lock.lock()
        namesLooks += 1
        guard partMayGo, let left = namesLeft else { lock.unlock(); return }
        let i = left.next, turn = namesTurn
        caseOut = true
        namesOut = true
        namesHad = !left.parts[i].isEmpty
        lock.unlock()
        _ = writeCase(["op": "names", "part": i, "more": i + 1 < left.parts.count, "names": left.parts[i]]) { [weak self] obj in
            self?.partAnswered(obj, turn)
        }
    }

    private var partMayGo: Bool {
        guard namesLeft != nil, !namesOut, ready, unwritten == 0, !caseOut else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        return !waiting.values.contains { now - $0.sentAt < Self.lostAfter }
    }

    private func partsTurn() {
        if partMayGo { namesQueue.async { [weak self] in self?.sendPart() } }
    }

    private func partAnswered(_ obj: [String: Any], _ turn: Int) {
        lock.lock()
        guard turn == namesTurn, var left = namesLeft else { lock.unlock(); return }
        namesOut = false
        let ok = obj["ok"] as? Bool == true
        left.next += 1
        let done = left.next == left.parts.count
        namesLeft = ok && !done ? left : nil
        lock.unlock()
        if ok && !done {
            namesQueue.async { [weak self] in self?.sendPart() }
        } else if ok {
            onEvent?("contacts-sent", [("names", Double(left.parts.reduce(0) { $0 + $1.count })), ("parts", Double(left.parts.count))])
        } else if left.again {
            onEvent?("contacts-refused", [])
        } else {
            sendNames(again: true)
        }
    }

    var isStarting: Bool {
        lock.lock(); defer { lock.unlock() }
        return !ready && (handSaid ?? .fits) == .fits && (process?.isRunning ?? false)
    }
    var handUnfit: Bool { lock.lock(); defer { lock.unlock() }; return (handSaid ?? .fits) != .fits }
    var handState: HandFit? { lock.lock(); defer { lock.unlock() }; return process == nil ? nil : handSaid }
    var givesFinals: Bool { lock.lock(); defer { lock.unlock() }; return ready && finalsOn }
    var givesPauseFinals: Bool { lock.lock(); defer { lock.unlock() }; return ready && pauseFinalsOn }
    var readsCapsLock: Bool { lock.lock(); defer { lock.unlock() }; return ready && capsLockOn }
    var givesRunNext: Bool { lock.lock(); defer { lock.unlock() }; return ready && runNextOn }
    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return process?.isRunning ?? false }
    var pid: Int32? { lock.lock(); defer { lock.unlock() }; return process?.processIdentifier }

    func start(fresh: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        if let p = process, p.isRunning, !stopping { return }
        let t = ProcessInfo.processInfo.systemUptime
        failures = fresh ? [] : failures.filter { t - $0 < 600 }
        if fresh {
            notReady = false
            handRestarted = false
        }
        if notReady || failures.count >= Self.failLimit { return }
        stopping = false
        ready = false
        handSaid = nil
        errTail = Data()
        let p = Process()
        if let launcher = Self.launcher {
            p.executableURL = URL(fileURLWithPath: launcher)
            p.arguments = ["--decoder-process", config.python, "-c", Self.bootstrap, "--decoder", config.decoder]
        } else {
            p.executableURL = URL(fileURLWithPath: config.python)
            p.arguments = ["-c", Self.bootstrap, "--decoder", config.decoder]
        }
        p.qualityOfService = .userInteractive
        let folder = Self.runtimeFolder(repo: config.repo)
        let fp = Self.fingerprint(config, folder: folder)
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        p.environment = Self.environment(hand: Keys.map.hand)
        startedHand = Keys.map.hand
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        let reader = Thread { [weak self] in
            Self.readersLock.lock(); Self.readers += 1; Self.readersLock.unlock()
            defer { Self.readersLock.lock(); Self.readers -= 1; Self.readersLock.unlock() }
            let h = outPipe.fileHandleForReading
            var buf = [UInt8](repeating: 0, count: 65536)
            var pending = Data()
            while true {
                let n = read(h.fileDescriptor, &buf, buf.count)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                pending.append(contentsOf: buf[0..<n])
                var lines: [Data] = []
                while let nl = pending.firstIndex(of: 0x0A) {
                    lines.append(pending[pending.startIndex..<nl])
                    pending.removeSubrange(pending.startIndex...nl)
                }
                if !lines.isEmpty { self?.received(lines, from: p) }
            }
            try? h.close()
        }
        reader.qualityOfService = .userInteractive
        reader.name = "homerow.decoder-answers"
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            guard let self else { return }
            self.lock.lock()
            if !self.ready { self.errTail.append(data); if self.errTail.count > 2048 { self.errTail = self.errTail.suffix(2048) } }
            self.lock.unlock()
        }
        p.terminationHandler = { [weak self] proc in self?.ended(proc) }
        do {
            try p.run()
        } catch {
            failures.append(t)
            notReady = true
            onEvent?("decoder-spawn-failed", [])
            DispatchQueue.main.async { [weak self] in self?.onNotReady?() }
            return
        }
        reader.start()
        for w in waiting.values { w.sem.signal() }
        waiting = [:]
        finals = [:]
        process = p
        input = inPipe.fileHandleForWriting
        startedAt = t
        heard = t
        hungEnded = false
        runningFingerprint = fp
        onEvent?("decoder-started", [("pid", Double(p.processIdentifier)), ("versioned", folder == config.repo ? 0 : 1)])
    }

    static func runtimeFolder(repo: String) -> String {
        let link = URL(fileURLWithPath: repo).appendingPathComponent("rt").appendingPathComponent("current")
        let folder = link.resolvingSymlinksInPath()
        guard folder.path != link.path,
              FileManager.default.fileExists(atPath: folder.appendingPathComponent("homerow/server.py").path)
        else { return repo }
        return folder.path
    }

    static func fingerprint(_ c: Config, folder: String) -> String {
        func stat(_ path: String) -> String {
            guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return "none" }
            let size = (a[.size] as? NSNumber)?.int64Value ?? -1
            let time = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            let inode = (a[.systemFileNumber] as? NSNumber)?.int64Value ?? -1
            return "\(size):\(time):\(inode)"
        }
        return [c.python, c.decoder, folder, stat(folder + "/settings.env"), stat(folder + "/homerow/server.py")]
            .joined(separator: "|")
    }

    enum AtOn: Int {
        case kept = 0
        case notRunning = 1
        case changed = 2
        case loadingTooLong = 3
        case noAnswer = 4
        case stillLoading = 5
    }

    func ensure(_ c: Config, pingWait: TimeInterval = 0.5, loadingLimit: TimeInterval = ServerDecoder.loadingLimit)
        -> (AtOn, Double) {
        lock.lock()
        let running = process?.isRunning ?? false
        let isReadyNow = ready
        let was = runningFingerprint
        let since = startedAt
        let forHand = startedHand
        let sameConfig = config == c
        lock.unlock()
        func again(_ why: AtOn, wait: TimeInterval = 1) -> (AtOn, Double) {
            if running { stop(wait: wait) }
            lock.lock(); config = c; lock.unlock()
            start(fresh: true)
            return (why, 0)
        }
        guard running else { return again(.notRunning) }
        guard forHand == Keys.map.hand else { return again(.changed, wait: isReadyNow ? 1 : 0) }
        guard sameConfig, was == Self.fingerprint(c, folder: Self.runtimeFolder(repo: c.repo)) else { return again(.changed) }
        guard isReadyNow else {
            return ProcessInfo.processInfo.systemUptime - since > loadingLimit ? again(.loadingTooLong) : (.stillLoading, 0)
        }
        let t = ProcessInfo.processInfo.systemUptime
        guard send(["op": "ping"], wait: pingWait, late: nil, timed: false) != nil else {
            let r = again(.noAnswer)
            return (r.0, pingWait * 1000)
        }
        return (.kept, (ProcessInfo.processInfo.systemUptime - t) * 1000)
    }

    func stop(wait: TimeInterval = 1) {
        lock.lock()
        stopping = true
        let p = process, h = input
        input = nil
        ready = false
        lock.unlock()
        let kids = p.map { Memory.children(of: $0.processIdentifier) } ?? []
        if let h { writer.async { try? h.close() } }
        guard let p else { return }
        let deadline = Date().addingTimeInterval(wait)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning {
            kill(p.processIdentifier, SIGKILL)
            let gone = Date().addingTimeInterval(0.5)
            while p.isRunning && Date() < gone { usleep(5_000) }
        }
        endLeftovers(kids, within: 0.5)
    }

    func childProcesses() -> [(pid: Int32, start: UInt64)] {
        guard let pid else { return [] }
        let kids = Memory.children(of: pid)
        lock.lock(); serverChildren = kids; lock.unlock()
        return kids
    }

    private func endLeftovers(_ kids: [(pid: Int32, start: UInt64)], within: TimeInterval) {
        guard !kids.isEmpty else { return }
        func alive() -> [(pid: Int32, start: UInt64)] { kids.filter { Memory.startTime($0.pid) == $0.start } }
        let until = Date().addingTimeInterval(within)
        while !alive().isEmpty && Date() < until { usleep(20_000) }
        let left = alive()
        guard !left.isEmpty else { return }
        for k in left { kill(k.pid, SIGKILL) }
        let gone = Date().addingTimeInterval(0.3)
        while !alive().isEmpty && Date() < gone { usleep(5_000) }
        onEvent?("decoder-leftover-stopped", [("processes", Double(left.count))])
    }

    private func ended(_ p: Process) {
        lock.lock()
        let wasReady = ready
        guard process === p else { lock.unlock(); return }
        process = nil
        input = nil
        ready = false
        let waiters = waiting
        waiting = [:]
        finals = [:]
        let stopped = stopping
        let tail = String(decoding: errTail, as: UTF8.self)
        if !stopped { failures.append(ProcessInfo.processInfo.systemUptime) }
        let kids = serverChildren
        serverChildren = []
        lock.unlock()
        if !stopped && !kids.isEmpty {
            DispatchQueue.global(qos: .utility).async { [weak self] in self?.endLeftovers(kids, within: 1) }
        }
        for (_, w) in waiters { w.sem.signal() }
        if stopped { onEvent?("decoder-stopped", []); return }
        let firstWord = tail.split(whereSeparator: \.isNewline).last.map { String($0.prefix(while: { $0 != ":" })) } ?? ""
        onEvent?(wasReady ? "decoder-died" : "decoder-failed-to-load",
                 [("status", Double(p.terminationStatus)), ("stderr_bytes", Double(tail.utf8.count))])
        if !wasReady && !firstWord.isEmpty { Log.errorType(firstWord) }
        lock.lock()
        let t = ProcessInfo.processInfo.systemUptime
        let saidSo = !wasReady && p.terminationReason == .exit
            && (p.terminationStatus == Self.notReadyStatus || Self.launcher != nil && p.terminationStatus == Self.launchFailedStatus)
        let giveUp = !wasReady && !saidSo && failures.filter { t - $0 < 600 }.count >= Self.failLimit
        let first = (saidSo || giveUp) && !notReady
        if saidSo || giveUp { notReady = true }
        let stay = notReady
        lock.unlock()
        if first {
            if giveUp { onEvent?("decoder-gave-up", [("failures", Double(Self.failLimit))]) }
            DispatchQueue.main.async { [weak self] in self?.onNotReady?() }
        }
        if stay { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.start() }
    }

    private func received(_ lines: [Data], from child: Process) {
        lock.lock()
        let current = process === child
        if current { heard = ProcessInfo.processInfo.systemUptime }
        lock.unlock()
        guard current else { return }
        for line in lines {
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if obj["ready"] as? Bool == false {
                lock.lock()
                let first = !notReady
                notReady = true
                lock.unlock()
                let error = obj["error"] as? String ?? ""
                let code: Double = error == "FileNotFoundError" ? 1 : error == "ImportError" || error == "ModuleNotFoundError"
                    ? 2 : error == "MemoryError" ? 3 : 0
                onEvent?("decoder-not-ready", [("load_ms", (obj["load_ms"] as? Double) ?? -1), ("error", code)])
                if first { DispatchQueue.main.async { [weak self] in self?.onNotReady?() } }
                continue
            }
            if obj["ready"] as? Bool == true {
                let fit = Self.handFit(app: Keys.map.hand, keys: Keys.map.homeKeys, line: obj)
                lock.lock()
                let again = fit == .unasked && !handRestarted
                if again { handRestarted = true }
                handSaid = again ? nil : fit
                lock.unlock()
                if fit != .fits {
                    let code: Double = fit == .noHand ? 1 : fit == .otherHand ? 2 : fit == .otherKeys ? 3 : 4
                    onEvent?("decoder-hand-unfit", [("fit", code), ("restart", again ? 1 : 0)])
                    if again { DispatchQueue.main.async { [weak self] in self?.startAgainForHand(child) } }
                    continue
                }
                lock.lock()
                learnOff = false
                aboveOff = false
                finalsOn = obj["finals"] as? Bool == true
                pauseFinalsOn = obj["pause_finals"] as? Bool == true
                learnFromFile = obj["learn_file"] as? Bool == true
                capsLockOn = obj["caps"] as? Bool == true
                runNextOn = obj["run_next"] as? Bool == true
                readyContextOn = obj["ready_context"] as? Bool == true
                casesOn = obj["cases"] as? Bool == true
                handsOn = (obj["hands"] as? NSNumber)?.intValue == 1
                allOn = ((obj["hand"] as? [String: Any])?["hand"] as? String) == Hand.all.rawValue
                namesOn = (obj["names"] as? NSNumber)?.intValue == 1
                namesHad = false
                if let p = process?.processIdentifier { serverChildren = Memory.children(of: p) }
                let ms = (ProcessInfo.processInfo.systemUptime - startedAt) * 1000
                lock.unlock()
                var f: [(String, Double)] = [("ms", ms), ("load_ms", (obj["load_ms"] as? Double) ?? -1)]
                for (k, v) in obj.sorted(by: { $0.key < $1.key }) where k != "ready" && k != "load_ms" {
                    if let n = v as? NSNumber {
                        f.append((k, CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? 1 : 0) : n.doubleValue))
                    } else if k == "settings", let set = v as? [String: Any] {
                        for (name, value) in set.sorted(by: { $0.key < $1.key }) {
                            if let n = value as? NSNumber { f.append((name, n.doubleValue)) }
                            else if let t = value as? String, let n = Double(t) { f.append((name, n)) }
                        }
                    }
                }
                onEvent?("decoder-ready", f)
                DispatchQueue.main.async { [weak self] in self?.becameReady(child) }
                continue
            }
            let slips = Self.slipReadFields(obj["slip_read"])
            if !slips.isEmpty { onEvent?("slip-read", slips) }
            let retyped = Self.slipReadFields(obj["slip_read"], Self.retypeSplitKinds)
            if !retyped.isEmpty { onEvent?("retype-split", retyped) }
            let reply = Self.slipReadFields(obj["slip_read"], Self.replyFrontKinds)
            if !reply.isEmpty { onEvent?("reply-front", reply) }
            let aboveFront = Self.slipReadFields(obj["slip_read"], Self.aboveFrontKinds)
            if !aboveFront.isEmpty { onEvent?("above-front", aboveFront) }
            guard let id = obj["id"] as? Int else { continue }
            if obj["final"] as? Bool == true {
                lock.lock()
                let f = finals[id]
                lock.unlock()
                if let f, var words = Self.finalWords(obj["words"]) {
                    if obj["pause"] as? Bool == true {
                        for i in words.indices { words[i].pause = true; words[i].line = obj["line"] as? Bool == true }
                    }
                    DispatchQueue.main.async { f.take(words) }
                }
                continue
            }
            let readAt = ProcessInfo.processInfo.systemUptime
            lock.lock()
            let w = waiting.removeValue(forKey: id)
            partsTurn()
            noteFront(obj["front"])
            if let err = obj["error"] as? String { noteError(err) }
            if let a = w?.answer {
                lock.unlock()
                DispatchQueue.main.async { a(obj) }
                continue
            }
            var late: (([String: Any]) -> Void)?
            var lateFields: [(String, Double)] = []
            var firstFields: (name: StaticString, fields: [(String, Double)])?
            if let w {
                w.readAt = readAt
                if let k = w.first { firstFields = noteFirst(k, w, obj) }
                if w.timedOut {
                    late = w.late
                    timesLate += 1
                    let round = (readAt - w.sentAt) * 1000
                    let ms = obj["ms"] as? Double
                    lateFields = [("round_trip_ms", round), ("server_ms", ms ?? -1), ("rest_ms", ms.map { round - $0 } ?? -1),
                                  ("waited_ms", w.wait * 1000), ("skipped", obj["skipped"] != nil ? 1 : 0)]
                } else {
                    w.reply = obj
                    w.sem.signal()
                }
            }
            lock.unlock()
            if !lateFields.isEmpty { onEvent?("decode-late", lateFields) }
            if let f = firstFields { onEvent?(f.name, f.fields) }
            if let err = obj["error"] as? String { Log.errorType(err) }
            if let late, obj["skipped"] == nil, obj["error"] == nil {
                DispatchQueue.main.async { late(obj) }
            }
        }
    }

    static let slipReadKinds = ["words", "exact", "near", "missed", "repeated", "swapped", "stray", "space", "rare"]

    static let retypeSplitKinds = [
        "rt_words", "rt_d0", "rt_d1", "rt_d2", "rt_d0_way", "rt_mid_d0", "rt_mid_d1", "rt_mid_d2",
        "rt_k_neighbour", "rt_k_far", "rt_k_missed", "rt_k_extra", "rt_k_doubled", "rt_k_swapped", "rt_k_space",
        "rt_d0_beam", "rt_d0_list", "rt_d0_none", "rt_d0_unread", "rt_d1_beam", "rt_d1_list", "rt_d1_none", "rt_d1_unread",
        "rt_gap2", "rt_gap6", "rt_gapmore", "rt_gapnone", "rt_gapunread"]
    static let replyFrontKinds = ["reply_lines", "reply_pieces", "reply_failed"]
    static let aboveFrontKinds = ["above_lines", "above_set", "above_box", "above_pieces"]

    static func slipReadFields(_ v: Any?, _ kinds: [String] = slipReadKinds) -> [(String, Double)] {
        guard let counts = v as? [String: Any] else { return [] }
        return kinds.compactMap { k in (counts[k] as? NSNumber).map { (k, $0.doubleValue) } }
    }

    static func finalWords(_ v: Any?) -> [FinalWord]? {
        guard let list = v as? [[Any]] else { return nil }
        var out: [FinalWord] = []
        for e in list {
            guard e.count == 3, let a = e[0] as? Int, let b = e[1] as? Int, let t = e[2] as? String, 0 <= a, a < b
            else { return nil }
            out.append(FinalWord(start: a, end: b, text: t))
        }
        return out
    }

    private func startAgainForHand(_ child: Process) {
        lock.lock()
        let current = process === child
        lock.unlock()
        guard current else { return }
        stop()
        start()
    }

    private func becameReady(_ child: Process) {
        lock.lock()
        guard process === child else { lock.unlock(); return }
        ready = true
        hostsHad = 0
        let fromFile = learnFromFile
        let kept = fromFile ? learnKept.filter { !$0.filed } : learnKept
        let dropped = learnKept.count - kept.count
        if fromFile { learnKept.removeAll() }
        lock.unlock()
        if fromFile { onEvent?("decoder-learn-file", [("kept_dropped", Double(dropped)), ("not_filed", Double(kept.count))]) }
        defer { sendNames() }
        guard !kept.isEmpty else { onReady?(); return }
        var sent = 0
        for l in kept where askLearn(l.text, l.corrected, l.ended, answered: { _ in }) { sent += 1 }
        onEvent?("decoder-learn-replayed", [("lines", Double(kept.count)), ("sent", Double(sent))])
        onReady?()
    }

    private func send(_ body: [String: Any], wait: TimeInterval, late: (([String: Any]) -> Void)?,
                      final: (([FinalWord]) -> Void)? = nil, timed: Bool = true) -> [String: Any]? {
        lock.lock()
        guard ready, let h = input, handsOn || body["hands"] == nil else { lock.unlock(); return nil }
        endIfHung()
        let id = nextID
        nextID += 1
        if let op = body["op"] as? String, op == "alternatives" || op == "run_next" { lastListID = id }
        let w = Waiter()
        w.late = late
        w.wait = wait
        w.sentAt = ProcessInfo.processInfo.systemUptime
        w.first = Self.firstKey(body)
        waiting[id] = w
        if let final, finalsOn || pauseFinalsOn {
            let now = ProcessInfo.processInfo.systemUptime
            finals = finals.filter { now - $0.value.at < Self.finalsKept }
            finals[id] = (final, now)
        }
        lock.unlock()
        var obj = body
        obj["id"] = id
        guard var data = try? JSONSerialization.data(withJSONObject: obj) else {
            lock.lock(); waiting[id] = nil; finals[id] = nil; lock.unlock()
            return nil
        }
        data.append(0x0A)
        let queued = write(data, to: h) { [weak self] in
            self?.forget(id)
            w.sem.signal()
        }
        guard queued else {
            forget(id)
            return nil
        }
        if w.sem.wait(timeout: .now() + wait) == .success, let r = w.reply {
            if timed { noteTimes(w, r, woke: ProcessInfo.processInfo.systemUptime) }
            return usable(r)
        }
        lock.lock()
        if let r = w.reply {
            lock.unlock()
            if timed { noteTimes(w, r, woke: ProcessInfo.processInfo.systemUptime) }
            return usable(r)
        }
        w.timedOut = true
        lock.unlock()
        return nil
    }

    private func ask(_ body: [String: Any], answer: @escaping ([String: Any]) -> Void) -> Bool {
        lock.lock()
        guard ready, let h = input, handsOn || body["hands"] == nil else { lock.unlock(); return false }
        endIfHung()
        let id = nextID
        nextID += 1
        let w = Waiter()
        w.answer = answer
        w.sentAt = ProcessInfo.processInfo.systemUptime
        waiting[id] = w
        lock.unlock()
        var obj = body
        obj["id"] = id
        guard var data = try? JSONSerialization.data(withJSONObject: obj) else {
            lock.lock(); waiting[id] = nil; lock.unlock()
            return false
        }
        data.append(0x0A)
        guard write(data, to: h, failed: { [weak self] in self?.forget(id) }) else {
            forget(id)
            return false
        }
        return true
    }

    private func write(_ data: Data, to h: FileHandle, failed: @escaping () -> Void) -> Bool {
        lock.lock()
        guard unwritten + data.count <= Self.writeLimit else { lock.unlock(); return false }
        unwritten += data.count
        lock.unlock()
        writer.async { [weak self] in
            let ok = (try? h.write(contentsOf: data)) != nil
            if let self { self.lock.lock(); self.unwritten -= data.count; self.partsTurn(); self.lock.unlock() }
            if !ok { failed() }
        }
        return true
    }

    private func forget(_ id: Int) {
        lock.lock(); waiting[id] = nil; finals[id] = nil; partsTurn(); lock.unlock()
    }

    private func endIfHung() {
        let now = ProcessInfo.processInfo.systemUptime
        guard !hungEnded, let p = process,
              waiting.values.contains(where: { $0.sentAt > heard && now - $0.sentAt >= Self.hangLimit }) else { return }
        hungEnded = true
        onEvent?("decoder-hung", [("silent_ms", (now - heard) * 1000)])
        DispatchQueue.global(qos: .userInitiated).async { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
    }

    static func firstKey(_ body: [String: Any]) -> FirstKey? {
        guard body["op"] as? String == "decode", (body["run_offset"] as? Int) == 0,
              let typed = body["typed"] as? String, typed.count == 1 else { return nil }
        guard let n = body["field_before"] as? Int, n > 0 else { return FirstKey.none }
        return body["context_app"] as? String == "org.tabby" ? .box : .bar
    }

    private func noteFirst(_ k: FirstKey, _ w: Waiter, _ obj: [String: Any]) -> (name: StaticString, fields: [(String, Double)])? {
        var e = firsts[k] ?? ([], [], 0)
        e.round.append((w.readAt - w.sentAt) * 1000)
        if let ms = obj["ms"] as? Double { e.server.append(ms) }
        if w.timedOut { e.late += 1 }
        guard e.round.count >= Self.firstEvery else {
            firsts[k] = e
            return nil
        }
        firsts[k] = nil
        var fields: [(String, Double)] = [("n", Double(e.round.count)), ("late", Double(e.late))]
        for (name, v) in [("round_trip", e.round), ("server", e.server)] where !v.isEmpty {
            let x = v.sorted()
            fields += [("\(name)_p50_ms", x[x.count / 2]), ("\(name)_p95_ms", x[min(x.count - 1, x.count * 95 / 100)]),
                       ("\(name)_max_ms", x.last!), ("\(name)_over_40ms", Double(x.filter { $0 > 40 }.count))]
        }
        switch k {
        case .box: return ("first-key-times-box", fields)
        case .bar: return ("first-key-times-bar", fields)
        case .none: return ("first-key-times-none", fields)
        }
    }

    private func noteTimes(_ w: Waiter, _ r: [String: Any], woke: TimeInterval) {
        lock.lock()
        let round = (w.readAt - w.sentAt) * 1000
        times.round.append(round)
        times.wake.append(max(0, woke - w.readAt) * 1000)
        if let ms = r["ms"] as? Double {
            times.server.append(ms)
            times.rest.append(round - ms)
        }
        var fields: [(String, Double)] = []
        if times.round.count >= Self.timesEvery {
            func spread(_ name: String, _ v: [Double]) {
                guard !v.isEmpty else { return }
                let x = v.sorted()
                fields += [("\(name)_p50_ms", x[x.count / 2]), ("\(name)_p95_ms", x[min(x.count - 1, x.count * 95 / 100)]),
                           ("\(name)_max_ms", x.last!)]
            }
            fields.append(("answers", Double(times.round.count)))
            spread("round_trip", times.round)
            spread("server", times.server)
            spread("rest", times.rest)
            spread("wake", times.wake)
            fields.append(("late", Double(timesLate)))
            times = ([], [], [], [])
            timesLate = 0
        }
        lock.unlock()
        if !fields.isEmpty { onEvent?("decode-times", fields) }
    }

    private func usable(_ r: [String: Any]) -> [String: Any]? {
        (r["skipped"] != nil || r["error"] != nil) ? nil : r
    }

    private var fronts: [String: Int] = [:]

    static let frontNames: Set<String> = ["reply", "above", "place", "own", "other"]
    static let frontWhy: Set<String> = ["reply-off", "other-field", "no-reply", "new-reply-not-read", "stale", "no-pieces",
                                         "front-not-read", "other"]

    static func frontName(_ f: Any?) -> String? {
        guard let f = f as? [String: Any], let on = f["on"] as? String else { return nil }
        var name = "lines-front-" + (frontNames.contains(on) ? on : "other")
        if let why = f["why"] as? String { name += "-" + (frontWhy.contains(why) ? why : "other") }
        return name
    }

    func noteFront(_ f: Any?) {
        if let name = Self.frontName(f) { fronts[name, default: 0] += 1 }
    }

    private var errors: [String: Int] = [:]

    static func errorName(_ type: String) -> String {
        let ok = type.count <= 40 && !type.isEmpty && type.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        return "decoder-errors-" + (ok ? type : "other")
    }

    func noteError(_ type: String) {
        errors[Self.errorName(type), default: 0] += 1
    }

    func takeErrors() -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        let r = errors
        errors = [:]
        return r
    }

    func takeFronts() -> [String: Int] {
        lock.lock(); defer { lock.unlock() }
        let r = fronts
        fronts = [:]
        return r
    }

    func takeHinted() -> (kinds: [String: Int], apps: [String: Int]) {
        lock.lock(); defer { lock.unlock() }
        let r = (hintedKinds, hintedApps)
        hintedKinds = [:]
        hintedApps = [:]
        return r
    }

    private func body(_ op: String, _ req: DecodeRequest) -> [String: Any] {
        let k = contextKind, a = contextApp
        var b = Self.placed(Self.body(op, req), kind: k ?? pageKind, app: a, window: windowTold)
        if let t = keyTime { b["key_t"] = t }
        if k != nil || a != nil {
            lock.lock()
            if let k { hintedKinds[k, default: 0] += 1 }
            if let a { hintedApps[a, default: 0] += 1 }
            lock.unlock()
        }
        return withHosts(b)
    }

    private func withHosts(_ b: [String: Any]) -> [String: Any] {
        guard b["context_kind"] as? String == "address", let h = hosts?(), h.count > 0, h.version != hostsHad else { return b }
        var b = b
        b["sites"] = h.sent()
        hostsHad = h.version
        return b
    }

    static func placed(_ b: [String: Any], kind: String?, app: String?, window: String?) -> [String: Any] {
        var b = b
        if let kind { b["context_kind"] = kind }
        if let app { b["context_app"] = app }
        if let window { b["window"] = window }
        return b
    }

    static func body(_ op: String, _ req: DecodeRequest) -> [String: Any] {
        var fixed: [String: String] = [:]
        for (k, v) in req.fixed { fixed[String(k)] = v }
        var b: [String: Any] = ["op": op, "typed": String(req.typed), "fixed": fixed, "live": true, "run": req.run]
        if !req.context.isEmpty { b["context"] = String(req.context) }
        if req.slips { b["slips"] = true }
        if req.split { b["split"] = true }
        if !req.recent.isEmpty { b["recent"] = req.recent }
        if req.exactShift { b["exact_shift"] = true }
        if req.slips && req.exactShift { b["shift_slips"] = true }
        if req.slips && req.exactShift { b["mark_slips"] = true }
        if req.pauseLine { b["pause_line"] = true }
        if req.pauseShown { b["pause_shown"] = true }
        if !req.capsLock.isEmpty { b["caps"] = req.capsLock }
        if !req.capsLock.isEmpty && req.slips && req.exactShift { b["caps_slips"] = true }
        b["run_offset"] = req.runOffset
        if req.fieldBefore > 0 { b["field_before"] = req.fieldBefore }
        if !req.after.isEmpty { b["after"] = String(req.after) }
        if !req.against.isEmpty { b["against"] = req.against.map { [$0.at.lowerBound, $0.at.upperBound, $0.text] as [Any] } }
        if !req.hands.isEmpty { b["hands"] = runs(req.hands).map { [$0.start, $0.end, $0.hand.rawValue] as [Any] } }
        return b
    }

    static func runs(_ hands: [Int: Hand]) -> [(start: Int, end: Int, hand: Hand)] {
        var out: [(start: Int, end: Int, hand: Hand)] = []
        for i in hands.keys.sorted() {
            guard let h = hands[i] else { continue }
            if let l = out.last, l.end == i, l.hand == h {
                out[out.count - 1].end = i + 1
            } else {
                out.append((i, i + 1, h))
            }
        }
        return out
    }

    func decode(_ request: DecodeRequest, wait: TimeInterval, late: ((String) -> Void)?) -> String? {
        decode(request, wait: wait, late: late, final: nil)
    }

    func decode(_ request: DecodeRequest, wait: TimeInterval, late: ((String) -> Void)?,
                final: (([FinalWord]) -> Void)?) -> String? {
        let r = send(body("decode", request), wait: wait, late: late.map { cb in { [weak self] obj in
            self?.lastDecodeMs = obj["ms"] as? Double
            self?.lastDecodeBy = obj["by"] as? String
            if let t = obj["text"] as? String { cb(t) }
        } }, final: final)
        if let r {
            lastDecodeMs = r["ms"] as? Double
            lastDecodeBy = r["by"] as? String
        }
        return r?["text"] as? String
    }

    func alternatives(_ request: DecodeRequest, start: Int, end: Int, n: Int, wait: TimeInterval) -> [String]? {
        alternatives(request, start: start, end: end, n: n, wait: wait, late: nil)
    }

    func alternatives(_ request: DecodeRequest, start: Int, end: Int, n: Int, wait: TimeInterval,
                      late: (([String]) -> Void)?) -> [String]? {
        var b = body("alternatives", request)
        b["start"] = start
        b["end"] = end
        b["n"] = n
        let after = late.map { take in { (obj: [String: Any]) in if let a = obj["alternatives"] as? [String] { take(a) } } }
        return send(b, wait: wait, late: after)?["alternatives"] as? [String]
    }

    func runNext(_ request: DecodeRequest, shown: String, pinned: [Range<Int>], n: Int, wait: TimeInterval) -> [RunNextEntry]? {
        runNext(request, shown: shown, pinned: pinned, n: n, wait: wait, late: nil)
    }

    func runNext(_ request: DecodeRequest, shown: String, pinned: [Range<Int>], n: Int, wait: TimeInterval,
                 late: (([RunNextEntry]) -> Void)?) -> [RunNextEntry]? {
        var b = body("run_next", request)
        b["shown"] = shown
        b["pinned"] = pinned.map { [$0.lowerBound, $0.upperBound] }
        b["n"] = n
        let after = late.map { take in { (obj: [String: Any]) in
            if let changes = obj["changes"] as? [[String: Any]] { take(Self.runNextEntries(changes)) }
        } }
        guard let changes = send(b, wait: wait, late: after)?["changes"] as? [[String: Any]] else { return nil }
        return Self.runNextEntries(changes)
    }

    static func runNextEntries(_ changes: [[String: Any]]) -> [RunNextEntry] {
        var out: [RunNextEntry] = []
        for c in changes {
            guard let ws = c["words"] as? [[Any]], !ws.isEmpty else { continue }
            var words: [RunNextWord] = []
            for w in ws {
                guard w.count == 3, let a = (w[0] as? NSNumber)?.intValue, let e = (w[1] as? NSNumber)?.intValue,
                      let t = w[2] as? String, a >= 0, a < e else { words = []; break }
                words.append(RunNextWord(at: a..<e, text: t))
            }
            if !words.isEmpty { out.append(RunNextEntry(words: words, gap: (c["gap"] as? NSNumber)?.doubleValue ?? 0)) }
        }
        return out
    }

    func firstReading(_ request: DecodeRequest, start: Int, end: Int, done: @escaping (String?) -> Void) {
        var b = body("alternatives", request)
        b["start"] = start
        b["end"] = end
        b["n"] = 1
        if !ask(b, answer: { obj in done((obj["alternatives"] as? [String])?.first) }) { done(nil) }
    }

    func learn(text: String, corrected: [(Int, String)], ended: Bool, answered: @escaping (Int?) -> Void) -> Bool {
        let sent = askLearn(text, corrected, ended, answered: answered)
        lock.lock()
        learnKept.append((text, corrected, ended, sent && learnFromFile))
        while learnKept.count > Self.learnKeep {
            guard let e = learnKept.firstIndex(where: { $0.ended }), e < learnKept.count - 1 else {
                learnKept.removeFirst(learnKept.count - Self.learnKeep)
                break
            }
            learnKept.removeFirst(e + 1)
        }
        lock.unlock()
        return sent
    }

    var outstanding: Int { lock.lock(); defer { lock.unlock() }; return waiting.count }
    var learnKeptCount: Int { lock.lock(); defer { lock.unlock() }; return learnKept.count }
    var learnKeptEnds: [Bool] { lock.lock(); defer { lock.unlock() }; return learnKept.map { $0.ended } }

    static func aboveBody(_ send: AboveSend, app: String?, kind: String?) -> [String: Any] {
        var b: [String: Any] = ["op": "above", "text": send.text]
        if !send.before.isEmpty { b["before"] = send.before }
        if !send.after.isEmpty { b["after"] = send.after }
        if send.keepBox { b["keep_box"] = true }
        if let app { b["app"] = app }
        if let kind { b["context_kind"] = kind }
        if !send.chat.isEmpty { b["chat"] = send.chat }
        if !send.members.isEmpty { b["members"] = send.members }
        if !send.files.isEmpty { b["files"] = send.files }
        return b
    }

    func above(_ send: AboveSend, app: String?, kind: String?) {
        lock.lock()
        let off = aboveOff
        lock.unlock()
        guard !off else { return }
        _ = ask(Self.aboveBody(send, app: app, kind: kind)) { [weak self] obj in
            if obj["error"] as? String == "UnknownOp", let self {
                self.lock.lock()
                self.aboveOff = true
                self.lock.unlock()
            }
        }
    }

    func ahead(_ request: DecodeRequest, kind: String, app: String?) -> Bool {
        ask(withHosts(Self.aheadBody(request, kind: kind, app: app))) { _ in }
    }

    func aheadText(_ request: DecodeRequest, kind: String?, app: String?) -> Bool {
        lock.lock()
        let on = readyContextOn
        lock.unlock()
        guard on, !request.context.isEmpty else { return false }
        return ask(withHosts(Self.aheadTextBody(request, kind: kind, app: app))) { _ in }
    }

    static func aheadTextBody(_ request: DecodeRequest, kind: String?, app: String?) -> [String: Any] {
        var b = body("decode", request)
        if let kind { b["context_kind"] = kind }
        if let app { b["context_app"] = app }
        return b
    }

    static func aheadBody(_ request: DecodeRequest, kind: String, app: String?) -> [String: Any] {
        var b = body("decode", request)
        b["context"] = ""
        b["context_kind"] = kind
        if let app { b["context_app"] = app }
        return b
    }

    private func askLearn(_ text: String, _ corrected: [(Int, String)], _ ended: Bool,
                          answered: @escaping (Int?) -> Void) -> Bool {
        lock.lock()
        let off = learnOff
        lock.unlock()
        guard !off else { return false }
        let b: [String: Any] = ["op": "learn", "text": text, "corrected": corrected.map { [$0.0, $0.1] as [Any] },
                                "ended": ended]
        return ask(b) { [weak self] obj in
            if obj["error"] as? String == "UnknownOp", let self {
                self.lock.lock()
                self.learnOff = true
                self.lock.unlock()
            }
            answered(obj["learned"] as? Int)
        }
    }
}
