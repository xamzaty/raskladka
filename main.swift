// Raskladka — tiny Punto Switcher for macOS.
// Auto-fixes words typed in the wrong layout on Space/Enter; double Shift converts the
// current/last word by hand (and, right after an auto-fix, reverts it and remembers the word).
import AppKit
import Carbon
import ServiceManagement

struct Key: Equatable { let code: UInt16; let mods: UInt32 }  // mods: Carbon modifier byte (shift=2, caps=4)

final class Layout {
    let src: TISInputSource, id: String, lang: String
    private let data: Data
    init?(_ src: TISInputSource) {
        guard let p = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        self.src = src
        data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
        id = Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(src, kTISPropertyInputSourceID)).takeUnretainedValue() as String
        let langs = TISGetInputSourceProperty(src, kTISPropertyInputSourceLanguages)
            .map { Unmanaged<CFArray>.fromOpaque($0).takeUnretainedValue() as! [String] } ?? []
        lang = langs.first ?? "en"
    }
    func char(_ k: Key) -> String {
        var dead: UInt32 = 0, len = 0
        var buf = [UniChar](repeating: 0, count: 4)
        data.withUnsafeBytes { raw in
            _ = UCKeyTranslate(raw.baseAddress!.assumingMemoryBound(to: UCKeyboardLayout.self), k.code,
                               UInt16(kUCKeyActionDown), k.mods, UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &buf)
        }
        return String(utf16CodeUnits: buf, count: len)
    }
    func text(_ keys: [Key]) -> String { keys.map(char).joined() }
}

enum Brain {
    static let spell = NSSpellChecker.shared
    static func valid(_ w: String, _ lang: String) -> Bool {
        spell.checkSpelling(of: w, startingAt: 0, language: lang, wrap: false,
                            inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }
    static let wordChars = CharacterSet.letters.union(CharacterSet(charactersIn: "-'’"))
    static func core(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet.letters.inverted) }
    // ponytail: vowel heuristic only for words no dictionary knows; swap for bigram stats if it misfires.
    static func garbage(_ w: String) -> Bool {
        let vowels = Set("aeiouyаеёиоуыэюяAEIOUYАЕЁИОУЫЭЮЯ")
        var run = 0, maxRun = 0, hasVowel = false
        for c in w { if vowels.contains(c) { hasVowel = true; run = 0 } else { run += 1; maxRun = max(maxRun, run) } }
        return w.count >= 4 && (!hasVowel || maxRun >= 5)
    }
    // Spellcheckers accept any single letter, so one-letter words are checked against real ones.
    static let singles: [String: Set<String>] = ["en": ["a", "i"], "ru": Set("авикосуяж".map(String.init))]
    static func word(_ w: String, _ lang: String) -> Bool {
        w.count == 1 ? singles[lang]?.contains(w.lowercased()) ?? true : valid(w, lang)
    }
    /// Returns the layout the keys were meant for, or nil if the current one is fine.
    static func better(_ keys: [Key], cur: Layout, all: [Layout], exceptions: Set<String>) -> Layout? {
        let typed = cur.text(keys), w = core(typed)
        // Inner punctuation is allowed: on Latin keys `,` `.` `;` `[` are Russian б ю ж х.
        guard w.count >= 2, !exceptions.contains(typed.lowercased()),
              !typed.unicodeScalars.contains(where: CharacterSet.decimalDigits.contains) else { return nil }
        if w.unicodeScalars.allSatisfy(wordChars.contains) && word(w, cur.lang) { return nil }
        let alts = all.filter { $0.id != cur.id }.map { ($0, core($0.text(keys))) }
            .filter { $0.1.count >= 2 && $0.1.unicodeScalars.allSatisfy(wordChars.contains) }
        if let hit = alts.first(where: { word($0.1, $0.0.lang) }) { return hit.0 }
        if garbage(w), let hit = alts.first(where: { $0.1.count >= 4 && !garbage($0.1) }) { return hit.0 }
        return nil
    }
}

final class Switcher {
    static let magic: Int64 = 0x5241534B  // marks our own synthetic events
    var layouts: [Layout] = []
    var buf: [Key] = []
    // last finished word (before Space), the layout it was auto-fixed from, the layout it ended up in
    var last: (keys: [Key], auto: Layout?, typedIn: Layout?) = ([], nil, nil)
    var lastShift = 0.0, keySinceShift = true
    var enabled = true
    var exceptions = Set(UserDefaults.standard.stringArray(forKey: "exceptions") ?? [])
    let source = CGEventSource(stateID: .privateState)

