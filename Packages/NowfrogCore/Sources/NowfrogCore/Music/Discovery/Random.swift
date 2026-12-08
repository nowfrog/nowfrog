import Foundation

/// SF `shuffled` (random.ts): Fisher-Yates on a copy with the given generator (injectable in tests).
public func shuffled<T>(_ items: [T], _ random: () -> Double) -> [T] {
    var a = items
    var i = a.count - 1
    while i > 0 {
        let x = (random() * Double(i + 1)).rounded(.down)
        // `Math.min(i, Math.floor(...))`: a generator at its limit (1) stays in the array.
        let j = x.isFinite && x < Double(i) ? max(0, Int(x)) : i
        a.swapAt(i, j)
        i -= 1
    }
    return a
}
