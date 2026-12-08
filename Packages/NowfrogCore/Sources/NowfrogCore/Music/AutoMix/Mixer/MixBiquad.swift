import Foundation

/// Web Audio BiquadFilterNode coefficients (spec "Filters characteristics", Audio EQ Cookbook) for the three types
/// SF's engine uses: lowshelf (bass swap), highpass and lowpass (sweeps, echo send, trick bus). `q` is in dB for
/// highpass/lowpass as in Web Audio; lowshelf ignores it (S = 1). At the edges the spec's exact limits apply: a
/// high-pass at 0 Hz and a low-pass at Nyquist are the identity, a lowshelf at 0 dB too.
public struct MixBiquad: Equatable, Sendable {
    public enum Kind: Sendable { case lowshelf, highpass, lowpass }

    public var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0

    public init() {}

    public init(_ kind: Kind, frequency: Double, q: Double, gainDb: Double, sampleRate: Double) {
        let nyquist = sampleRate / 2
        let f = nyquist > 0 && frequency.isFinite ? min(1, max(0, frequency / nyquist)) : 1
        switch kind {
        case .lowpass:
            if f >= 1 { return }
            if f <= 0 { b0 = 0; return }
            let w0 = Double.pi * f
            let alpha = sin(w0) / (2 * pow(10, q / 20))
            let c = cos(w0)
            set(b0: (1 - c) / 2, b1: 1 - c, b2: (1 - c) / 2, a0: 1 + alpha, a1: -2 * c, a2: 1 - alpha)
        case .highpass:
            if f <= 0 { return }
            if f >= 1 { b0 = 0; return }
            let w0 = Double.pi * f
            let alpha = sin(w0) / (2 * pow(10, q / 20))
            let c = cos(w0)
            set(b0: (1 + c) / 2, b1: -(1 + c), b2: (1 + c) / 2, a0: 1 + alpha, a1: -2 * c, a2: 1 - alpha)
        case .lowshelf:
            let A = pow(10, gainDb / 40)
            if f >= 1 { b0 = A * A; return }
            if f <= 0 || gainDb == 0 { return }
            let w0 = Double.pi * f
            let c = cos(w0)
            let alpha = sin(w0) / 2 * 2.0.squareRoot()
            let k = 2 * A.squareRoot() * alpha
            set(b0: A * ((A + 1) - (A - 1) * c + k), b1: 2 * A * ((A - 1) - (A + 1) * c),
                b2: A * ((A + 1) - (A - 1) * c - k), a0: (A + 1) + (A - 1) * c + k,
                a1: -2 * ((A - 1) + (A + 1) * c), a2: (A + 1) + (A - 1) * c - k)
        }
    }

    private mutating func set(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) {
        self.b0 = b0 / a0; self.b1 = b1 / a0; self.b2 = b2 / a0; self.a1 = a1 / a0; self.a2 = a2 / a0
    }

    /// Identity filter (output = input).
    public var isIdentity: Bool { b0 == 1 && b1 == 0 && b2 == 0 && a1 == 0 && a2 == 0 }

    /// Magnitude response at `hz` (for tests).
    public func magnitude(at hz: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * hz / sampleRate
        let (c1, s1, c2, s2) = (cos(w), sin(w), cos(2 * w), sin(2 * w))
        let nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2)
        let dr = 1 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2)
        return ((nr * nr + ni * ni) / (dr * dr + di * di)).squareRoot()
    }
}

/// State of a stereo biquad (transposed direct form II, in Double).
struct MixBiquadState {
    var z1 = (0.0, 0.0), z2 = (0.0, 0.0)

    @inline(__always)
    mutating func process(_ c: MixBiquad, _ x: Float, _ ch: Int) -> Float {
        let xd = Double(x)
        if ch == 0 {
            let y = c.b0 * xd + z1.0
            z1.0 = c.b1 * xd - c.a1 * y + z2.0
            z2.0 = c.b2 * xd - c.a2 * y
            return Float(y)
        }
        let y = c.b0 * xd + z1.1
        z1.1 = c.b1 * xd - c.a1 * y + z2.1
        z2.1 = c.b2 * xd - c.a2 * y
        return Float(y)
    }
}
