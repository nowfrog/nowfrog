import AVFoundation
import SwiftUI
import MediaPlayer
import UIKit

/// Vendored from Spotifrog `SystemVolumeSliderView.swift` (ExpoView → UIView).
/// Volume di sistema con l'aspetto delle barre di Apple Music su iOS 26/27, come la barra di avanzamento del player
/// (src/app/player.tsx, stessi valori): barra di 5 pt senza pallino che al tocco diventa di 10 pt e si allarga del
/// 3 % con una molla, si trascina da qualunque punto (spostamento relativo) e oltre i bordi si allunga elastica.
///
/// Il volume lo cambia il cursore di MPVolumeView, presente ma quasi trasparente (alpha 0,01: con MPVolumeView
/// nascosta o assente iOS mostrerebbe il suo riquadro del volume a ogni cambio) e senza tocchi; lo si legge da
/// `outputVolume` della sessione audio, cosi' la barra segue tasti laterali e Centro di Controllo.
final class SystemVolumeSliderView: UIView {
  private static let restHeight: CGFloat = 5
  private static let activeHeight: CGFloat = 10
  private static let activeStretch: CGFloat = 0.03
  private static let maxOvershoot: CGFloat = 0.05
  /// Passo di VoiceOver (scorri su/giu'): 1/16, come i tasti laterali.
  private static let accessibilityStep: CGFloat = 1.0 / 16.0

  private let volumeView = MPVolumeView(frame: .zero)
  private let bar = UIView()
  private let fill = UIView()
  private var fillColor: UIColor = .white
  private var trackColor: UIColor = UIColor.white.withAlphaComponent(0.25)

  /// Volume mostrato (0...1).
  private var value: CGFloat = 0
  /// Dito sulla barra.
  private var active = false
  /// Allungamento elastico oltre un bordo (frazione della larghezza, col segno).
  private var overshoot: CGFloat = 0
  private var touchStartX: CGFloat = 0
  private var touchStartValue: CGFloat = 0
  private var volumeObservation: NSKeyValueObservation?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    clipsToBounds = false

    volumeView.alpha = 0.01
    volumeView.isUserInteractionEnabled = false
    volumeView.accessibilityElementsHidden = true
    addSubview(volumeView)

    bar.isUserInteractionEnabled = false
    bar.clipsToBounds = true
    fill.isUserInteractionEnabled = false
    bar.addSubview(fill)
    addSubview(bar)

    isAccessibilityElement = true
    accessibilityTraits = .adjustable

    let session = AVAudioSession.sharedInstance()
    value = CGFloat(session.outputVolume)
    volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
      guard let volume = change.newValue else { return }
      DispatchQueue.main.async { self?.systemVolumeChanged(CGFloat(volume)) }
    }
    applyColors()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("not used") }

  deinit {
    volumeObservation?.invalidate()
  }

  func setFillColor(_ color: UIColor?) {
    fillColor = color ?? .white
    applyColors()
  }

  func setTrackColor(_ color: UIColor?) {
    trackColor = color ?? UIColor.white.withAlphaComponent(0.25)
    applyColors()
  }

  func setLabel(_ label: String?) {
    accessibilityLabel = label
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    volumeView.frame = bounds
    layoutBar()
  }

  // MARK: - Disegno

  private func layoutBar() {
    let height = active ? Self.activeHeight : Self.restHeight
    var width = bounds.width * (1 + (active ? Self.activeStretch : 0))
    var x = bounds.midX - width / 2
    // l'allungamento elastico cresce dalla parte del bordo superato
    let extra = bounds.width * overshoot
    if extra > 0 {
      width += extra
    } else if extra < 0 {
      width -= extra
      x += extra
    }
    bar.frame = CGRect(x: x, y: bounds.midY - height / 2, width: width, height: height)
    bar.layer.cornerRadius = height / 2
    fill.frame = CGRect(x: 0, y: 0, width: width * min(1, max(0, value)), height: height)
  }

  private func applyColors() {
    bar.backgroundColor = trackColor
    // a riposo il riempimento e' piu' tenue, col dito sopra pieno (Apple Music)
    fill.backgroundColor = fillColor
    fill.alpha = active ? 1 : 0.75
  }

  /// Dito sopra o via: spessore, larghezza e colore con una molla (con Riduci movimento, una breve dissolvenza).
  private func setActive(_ on: Bool) {
    active = on
    let changes = {
      self.layoutBar()
      self.applyColors()
    }
    if UIAccessibility.isReduceMotionEnabled {
      UIView.animate(
        withDuration: 0.16,
        delay: 0,
        options: [.allowUserInteraction, .beginFromCurrentState],
        animations: changes
      )
    } else {
      UIView.animate(
        withDuration: 0.45,
        delay: 0,
        usingSpringWithDamping: 0.68,
        initialSpringVelocity: 0,
        options: [.allowUserInteraction, .beginFromCurrentState],
        animations: changes
      )
    }
  }

  // MARK: - Volume

  private func systemVolumeChanged(_ volume: CGFloat) {
    // mentre si trascina comanda il dito (il valore di sistema arriva un attimo dopo)
    guard !active else { return }
    value = volume
    layoutBar()
  }

  private func setVolume(_ volume: CGFloat) {
    value = min(1, max(0, volume))
    guard let slider = Self.findSlider(in: volumeView) else { return }
    slider.value = Float(value)
    slider.sendActions(for: .valueChanged)
  }

  private static func findSlider(in view: UIView) -> UISlider? {
    for subview in view.subviews {
      if let slider = subview as? UISlider { return slider }
      if let slider = findSlider(in: subview) { return slider }
    }
    return nil
  }

  // MARK: - Tocchi

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let touch = touches.first else { return }
    touchStartX = touch.location(in: self).x
    touchStartValue = value
    overshoot = 0
    setActive(true)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let touch = touches.first, bounds.width > 0 else { return }
    let raw = touchStartValue + (touch.location(in: self).x - touchStartX) / bounds.width
    let clamped = min(1, max(0, raw))
    let over = raw - clamped
    overshoot = over == 0 ? 0 : (over > 0 ? 1 : -1) * Self.maxOvershoot * (1 - 1 / (abs(over) * 4 + 1))
    setVolume(clamped)
    layoutBar()
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    finishTouch()
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    finishTouch()
  }

  private func finishTouch() {
    overshoot = 0
    setActive(false)
  }

  // MARK: - VoiceOver

  override var accessibilityValue: String? {
    get { NumberFormatter.localizedString(from: NSNumber(value: Double(value)), number: .percent) }
    set {}
  }

  override func accessibilityIncrement() {
    setVolume(value + Self.accessibilityStep)
    layoutBar()
  }

  override func accessibilityDecrement() {
    setVolume(value - Self.accessibilityStep)
    layoutBar()
  }
}

/// SwiftUI wrapper (height 34 in Now Playing).
struct SystemVolumeSlider: UIViewRepresentable {
    var fill: UIColor = .white
    var track: UIColor = UIColor.white.withAlphaComponent(0.25)
    var label: String?

    func makeUIView(context: Context) -> SystemVolumeSliderView { SystemVolumeSliderView(frame: .zero) }

    func updateUIView(_ view: SystemVolumeSliderView, context: Context) {
        view.setFillColor(fill)
        view.setTrackColor(track)
        view.setLabel(label)
    }
}
