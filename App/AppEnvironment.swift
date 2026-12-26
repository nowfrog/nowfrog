import SwiftUI
import NowfrogCore
import os

/// Everything the app shares: folders, connections, sync, search. Created once in `NowfrogApp`.
@MainActor @Observable
final class AppEnvironment {
    let folders: LocalFolders
    let monitor: ConnectionMonitor
    let queue: SyncQueue
    let engine: SyncEngine
    let mirrors: MirrorStore
    let search: SearchIndex
    let credentials: any CredentialStore
    let transport: any HTTPTransport
    /// The owner's profile (Documents/Profile/profile.json) for the Life Clock.
    let profile: ProfileModel
    /// Tab bar, launch tab and accent (Documents/Profile/preferences.json).
    let shell: ShellModel
    /// Life sections kept as files in Documents; their stores are shared with the App Intents (`LifeStores`).
    let counters: CountersModel
    let reminders: RemindersModel
    /// nowfrog's own calendar (Documents/Calendar), with the reminders shown on their day.
    let calendar: CalendarModel
    let subscriptions: SubscriptionsModel
    /// Finance (Documents/Finance, private): accounts, net worth with the FrogShop inventory, budgets.
    let finance: FinanceModel
    /// Books: the BookFrog client (server-backed, mirrored and queued offline).
    let books: BooksModel
    /// NowMovies lists, mirrored offline; changes go through the sync queue.
    let movies: MoviesModel
    /// Games: the HalfFrog library mirrored on the phone (MirrorStore), changes and uploads through the queue.
    let games: GamesModel
    /// FrogShop (server-backed): mirror, queued changes, activity log in Documents/Shop.
    let shop: ShopModel
    /// TV Shows (TVfrog standard edition): mirror + queued changes + activity log (Documents/TV Shows).
    let tvShows: TVShowsModel
    /// Social: Presence (daily snapshots from the nowfrog Worker, Documents/Presence) and RSS (Documents/RSS).
    let presence: PresenceModel
    let rss: RSSModel
    /// Today's card order and visibility (Documents/Profile/today.json) and the bits it reads beyond the sections' models.
    let today: TodayModel
    /// Time spent consuming content (Life Clock, Today card).
    let timeSpent: TimeSpentModel
    /// "Send to Social queue" (RSS…): a draft in the BufferBuddy queue; copied to the clipboard when not logged in.
    var socialQueue: any SocialQueueSink = BufferBuddySocialQueueSink()
    /// ExploreIT: the photo library mirrored on the phone (MirrorStore), edits and uploads through the queue.
    let exploreit: ExploreModel
    /// SmileAI (cloud part only): gallery and Shorts mirrored offline, changes and uploads through the queue.
    let smileai: SmileAIModel
    /// Journal (Documents/Journal, complete file protection): entries in memory only while it is unlocked.
    let journal: JournalModel
    /// Voice Memos (Documents/Voice Memos): recordings, transcripts, folders; the app's one recorder and memo player.
    let voiceMemos: VoiceMemosModel
    /// Notes (Documents/Notes): Markdown notes in folders, pictures and files, Face ID locks, Claude's inbox.
    let notes: NotesModel
    /// Wardrobe (Documents/Wardrobe: Items, Looks): clothes with cut-out photos, looks, favourites.
    let wardrobe: WardrobeModel
    /// Life › Inventory (Documents/Inventory, private): objects, places, physical books and the Wardrobe's value.
    let inventory: InventoryModel
    /// Claude's changes to the phone-only sections (the Worker's command inbox), applied through the stores above.
    let claudeCommands: ClaudeCommandsModel
    /// Library › Saved (Documents/Saved): pages, videos, posts and files kept on the phone for offline reading.
    let saved: SavedModel
    /// Library › Photos: the archive published by the PC (thumbnails, index) plus Documents/Photos/library.json.
    let photos: PhotosModel
    /// Life › Atlas: the places of the photos (atlas.json and shapes published by the PC next to the manifest).
    let atlas: AtlasModel
    /// "Send to nowfrog" (share extension, Shortcuts): takes the handed-over items into the sections, shows the summary.
    let shareIntake: ShareIntake
    /// nowfrog Wrapped: the yearly recap in stories, one frozen snapshot per year in Documents/Wrapped.
    let wrapped: WrappedModel

