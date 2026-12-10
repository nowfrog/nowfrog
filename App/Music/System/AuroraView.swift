import SwiftUI

/// Live aurora (vendored from Spotifrog `modules/system-views/ios/AuroraView.swift`, Expo wrapper removed): a 3×3
/// MeshGradient with the artwork colours in slow motion. `colors` 9 #RRGGBB row by row (fewer repeat; none → dark
/// grey), `speed` 0...1, `paused` stops redrawing. The phase accumulates across pause and speed changes; colour and
/// amplitude changes animate over 0.8 s.

struct AuroraView: View {
  struct Props: Equatable {
    var colors: [String] = []
    var speed: Double = 0.5
    var paused: Bool = false
  }
  let props: Props
  /// false inside a page that moves (Now Playing dragged down): a view ignoring the safe area there stretches to the
  /// screen edge while its edge crosses the status bar band.
  var extendsIntoSafeArea = true

  /// Colori mostrati (9); cambiano con un'animazione quando cambiano i props.
  @State private var shownColors: [Color] = []
  /// Ampiezza del movimento mostrata; segue `speed` con un'animazione.
  @State private var amplitude: Float = AuroraMotion.amplitude(speed: 0.5)
  /// Fase accumulata fino a `baseDate`.
  @State private var phaseBase: Double = 0
  @State private var baseDate = Date()
  /// Radianti al secondo in uso da `baseDate` (0 = fermo).
  @State private var appliedRate: Double = 0

  init(colors: [String], speed: Double, paused: Bool, extendsIntoSafeArea: Bool = true) {
    self.props = Props(colors: colors, speed: speed, paused: paused)
    self.extendsIntoSafeArea = extendsIntoSafeArea
  }

  var body: some View {
    let colors = shownColors.count == AuroraMeshColors.count ? shownColors : AuroraMeshColors.colors(from: props.colors)
    // 30 fotogrammi al secondo bastano al movimento lento; da Spettacolare in su (velocita' oltre 0,8) i punti fanno
    // diversi pt per fotogramma e a 30 si vedrebbero gli scatti: 60.
    TimelineView(.animation(minimumInterval: appliedRate > 0.8 ? 1.0 / 60.0 : 1.0 / 30.0, paused: appliedRate == 0)) { context in
      MeshGradient(
        width: 3,
        height: 3,
        points: AuroraMotion.points(phase: phase(at: context.date), amplitude: amplitude),
        colors: colors
      )
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .ignoresSafeArea(edges: extendsIntoSafeArea ? .all : [])
    .allowsHitTesting(false)
    .onAppear {
      // Anche al ritorno sulla schermata: si riparte dalla fase in cui ci si era fermati.
      shownColors = AuroraMeshColors.colors(from: props.colors)
      amplitude = AuroraMotion.amplitude(speed: props.speed)
      baseDate = Date()
      appliedRate = targetRate
    }
    .onDisappear {
      phaseBase = phase(at: Date())
      baseDate = Date()
      appliedRate = 0
    }
    .onChange(of: props.colors) { _, newColors in
      withAnimation(.easeInOut(duration: 0.8)) {
        shownColors = AuroraMeshColors.colors(from: newColors)
      }
    }
    .onChange(of: props.speed) { _, newSpeed in
      withAnimation(.easeInOut(duration: 0.8)) {
        amplitude = AuroraMotion.amplitude(speed: newSpeed)
      }
    }
    .onChange(of: targetRate) { _, newRate in
      // La fase arriva fino ad ora con la velocita' vecchia, poi riparte da qui con la nuova: nessun salto.
      let now = Date()
      phaseBase = phase(at: now)
      baseDate = now
      appliedRate = newRate
    }
  }

  /// Velocita' voluta dai props (0 se in pausa).
  private var targetRate: Double {
    props.paused ? 0 : AuroraMotion.rate(speed: props.speed)
  }

  private func phase(at date: Date) -> Double {
    phaseBase + max(0, date.timeIntervalSince(baseDate)) * appliedRate
  }
}

/// Colori della griglia: 9 colori dalle stringhe #RRGGBB (o #RGB).
internal enum AuroraMeshColors {
  static let count = 9

  /// Grigio scuro, se JS non passa colori validi.
  private static let fallback = Color(.sRGB, red: 0.11, green: 0.11, blue: 0.13, opacity: 1)

  static func colors(from hexes: [String]) -> [Color] {
    let parsed: [Color] = hexes.compactMap { color(hex: $0) }
    guard !parsed.isEmpty else {
      return Array(repeating: fallback, count: count)
    }
    return (0..<count).map { parsed[$0 % parsed.count] }
  }

  private static func color(hex: String) -> Color? {
    var digits = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if digits.hasPrefix("#") {
      digits.removeFirst()
    }
    if digits.count == 3 {
      digits = digits.map { "\($0)\($0)" }.joined()
    }
    guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
      return nil
    }
    let red = Double((value >> 16) & 0xFF) / 255
    let green = Double((value >> 8) & 0xFF) / 255
    let blue = Double(value & 0xFF) / 255
    return Color(.sRGB, red: red, green: green, blue: blue, opacity: 1)
  }
}

/// Movimento dei punti della griglia. Gli angoli restano fermi, i punti a meta' dei lati scorrono lungo il proprio
/// lato (cosi' i bordi restano coperti) e il punto centrale si muove in due dimensioni.
internal enum AuroraMotion {
  /// Radianti al secondo: da circa 0,35 (Sobrio) a 1,2 (Spettacolare); periodo di 5-18 s. Prima 0,15-0,6 (10-40 s):
  /// sotto il velo scuro il movimento non si notava (beta, 18/11).
  static func rate(speed: Double) -> Double {
    0.35 + 0.85 * clamped(speed)
  }

  /// Spostamento massimo dei punti, in frazioni del lato (prima 0,07-0,18).
  static func amplitude(speed: Double) -> Float {
    Float(0.12 + 0.16 * clamped(speed))
  }

  static func points(phase: Double, amplitude: Float) -> [SIMD2<Float>] {
    let edge: Float = amplitude
    let center: Float = amplitude * 1.4
    let topX: Float = 0.5 + edge * wave(phase, 0.9, 0.0)
    let leftY: Float = 0.5 + edge * wave(phase, 0.8, 1.3)
    let centerX: Float = 0.5 + center * wave(phase, 0.7, 0.5)
    let centerY: Float = 0.5 + center * wave(phase, 1.0, 3.3)
    let rightY: Float = 0.5 + edge * wave(phase, 1.2, 4.0)
    let bottomX: Float = 0.5 + edge * wave(phase, 1.1, 2.1)
    let points: [SIMD2<Float>] = [
      SIMD2<Float>(0, 0), SIMD2<Float>(topX, 0), SIMD2<Float>(1, 0),
      SIMD2<Float>(0, leftY), SIMD2<Float>(centerX, centerY), SIMD2<Float>(1, rightY),
      SIMD2<Float>(0, 1), SIMD2<Float>(bottomX, 1), SIMD2<Float>(1, 1),
    ]
    return points
  }

  private static func wave(_ phase: Double, _ multiplier: Double, _ offset: Double) -> Float {
    Float(sin(phase * multiplier + offset))
  }

  private static func clamped(_ speed: Double) -> Double {
    speed.isFinite ? min(max(speed, 0), 1) : 0.5
  }
}
