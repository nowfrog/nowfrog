import SwiftUI
import UIKit
import NowfrogCore

/// Settings → Claude: the connector address to paste in Claude, the service logins the Worker may use for Claude,
/// which phone-only sections Claude may read from the backup, the amounts switch, authorized clients and the log.
struct ClaudeSettingsView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var settings = ClaudeConnector.Settings()
    @State private var grants: [ClaudeConnector.Grant] = []
    @State private var shared: [String: Bool] = [:]
    @State private var loaded = false
    @State private var busy = false
    @State private var message: String?
    @State private var error: String?
    @State private var copied = false
    @State private var commandResults: [ClaudeCommandRecord] = []
    /// What "Share connections" would send now: the logins this iPhone holds.
    @State private var ready: [String: ClaudeConnector.SharedService] = [:]
    @State private var loginFor: LoginTarget?

    private struct LoginTarget: Identifiable {
        let id: ServiceID
    }

    private var rows: [ClaudeConnector.ShareRow] { ClaudeConnector.shareRows(payload: ready, shared: shared) }

    /// Read by Siri intents too: the same switch covers both assistants.
    static let amountsDefaultsKey = "assistant.financeAmounts"

    private var connectorURL: URL? {
        env.endpoints.url(.nowfrog).map(ClaudeConnector.connectorURL(base:))
    }

    var body: some View {
        List {
            Section {
                if let url = connectorURL {
                    Text(url.absoluteString)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                    Button(copied ? "Copied" : "Copy address", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = url.absoluteString
                        copied = true
                    }
                } else {
                    Text("Set the nowfrog server in Connections first.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Connector")
            } footer: {
                Text("In Claude: Settings → Connectors → Add custom connector, paste this address, then Connect and sign in with your nowfrog password. Publishing, scheduling and deleting always ask you to confirm in the chat. The Journal is never shared.")
            }

            Section {
                ForEach(rows, id: \.id) { row in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ServiceCatalog.descriptor(row.id).name)
                            if let caption = row.state.caption {
                                Text(caption).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if row.state.canLogIn {
                            Button("Log in") { loginFor = LoginTarget(id: row.id) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        Image(systemName: row.state == .shared ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(row.state == .shared ? Color.green : Color.secondary)
                    }
                }
                if ClaudeConnector.needsShare(rows) {
                    Button { Task { await share() } } label: {
                        Label("Share connections", systemImage: "arrow.up.circle.fill").fontWeight(.semibold)
                    }
                    .disabled(busy)
                } else {
                    Button("Share connections", systemImage: "arrow.up.circle") { Task { await share() } }
                        .disabled(busy)
                }
                if shared.values.contains(true) {
                    Button("Stop sharing", systemImage: "xmark.circle", role: .destructive) { Task { await stopSharing() } }
                        .disabled(busy)
                }
            } header: {
                Text("Services Claude can reach")
            } footer: {
                Text("Sends the logins this iPhone holds (stored encrypted on your nowfrog server) so Claude can read and update TVfrog, NowMovies, BookFrog, Social, FrogShop, ExploreIT and SmileAI. A service needs a login on this iPhone first, even when its lists are public (NowMovies). Once shared, new logins are sent right away.")
            }

            Section {
                Toggle("Voice Memos", isOn: binding(\.sections.voiceMemos))
                Toggle("Wardrobe", isOn: binding(\.sections.wardrobe))
                Toggle("Inventory", isOn: binding(\.sections.inventory))
                Toggle("Finance", isOn: binding(\.sections.finance))
                Toggle("Notes (never locked ones)", isOn: binding(\.sections.notes))
                Toggle("Photos", isOn: binding(\.sections.photos))
                Toggle("Music", isOn: binding(\.sections.music))
                Toggle("Allow Siri & Claude to read amounts", isOn: binding(\.financeAmounts))
            } header: {
                Text("Phone sections Claude can read")
            } footer: {
                Text("Read-only, from the latest backup this iPhone uploaded. Without the amounts switch Finance shows only counts and categories. Photos lets Claude search the archive, see thumbnails and queue titles, favorites, albums and people names. Music (on unless you switch it off) lets Claude see your liked songs, playlists, artists and albums and queue likes, playlist changes and downloads; it never plays anything. Inventory lets Claude list your objects and queue new ones, edits, photos and deletions; their prices only with the amounts switch.")
            }
            .disabled(!loaded || busy)

            Section {
                if grants.isEmpty {
                    Text(loaded ? "No client is connected." : "Loading…").foregroundStyle(.secondary)
                }
                ForEach(grants) { g in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(g.clientName)
                        Text("Connected \(Self.day(g.createdAt)) · last used \(Self.day(g.lastUsedAt))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("Revoke", role: .destructive) { Task { await revoke(g.id) } }
                    }
                }
                if grants.count > 1 {
                    Button("Revoke all", role: .destructive) { Task { await revokeAll() } }
                }
            } header: {
                Text("Authorized clients")
            } footer: {
                Text("Swipe to revoke: Claude loses access at once and must sign in again.")
            }

            Section {
                NavigationLink {
                    ClaudeAuditView()
                } label: {
                    Label("Tool calls log", systemImage: "list.bullet.rectangle")
                }
            }

            Section {
                if commandResults.isEmpty {
                    Text(loaded ? "Nothing yet." : "Loading…").foregroundStyle(.secondary)
                }
                ForEach(commandResults) { r in
                    ClaudeCommandRow(record: r)
                }
            } header: {
                Text("Changes from Claude")
            } footer: {
                Text("What Claude asked to change on this iPhone (Reminders, Calendar, Notes…) and whether it was applied. nowfrog applies them when it opens. The Journal is never changed.")
            }

            if let message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Claude")
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $loginFor, onDismiss: { Task { await afterLogin() } }) { target in
            LoginSheet(service: target.id)
        }
    }

    /// After a login from a row: once sharing is on, send the new login at once; otherwise the row asks to share.
    private func afterLogin() async {
        let before = Set(ready.keys)
        ready = await env.claudeSharePayload()
        guard !Set(ready.keys).subtracting(before).isEmpty else { return }
        if UserDefaults.standard.bool(forKey: AppEnvironment.claudeAutoShareKey) { await share() }
    }

    private func binding(_ path: WritableKeyPath<ClaudeConnector.Settings, Bool>) -> Binding<Bool> {
        Binding(
            get: { settings[keyPath: path] },
            set: { value in
                var next = settings
                next[keyPath: path] = value
                settings = next
                Task { await save(next) }
            }
        )
    }

    private func client() async -> ClaudeConnectorAPI? {
        guard await env.isLoggedIn(.nowfrog), let api = await env.api(for: .nowfrog) else {
            error = "Log in to nowfrog in Connections first."
            return nil
        }
        return ClaudeConnectorAPI(api: api)
    }

    private func load() async {
        ready = await env.claudeSharePayload()
        guard let c = await client() else { return }
        do {
            settings = try await c.settings()
            UserDefaults.standard.set(settings.financeAmounts, forKey: Self.amountsDefaultsKey)
            grants = try await c.grants()
            shared = try await c.sharedServices()
            await env.claudeCommands.pull()
            commandResults = Array(await env.claudeCommands.recentResults().prefix(20))
            loaded = true
            error = nil
        } catch {
            self.error = AppEnvironment.describe(error)
        }
    }

    private func save(_ next: ClaudeConnector.Settings) async {
        guard let c = await client() else { return }
        busy = true
        defer { busy = false }
        do {
            settings = try await c.save(next)
            UserDefaults.standard.set(settings.financeAmounts, forKey: Self.amountsDefaultsKey)
            error = nil
        } catch {
            self.error = AppEnvironment.describe(error)
            await load()
        }
    }

    private func share() async {
        guard let c = await client() else { return }
        busy = true
        defer { busy = false }
        let payload = await env.claudeSharePayload()
        ready = payload
        do {
            shared = try await c.share(payload)
            UserDefaults.standard.set(true, forKey: AppEnvironment.claudeAutoShareKey)
            message = "Shared \(payload.count) service\(payload.count == 1 ? "" : "s") with Claude. nowfrog keeps them up to date at each launch."
            error = nil
        } catch {
            self.error = AppEnvironment.describe(error)
        }
    }

    private func stopSharing() async {
        guard let c = await client() else { return }
        busy = true
        defer { busy = false }
        do {
            try await c.forgetShared()
            UserDefaults.standard.set(false, forKey: AppEnvironment.claudeAutoShareKey)
            shared = [:]
            message = "Claude can no longer reach your services."
        } catch {
            self.error = AppEnvironment.describe(error)
        }
    }

    private func revoke(_ id: String) async {
        guard let c = await client() else { return }
        do {
            try await c.revoke(id)
            grants.removeAll { $0.id == id }
        } catch {
            self.error = AppEnvironment.describe(error)
        }
    }

    private func revokeAll() async {
        guard let c = await client() else { return }
        do {
            try await c.revokeAll()
            grants = []
        } catch {
            self.error = AppEnvironment.describe(error)
        }
    }

    static func day(_ iso: String) -> String {
        guard let d = ISODate.parse(iso) else { return iso }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Every tool call Claude made through the connector (newest first, last 30 days).
struct ClaudeAuditView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var entries: [ClaudeConnector.AuditEntry] = []
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        List {
            if let error {
                Text(error).foregroundStyle(.red)
            }
            if loaded && entries.isEmpty {
                Text("No calls yet.").foregroundStyle(.secondary)
            }
            ForEach(entries) { e in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Image(systemName: e.ok ? "checkmark.circle" : "exclamationmark.triangle")
                            .foregroundStyle(e.ok ? Color.green : Color.orange)
                        Text(e.tool).font(.callout.monospaced())
                        Spacer()
                        Text(Self.kindLabel(e.kind)).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("\(ClaudeSettingsView.day(e.at)) · \(e.client)").font(.caption).foregroundStyle(.secondary)
                    if let err = e.error {
                        Text(err).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        }
        .navigationTitle("Tool calls")
        .refreshable { await load() }
        .task { await load() }
    }

    static func kindLabel(_ kind: String) -> String {
        switch kind {
        case "read": return "Read"
        case "write": return "Change"
        case "pending": return "Asked to confirm"
        case "confirm": return "Confirmed"
        default: return kind
        }
    }

    private func load() async {
        guard await env.isLoggedIn(.nowfrog), let api = await env.api(for: .nowfrog) else {
            error = "Log in to nowfrog in Connections first."
            return
        }
        do {
            entries = try await ClaudeConnectorAPI(api: api).audit(days: 30, limit: 500)
            loaded = true
            error = nil
        } catch {
            self.error = AppEnvironment.describe(error)
        }
    }
}

extension AppEnvironment {
    /// Set by "Share connections", cleared by "Stop sharing".
    static let claudeAutoShareKey = "claude.autoShare"

    /// The logins this iPhone holds, for the services Claude may reach.
    func claudeSharePayload() async -> [String: ClaudeConnector.SharedService] {
        var tokens: [ServiceID: String] = [:]
        for id in ClaudeConnector.shareable {
            if let t = await credentials.token(for: id) { tokens[id] = t }
        }
        return ClaudeConnector.sharePayload(urls: endpoints.urls, tokens: tokens)
    }

    /// Tokens rotate (ExploreIT renews its JWT, FrogShop's session slides): once Andrea chose to share, send the
    /// current ones again at launch so Claude never works with an expired copy.
    func refreshClaudeConnections() async {
        guard UserDefaults.standard.bool(forKey: Self.claudeAutoShareKey),
              await isLoggedIn(.nowfrog), let api = await api(for: .nowfrog) else { return }
        let payload = await claudeSharePayload()
        guard !payload.isEmpty else { return }
        _ = try? await ClaudeConnectorAPI(api: api).share(payload)
    }
}

/// One of Claude's changes: its summary and how it went.
private struct ClaudeCommandRow: View {
    let record: ClaudeCommandRecord

    private var outcome: String {
        let message = record.message.map { ": \($0)" } ?? ""
        switch record.status {
        case .applied: return "Applied" + message
        case .failed: return "Failed" + message
        case .rejected: return "Rejected" + message
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(record.summary.isEmpty ? record.type : record.summary)
            Text(outcome)
                .font(.caption)
                .foregroundStyle(record.status == .applied ? Color.secondary : Color.red)
        }
    }
}