    private(set) var endpoints: ServiceEndpoints
    var statuses: [ServiceID: ConnectionStatus] = [:]
    var failedChanges: [FailedChange] = []
    var showSettings = false
    /// The Spotifrog world (full screen) and its engine, created the first time Music opens.
    var showMusic = false
    private(set) var music: MusicService?
    private(set) var musicError: String?
    @ObservationIgnored private var musicLoading: Task<MusicService?, Never>?
    /// Shared by every Diary screen and by search; reset when the app goes to the background.
    var diaryUnlocked = false
    private(set) var isSyncing = false
    private(set) var isBackingUp = false
    private(set) var lastBackupReport: BackupReport?
    private(set) var lastBackupAt: Date? = nil
    /// Where the running backup is (nil when none runs): Settings shows it.
    private(set) var backupProgress: BackupProgress?
    /// Why the last backup did not end ("Cancelled", paused in the background); nil once one ends or starts.
    private(set) var backupNote: String?
    /// On while nowfrog is in the background: a running backup stops.
    @ObservationIgnored private let backupPause = BackupPause()
    /// On when the user cancels the running backup.
    @ObservationIgnored private let backupCancel = BackupPause()
    @ObservationIgnored private var backupTime = UIBackgroundTaskIdentifier.invalid

    @ObservationIgnored private var statusTask: Task<Void, Never>?
    private let bundledEndpoints: ServiceEndpoints

    static let backupInterval: TimeInterval = 6 * 3600

