// Key codes, the layouts and the home-row scheme (the same table as the decoder's keymap.py).
import Foundation

struct Modifiers: OptionSet, Hashable {
    let rawValue: Int
    static let shift = Modifiers(rawValue: 1)
    static let control = Modifiers(rawValue: 2)
    static let option = Modifiers(rawValue: 4)
    static let command = Modifiers(rawValue: 8)
    static let capsLock = Modifiers(rawValue: 16)
    static let function = Modifiers(rawValue: 32)
    static let shortcut: Modifiers = [.control, .option, .command]
}

struct KeyInput {
    var keyCode: UInt16
    var modifiers: Modifiers = []
    var character: Character?
    var hand: Hand? = nil
    var run: Int? = nil
}

enum Keys {
    static let backspace: UInt16 = 51
    static let forwardDelete: UInt16 = 117
    static let leftShift: UInt16 = 56
    static let rightShift: UInt16 = 60
    static let leftShiftBit: UInt64 = 0x2
    static let rightShiftBit: UInt64 = 0x4
    static let returnKey: UInt16 = 36
    static let tab: UInt16 = 48
    static let tilde: UInt16 = 50
    static func leftAlone(_ code: UInt16, shortcut: Bool) -> UInt16? {
        if shortcut { return nil }
        switch code {
        case tab: return returnKey
        case tilde: return tab
        default: return nil
        }
    }
    static let escape: UInt16 = 53
    static let keypadEnter: UInt16 = 76
    static let space: UInt16 = 49
    static let w: UInt16 = 13

    static let home: [UInt16: Character] = [0: "a", 1: "s", 2: "e", 3: "t", 5: "g", 4: "y", 38: "n", 40: "i", 37: "o", 41: "h"]
    static let homeKeys: Set<Character> = Set("asetgynioh")

    static let layoutName: String = (UserDefaults.standard.string(forKey: "layout") ?? "qwerty").lowercased() == "norman" ? "norman" : "qwerty"
    static let normanColumns: [Character: String] = [
        "a": "qaz", "s": "wsx", "e": "dec", "t": "ftv", "g": "kgb",
        "y": "jyp", "n": "unm", "i": "ri,", "o": "lo.", "h": ";h/'",
    ]
    static let qwertyColumns: [Character: String] = [
        "a": "qaz", "s": "wsx", "e": "edc", "t": "rfv", "g": "tgb",
        "y": "yhn", "n": "ujm", "i": "ik,", "o": "ol.", "h": "p;/'",
    ]
    static let columns: [Character: String] = layoutName == "norman" ? normanColumns : qwertyColumns
    static let shifted: [Character: Character] = [":": ";", "?": "/", "\"": "'", "<": ",", ">": "."]

    static let keyOf: [Character: Character] = {
        var m: [Character: Character] = [:]
        for (key, chars) in columns {
            for c in chars {
                m[c] = key
                if c.isLetter { m[Character(c.uppercased())] = key }
            }
        }
        for (s, base) in shifted { m[s] = m[base] }
        return m
    }()

    static let candidates: [Character: Set<Character>] = {
        var m: [Character: Set<Character>] = [:]
        for (c, key) in keyOf { m[key, default: []].insert(c) }
        return m
    }()

    static func encode(_ text: String) -> String { String(text.map { keyOf[$0] ?? $0 }) }

    static let shiftOf: [Character: Character] = Dictionary(uniqueKeysWithValues: shifted.map { ($0.value, $0.key) })

    static func shift(_ c: Character) -> Character {
        if let s = shiftOf[c] { return s }
        let up = c.uppercased()
        return up.count == 1 ? Character(up) : c
    }

    static let homeChar: [Character: Character] = layoutName == "norman"
        ? Dictionary(uniqueKeysWithValues: "asetgynioh".map { ($0, $0) })
        : ["a": "a", "s": "s", "e": "d", "t": "f", "g": "g", "y": "h", "n": "j", "i": "k", "o": "l", "h": ";"]

    static func own(_ c: Character) -> Character { homeChar[c] ?? c }

    static func ownTyped(_ c: Character) -> Character { map.own[c] ?? own(c) }

    static let shiftedColumns: [Character: String] = {
        var m: [Character: String] = [:]
        for (key, chars) in columns {
            let k = own(key)
            var s = String(shift(k))
            for c in chars where c != k { s.append(shift(c)) }
            m[key] = s
        }
        return m
    }()

