// The entry point: with no argument it is the app; with --on, --off, --status, --quit or --permission it asks the running app.
import Cocoa

func becomeDecoder(_ argv: [String]) -> Never {
    var attr: posix_spawnattr_t?
    var fa: posix_spawn_file_actions_t?
    posix_spawnattr_init(&attr)
    posix_spawn_file_actions_init(&fa)
    for fd: Int32 in [0, 1, 2] { posix_spawn_file_actions_addinherit_np(&fa, fd) }
    var all = sigset_t(), none = sigset_t()
    sigfillset(&all)
    sigemptyset(&none)
    posix_spawnattr_setsigdefault(&attr, &all)
    posix_spawnattr_setsigmask(&attr, &none)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETEXEC | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF
                                          | POSIX_SPAWN_SETSIGMASK))
    posix_spawnattr_set_qos_class_np(&attr, qos_class_self())
    typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    if let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") {
        _ = unsafeBitCast(f, to: Disclaim.self)(&attr, 1)
    }
    let cArgs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    var pid: pid_t = 0
    let err = posix_spawn(&pid, argv[0], &fa, &attr, cArgs, environ)
    let line = "SpawnError: the decoder's Python could not be started: \(String(cString: strerror(err)))\n"
    _ = line.withCString { write(2, $0, strlen($0)) }
    exit(127)
}

if CommandLine.arguments.count >= 3 && CommandLine.arguments[1] == "--decoder-process" {
    becomeDecoder(Array(CommandLine.arguments.dropFirst(2)))
}

let commands: Set<String> = ["--toggle", "--on", "--off", "--status", "--quit", "--permission", "--request-access", "--hand",
                             "--contacts", "--request-contacts"]
let args = Array(CommandLine.arguments.dropFirst())

func runCommand(_ cmd: String) -> Int32 {
    let deadline = Date().addingTimeInterval(1.7)
    switch Control.request(cmd, timeout: 1.0) {
    case let .answer(a):
        print(a)
        return 0
    case .noAnswer:
        let until = Date().addingTimeInterval(0.3)
        while Control.listening && Date() < until { usleep(20_000) }
        if Control.listening {
            FileHandle.standardError.write(Data("Naimer Keyboard is busy: the command waits for it\n".utf8))
            return 1
        }
    case .noCopy:
        break
    }
    if cmd == "--quit" { print("off"); return 0 }
    if cmd == "--hand" || cmd == "--contacts" || cmd == "--request-contacts" { print(""); return 0 }
    let want = cmd == "--toggle" ? "--on" : cmd
    if let a = deliver(want, for: max(0.2, deadline.timeIntervalSinceNow)) { print(a); return 0 }
    if want == "--on" && handOff(want) { print("on"); return 0 }
    FileHandle.standardError.write(Data("Naimer Keyboard did not answer\n".utf8))
    return 1
}

func deliver(_ cmd: String, for seconds: TimeInterval) -> String? {
    let deadline = Date().addingTimeInterval(seconds)
    var opened = Date.distantPast
    while Date() < deadline {
        guard Control.listening else {
            if Date().timeIntervalSince(opened) >= 1 { startApp(); opened = Date() }
            usleep(30_000)
            continue
        }
        switch Control.request(cmd, timeout: max(0.1, deadline.timeIntervalSinceNow)) {
        case let .answer(a):
            return a
        case .noAnswer:
            if Control.listening { return cmd == "--on" ? "on" : nil }
        case .noCopy:
            break
        }
    }
    return nil
}

func startApp() {
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", "-j", Bundle.main.bundleURL.path]
    open.standardOutput = FileHandle.nullDevice
    open.standardError = FileHandle.nullDevice
    do { try open.run() } catch {
        FileHandle.standardError.write(Data("could not start Naimer Keyboard\n".utf8))
    }
}

func handOff(_ cmd: String) -> Bool {
    var fa: posix_spawn_file_actions_t?
    var attr: posix_spawnattr_t?
    posix_spawn_file_actions_init(&fa)
    posix_spawnattr_init(&attr)
    defer { posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&attr) }
    for fd: Int32 in [0, 1, 2] { posix_spawn_file_actions_addopen(&fa, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0) }
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
    let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let argv: [UnsafeMutablePointer<CChar>?] = [strdup(exe), strdup("--deliver"), strdup(cmd), nil]
    defer { for a in argv { free(a) } }
    var pid: pid_t = 0
    return posix_spawn(&pid, exe, &fa, &attr, argv, environ) == 0
}

if let cmd = args.first {
    switch cmd {
    case _ where commands.contains(cmd):
        exit(runCommand(cmd))
    case "--deliver" where args.count == 2:
        exit(deliver(args[1], for: 15) == nil ? 1 : 0)
    default:
        if !cmd.hasPrefix("-psn") {
            FileHandle.standardError.write(Data("usage: Naimer Keyboard --toggle | --on | --off | --status | --permission\n".utf8))
            exit(2)
        }
    }
}

signal(SIGPIPE, SIG_IGN)
ServerDecoder.launcher = Bundle.main.executablePath
Log.url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/Naimer Keyboard/app.log")
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
