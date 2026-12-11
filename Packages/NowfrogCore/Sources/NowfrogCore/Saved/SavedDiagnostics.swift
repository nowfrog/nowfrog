import Foundation

/// What each archive run tried and why a step failed, kept with the item (`SavedItem.diagnostics`) and shown in its
/// info sheet with "Copy Diagnostics". Never holds cookies, tokens or signed media addresses: queries are cut from
/// every address and cookie-like pairs are masked.
public enum SavedDiagnostics {
    /// Lines kept per item (the newest run only).
    public static let maxSteps = 40
    static let maxLine = 300

    /// A failure in a few words: "HTTP 429", "offline", "NSURLErrorDomain -1001: The request timed out."
    public static func describe(_ error: Error) -> String {
        if let e = error as? SavedDownloadError {
            switch e {
            case .http(let s): return "HTTP \(s)"
            case .incomplete(let got, let expected): return "got \(got) of \(expected) bytes"
            }
        }
        if let e = error as? APIError {
            switch e {
            case .offline: return "offline"
            case .unauthorized: return "unauthorized"
            case .rejected(let s, _): return "HTTP \(s)"
            case .server(let s): return "HTTP \(s)"
            case .decoding(let m): return redact(m)
            }
        }
        if let b = error as? SavedNetworkGuard.Blocked { return "blocked: \(b.host) is not a public address" }
        if let l = error as? HTTPLimitError { return l.localizedDescription }
        if error is CancellationError { return "cancelled" }
        if let s = error as? SavedArchiver.StepError { return clip(redact(s.message)) }
        if let h = error as? SavedArchiver.HTTPStatus { return "HTTP \(h.status)" }
        if let u = error as? URLError { return clip(redact("URLError \(u.code.rawValue): \(u.localizedDescription)")) }
        if let l = error as? LocalizedError, let d = l.errorDescription, !d.isEmpty {
            return clip(redact(d))
        }
        let ns = error as NSError
        var text = "\(ns.domain) \(ns.code)"
        let d = ns.localizedDescription
        if !d.isEmpty && !d.contains(ns.domain) { text += ": " + d }
        if let under = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += " (\(under.domain) \(under.code))"
        }
        return clip(redact(text))
    }

    /// Addresses lose their query and fragment (signed CDN links, `igsh` share ids); `name=value` pairs that look like
    /// session cookies or tokens are masked.
    public static func redact(_ s: String) -> String {
        var out = s.replacingOccurrences(of: #"(https?://[^\s?#"'<>]+)[?#][^\s"'<>]*"#, with: "$1?…", options: .regularExpression)
        out = out.replacingOccurrences(
            of: #"(?i)\b(sessionid|csrftoken|ds_user_id|rur|mid|ig_did|shbid|shbts|datr|sid_tt|sessionid_ss|auth_token|ct0|token|access_token|password)=[^;&\s"']+"#,
            with: "$1=…", options: .regularExpression)
        return out
    }

    /// An address as it may appear in a report: no query, no fragment.
    public static func address(_ url: URL?) -> String {
        guard let url, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "-" }
        c.query = nil
        c.fragment = nil
        c.user = nil
        c.password = nil
        return c.string ?? "-"
    }

    static func clip(_ s: String) -> String {
        s.count > maxLine ? String(s.prefix(maxLine - 1)) + "…" : s
    }

    /// The text "Copy Diagnostics" puts on the clipboard, for Andrea to paste in a chat.
    public static func report(_ item: SavedItem, app: String, system: String) -> String {
        var lines = ["nowfrog Saved diagnostics", "App \(app) · \(system)"]
        lines.append("Item \(item.id) · \(item.kind.title) · \(item.state.rawValue) · attempt \(item.attempts)")
        if let link = item.link { lines.append("Link: " + address(link)) }
        if let p = item.problem { lines.append("Problem: " + redact(p)) }
        let files = item.files.map { f -> String in
            "\(f.path) (\(f.role.rawValue), \(ByteCountFormatter.string(fromByteCount: Int64(f.bytes), countStyle: .file)))"
        }
        lines.append("Files: " + (files.isEmpty ? "none" : files.joined(separator: ", ")))
        lines.append("Steps:")
        if item.diagnostics.isEmpty {
            lines.append("- (none recorded)")
        } else {
            lines += item.diagnostics.map { "- " + redact($0) }
        }
        return lines.joined(separator: "\n")
    }
}