    init() {
        let fm = FileManager.default
        folders = LocalFolders(documents: fm.urls(for: .documentDirectory, in: .userDomainMask)[0],
                               support: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
        try? folders.ensureCreated()
        let store = JSONFileStore(directory: folders.stateDirectory)
        monitor = ConnectionMonitor(store: store)
        queue = SyncQueue(store: store)
        mirrors = MirrorStore(store: store)
        search = SearchIndex()
        credentials = KeychainCredentialStore()
        transport = URLSessionTransport()
        profile = ProfileModel(store: ProfileStore(folders: folders))
        shell = ShellModel(store: ShellPreferencesStore(folders: folders))
        today = TodayModel(folders: folders)
        timeSpent = TimeSpentModel(folders: folders)
        let life = LifeStores.shared
        counters = CountersModel(store: life.counters)
        reminders = RemindersModel(store: life.reminders)
        calendar = CalendarModel(store: life.calendar)
        subscriptions = SubscriptionsModel(store: life.subscriptions)
        books = BooksModel(folders: folders, mirrors: mirrors, queue: queue, search: search,
                           credentials: credentials, transport: transport)
        let moviesModel = MoviesModel(folders: folders, mirrors: mirrors, queue: queue, search: search,
                                      credentials: credentials, transport: transport)
        movies = moviesModel
        let gamesSession = GamesSession(credentials: credentials)
        let gamesFiles = folders.stateDirectory.appendingPathComponent("halffrog-files", isDirectory: true)
        let gamesCache = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("halffrog", isDirectory: true)
        let gamesStore = GamesStore(mirrors: mirrors, queue: queue, activityDirectory: folders.url(.games),
                                    filesDirectory: gamesFiles, cacheDirectory: gamesCache,
                                    now: { Date() }, calendar: .autoupdatingCurrent)
        games = GamesModel(store: gamesStore, session: gamesSession, transport: transport, searchIndex: search,
                           filesDirectory: gamesFiles, cacheDirectory: gamesCache,
                           exportsDirectory: folders.url(.exports))
        let halffrog = HalfFrogAdapter(store: gamesStore, queue: queue, session: gamesSession, transport: transport, now: { Date() })
        shop = ShopModel(folders: folders, mirrors: mirrors, queue: queue)
        finance = FinanceModel(directory: folders.url(.finance), transport: transport, search: search)
        finance.connect(shop: shop.store, subscriptions: subscriptions)
        presence = PresenceModel(store: PresenceStore(directory: folders.url(.presence)))
        rss = RSSModel(store: RSSStore(directory: folders.url(.rss),
                                       cacheDirectory: folders.stateDirectory.appendingPathComponent("rss", isDirectory: true),
                                       transport: transport),
                       search: search)
        let exploreSession = ExploreSessionStore(credentials: credentials)
        let exploreFiles = folders.stateDirectory.appendingPathComponent("exploreit-files", isDirectory: true)
        let exploreCache = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("exploreit", isDirectory: true)
        let exploreStore = ExploreStore(mirrors: mirrors, queue: queue, activityDirectory: folders.url(.exploreit),
                                        filesDirectory: exploreFiles, cacheDirectory: exploreCache, now: { Date() })
        exploreit = ExploreModel(store: exploreStore, session: exploreSession, transport: transport, searchIndex: search,
                                 filesDirectory: exploreFiles, cacheDirectory: exploreCache,
                                 inbox: ExploreInbox(directory: ExploreModel.inboxDirectory()))
        let exploreAdapter = ExploreITAdapter(store: exploreStore, queue: queue, session: exploreSession, transport: transport, now: { Date() })
        let smileSession = SmileAIAppSession(credentials: credentials)
        let smileProgress = SmileUploadProgress()
        let smileStore = SmileAIStore(mirrors: mirrors, queue: queue, activityDirectory: folders.url(.smileai),
                                      filesDirectory: SmileAIPaths.files, cacheDirectory: SmileAIPaths.cache,
                                      inboxDirectory: SmileAIPaths.inbox, now: { Date() })
        smileai = SmileAIModel(store: smileStore, session: smileSession, transport: transport, searchIndex: search,
                               progress: smileProgress)
        let smileAdapter = SmileAIAdapter(store: smileStore, queue: queue, session: smileSession, transport: transport,
                                          uploader: URLSessionSmileUploader(progress: smileProgress), now: { Date() })
        journal = JournalModel(folders: folders, transport: transport)
        voiceMemos = VoiceMemosModel(directory: folders.url(.voiceMemos), search: search)
        notes = NotesModel(directory: folders.url(.notes), search: search)
        shareIntake = ShareIntake()
        wrapped = WrappedModel(folders: folders)
        saved = SavedModel(directory: folders.url(.saved), search: search)
        let photosModel = PhotosModel(documents: folders.documents, stateDirectory: folders.stateDirectory, transport: transport)
        photos = photosModel
        atlas = AtlasModel()
        let photoSender = PhotoCommandSender()
        photoSender.model = photosModel
        let photoDeleter = PhotoCommandDeleter()
        photoDeleter.model = photosModel
        let photoEditor = PhotoCommandEditor()
        photoEditor.model = photosModel
        let photoSaver = SavedPhotoSaver()
        photoSaver.photos = photosModel
        photoSaver.saved = saved
        wardrobe = WardrobeModel(directory: folders.url(.wardrobeItems).deletingLastPathComponent(), search: search)
        inventory = InventoryModel(directory: folders.url(.inventory))
        let gamesModel = games
        let musicBridge = MusicCommandBridge()
        claudeCommands = ClaudeCommandsModel(
            stateDirectory: folders.stateDirectory,
            stores: ClaudeCommandStores(reminders: life.reminders, calendar: life.calendar, counters: life.counters,
                                        subscriptions: life.subscriptions, finance: finance.store, notes: notes.store,
                                        voiceMemos: voiceMemos.store, wardrobe: wardrobe.store, rss: rss.store,
                                        saved: saved.store, photos: photosModel.store, photoSender: photoSender,
                                        photoDeleter: photoDeleter, photoSaver: photoSaver, photoEditor: photoEditor,
                                        games: gamesModel.store, gamesRefresh: { await gamesModel.refreshFromServer() },
                                        music: musicBridge, wardrobePhotos: WardrobeCommandPhotos(),
                                        noteImages: NoteCommandImages(), inventory: inventory.store,
                                        inventoryPhotos: InventoryCommandPhotos()))
        let bundled = Self.loadBundledEndpoints()
        let tvMetadata = TVMetadataClient(transport: transport)
        let tvLibrary = TVLibrary(mirrors: mirrors, queue: queue, activity: ActivityLog(directory: folders.url(.tvShows)),
                                  metadata: tvMetadata,
                                  uploads: folders.stateDirectory.appendingPathComponent("tvfrog-uploads", isDirectory: true))
        let tvAPI = Self.tvfrogAPIProvider(bundled: bundled, credentials: credentials, transport: transport)
        tvShows = TVShowsModel(library: tvLibrary, metadata: tvMetadata, search: search, credentials: credentials, api: tvAPI)
        // Section adapters register here as each phase lands.
        engine = SyncEngine(queue: queue, monitor: monitor,
                            adapters: [books.adapter, moviesModel.adapter, halffrog, shop.adapter,
                                       TVfrogAdapter(library: tvLibrary, api: tvAPI), SocialStores.shared.adapter, exploreAdapter, smileAdapter],
                            now: { Date() })
        books.attach(engine: engine)
        var current = bundled
        for id in ServiceID.allCases {
            if let s = UserDefaults.standard.string(forKey: "endpoint.\(id.rawValue)"), let u = URL(string: s), u.scheme == "https" {
                current.urls[id] = u
            }
        }
        bundledEndpoints = bundled
        endpoints = current
        let t = UserDefaults.standard.double(forKey: "lastBackupAt")
        lastBackupAt = t > 0 ? Date(timeIntervalSince1970: t) : nil
        games.requestSync = { [weak self] in
            Task { await self?.sync(.halffrog) }
        }
        games.syncAndWait = { [weak self] in
            guard let self else { return }
            await self.engine.syncAfresh(.halffrog)
            await self.refreshFailed()
        }
        shop.attach(self)
        SocialStores.connect(self)
        let worker: @MainActor () async -> APIClient? = { [weak self] in
            guard let self, await self.isLoggedIn(.nowfrog) else { return nil }
            return await self.api(for: .nowfrog)
        }
        presence.api = worker
        presence.transport = transport
        rss.api = worker
        timeSpent.api = worker
        notes.api = worker
        claudeCommands.api = worker
        photos.api = worker
        atlas.api = worker
        inventory.api = worker
        inventory.connect(books: books, wardrobe: wardrobe, finance: finance)
        photos.env = self
        musicBridge.env = self
        claudeCommands.afterApply = { [weak self] report in
            guard let self else { return }
            self.reminders.scheduleNotifications()
            self.calendar.scheduleNotifications()
            self.subscriptions.scheduleNotifications()
            if report.sections.contains("rss") { await self.rss.reloadMeta() }
            if report.sections.contains("saved") { await self.saved.reload() }
            if report.sections.contains("photos") { await self.photos.reloadLibrary() }
            if report.sections.contains("games") { self.games.scheduleSync() }
            if report.sections.contains("wardrobe") { self.wardrobe.reloadPhotos() }
            // library.json first, so the backup below carries Claude's music changes
            if report.sections.contains("music") { await musicBridge.libraryChanged() }
            self.startAutomaticBackup()
        }
        exploreit.syncHandler = { [weak self] in await self?.sync(.exploreit) }
        smileai.nowfrogAPI = worker
        smileai.requestSync = { [weak self] in
            Task { await self?.sync(.smileai) }
        }
        tvShows.syncHandler = { [weak self] in await self?.sync(.tvfrog) }
        voiceMemos.music = { [weak self] in self?.music }
        shareIntake.env = self
        saved.api = worker
        saved.env = self
        saved.youtubeLink.provider = { [weak self] in await self?.ensureMusic()?.youtube }
    }

    /// TVfrog's folder (`…/tvfrog/`, always with the final slash), the Settings override first.
    nonisolated static func tvfrogBase(bundled: ServiceEndpoints) -> URL? {
        var url = bundled.url(.tvfrog)
        if let s = UserDefaults.standard.string(forKey: "endpoint.tvfrog"), let u = URL(string: s), u.scheme == "https" { url = u }
        guard let url else { return nil }
        return url.absoluteString.hasSuffix("/") ? url : URL(string: url.absoluteString + "/")
    }

    /// The TVfrog client with the current address and login token; nil when logged out.
    nonisolated static func tvfrogAPIProvider(bundled: ServiceEndpoints, credentials: any CredentialStore,
                                              transport: any HTTPTransport) -> @Sendable () async -> TVfrogAPI? {
        return {
            guard let base = tvfrogBase(bundled: bundled), let token = await credentials.token(for: .tvfrog) else { return nil }
            return TVfrogAPI(baseURL: base, token: token, transport: transport)
        }
    }

    /// Base URLs come from `services.json`, generated at build time (not in git: the hostnames carry account names).
    private static func loadBundledEndpoints() -> ServiceEndpoints {
        guard let url = Bundle.main.url(forResource: "services", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? ServiceEndpoints.decode(data) else { return ServiceEndpoints(urls: [:]) }
        return decoded
    }

    // MARK: Lifecycle

    func openMusic() {
        showMusic = true
        Task { _ = await ensureMusic() }
    }

    func ensureMusic() async -> MusicService? {
        if let music { return music }
        if musicLoading == nil {
            let dir = folders.stateDirectory
            let backupDir = folders.url(.music)
            musicLoading = Task {
                do { return try await MusicService.open(stateDirectory: dir, backupDirectory: backupDir) } catch {
                    self.musicError = error.localizedDescription
                    return nil
                }
            }
        }
        let m = await musicLoading?.value
        if m == nil { musicLoading = nil } else { music = m; musicError = nil }
        return m
    }

    func start() async {
        guard statusTask == nil else { return }
        counters.start()
        reminders.start()
        calendar.start()
        subscriptions.start()
        finance.start()
        books.start()
        movies.syncHandler = { [weak self] in await self?.sync(.nowmovies) }
        movies.start()
        games.start()
        shop.start()
        tvShows.start()
        presence.start()
        rss.start()
        exploreit.start()
        smileai.start()
        journal.start()
        voiceMemos.start()
        notes.start()
        wardrobe.start()
        inventory.start()
        SearchFeeds.start(self)
        saved.start()
        photos.start()
        timeSpent.start(self)
        Task { await shareIntake.process() }
        // the share sheet's pick lists, once the sections have read their libraries
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self else { return }
            ShareCatalogWriter.write(self)
        }
        let monitor = self.monitor
        statusTask = Task { [weak self] in
            for await snapshot in await monitor.updates() {
                self?.statuses = snapshot
            }
        }
        await refreshFailed()
        Task { await refreshClaudeConnections() }
        Task { await claudeCommands.pull() }
    }

    /// Called whenever the app comes to the foreground: sync everything, back up if due.
    func becameActive() async {
        if UIApplication.shared.applicationState != .background { backupPause.isOn = false }
        if statusTask != nil { Task { await shareIntake.process() } }
        subscriptions.refresh()
        Task { await finance.becameActive() }
        reminders.scheduleNotifications()
        calendar.scheduleNotifications()
        presence.becameActive()
        rss.becameActive()
        Task { await notes.pullInbox() }
        Task { await claudeCommands.pull() }
        saved.becameActive()
        // "Now in Cinemas" for Movies and the Coming out widget: downloaded again at most every 12 hours
        Task { await movies.refreshCinemas() }
        photos.becameActive()
        Task { await inventory.becameActive() }
        timeSpent.becameActive()
        journal.scheduleReminders()
        await syncAll()
        if !backupPending, let last = lastBackupAt, Date().timeIntervalSince(last) < Self.backupInterval { return }
        startAutomaticBackup()
    }

    /// Music keeps nowfrog running in the background, where iOS ends an app that uses much CPU for a minute: a running
    /// backup stops there (the file being uploaded gets a little time to finish) and goes on at the next `becameActive`.
    func enteredBackground() {
        timeSpent.enteredBackground()
        backupPause.isOn = true
        guard isBackingUp, backupTime == .invalid else { return }
        backupTime = UIApplication.shared.beginBackgroundTask(withName: "backup") { [weak self] in
            MainActor.assumeIsolated { self?.endBackupTime() }
        }
    }

    private func endBackupTime() {
        guard backupTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backupTime)
        backupTime = .invalid
    }