    init() {
        reload()
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
                                                            object: nil, queue: .main) { [weak self] _ in self?.reload() }
    }
    func reload() {
        let filter = [kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource!,
                      kTISPropertyInputSourceIsSelectCapable: true] as CFDictionary
        let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] ?? []
        layouts = list.compactMap(Layout.init)
    }
    var current: Layout? {
        let src = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
        let id = Unmanaged<CFString>.fromOpaque(TISGetInputSourceProperty(src, kTISPropertyInputSourceID)).takeUnretainedValue() as String
        return layouts.first { $0.id == id }
    }
    func next(after l: Layout) -> Layout? {
        guard let i = layouts.firstIndex(where: { $0.id == l.id }), layouts.count > 1 else { return nil }
        return layouts[(i + 1) % layouts.count]
    }

    // MARK: event tap
    func handle(_ type: CGEventType, _ e: CGEvent) -> CGEvent? {
        guard enabled, e.getIntegerValueField(.eventSourceUserData) != Self.magic else { return e }
        switch type {
        case .leftMouseDown, .rightMouseDown: reset()
        case .flagsChanged:
            let code = UInt16(e.getIntegerValueField(.keyboardEventKeycode))
            guard code == 56 || code == 60 else { lastShift = 0; return e }
            let others: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
            guard e.flags.contains(.maskShift), e.flags.isDisjoint(with: others) else { return e }
            let now = ProcessInfo.processInfo.systemUptime
            if !keySinceShift && now - lastShift < 0.35 { lastShift = 0; manual() } else { lastShift = now }
            keySinceShift = false
        case .keyDown:
            keySinceShift = true
            let code = UInt16(e.getIntegerValueField(.keyboardEventKeycode))
            if !e.flags.isDisjoint(with: [.maskCommand, .maskControl, .maskAlternate]) { reset(); return e }
            switch code {
            case 49, 36, 76: return boundary(e, space: code == 49)  // space, return, keypad enter
            case 51: if buf.popLast() == nil { reset() }; return e   // backspace
            default: break
            }
            var mods: UInt32 = 0
            if e.flags.contains(.maskShift) { mods |= 2 }
            if e.flags.contains(.maskAlphaShift) { mods |= 4 }
            let k = Key(code: code, mods: mods)
            guard let s = current?.char(k).unicodeScalars.first, s.value >= 0x21, s.value != 0x7F, s.value < 0xF700
            else { reset(); return e }  // arrows, tab, esc, F-keys…
            buf.append(k)
        default: break
        }
        return e
    }

    func reset() { buf = []; last = ([], nil, nil) }

    func boundary(_ e: CGEvent, space: Bool) -> CGEvent? {
        guard let cur = current else { reset(); return e }
        guard let fix = commit(cur: cur, space: space) else { return e }
        retype(erase: fix.erase, text: fix.text, switchTo: fix.to)
        e.setIntegerValueField(.eventSourceUserData, value: Self.magic)
        e.post(tap: .cghidEventTap)  // re-send Space/Enter after the fixed word
        return nil
    }

    /// Decides what to fix when a word ends and updates the word state. Posts nothing.
    func commit(cur: Layout, space: Bool) -> (erase: Int, text: String, to: Layout)? {
        defer { buf = [] }
        guard !buf.isEmpty else { last = ([], nil, nil); return nil }
        let to = Brain.better(buf, cur: cur, all: layouts, exceptions: exceptions), final = to ?? cur
        var erase = 0, text = ""
        if let to { erase = buf.count; text = to.text(buf) }
        // A lone letter is ambiguous (b/и, z/я): fix it only once the next word tells the language.
        if last.keys.count == 1, let l = last.typedIn, l.id != final.id, buf.count >= 2,
           to != nil || Brain.word(Brain.core(cur.text(buf)), cur.lang),
           !Brain.word(l.text(last.keys), l.lang), Brain.word(final.text(last.keys), final.lang) {
            erase = buf.count + 2
            text = final.text(last.keys) + " " + final.text(buf)
        }
        guard erase > 0 else { last = (space ? buf : [], nil, cur); return nil }
        last = (space ? buf : [], to == nil ? nil : cur, final)
        return (erase, text, final)
    }

    func manual() {
        guard let cur = current else { return }
        if !buf.isEmpty {
            guard let to = next(after: cur) else { return }
            retype(erase: buf.count, text: to.text(buf), switchTo: to)  // buf stays valid: it holds key codes
        } else if !last.keys.isEmpty {
            let to: Layout
            if let orig = last.auto {  // undo an auto-fix and never repeat it for this word
                to = orig
                exceptions.insert(orig.text(last.keys).lowercased())
                UserDefaults.standard.set(Array(exceptions), forKey: "exceptions")
            } else { guard let n = next(after: cur) else { return }; to = n }
            retype(erase: last.keys.count + 1, text: to.text(last.keys) + " ", switchTo: to)
            last.auto = nil; last.typedIn = to
        }
    }

    func retype(erase n: Int, text: String, switchTo: Layout) {
        func post(_ code: CGKeyCode, _ str: String? = nil) {
            for down in [true, false] {
                guard let ev = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
                ev.flags = []
                if let str { ev.keyboardSetUnicodeString(stringLength: str.utf16.count, unicodeString: Array(str.utf16)) }
                ev.setIntegerValueField(.eventSourceUserData, value: Self.magic)
                ev.post(tap: .cghidEventTap)
            }
        }
        for _ in 0..<n { post(51) }
        for c in text { post(0, String(c)) }
        TISSelectInputSource(switchTo.src)
    }
}

