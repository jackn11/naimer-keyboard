// One hand recognised by itself from the keys typed since the last key of the other half: on unless the setting
// autoHand is off; its counts (four numbers) are kept in the app's own settings then.
import Foundation

struct HandOdds {
    struct Counts: Equatable {
        var runs: Int, tapped: Int
        var keys: Int, offRow: Int

        static let start = Counts(runs: 2020, tapped: 0, keys: 0, offRow: 0)

        var kept: [Int] { [runs, tapped, keys, offRow] }
        init(runs: Int, tapped: Int, keys: Int, offRow: Int) {
            (self.runs, self.tapped, self.keys, self.offRow) = (runs, tapped, keys, offRow)
        }
        init?(kept: [Int]?) {
            guard let k = kept, k.count == 4, k.allSatisfy({ $0 >= 0 }), k[1] <= k[0], k[3] <= k[2] else { return nil }
            self.init(runs: k[0], tapped: k[1], keys: k[2], offRow: k[3])
        }
    }

    struct Shares { var home: Double, left: Double, offLeft: Double }
    static let shares: [String: Shares] = [
        "norman": Shares(home: 0.6614, left: 0.5066, offLeft: 0.4160),
        "qwerty": Shares(home: 0.3246, left: 0.5477, offLeft: 0.4949),
    ]

    var on = false { didSet { if !on { cut() } } }
    var counts = Counts.start
    var share = HandOdds.shares[Keys.layoutName]!

    private(set) var half: Hand?
    private(set) var run = 0
    private(set) var keys = 0
    private(set) var offRow = 0
    private(set) var logOdds = 0.0
    private(set) var labelled = false
    private(set) var told = false

    mutating func key(on half: Hand) {
        guard on, half != self.half else { return }
        begin(half)
    }

    mutating func tapped(_ hand: Hand) {
        guard on else { return }
        begin(hand)
        labelled = true
        counts.runs += 1
        counts.tapped += 1
    }

    mutating func add(on half: Hand, home: Bool, after standing: [Bool]) -> Bool {
        guard on else { return false }
        key(on: half)
        guard !labelled else { return false }
        let all = standing + [home]
        logOdds = prior + evidence(half, all)
        keys = all.count
        offRow = all.filter { !$0 }.count
        return logOdds > 0
    }

    mutating func recognised() { told = true }

    private var prior: Double { log((Double(counts.tapped) + 0.5) / (Double(counts.runs - counts.tapped) + 0.5)) }

    private func evidence(_ half: Hand, _ all: [Bool]) -> Double {
        let left = half == .left
        var sum = 0.0, n = 0, off = 0
        for home in all {
            let rho = (Double(counts.offRow + off) + 0.5) / Double(counts.keys + n + 1)
            let both = home ? (1 - rho) * (left ? share.left : 1 - share.left)
                : rho * (left ? share.offLeft : 1 - share.offLeft)
            sum += log((home ? share.home : 1 - share.home) / both)
            n += 1
            if !home { off += 1 }
        }
        return sum
    }

    func stays(_ half: Hand, whole: [Bool], begun: Bool) -> Bool {
        !whole.isEmpty && (begun ? prior : 0) + evidence(half, whole) > 0
    }

    mutating func over(both all: [Bool]) {
        counts.keys += all.count
        counts.offRow += all.filter { !$0 }.count
    }

    mutating func cut() {
        close()
        half = nil
    }

    private mutating func begin(_ half: Hand) {
        close()
        self.half = half
        run += 1
    }

    private mutating func close() {
        if !labelled && keys > 0 {
            counts.runs += 1
            if !told {
                counts.keys += keys
                counts.offRow += offRow
            }
        }
        labelled = false
        told = false
        keys = 0
        offRow = 0
        logOdds = 0
    }
}
