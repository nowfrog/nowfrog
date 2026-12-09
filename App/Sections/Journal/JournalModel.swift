import SwiftUI
import UIKit
import LocalAuthentication
import NowfrogCore

/// The Journal as the screens see it. Entries are in memory only while the Journal is unlocked: closing it, leaving
/// the app or locking the phone drops them (`purge`). Nothing here ever feeds search, Today, widgets or Siri.
@MainActor @Observable
final class JournalModel {
    private(set) var lock = JournalLock()
    private(set) var entries: [JournalEntry] = []
    private(set) var settings = JournalSettings()
    private(set) var loadReport: LoadReport?
    private(set) var authenticating = false
    /// Why the last unlock did not happen (cancelled, no passcode…).
    var lockMessage: String?
    var errorMessage: String?
    var hasError: Bool {
        get { errorMessage != nil }
        set { if !newValue { errorMessage = nil } }
    }

    let calendar = Calendar.autoupdatingCurrent
    @ObservationIgnored let store: JournalStore
    @ObservationIgnored let folders: LocalFolders
    @ObservationIgnored let weather: JournalWeatherClient
    @ObservationIgnored private var started = false
    /// Set when the app went to the background with the Journal showing: ask again as soon as it is back.
    @ObservationIgnored var promptWhenActive = false

    init(folders: LocalFolders, transport: any HTTPTransport) {
        self.folders = folders
        store = JournalStore(directory: folders.url(.journal), now: { Date() }, calendar: .autoupdatingCurrent)
        weather = JournalWeatherClient(transport: transport)
    }

    var isUnlocked: Bool { lock.isUnlocked }

    func start() {
        guard !started else { return }
        started = true
        scheduleReminders()
        // Recordings left behind by a crash or a kill mid-recording (also the old temporary location).
        let journal = folders.url(.journal)
        Task.detached(priority: .utility) {
            JournalScratch.sweep(journal: journal, temporary: FileManager.default.temporaryDirectory)
        }
    }

    // MARK: Lock

    /// The Journal appeared on screen.
    func opened() {
        lock.opened(at: Date())
        if lock.isUnlocked { reload() }
    }

    /// The Journal left the screen: next time asks again.
    func closed() {
        promptWhenActive = false
        lock.closed()
        purge()
    }

    /// The app went to the background (or the Diary was locked).
    func backgrounded() {
        if lock.openedAt != nil { promptWhenActive = true }
        lock.backgrounded()
        purge()
    }

    /// A real Face ID / passcode success (from this screen or the Diary's gate). Never called without one.
    func authenticated() {
        lock.authenticated(at: Date())
        if lock.isUnlocked { reload() }
    }

    /// Face ID, falling back to the device passcode. Without a passcode on the device the Journal stays shut.
    func unlock() async {
        guard !authenticating, !lock.isUnlocked else { return }
        authenticating = true
        defer { authenticating = false }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            lockMessage = "Set a passcode on this iPhone (Settings › Face ID & Passcode) to open your Journal."
            return
        }
        do {
            if try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open your Journal.") {
                lockMessage = nil
                authenticated()
            }
        } catch {
            lockMessage = error.localizedDescription
        }
    }

    private func purge() {
        entries = []
        loadReport = nil
        let store = self.store
        Task { await store.close() }
    }

    // MARK: Reading

    func reload() {
        let store = self.store
        Task {
            let report = await store.load()
            let all = await store.all()
            let s = await store.settings()
            // Locked again while reading: keep nothing.
            guard self.lock.isUnlocked else { await store.close(); return }
            self.entries = all
            self.settings = s
            self.loadReport = report
        }
    }

    private func refresh() async {
        let all = await store.all()
        if lock.isUnlocked { entries = all }
    }

    func entry(_ id: UUID) -> JournalEntry? { entries.first { $0.id == id } }

    func attachmentURL(_ a: JournalAttachment, of id: UUID) async -> URL? {
        await store.attachmentURL(a, of: id)
    }

    // MARK: Changing

    @discardableResult
    func create(_ draft: JournalDraft) async -> JournalEntry? {
        await run { try await $0.create(draft) }
    }

    @discardableResult
    func update(_ entry: JournalEntry) async -> JournalEntry? {
        await run { try await $0.update(entry) }
    }

    func setBookmarked(_ entry: JournalEntry, _ on: Bool) {
        let id = entry.id
        Task { _ = await run { try await $0.setBookmarked(id, on) } }
    }

    func delete(_ entry: JournalEntry) {
        let id = entry.id
        Task { _ = await run { try await $0.delete(id) } }
    }

    @discardableResult
    func addAttachment(_ data: Data, kind: JournalAttachmentKind, ext: String, to id: UUID) async -> JournalAttachment? {
        await run { try await $0.addAttachment(data, kind: kind, fileExtension: ext, to: id) }
    }

    func removeAttachment(_ a: JournalAttachment, from id: UUID) async {
        _ = await run { try await $0.removeAttachment(a, from: id) }
    }

    func importAppleJournal(from folder: URL) async -> JournalImportReport? {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        return await run { try await $0.importAppleJournal(from: folder) }
    }

    func saveSettings(_ s: JournalSettings) {
        settings = s
        Task {
            _ = await run { try await $0.saveSettings(s) }
            scheduleReminders()
        }
    }

    private func run<T: Sendable>(_ work: @escaping @Sendable (JournalStore) async throws -> T) async -> T? {
        guard lock.isUnlocked else { return nil }
        do {
            let value = try await work(store)
            await refresh()
            return value
        } catch {
            errorMessage = error.localizedDescription
            await refresh()
            return nil
        }
    }

    // MARK: Around an entry

    /// The daily reminder. Only when protected data is readable: a locked phone must not look like "no reminder".
    func scheduleReminders() {
        guard UIApplication.shared.isProtectedDataAvailable else { return }
        let store = self.store
        let calendar = self.calendar
        Task {
            let s = await store.settings()
            let plan = JournalReminder.plan(s, now: Date(), calendar: calendar, days: 14)
            await LocalNotifications.apply(plan, prefix: JournalReminder.prefix)
        }
    }

    /// "From your day": what the other sections logged today (never the Diary's own).
    func suggestions(for day: Date) async -> [JournalSuggestion] {
        let dirs = TodayModel.activityFolders.map { folders.url($0) }
        let calendar = self.calendar
        return await Task.detached {
            var events: [ActivityEvent] = []
            for dir in dirs { events += (try? ActivityLog(directory: dir).read().events) ?? [] }
            return JournalSuggestions.make(events, day: day, calendar: calendar)
        }.value
    }

    var insights: JournalInsights { JournalInsights.make(entries, now: Date(), calendar: calendar) }
}
