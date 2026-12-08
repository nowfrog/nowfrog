import Foundation

/// Low Power Mode and its change notification (vendored from Spotifrog `PowerState.swift`).
final class PowerStateObserver: @unchecked Sendable {
  private let onChange: @Sendable (Bool) -> Void
  private var token: NSObjectProtocol?

  init(onChange: @escaping @Sendable (Bool) -> Void) {
    self.onChange = onChange
  }

  deinit {
    stop()
  }

  static var isLowPowerModeEnabled: Bool {
    ProcessInfo.processInfo.isLowPowerModeEnabled
  }

  func start() {
    guard token == nil else {
      return
    }
    token = NotificationCenter.default.addObserver(
      forName: .NSProcessInfoPowerStateDidChange,
      object: nil,
      queue: nil
    ) { [weak self] _ in
      self?.onChange(PowerStateObserver.isLowPowerModeEnabled)
    }
  }

  func stop() {
    if let token {
      NotificationCenter.default.removeObserver(token)
      self.token = nil
    }
  }
}
