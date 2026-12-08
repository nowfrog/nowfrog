import Foundation

/// What the error screen shows (SF `core/fatalError.ts`): "Name: message" and the first lines of the stack.
public struct FatalErrorDetails: Equatable, Sendable {
    public var message: String
    /// First `maxStackLines` non-empty lines; "" when there is none.
    public var stack: String

    public init(message: String, stack: String) { self.message = message; self.stack = stack }

    /// Message and stack in one selectable/copyable text.
    public var text: String { stack.isEmpty ? message : "\(message)\n\n\(stack)" }
}

/// Errors that would otherwise leave the Music world blank, shown on screen with Retry and Copy (SF `fatalError.ts`).
/// Swift has no uncaught exceptions to catch: the fatal errors here are the start-up failures of the Music world and
/// JavaScript exceptions of the YouTube layer, whose stack comes from JavaScriptCore.
public enum FatalErrors {
    public static let maxStackLines = 15

    static func firstLines<S: Sequence>(_ lines: S) -> String where S.Element == String {
        lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(maxStackLines).joined(separator: "\n")
    }

    /// A JavaScript exception (name, message and stack as JavaScriptCore gives them).
    public static func details(name: String?, message: String?, stack: String?, _ tr: SFTranslator) -> FatalErrorDetails {
        let raw = message ?? ""
        let n = name ?? ""
        let text = !n.isEmpty && !raw.isEmpty ? "\(n): \(raw)" : (!n.isEmpty ? n : (!raw.isEmpty ? raw : tr.t("fatalError.unknown")))
        var s = stack ?? ""
        // V8 and Hermes repeat "Name: message" at the top of the stack: it is already the title
        if s.hasPrefix(text) { s = String(s.dropFirst(text.count)) }
        return FatalErrorDetails(message: text, stack: firstLines(s.components(separatedBy: "\n")))
    }

    /// A Swift error: its description, with the type name for a plain error; for an NSError the domain and code, then
    /// the chain of underlying errors as the "stack".
    public static func details(_ error: Error?, _ tr: SFTranslator) -> FatalErrorDetails {
        guard let error else { return FatalErrorDetails(message: tr.t("fatalError.unknown"), stack: "") }
        let described = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = described.isEmpty ? tr.t("fatalError.unknown") : described
        var lines: [String] = []
        var ns: NSError? = error as NSError
        var depth = 0
        while let e = ns, depth < maxStackLines {
            let line = "\(e.domain) \(e.code)"
            lines.append(depth == 0 ? line : "← \(line): \(e.localizedDescription)")
            ns = e.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return FatalErrorDetails(message: message, stack: firstLines(lines))
    }
}

/// The first fatal error of the session (later ones are usually consequences); Retry forgets it.
public final class FatalErrorStore: @unchecked Sendable {
    private let lock = NSLock()
    private var current: FatalErrorDetails?
    private var listeners: [UUID: @Sendable () -> Void] = [:]

    public init() {}

    public var error: FatalErrorDetails? { lock.withLock { current } }

    /// Records the error unless one is already there.
    public func record(_ details: FatalErrorDetails) {
        let notify: [@Sendable () -> Void]? = lock.withLock {
            if current != nil { return nil }
            current = details
            return Array(listeners.values)
        }
        notify?.forEach { $0() }
    }

    public func clear() {
        let notify: [@Sendable () -> Void]? = lock.withLock {
            if current == nil { return nil }
            current = nil
            return Array(listeners.values)
        }
        notify?.forEach { $0() }
    }

    /// Returns the function that unsubscribes.
    @discardableResult
    public func subscribe(_ listener: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let id = UUID()
        lock.withLock { listeners[id] = listener }
        return { [weak self] in self?.lock.withLock { _ = self?.listeners.removeValue(forKey: id) } }
    }
}