    // MARK: Sync

    func syncAll() async {
        guard !isSyncing else { return }
        isSyncing = true
        await engine.syncAll()
        await tvShows.library.refresh()
        isSyncing = false
        await refreshFailed()
    }

    func sync(_ id: ServiceID) async {
        if id == .nowfrog {
            await backupNow()
            return
        }
        await engine.sync(id)
        await refreshFailed()
    }

    /// One service's sync for a progress bar: each stage goes to `progress`, the outcome comes back.
    func sync(_ id: ServiceID, progress: @escaping ProgressHandler) async -> SyncEngine.Outcome {
        let outcome = await engine.sync(id, progress: progress)
        await refreshFailed()
        return outcome
    }

    func refreshFailed() async {
        failedChanges = await queue.failed()
    }

    func retry(_ change: FailedChange) async {
        await queue.retryFailed(change.change.id)
        if change.change.service == .frogshop { await shop.store.refresh() }
        await sync(change.change.service)
    }

    func discard(_ change: FailedChange) async {
        await queue.discardFailed(change.change.id)
        if change.change.service == .frogshop {
            await shop.store.cleanUploads()
            await shop.store.refresh()
        }
        await refreshFailed()
    }

    // MARK: Connections

    /// Changes a service's address. Only https addresses are accepted; moving to another host forgets the login,
    /// so a token is never sent to a server it was not issued by.
    func setEndpoint(_ url: URL?, for id: ServiceID) async throws {
        let target: URL?
        if let url {
            guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { throw AppError.badAddress }
            target = url
        } else {
            target = bundledEndpoints.url(id)
        }
        if target?.host?.lowercased() != endpoints.url(id)?.host?.lowercased() {
            await credentials.setToken(nil, for: id)
        }
        if let url {
            UserDefaults.standard.set(url.absoluteString, forKey: "endpoint.\(id.rawValue)")
        } else {
            UserDefaults.standard.removeObject(forKey: "endpoint.\(id.rawValue)")
        }
        endpoints.urls[id] = target
    }

