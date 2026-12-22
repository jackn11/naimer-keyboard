// The running app: the on/off state, the menu bar item shown while on, and the key engine.
import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var port: CFMessagePort?
    private var statusItem: NSStatusItem?
    private var engine: Engine?
    private var waitingForTrust: Timer?
    private var unlockObserver: NSObjectProtocol?
    private(set) var isOn = false
    private var toggle: DoubleTap?
    private lazy var contacts: ContactNames = {
        let d = UserDefaults.standard
        let c = ContactNames(book: ContactBook(), isOn: { d.object(forKey: "contacts") == nil || d.bool(forKey: "contacts") },
                             wasAnswered: { d.bool(forKey: "contactsAnswered") },
                             noteAnswered: { d.set(true, forKey: "contactsAnswered"); d.removeObject(forKey: "contactsAsked") },
                             give: { [weak self] in self?.engine?.giveNames($0) })
        c.onEvent = { Log.event($0, $1) }
        return c
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["layout": "qwerty", "decoder": "sent", "holdPinMs": 200,
                                                  "maxRewriteChars": 400, "rewriteWords": 50, "slips": true,
                                                  "chatNames": true, "wordDeleteByField": true])
        port = Control.serve { [weak self] cmd in self?.command(cmd) ?? "off" }
        Log.event("app-started", [("trusted", Permission.trusted ? 1 : 0)])
        let t = DoubleTap({ [weak self] in
            guard let self else { return }
            self.choose(!self.isOn)
        }, thrice: { [weak self] in self?.changeKeys() })
        t.start()
        toggle = t
        onTrustLost = { [weak self] in self?.toggle?.start() }
        showItem(true)
        if Self.chosenOn { startOn() }
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        signal(SIGTERM, SIG_IGN)
        term.setEventHandler { [weak self] in self?.quit() }
        term.resume()
        termSource = term
    }
    private var termSource: DispatchSourceSignal?

    private func command(_ cmd: String) -> String {
        switch cmd {
        case "--on": choose(true)
        case "--off": choose(false)
        case "--toggle": choose(!isOn)
        case "--quit":
            DispatchQueue.main.async { self.quit() }
            return "off"
        case "--permission":
            return Permission.trusted ? "trusted" : "not trusted"
        case "--hand":
            return engine?.handState ?? ""
        case "--request-access":
            Log.event("access-requested")
            return Permission.request() ? "trusted" : "asked"
        case "--contacts":
            CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            lookAtContacts(asking: false)
            return contacts.state.rawValue
        case "--request-contacts":
            CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
            return contacts.request() ? "asked" : contacts.state.rawValue
        default: break
        }
        return isOn ? "on" : "off"
    }

    static var chosenOn: Bool {
        let d = UserDefaults.standard
        return d.object(forKey: "keyboardOn") == nil || d.bool(forKey: "keyboardOn")
    }

    func choose(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "keyboardOn")
        if !on {
            waitingForTrust?.invalidate()
            waitingForTrust = nil
        }
        setOn(on)
        refreshItem()
    }

    private func startOn() {
        if Permission.trusted {
            setOn(true)
            return
        }
        Log.event("on-at-start-waits-for-trust")
        waitingForTrust?.invalidate()
        waitingForTrust = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            guard let self, Self.chosenOn, !self.isOn else {
                t.invalidate()
                self?.waitingForTrust = nil
                return
            }
            if Permission.trusted {
                t.invalidate()
                self.waitingForTrust = nil
                self.setOn(true)
            }
            self.refreshItem()
        }
    }

    private func setOn(_ on: Bool) {
        guard on != isOn else { return }
        if on {
            guard Permission.trusted else {
                Log.event("on-refused-not-trusted")
                waitForTrust()
                return
            }
            let e = engine ?? Engine()
            engine = e
            e.onDecoderFailed = { [weak self] in
                guard let self, self.isOn else { return }
                Log.event("off-decoder-not-ready")
                self.setOn(false)
                Banner.show("Naimer Keyboard is off", "its model did not load")
            }
            e.onModel = { [weak self] up in
                guard let self, self.isOn else { return }
                self.showLoading(!up)
                if up { self.lookAtContacts() }
            }
            e.onTrustLost = { [weak self] in self?.trustLost() }
            e.onHandOff = { [weak self] in
                guard let self, self.isOn else { return }
                Log.event("off-left-option-hand-alone")
                self.setOn(false)
            }
            guard e.start() else {
                Log.event("on-failed")
                retryAtUnlock()
                return
            }
            stopRetry()
            isOn = true
            showItem(true)
            showLoading(!e.modelUp)
            trustWatch = Timer.scheduledTimer(withTimeInterval: Self.trustEvery, repeats: true) { [weak self] _ in
                guard let self, self.isOn else { return }
                if Permission.trusted { self.lookAtContacts() } else { self.trustLost() }
            }
            lookAtContacts()
            Log.event("on")
        } else {
            waitingForTrust?.invalidate()
            waitingForTrust = nil
            trustWatch?.invalidate()
            trustWatch = nil
            stopRetry()
            engine?.stop()
            isOn = false
            showItem(false)
            Log.event("off")
        }
    }

    private func lookAtContacts(asking: Bool = true) {
        contacts.look(takes: isOn && engine?.takesNames == true, quiet: { [weak self] in asking && self?.engine?.mayAsk == true })
    }

    private func changeKeys() {
        let all = Keys.map.hand != .all
        Keys.keep(all: all)
        setOn(false)
        Keys.map = Keys.chosen()
        Log.event("keys-changed", [("keys", Double(Keys.map.homeKeys.count))])
        Banner.show(all ? "26 keys" : Keys.map.hand == nil ? "10 keys" : "One hand", "Naimer Keyboard", seconds: 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.choose(true) }
    }

    private func waitForTrust() {
        waitingForTrust?.invalidate()
        var tries = 0
        waitingForTrust = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            tries += 1
            if Permission.trusted {
                t.invalidate()
                self?.waitingForTrust = nil
                self?.setOn(true)
            } else if tries >= 60 {
                t.invalidate()
                self?.waitingForTrust = nil
            }
        }
    }

    private func retryAtUnlock() {
        guard unlockObserver == nil else { return }
        unlockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isOn else { return }
            self.stopRetry()
            Log.event("on-retried-at-unlock")
            self.setOn(true)
        }
    }

    private func stopRetry() {
        if let o = unlockObserver { DistributedNotificationCenter.default().removeObserver(o) }
        unlockObserver = nil
    }

    private func trustLost() {
        guard isOn else { return }
        Log.event("off-not-trusted")
        setOn(false)
        Banner.show("Naimer Keyboard is off", "it no longer has the Accessibility permission")
        onTrustLost?()
    }
    private var trustWatch: Timer?
    static let trustEvery: TimeInterval = 2
    var onTrustLost: (() -> Void)?

    private func showLoading(_ loading: Bool) {
        modelLoading = loading
        refreshItem()
    }
    private var modelLoading = false

    private func showItem(_ on: Bool) {
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.font = NSFont.menuBarFont(ofSize: 0)
            let menu = NSMenu()
            menu.autoenablesItems = false
            let said = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            said.isEnabled = false
            said.tag = 1
            let onItem = NSMenuItem(title: "On", action: #selector(menuOn), keyEquivalent: "")
            onItem.target = self
            onItem.tag = 2
            let offItem = NSMenuItem(title: "Off", action: #selector(menuOff), keyEquivalent: "")
            offItem.target = self
            offItem.tag = 3
            menu.addItem(said)
            menu.addItem(.separator())
            menu.addItem(onItem)
            menu.addItem(offItem)
            item.menu = menu
            statusItem = item
        }
        if !on { modelLoading = false }
        refreshItem()
    }

    private func refreshItem() {
        guard let item = statusItem else { return }
        let waits = !isOn && waitingForTrust != nil && !Permission.trusted
        let said = isOn ? (modelLoading ? "Naimer Keyboard is on: its model is loading" : "Naimer Keyboard is on")
            : waits ? "Naimer Keyboard is off until it has the Accessibility permission" : "Naimer Keyboard is off"
        item.button?.attributedTitle = NSAttributedString(string: isOn && modelLoading ? "N…" : "N", attributes: [
            .font: NSFont.menuBarFont(ofSize: 0),
            .foregroundColor: isOn ? NSColor.labelColor : NSColor.tertiaryLabelColor])
        item.button?.toolTip = said
        item.menu?.item(withTag: 1)?.title = said
        item.menu?.item(withTag: 2)?.state = isOn ? .on : .off
        item.menu?.item(withTag: 3)?.state = isOn ? .off : .on
    }

    @objc private func menuOn() { choose(true) }
    @objc private func menuOff() { choose(false) }

    private func quit() {
        engine?.stop()
        engine?.shutdown()
        Log.event("quit")
        Log.drain()
        exit(0)
    }
}
