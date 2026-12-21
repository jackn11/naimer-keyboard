// The keyboard event tap: sees each key before the app in front, and passes it on, swallows it or types a correction.
import Cocoa
import CoreGraphics

public struct TapKey {
    public let keyCode: UInt16
    public let flags: CGEventFlags
    public let isRepeat: Bool
    public let time: TimeInterval
    public init(keyCode: UInt16, flags: CGEventFlags, isRepeat: Bool,
                time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.keyCode = keyCode
        self.flags = flags
        self.isRepeat = isRepeat
        self.time = time
    }
}

public enum TapAction {
    case pass
    case swallow
    case replace(deleteCount: Int, text: String)
    case replaceThenPass(deleteCount: Int, text: String)
    case replaceClearingSuggestion(deleteCount: Int, text: String)
    case replaceClearingSuggestionThenPass(deleteCount: Int, text: String)
}

public struct PlannedKey: Equatable {
    public let keyCode: UInt16
    public let down: Bool
    public let shift: Bool
    public let text: [UInt16]?
    public init(keyCode: UInt16, down: Bool, shift: Bool, text: [UInt16]?) {
        self.keyCode = keyCode
        self.down = down
        self.shift = shift
        self.text = text
    }
}

public final class KeyTap {
    public static let backspaceKeyCode: UInt16 = 51
    public static let forwardDeleteKeyCode: UInt16 = 117
    public static let returnKeyCode: UInt16 = 36
    public static let tabKeyCode: UInt16 = 48
    public static let maxUnitsPerEvent = 20
    static let ownTag: Int64 = 0x486F_6D65_526F_77
    static let modifierFlags: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskAlphaShift,
                                              .maskSecondaryFn, .maskNumericPad, .maskHelp]
    static let keypadKeyCodes: Set<UInt16> = [65, 67, 69, 71, 75, 76, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92]

    private let onKey: (TapKey) -> TapAction
    private let onBreak: (String) -> Void
    public var onKeyUp: ((UInt16, TimeInterval) -> Void)?
    public var onModifier: ((UInt16, UInt64, TimeInterval) -> Void)?
    public var remap: ((UInt16, CGEventFlags) -> UInt16?)?
    static func canBecome(_ to: UInt16) -> Bool { to == returnKeyCode || to == tabKeyCode }
    public var clearEachBackspace = false
    public var mark: Character?
    public var trusted: () -> Bool = { AXIsProcessTrusted() }
    private var port: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private let eventSource: CGEventSource?
    private var layout: [Character: UInt16] = [:]
    private var own = OwnEvents()
    private var upSwallowed = Set<UInt16>()
    private var remapped: [UInt16: UInt16] = [:]

    public init(onKey: @escaping (TapKey) -> TapAction, onBreak: @escaping (String) -> Void) {
        self.onKey = onKey
        self.onBreak = onBreak
        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0
        let all: CGEventFilterMask = [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents]
        source?.setLocalEventsFilterDuringSuppressionState(all, state: .eventSuppressionStateSuppressionInterval)
        source?.setLocalEventsFilterDuringSuppressionState(all, state: .eventSuppressionStateRemoteMouseDrag)
        eventSource = source
    }

    deinit { stop() }

    public var isRunning: Bool {
        guard let port else { return false }
        return CGEvent.tapIsEnabled(tap: port)
    }

    public var ownInFlight: Int { own.count }

    public var sinceOwn: TimeInterval {
        own.last == 0 ? .infinity : Double(DispatchTime.now().uptimeNanoseconds &- own.last) / 1e9
    }

    public func start() -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        if port != nil { return isRunning }
        guard AXIsProcessTrusted() else { return false }
        var mask: CGEventMask = 0
        for type in [CGEventType.keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown] {
            mask |= CGEventMask(1) << CGEventMask(type.rawValue)
        }
        if onModifier != nil { mask |= CGEventMask(1) << CGEventMask(CGEventType.flagsChanged.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask,
                                          callback: keyTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        port = tap
        layout = KeyTap.layoutKeys(source: eventSource)
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        runLoopSource = source
        CGEvent.tapEnable(tap: tap, enable: true)
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                           object: nil, queue: .main) { [weak self] _ in
            self?.onBreak("app")
        }))
        let distributed: NotificationCenter = DistributedNotificationCenter.default()
        let layoutChanged = Notification.Name("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged")
        observers.append((distributed, distributed.addObserver(forName: layoutChanged, object: nil,
                                                               queue: .main) { [weak self] _ in
            guard let self else { return }
            self.layout = KeyTap.layoutKeys(source: self.eventSource)
        }))
        return true
    }

    public func stop() {
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        port = nil
        runLoopSource = nil
        own.forget()
        upSwallowed.removeAll()
    }

    public func correct(deleteCount: Int, text: String, clearingSuggestion: Bool = false) {
        guard port != nil else { return }
        post(KeyTap.plan(deleteCount: deleteCount, text: text, clearingSuggestion: clearingSuggestion,
                         clearEach: clearEachBackspace, mark: mark, keyFor: keyFor))
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let passed = Unmanaged.passUnretained(event)
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            own.forget()
            upSwallowed.removeAll()
            remapped.removeAll()
            guard trusted() else {
                onBreak("trust-lost")
                return passed
            }
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            onBreak("tap-reenabled")
            return passed
        case .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            break
        case .flagsChanged:
            onModifier?(UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)), event.flags.rawValue,
                        KeyTap.time(of: event))
            return passed
        default:
            return passed
        }
        let now = DispatchTime.now().uptimeNanoseconds
        if event.getIntegerValueField(.eventSourceUserData) == KeyTap.ownTag {
            own.seen(at: now)
            return passed
        }
        if own.count > 0 { own.check(pressed: UInt64(max(0, KeyTap.time(of: event)) * 1e9), now: now) }
        if type != .keyDown && type != .keyUp {
            onBreak("mouse")
            return passInOrder(event)
        }
        var code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        if let to = type == .keyUp ? remapped.removeValue(forKey: code)
            : remapped[code] ?? (event.getIntegerValueField(.keyboardEventAutorepeat) != 0 ? nil
                                 : remap?(code, event.flags).flatMap({ KeyTap.canBecome($0) ? $0 : nil })) {
            if type == .keyDown { remapped[code] = to }
            KeyTap.become(event, to)
            code = to
        }
        if type == .keyUp {
            onKeyUp?(code, KeyTap.time(of: event))
            if upSwallowed.remove(code) != nil { return nil }
            return passInOrder(event)
        }
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let deleteCount: Int, text: String, clearing: Bool, thenPass: Bool
        switch onKey(TapKey(keyCode: code, flags: event.flags, isRepeat: isRepeat, time: KeyTap.time(of: event))) {
        case .pass:
            upSwallowed.remove(code)
            return passInOrder(event)
        case .swallow:
            if !isRepeat { upSwallowed.insert(code) }
            return nil
        case .replace(let d, let t): (deleteCount, text, clearing, thenPass) = (d, t, false, false)
        case .replaceThenPass(let d, let t): (deleteCount, text, clearing, thenPass) = (d, t, false, true)
        case .replaceClearingSuggestion(let d, let t): (deleteCount, text, clearing, thenPass) = (d, t, true, false)
        case .replaceClearingSuggestionThenPass(let d, let t): (deleteCount, text, clearing, thenPass) = (d, t, true, true)
        }
        if thenPass {
            upSwallowed.remove(code)
        } else if !isRepeat {
            upSwallowed.insert(code)
        }
        post(KeyTap.plan(deleteCount: deleteCount, text: text, clearingSuggestion: clearing, clearEach: clearEachBackspace,
                         mark: mark, keyFor: keyFor))
        return thenPass ? passInOrder(event) : nil
    }

    static func become(_ event: CGEvent, _ to: UInt16) {
        event.setIntegerValueField(.keyboardEventKeycode, value: Int64(to))
        if to == returnKeyCode { event.keyboardSetUnicodeString(stringLength: 1, unicodeString: [13]) }
        if to == tabKeyCode {
            event.keyboardSetUnicodeString(stringLength: 1, unicodeString: [event.flags.contains(.maskShift) ? 25 : 9])
        }
    }

    private func passInOrder(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard own.count > 0, let copy = event.copy() else { return Unmanaged.passUnretained(event) }
        copy.setIntegerValueField(.eventSourceUserData, value: KeyTap.ownTag)
        own.posted(at: DispatchTime.now().uptimeNanoseconds)
        copy.post(tap: .cgSessionEventTap)
        return nil
    }

    private func post(_ keys: [PlannedKey]) {
        for key in keys {
            guard let event = KeyTap.event(for: key, source: eventSource) else { continue }
            own.posted(at: DispatchTime.now().uptimeNanoseconds)
            event.post(tap: .cgSessionEventTap)
        }
    }

    public static func event(for key: PlannedKey, source: CGEventSource?) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: key.keyCode, keyDown: key.down) else {
            return nil
        }
        var flags = event.flags.subtracting(modifierFlags)
        if key.shift { flags.insert(.maskShift) }
        event.flags = flags
        if let text = key.text {
            text.withUnsafeBufferPointer {
                event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
            }
        }
        event.setIntegerValueField(.eventSourceUserData, value: ownTag)
        return event
    }

    static func time(of event: CGEvent) -> TimeInterval {
        NSEvent(cgEvent: event)?.timestamp ?? ProcessInfo.processInfo.systemUptime
    }

    private func keyFor(_ character: Character) -> (keyCode: UInt16, shift: Bool)? {
        KeyTap.key(for: character, in: layout)
    }

    public static func plan(deleteCount: Int, text: String, clearingSuggestion: Bool = false, clearEach: Bool = false,
                            mark: Character? = nil,
                            keyFor: (Character) -> (keyCode: UInt16, shift: Bool)?) -> [PlannedKey] {
        var keys: [PlannedKey] = []
        var backspaces = max(0, deleteCount)
        let marked = clearingSuggestion && mark != nil && backspaces > 0
        if marked, let mark {
            let units = Array(String(mark).utf16)
            keys.append(PlannedKey(keyCode: 0, down: true, shift: false, text: units))
            keys.append(PlannedKey(keyCode: 0, down: false, shift: false, text: units))
            backspaces += 1
        } else if clearingSuggestion {
            keys.append(PlannedKey(keyCode: forwardDeleteKeyCode, down: true, shift: false, text: nil))
            keys.append(PlannedKey(keyCode: forwardDeleteKeyCode, down: false, shift: false, text: nil))
        }
        for i in 0..<backspaces {
            if clearingSuggestion && clearEach && !marked && i > 0 {
                keys.append(PlannedKey(keyCode: forwardDeleteKeyCode, down: true, shift: false, text: nil))
                keys.append(PlannedKey(keyCode: forwardDeleteKeyCode, down: false, shift: false, text: nil))
            }
            keys.append(PlannedKey(keyCode: backspaceKeyCode, down: true, shift: false, text: nil))
            keys.append(PlannedKey(keyCode: backspaceKeyCode, down: false, shift: false, text: nil))
        }
        for character in text {
            var code: UInt16 = 0
            var shift = false
            let chunks: [[UInt16]]
            switch character {
            case "\n", "\r", "\r\n":
                code = returnKeyCode
                chunks = [[13]]
            case "\t":
                code = tabKeyCode
                chunks = [[9]]
            default:
                if let key = keyFor(character) {
                    code = key.keyCode
                    shift = key.shift
                }
                chunks = split(Array(String(character).utf16))
            }
            for chunk in chunks {
                keys.append(PlannedKey(keyCode: code, down: true, shift: shift, text: chunk))
                keys.append(PlannedKey(keyCode: code, down: false, shift: shift, text: chunk))
            }
        }
        return keys
    }

    public static func split(_ units: [UInt16]) -> [[UInt16]] {
        var chunks: [[UInt16]] = []
        var start = 0
        while start < units.count {
            var end = min(start + maxUnitsPerEvent, units.count)
            if end < units.count && UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
            chunks.append(Array(units[start..<end]))
            start = end
        }
        return chunks
    }

    public static func key(for character: Character, in layout: [Character: UInt16]) -> (keyCode: UInt16, shift: Bool)? {
        if let code = layout[character] { return (code, false) }
        let lower = String(character).lowercased()
        if lower != String(character), lower.count == 1, let small = lower.first, let code = layout[small] {
            return (code, true)
        }
        return nil
    }

    public static func layoutKeys(source: CGEventSource?) -> [Character: UInt16] {
        var map: [Character: UInt16] = [:]
        for code in UInt16(0)..<128 where !keypadKeyCodes.contains(code) {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) else { continue }
            var length = 0
            var units = [UniChar](repeating: 0, count: 4)
            event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &units)
            guard length > 0 else { continue }
            let string = String(utf16CodeUnits: units, count: length)
            guard string.count == 1, let character = string.first,
                  character == " " || character.isLetter || character.isNumber || character.isPunctuation
                    || character.isSymbol else { continue }
            if map[character] == nil { map[character] = code }
        }
        return map
    }
}

private func keyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                            refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<KeyTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