    func api(for id: ServiceID) async -> APIClient? {
        guard let base = endpoints.url(id) else { return nil }
        let token = await credentials.token(for: id)
        // FrogShop authenticates with its session cookie, the others with a bearer token.
        let auth: AuthScheme? = token.map { id == .frogshop ? .cookie(name: FrogShopAPI.cookieName, value: $0) : .bearer($0) }
        return APIClient(baseURL: base, auth: auth ?? .none, transport: transport)
    }

    func isLoggedIn(_ id: ServiceID) async -> Bool {
        await credentials.token(for: id) != nil
    }

    func logIn(_ id: ServiceID, password: String) async throws {
        guard let base = endpoints.url(id) else { throw AppError.noServer }
        switch id {
        case .nowfrog:
            let api = APIClient(baseURL: base, auth: .none, transport: transport)
            let session = try await NowfrogAccount.login(api: api, password: password)
            await credentials.setToken(session.token, for: .nowfrog)
            await monitor.recordSuccess(.nowfrog, at: Date(), pending: 0)
        case .bookfrog:
            try await books.logIn(password: password)
            await monitor.recordSuccess(.bookfrog, at: Date(), pending: await queue.pendingCount(for: .bookfrog))
            Task { await sync(.bookfrog) }
        case .nowmovies:
            let session = try await NowMoviesAPI(baseURL: base, token: nil, transport: transport).login(password: password)
            await credentials.setToken(session.token, for: .nowmovies)
            await monitor.recordSuccess(.nowmovies, at: Date(), pending: await queue.pendingCount(for: .nowmovies))
            await movies.refreshLogin()
            Task { await self.sync(.nowmovies) }
        case .halffrog:
            try await games.logIn(password: password)
            await monitor.recordSuccess(.halffrog, at: Date(), pending: 0)
            Task { await self.sync(.halffrog) }
        case .frogshop:
            let session = try await FrogShopAPI.login(baseURL: base, password: password, transport: transport)
            await credentials.setToken(session, for: .frogshop)
            await monitor.recordSuccess(.frogshop, at: Date(), pending: await queue.pendingCount(for: .frogshop))
        case .tvfrog:
            let token = try await TVfrogAPI.login(baseURL: Self.tvfrogBase(bundled: bundledEndpoints) ?? base, password: password,
                                                  deviceName: "nowfrog (\(UIDevice.current.model))", transport: transport)
            await credentials.setToken(token, for: .tvfrog)
            await monitor.recordSuccess(.tvfrog, at: Date(), pending: await queue.pendingCount(for: .tvfrog))
            await tvShows.refreshLoginState()
        case .bufferbuddy:
            let token = try await SocialStores.logIn(base: base, transport: transport, password: password)
            await credentials.setToken(token, for: .bufferbuddy)
            // A sync before this login (no token yet) left "login expired"; the engine skips such services.
            await monitor.recordLogin(.bufferbuddy)
            await sync(.bufferbuddy)
        case .exploreit:
            try await exploreit.logIn(password: password)
            await monitor.recordSuccess(.exploreit, at: Date(), pending: await queue.pendingCount(for: .exploreit))
            Task { await self.sync(.exploreit) }
        case .smileai:
            try await smileai.logIn(password: password)
            await monitor.recordSuccess(.smileai, at: Date(), pending: await queue.pendingCount(for: .smileai))
            Task { await self.sync(.smileai) }
        default:
            throw AppError.loginNotYet(ServiceCatalog.descriptor(id).name)
        }
    }

