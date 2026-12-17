import Foundation
import NowfrogCore
import JavaScriptCore
import os

/// A JavaScriptCore context confined to its own thread with a run loop, plus the native pieces the bundle's polyfills
/// expect in `__native` (tools/youtube-js/src/polyfills.ts): log, timers, random bytes, fetch over URLSession.
/// Every JSContext/JSValue access happens on `thread`; callbacks from other threads hop back with `perform`.
final class JSHost: @unchecked Sendable {
    private static let log = Logger(subsystem: "com.nowfrog.app", category: "youtube-js")

    private var thread: Thread!
    private var runLoop: CFRunLoop!
    private var context: JSContext!
    private let session: URLSession
    private var nextId = 1
    private var callbacks: [Int: JSValue] = [:]
    private var timers: [Int: Timer] = [:]
    private var tasks: [Int: URLSessionDataTask] = [:]

    init(script: String, session: URLSession = .shared) {
        self.session = session
        let started = DispatchSemaphore(value: 0)
        thread = Thread { [unowned self] in
            self.runLoop = CFRunLoopGetCurrent()
            // a port keeps the run loop alive with no timers scheduled
            RunLoop.current.add(NSMachPort(), forMode: .default)
            self.setUp(script: script)
            started.signal()
            while true { autoreleasepool { _ = RunLoop.current.run(mode: .default, before: .distantFuture) } }
        }
        thread.name = "nowfrog.youtube-js"
        thread.qualityOfService = .userInitiated
        thread.stackSize = 4 << 20
        thread.start()
        started.wait()
        // the YouTube layer's garbage goes too when nowfrog trims its memory (background, memory warning)
        MemoryTrim.add { [weak self] in
            guard let self else { return false }
            self.perform { JSGarbageCollect($0.jsGlobalContextRef) }
            return true
        }
    }

    /// Runs `block` on the JS thread.
    func perform(_ block: @escaping @Sendable (JSContext) -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { [unowned self] in block(self.context) }
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: - setup (JS thread)

    private func setUp(script: String) {
        context = JSContext()
        context.name = "nowfrog youtube"
        context.exceptionHandler = { _, exception in
            Self.log.error("JS exception: \(exception?.toString() ?? "?", privacy: .public)")
        }
        let native = JSValue(newObjectIn: context)!

        let log: @convention(block) (String) -> Void = { Self.log.debug("\($0, privacy: .public)") }
        let setTimeout: @convention(block) (JSValue, Double) -> Int = { [unowned self] cb, ms in self.addTimer(cb, ms) }
        let clearTimeout: @convention(block) (Int) -> Void = { [unowned self] id in self.removeTimer(id) }
        let randomBytes: @convention(block) (Int) -> [Int] = { n in
            var bytes = [UInt8](repeating: 0, count: max(0, min(n, 65_536)))
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            return bytes.map(Int.init)
        }
        let fetch: @convention(block) (String, JSValue) -> Int = { [unowned self] req, cb in self.startFetch(req, cb) }
        let cancelFetch: @convention(block) (Int) -> Void = { [unowned self] id in self.cancelFetch(id) }

        native.setObject(log, forKeyedSubscript: "log" as NSString)
        native.setObject(setTimeout, forKeyedSubscript: "setTimeout" as NSString)
        native.setObject(clearTimeout, forKeyedSubscript: "clearTimeout" as NSString)
        native.setObject(randomBytes, forKeyedSubscript: "randomBytes" as NSString)
        native.setObject(fetch, forKeyedSubscript: "fetch" as NSString)
        native.setObject(cancelFetch, forKeyedSubscript: "cancelFetch" as NSString)
        context.setObject(native, forKeyedSubscript: "__native" as NSString)
        context.evaluateScript(script, withSourceURL: URL(string: "nowfrog://youtube.bundle.js"))
        // an exception while the bundle loads leaves the YouTube layer unusable: shown as a fatal error (SF errors
        // during module loading, `platform/errorHandling.tsx`)
        if let e = context.exception, !e.isUndefined, !e.isNull {
            func prop(_ k: String) -> String? {
                guard let v = e.forProperty(k), !v.isUndefined, !v.isNull else { return nil }
                return v.toString()
            }
            let message = prop("message") ?? (e.isObject ? nil : e.toString())
            Self.fatalErrors.record(FatalErrors.details(name: prop("name"), message: message, stack: prop("stack"), SFText.translator))
            context.exception = nil
        }
    }

    /// First fatal error of the YouTube layer this session (the Music world shows it on the error screen).
    static let fatalErrors = FatalErrorStore()

    private func newId() -> Int { defer { nextId += 1 }; return nextId }

    // MARK: timers (JS thread)

    private func addTimer(_ cb: JSValue, _ ms: Double) -> Int {
        let id = newId()
        callbacks[id] = cb
        let timer = Timer(timeInterval: max(0, ms) / 1000, repeats: false) { [unowned self] _ in
            // fires on the JS thread's run loop
            self.timers[id] = nil
            if let cb = self.callbacks.removeValue(forKey: id) { cb.call(withArguments: []) }
        }
        timers[id] = timer
        RunLoop.current.add(timer, forMode: .default)
        return id
    }

    private func removeTimer(_ id: Int) {
        timers.removeValue(forKey: id)?.invalidate()
        callbacks[id] = nil
    }

    // MARK: fetch

    private struct Req: Decodable { let url: String; let method: String; let headers: [[String]]; let body: String?; let redirect: String? }
    private struct Meta: Encodable { let status: Int; let statusText: String; let url: String; let headers: [[String]] }

    private func startFetch(_ json: String, _ cb: JSValue) -> Int {
        let id = newId()
        guard let req = try? JSONDecoder().decode(Req.self, from: Data(json.utf8)), let url = URL(string: req.url),
              url.scheme == "https" || url.scheme == "http" else {
            cb.call(withArguments: ["bad request", NSNull(), NSNull()])
            return id
        }
        callbacks[id] = cb
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.httpMethod = req.method
        for h in req.headers where h.count == 2 { r.addValue(h[1], forHTTPHeaderField: h[0]) }
        if let b = req.body { r.httpBody = Data(base64Encoded: b) }
        let task = session.dataTask(with: r) { [weak self] data, response, error in
            guard let self else { return }
            let http = response as? HTTPURLResponse
            let meta = http.map { h in
                Meta(status: h.statusCode, statusText: HTTPURLResponse.localizedString(forStatusCode: h.statusCode),
                     url: h.url?.absoluteString ?? req.url,
                     headers: h.allHeaderFields.map { ["\($0.key)".lowercased(), "\($0.value)"] })
            }
            let metaJSON = meta.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
            let body = (data ?? Data()).base64EncodedString()
            let failure = error.map { $0.localizedDescription } ?? (metaJSON == nil ? "no response" : nil)
            self.perform { _ in self.finishFetch(id, failure, metaJSON, body) }
        }
        tasks[id] = task
        task.resume()
        return id
    }

    private func finishFetch(_ id: Int, _ failure: String?, _ meta: String?, _ body: String) {
        tasks[id] = nil
        guard let cb = callbacks.removeValue(forKey: id) else { return }   // cancelled
        if let failure { cb.call(withArguments: [failure, NSNull(), NSNull()]) } else { cb.call(withArguments: [NSNull(), meta ?? "{}", body]) }
    }

    private func cancelFetch(_ id: Int) {
        callbacks[id] = nil
        tasks.removeValue(forKey: id)?.cancel()
    }
}