// MARK: self-test (run: Raskladka --selftest)
func selftest() {
    let sw = Switcher()
    guard let en = sw.layouts.first(where: { $0.lang == "en" }), let ru = sw.layouts.first(where: { $0.lang == "ru" })
    else { print("need EN + RU layouts enabled"); exit(1) }
    func reverse(_ l: Layout) -> [String: Key] {
        var r: [String: Key] = [:]
        for code in UInt16(0)..<128 { for m: UInt32 in [0, 2] { let k = Key(code: code, mods: m); if r[l.char(k)] == nil { r[l.char(k)] = k } } }
        return r
    }
    let revEN = reverse(en), revRU = reverse(ru)
    func keys(_ s: String, _ l: Layout? = nil) -> [Key] {
        let rev = l?.lang == "ru" ? revRU.merging(revEN) { a, _ in a } : revEN.merging(revRU) { a, _ in a }
        return s.map { rev[String($0)]! }
    }
    func check(_ typed: String, _ cur: Layout, _ want: String?, except: Set<String> = []) {
        let to = Brain.better(keys(typed), cur: cur, all: [en, ru], exceptions: except)
        let got = to?.text(keys(typed))
        print(got == want ? "ok  " : "FAIL", typed, "→", got ?? "(keep)")
        if got != want { exit(1) }
    }
    check("ghbdtn", en, "привет"); check("Ghbdtn", en, "Привет"); check("yt", en, "не")
    check("ghbdtn?", en, "привет?"); check("cjdtncrbq", en, "советский")
    check("hello", en, nil); check("ok", en, nil); check("github", en, nil); check("src", en, nil); check("ctx", en, nil, except: ["ctx"])
    check("hello", ru, "hello"); check("ghbdtn", ru, nil)
    check("nt,z", en, "тебя"); check("k.,k.!", en, "люблю!"); check("whats", en, nil); check("name?", en, nil)
    check("Z", en, nil); check("b", en, nil)  // lone letters wait for the next word
    // Whole phrase: the user presses keys for each intended word, the layout follows our switches.
    func phrase(_ intended: String, start: Layout) {
        var cur = start, doc = ""
        for w in intended.split(separator: " ").map(String.init) {
            let isRU = w.unicodeScalars.contains { (0x400...0x4FF).contains($0.value) }
            sw.buf = keys(w, isRU ? ru : en)
            doc += cur.text(sw.buf)
            if let fix = sw.commit(cur: cur, space: true) { doc.removeLast(fix.erase); doc += fix.text; cur = fix.to }
            doc += " "
        }
        let got = doc.trimmingCharacters(in: .whitespaces)
        print(got == intended ? "ok  " : "FAIL", "phrase →", got)
        if got != intended { exit(1) }
    }
    phrase("Я тебя люблю!", start: en); phrase("I love you", start: ru)
    phrase("привет! whats your name? Что делаешь? I love you друг мой! hello! Я тебя люблю!", start: en)
    let t0 = Date(); for _ in 0..<100 { _ = Brain.better(keys("cjdtncrbq"), cur: en, all: [en, ru], exceptions: []) }
    print(String(format: "decision: %.2f ms", Date().timeIntervalSince(t0) * 10))
    exit(0)
}

// MARK: app
final class App: NSObject, NSApplicationDelegate {
    let sw = Switcher()
    var item: NSStatusItem!
    var tap: CFMachPort?

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "Raskladka")
        let menu = NSMenu()
        menu.addItem(withTitle: "Включено", action: #selector(toggle), keyEquivalent: "").state = .on
        menu.addItem(withTitle: "Запускать при входе", action: #selector(login), keyEquivalent: "").state =
            SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(withTitle: "Забыть исключения", action: #selector(forget), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Выход", action: #selector(NSApp.terminate), keyEquivalent: "q")
        item.menu = menu
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        startTap()
    }

    func startTap() {
        let mask = [CGEventType.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]
            .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: mask, callback: { _, type, e, ctx in
            let app = Unmanaged<App>.fromOpaque(ctx!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = app.tap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(e)
            }
            return app.sw.handle(type, e).map { Unmanaged.passUnretained($0) }
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else {  // no Accessibility permission yet — retry until granted
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.startTap() }
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    }

    @objc func toggle(_ m: NSMenuItem) {
        sw.enabled.toggle(); sw.reset(); m.state = sw.enabled ? .on : .off
        item.button?.appearsDisabled = !sw.enabled
    }
    @objc func login(_ m: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSLog("login item: \(error)") }
        m.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
    @objc func forget() { sw.exceptions = []; UserDefaults.standard.removeObject(forKey: "exceptions") }
}

if CommandLine.arguments.contains("--selftest") { selftest() }
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