    func logOut(_ id: ServiceID) async {
        if id == .tvfrog, let token = await credentials.token(for: .tvfrog), let base = Self.tvfrogBase(bundled: bundledEndpoints) {
            // Frees this phone's slot on the server (patched auth.php); never blocks logging out.
            let api = TVfrogAPI(baseURL: base, token: token, transport: transport)
            Task.detached { await api.logout(token: token) }
        }
        await credentials.setToken(nil, for: id)
        if id == .halffrog { await games.logOut() }
        if id == .tvfrog { await tvShows.refreshLoginState() }
        if id == .smileai { await smileai.logOut() }
    }

    /// One request to the service; returns a line for the user.
    func testConnection(_ id: ServiceID) async -> String {
        guard let api = await api(for: id) else { return AppError.noServer.localizedDescription }
        do {
            let path = id == .nowfrog ? "health" : id == .frogshop ? "api/sessione" : ""
            _ = try await api.raw("GET", path, body: nil, headers: ["Accept": "*/*"])
            return "Reachable"
        } catch APIError.unauthorized {
            return "Reachable · login needed"
        } catch {
            return Self.describe(error)
        }
    }

    /// What each part of nowfrog keeps on the server's R2 bucket (GET /usage; the Worker keeps the figures 10 minutes).
    func storageUsage() async throws -> StorageUsage {
        guard let api = await api(for: .nowfrog) else { throw AppError.noServer }
        guard await isLoggedIn(.nowfrog) else { throw APIError.unauthorized }
        return try await api.get("usage")
    }