    static let capsColumns: [Character: String] = {
        var m: [Character: String] = [:]
        for (key, chars) in columns {
            let k = own(key)
            var s = String(k.isLetter ? shift(k) : k)
            for c in chars where c != k { s.append(c.isLetter ? shift(c) : c) }
            m[key] = s
        }
        return m
    }()
    static let capitalSets: Set<String> = Set(shiftedColumns.values).union(capsColumns.values)

    static let norman: [UInt16: (Character, Character)] = [
        12: ("q", "Q"), 13: ("w", "W"), 14: ("d", "D"), 15: ("f", "F"), 17: ("k", "K"), 16: ("j", "J"),
        32: ("u", "U"), 34: ("r", "R"), 31: ("l", "L"), 35: (";", ":"),
        0: ("a", "A"), 1: ("s", "S"), 2: ("e", "E"), 3: ("t", "T"), 5: ("g", "G"), 4: ("y", "Y"),
        38: ("n", "N"), 40: ("i", "I"), 37: ("o", "O"), 41: ("h", "H"), 39: ("'", "\""),
        6: ("z", "Z"), 7: ("x", "X"), 8: ("c", "C"), 9: ("v", "V"), 11: ("b", "B"), 45: ("p", "P"),
        46: ("m", "M"), 43: (",", "<"), 47: (".", ">"), 44: ("/", "?"),
        18: ("1", "!"), 19: ("2", "@"), 20: ("3", "#"), 21: ("4", "$"), 23: ("5", "%"), 22: ("6", "^"),
        26: ("7", "&"), 28: ("8", "*"), 25: ("9", "("), 29: ("0", ")"), 27: ("-", "_"), 24: ("=", "+"),
        33: ("[", "{"), 30: ("]", "}"), 42: ("\\", "|"), 50: ("`", "~"),
    ]

    static let qwerty: [UInt16: (Character, Character)] = [
        12: ("q", "Q"), 13: ("w", "W"), 14: ("e", "E"), 15: ("r", "R"), 17: ("t", "T"), 16: ("y", "Y"),
        32: ("u", "U"), 34: ("i", "I"), 31: ("o", "O"), 35: ("p", "P"),
        0: ("a", "A"), 1: ("s", "S"), 2: ("d", "D"), 3: ("f", "F"), 5: ("g", "G"), 4: ("h", "H"),
        38: ("j", "J"), 40: ("k", "K"), 37: ("l", "L"), 41: (";", ":"), 39: ("'", "\""),
        6: ("z", "Z"), 7: ("x", "X"), 8: ("c", "C"), 9: ("v", "V"), 11: ("b", "B"), 45: ("n", "N"),
        46: ("m", "M"), 43: (",", "<"), 47: (".", ">"), 44: ("/", "?"),
        18: ("1", "!"), 19: ("2", "@"), 20: ("3", "#"), 21: ("4", "$"), 23: ("5", "%"), 22: ("6", "^"),
        26: ("7", "&"), 28: ("8", "*"), 25: ("9", "("), 29: ("0", ")"), 27: ("-", "_"), 24: ("=", "+"),
        33: ("[", "{"), 30: ("]", "}"), 42: ("\\", "|"), 50: ("`", "~"),
    ]

    static let table: [UInt16: (Character, Character)] = layoutName == "norman" ? norman : qwerty

    static let typeable: Set<Character> = Set(table.values.flatMap { [$0.0, $0.1] })
}

enum Hand: String {
    case right, left, all

    init?(setting: String?) {
        guard let s = setting?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), let h = Hand(rawValue: s) else {
            return nil
        }
        self = h
    }
}

struct KeyMap: Equatable {
    var hand: Hand?
    var home: [UInt16: Character]
    var homeKeys: Set<Character>
    var columns: [Character: String]
    var keyOf: [Character: Character]
    var candidates: [Character: Set<Character>]
    var unshifted: [Character: String]
    var marksUnshifted: Set<Character>
    var shiftedColumns: [Character: String]
    var capsColumns: [Character: String]
    var capitalSets: Set<String>
    var own: [Character: Character]

    static let ten = KeyMap(hand: nil, home: Keys.home, homeKeys: Keys.homeKeys, columns: Keys.columns, keyOf: Keys.keyOf,
                            candidates: Keys.candidates, unshifted: Keys.columns, marksUnshifted: [],
                            shiftedColumns: Keys.shiftedColumns, capsColumns: Keys.capsColumns,
                            capitalSets: Keys.capitalSets, own: [:])

    static let grids: [String: [String]] = [
        "qwerty": ["qwertyuiop", "asdfghjkl;", "zxcvbnm,./"],
        "norman": ["qwdfkjurl;", "asetgynioh", "zxcvbpm,./"],
    ]
    static let codes: [[UInt16]] = [
        [12, 13, 14, 15, 17, 16, 32, 34, 31, 35],
        [0, 1, 2, 3, 5, 4, 38, 40, 37, 41],
        [6, 7, 8, 9, 11, 45, 46, 43, 47, 44],
    ]

