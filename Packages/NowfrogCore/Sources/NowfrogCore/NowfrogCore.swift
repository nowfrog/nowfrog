public enum NowfrogCore {
    /// "1.0.0 (55)": the app's version and build from its Info.plist (`Bundle.main.infoDictionary`), as Settings ›
    /// About and the diagnostics show it. The build number is the IPA count (see docs on versioning).
    public static func versionLabel(_ info: [String: Any]?) -> String {
        let version = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        switch (version, build) {
        case (let v?, let b?): return "\(v) (\(b))"
        case (let v?, nil): return v
        case (nil, let b?): return "? (\(b))"
        case (nil, nil): return "?"
        }
    }
}