    // MARK: Backup

    /// Deletes are sent only once this install has restored from the backup (or found it empty), so a fresh
    /// install with empty folders can never wipe the remote copy. Reset by reinstalling (UserDefaults).
    private var backupDeletesAllowed: Bool {
        get { UserDefaults.standard.bool(forKey: "backupDeletesAllowed") }
        set { UserDefaults.standard.set(newValue, forKey: "backupDeletesAllowed") }
    }

    /// True while this install has not restored yet and the remote backup is not empty: Settings suggests Restore.
    private(set) var restoreSuggested = false

    /// A backup stopped before its end (or asked for in the background): due at the next activation, whatever the hour.
    private var backupPending: Bool {
        get { UserDefaults.standard.bool(forKey: "backupPending") }
        set { UserDefaults.standard.set(newValue, forKey: "backupPending") }
    }

    /// The backups nobody asked for: at low priority (nothing awaits the task, which would raise it) and never started
    /// in the background.
    private func startAutomaticBackup() {
        guard UIApplication.shared.applicationState != .background else {
            backupPending = true
            return
        }
        Task(priority: .utility) { await self.backupNow() }
    }

    /// Stops the running backup after the request being sent; it shows as "Cancelled", not as an error.
    func cancelBackup() {
        guard isBackingUp else { return }
        backupCancel.isOn = true
    }