    static func grid(_ layout: String, hand: Hand?) -> KeyMap {
        let rows = (grids[layout] ?? grids["norman"]!).map(Array.init)
        let names = grids["norman"]!.map(Array.init)
        var columns: [Character: String] = [:], home: [UInt16: Character] = [:], own: [Character: Character] = [:]
        if hand == .all {
            for r in 0..<3 {
                for j in 0..<10 {
                    columns[names[r][j]] = String(rows[r][j])
                    home[codes[r][j]] = names[r][j]
                    own[names[r][j]] = rows[r][j]
                }
            }
        } else if let hand {
            for r in 0..<3 {
                for j in hand == .left ? 0..<5 : 5..<10 {
                    columns[names[r][j]] = String([rows[r][j], rows[r][9 - j]]) + (hand == .left && r == 1 && j == 0 ? "'" : "")
                    home[codes[r][j]] = names[r][j]
                    own[names[r][j]] = rows[r][j]
                }
            }
        } else {
            for j in 0..<10 {
                columns[names[1][j]] = String([rows[0][j], rows[1][j], rows[2][j]]) + (j == 9 ? "'" : "")
                home[codes[1][j]] = names[1][j]
                own[names[1][j]] = rows[1][j]
            }
        }
        return KeyMap(hand: hand, home: home, columns: columns, own: own)
    }

    static func chosen(hand setting: String?, layout: String) -> KeyMap {
        Hand(setting: setting).map { grid(layout, hand: $0) } ?? ten
    }
}

extension KeyMap {
    init(hand: Hand?, home: [UInt16: Character], columns: [Character: String], own: [Character: Character]) {
        var keyOf: [Character: Character] = [:]
        for (key, chars) in columns {
            for c in chars {
                keyOf[c] = key
                if c.isLetter { keyOf[Character(c.uppercased())] = key }
            }
        }
        for (s, base) in Keys.shifted { keyOf[s] = keyOf[base] }
        var candidates: [Character: Set<Character>] = [:]
        for (c, key) in keyOf { candidates[key, default: []].insert(c) }
        let one = hand == .left || hand == .right
        var shifted: [Character: String] = [:], caps: [Character: String] = [:], unshifted = columns
        for (key, chars) in columns {
            let k = own[key] ?? key
            var s = one && !k.isLetter ? "" : String(Keys.shift(k)), l = String(k.isLetter ? Keys.shift(k) : k)
            for c in chars where c != k {
                if !one || c.isLetter { s.append(Keys.shift(c)) }
                l.append(c.isLetter ? Keys.shift(c) : c)
            }
            if one {
                let other = String(chars.filter { !$0.isLetter }.map(Keys.shift))
                unshifted[key] = chars + other
                l += other
            }
            shifted[key] = s
            caps[key] = l
        }
        self.init(hand: hand, home: home, homeKeys: Set(home.values), columns: columns, keyOf: keyOf, candidates: candidates,
                  unshifted: unshifted, marksUnshifted: one ? Set(Keys.shifted.keys.filter { keyOf[$0] != nil }) : [],
                  shiftedColumns: shifted, capsColumns: caps, capitalSets: Set(shifted.values).union(caps.values),
                  own: hand == nil ? [:] : own)
    }

    func sent(_ a: String, for key: Character) -> String {
        marksUnshifted.isEmpty || a != capsColumns[key] ? a : a.filter { !marksUnshifted.contains($0) }
    }
}

extension KeyMap {
    func single(_ code: UInt16) -> Bool { home[code].map { columns[$0]?.count == 1 } ?? true }
}

extension Keys {
    static var map = chosen()

    static func chosen() -> KeyMap {
        let all = UserDefaults.standard.integer(forKey: "keys") == 26
        return KeyMap.chosen(hand: all ? Hand.all.rawValue : UserDefaults.standard.string(forKey: "hand"), layout: layoutName)
    }

    static func keep(all: Bool) {
        if all { UserDefaults.standard.set(26, forKey: "keys") } else { UserDefaults.standard.removeObject(forKey: "keys") }
    }

    static var handSet: Hand? { Hand(setting: UserDefaults.standard.string(forKey: "hand")) }

    static let leftOption: UInt16 = 58
    static let rightOption: UInt16 = 61

    static func onOffOption(_ hand: Hand?) -> UInt16 { hand == .left ? leftOption : rightOption }
}
