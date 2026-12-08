import Foundation

/// Error of the AutoMix analyzers (SF throws `Error` with a message: invalid sample rate, closed analysis, ...).
public struct AutoMixAnalysisError: Error, CustomStringConvertible, Sendable {
    public let message: String
    init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Number array that grows by doubling, without a known size in advance: one value per analysis window
/// (SF growable.ts, used by AutoMixAnalysis and AutoMixBeats).
struct AutoMixGrowable {
    private(set) var values: [Double]

    init() {
        values = []
        values.reserveCapacity(1024)
    }

    mutating func push(_ v: Double) { values.append(v) }
    func get(_ i: Int) -> Double { values[i] }
    /// The values collected so far (a copy-on-write value: stays valid after later pushes, unlike SF's view).
    func view() -> [Double] { values }
    var length: Int { values.count }
}