    func backupNow() async {
        guard !isBackingUp else { return }
        isBackingUp = true
        backupCancel.isOn = false
        backupNote = nil
        backupProgress = BackupProgress()
        // The backup reports from its own actor after every file; the screen reads the latest a few times a second.
        let latest = ProgressBox()
        let poller = Task { [weak self] in
            while !Task.isCancelled {
                if let p = latest.value { self?.backupProgress = p }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer {
            poller.cancel()
            isBackingUp = false
            backupProgress = nil
            endBackupTime()
        }
        guard await isLoggedIn(.nowfrog), let api = await api(for: .nowfrog) else { return }
        let probe = BackupClient(api: api, documents: folders.documents, monitor: monitor)
        if !backupDeletesAllowed, (try? await probe.remoteIsEmpty()) == true { backupDeletesAllowed = true }
        restoreSuggested = !backupDeletesAllowed
        let client = BackupClient(api: api, documents: folders.documents, monitor: monitor, allowDeletes: backupDeletesAllowed,
                                  hashCache: folders.stateDirectory.appendingPathComponent("backup-hashes.json"))
        let pause = backupPause, cancel = backupCancel
        let stop: @Sendable () -> Bool = { pause.isOn || cancel.isOn }
        let onProgress: @Sendable (BackupProgress) -> Void = { latest.value = $0 }
        var result = await client.backup(now: Date(), shouldStop: stop, progress: onProgress)
        // Stopped by a moment in the background, and nowfrog is in front again: go on. A request cancelled underneath
        // also ends a run as interrupted: a few more tries, then the next activation.
        var tries = 0
        while result.interrupted, !pause.isOn, !cancel.isOn, !Task.isCancelled, tries < 3 {
            tries += 1
            result = await client.backup(now: Date(), shouldStop: stop, progress: onProgress)
        }
        if result.interrupted {
            if cancel.isOn {
                // the user's choice: not due again before its time
                backupPending = false
                backupNote = "Cancelled"
            } else {
                backupPending = true
                backupNote = pause.isOn ? "Paused in the background: goes on when nowfrog is open again."
                                        : "Interrupted: goes on the next time nowfrog is opened."
            }
            return
        }
        backupPending = false
        let report = result
        lastBackupReport = report
        // Files over the size limit are never retried, so they don't keep the backup "due".
        if report.failed.isEmpty, await monitor.status(.nowfrog).state == .synced {
            let now = Date()
            lastBackupAt = now
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: "lastBackupAt")
        }
    }

    func restoreFromBackup() async throws -> Int {
        guard !isBackingUp else { throw AppError.busy }
        isBackingUp = true
        defer { isBackingUp = false }
        guard let api = await api(for: .nowfrog) else { throw AppError.noServer }
        let client = BackupClient(api: api, documents: folders.documents, monitor: monitor)
        let written = try await client.restore(into: folders.documents)
        timeSpent.reloadFiles()
        backupDeletesAllowed = true
        restoreSuggested = false
        return written
    }

    // MARK: Errors

    static func describe(_ error: Error) -> String {
        switch error {
        case APIError.offline: return "You're offline."
        case APIError.unauthorized: return "Wrong password or login expired."
        case APIError.rejected(_, let message): return message.isEmpty ? "The server refused the request." : message
        case APIError.server(let status): return "Server error \(status). Try again later."
        case APIError.decoding(let message): return "Unexpected answer from the server (\(message))."
        default: return error.localizedDescription
        }
    }
}

enum AppError: LocalizedError {
    case noServer
    case badAddress
    case busy
    case loginNotYet(String)

    var errorDescription: String? {
        switch self {
        case .noServer: return "No server address set for this service."
        case .badAddress: return "Use a full https:// address."
        case .busy: return "A backup is running. Try again in a moment."
        case .loginNotYet(let name): return "Logging in to \(name) arrives with its section."
        }
    }
}

/// The running backup's latest progress, written from its actor and read by the main actor.
private final class ProgressBox: Sendable {
    private let box = OSAllocatedUnfairLock<BackupProgress?>(initialState: nil)
    var value: BackupProgress? {
        get { box.withLock { $0 } }
        set { box.withLock { $0 = newValue } }
    }
}

/// A switch read by the running backup from its own thread.
private final class BackupPause: Sendable {
    private let on = OSAllocatedUnfairLock(initialState: false)
    var isOn: Bool {
        get { on.withLock { $0 } }
        set { on.withLock { $0 = newValue } }
    }
}
