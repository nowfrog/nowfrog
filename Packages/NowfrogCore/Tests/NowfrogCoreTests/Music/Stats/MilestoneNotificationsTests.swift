import Foundation
import XCTest
@testable import NowfrogCore

/// Port of SF `src/core/stats/milestoneNotifications.test.ts`.
final class MilestoneNotificationsTests: XCTestCase {
    private func h(_ v: Int) -> Milestone { Milestone(kind: .hours, value: v) }
    private func p(_ v: Int) -> Milestone { Milestone(kind: .plays, value: v) }
    private func s(_ v: Int) -> Milestone { Milestone(kind: .streak, value: v) }
    private func m(_ kind: MilestoneKind, _ v: Int) -> Milestone { Milestone(kind: kind, value: v) }
    private func content(_ ms: [Milestone], _ tr: SFTranslator = italian) -> NotificationContent? {
        MilestoneNotifications.milestoneNotificationContent(ms, translator: tr)
    }
    private func body(_ ms: Milestone, _ tr: SFTranslator = italian) -> String? { content([ms], tr)?.body }
    private func nc(_ title: String, _ body: String) -> NotificationContent { NotificationContent(title: title, body: body) }

    // MARK: text

    func test_un_traguardo_nuovo_traguardo_e_la_frase_del_tipo() {
        XCTAssertEqual(content([h(100)]), nc("Nuovo traguardo!", "Hai ascoltato 100 ore di musica"))
        XCTAssertEqual(content([p(10000)]), nc("Nuovo traguardo!", "Hai raggiunto 10.000 ascolti"))
        XCTAssertEqual(content([s(7)]), nc("Nuovo traguardo!", "Hai ascoltato musica per 7 giorni di fila"))
    }

    func test_piu_traguardi_una_sola_notifica_col_piu_importante_e_altri_N() {
        XCTAssertEqual(content([p(100), h(100), s(7)]), nc("Nuovi traguardi!", "100 ore di musica e altri 2"))
        XCTAssertEqual(content([s(7), h(5)]), nc("Nuovi traguardi!", "7 giorni di fila e un altro"))
        XCTAssertEqual(content([m(.album, 1), h(5)]), nc("Nuovi traguardi!", "1 album ascoltato tutto di fila e un altro"))
        // steps of the same kind: only the highest, the others do not count in «e altri N» (only different kinds)
        XCTAssertEqual(content([h(10), h(50), h(100)]), nc("Nuovo traguardo!", "Hai ascoltato 100 ore di musica"))
        XCTAssertEqual(content([h(10), h(50), s(7)]), nc("Nuovi traguardi!", "50 ore di musica e un altro"))
    }

    func test_frase_di_ogni_tipo_nuovo_con_i_plurali() {
        XCTAssertEqual(body(h(1)), "Hai ascoltato 1 ora di musica")
        XCTAssertEqual(body(m(.artists, 10)), "Hai ascoltato 10 artisti diversi")
        XCTAssertEqual(body(m(.tracks, 25)), "Hai ascoltato 25 brani diversi")
        XCTAssertEqual(body(m(.likes, 10)), "Hai 10 brani tra i Mi piace")
        XCTAssertEqual(body(m(.playlists, 1)), "Hai creato 1 playlist")
        XCTAssertEqual(body(m(.playlists, 5)), "Hai creato 5 playlist")
        XCTAssertEqual(body(m(.night, 10)), "Hai fatto 10 ascolti tra mezzanotte e le 5")
        XCTAssertEqual(body(m(.fan, 50)), "Hai ascoltato 50 volte il tuo artista preferito")
        XCTAssertEqual(body(m(.explorer, 5)), "Hai scoperto 5 artisti nuovi in un mese")
        XCTAssertEqual(body(m(.album, 1)), "Hai ascoltato 1 album tutto di fila")
        XCTAssertEqual(body(m(.album, 10)), "Hai ascoltato 10 album tutti di fila")
    }

    func test_nessuna_emoji_nelle_notifiche() {
        for tr in [italian, english] {
            for kind in MilestoneKind.allCases {
                for value in Milestones.steps(kind) {
                    let one = content([m(kind, value)], tr)
                    let group = content([m(kind, value), m(kind == .hours ? .plays : .hours, 10)], tr)
                    for text in [one?.title, one?.body, group?.title, group?.body] {
                        XCTAssertFalse(text?.isEmpty ?? true)
                        XCTAssertFalse(hasPictographic(text ?? ""), text ?? "")
                    }
                }
            }
        }
    }

    func test_nessun_traguardo_nessuna_notifica() {
        XCTAssertNil(content([]))
    }

    func test_in_inglese_titolo_frase_e_gruppo() {
        XCTAssertEqual(content([h(100)], english), nc("New milestone!", "You’ve listened to 100 hours of music"))
        XCTAssertEqual(content([p(1000), h(10)], english), nc("New milestones!", "1,000 plays and 1 more"))
    }

    func test_in_inglese_frase_di_ogni_tipo_nuovo() {
        XCTAssertEqual(body(h(1), english), "You’ve listened to 1 hour of music")
        XCTAssertEqual(body(m(.artists, 10), english), "You’ve listened to 10 different artists")
        XCTAssertEqual(body(m(.tracks, 25), english), "You’ve listened to 25 different songs")
        XCTAssertEqual(body(m(.likes, 10), english), "You have 10 Favorite songs")
        XCTAssertEqual(body(m(.playlists, 1), english), "You’ve created 1 playlist")
        XCTAssertEqual(body(m(.playlists, 5), english), "You’ve created 5 playlists")
        XCTAssertEqual(body(m(.night, 10), english), "You’ve played 10 songs between midnight and 5 AM")
        XCTAssertEqual(body(m(.fan, 50), english), "You’ve played your top artist 50 times")
        XCTAssertEqual(body(m(.explorer, 5), english), "You’ve discovered 5 new artists in a month")
        XCTAssertEqual(body(m(.album, 1), english), "You’ve played 1 album straight through")
        XCTAssertEqual(body(m(.album, 10), english), "You’ve played 10 albums straight through")
    }

    // MARK: switch and permission card

    func test_interruttore_acceso_salvo_0_e_solo_col_permesso_concesso() {
        XCTAssertTrue(MilestoneNotifications.milestoneNotificationsOn(nil))
        XCTAssertTrue(MilestoneNotifications.milestoneNotificationsOn("1"))
        XCTAssertFalse(MilestoneNotifications.milestoneNotificationsOn("0"))
        XCTAssertTrue(MilestoneNotifications.notificationsSwitchValue(.granted, nil))
        XCTAssertFalse(MilestoneNotifications.notificationsSwitchValue(.granted, "0"))
        for perm in [NotificationPermission.denied, .undetermined, .unavailable] {
            XCTAssertFalse(MilestoneNotifications.notificationsSwitchValue(perm, "1"))
        }
    }

    func test_schedina_solo_con_il_permesso_mai_chiesto_e_senza_risposta() {
        XCTAssertTrue(MilestoneNotifications.shouldOfferNotifications(.undetermined, prompted: nil))
        XCTAssertFalse(MilestoneNotifications.shouldOfferNotifications(.undetermined, prompted: "1"))
        XCTAssertFalse(MilestoneNotifications.shouldOfferNotifications(.granted, prompted: nil))
        XCTAssertFalse(MilestoneNotifications.shouldOfferNotifications(.denied, prompted: nil))
        XCTAssertFalse(MilestoneNotifications.shouldOfferNotifications(.unavailable, prompted: nil))
    }

    // MARK: notifier

    private final class FakeState: StatsSettingsStore, @unchecked Sendable {
        private let lock = NSLock()
        private var _active: Bool
        private var _permission: NotificationPermission
        let stored: String?
        let sent = StatsRecorder<NotificationContent>()
        init(permission: NotificationPermission = .granted, active: Bool = false, setting: String? = nil) {
            _permission = permission; _active = active; self.stored = setting
        }
        var active: Bool {
            get { lock.lock(); defer { lock.unlock() }; return _active }
            set { lock.lock(); _active = newValue; lock.unlock() }
        }
        var permission: NotificationPermission { lock.lock(); defer { lock.unlock() }; return _permission }
        func setting(_ key: String) async throws -> String? { key == StatsSettingKeys.milestoneNotifications ? stored : nil }
        func setSetting(_ key: String, _ value: String) async throws {}
    }

    private func fake(permission: NotificationPermission = .granted, active: Bool = false, setting: String? = nil) -> (MilestoneNotifier, FakeState) {
        let state = FakeState(permission: permission, active: active, setting: setting)
        let notifier = MilestoneNotifier(MilestoneNotifierDeps(
            settings: state, permission: { state.permission }, isActive: { state.active },
            present: { state.sent.append($0) }), translator: { italian })
        return (notifier, state)
    }

    func test_in_background_interruttore_acceso_e_permesso_concesso_una_notifica_per_tutti() async throws {
        let (notifier, state) = fake()
        let sent = try await notifier.notify([h(100), p(100), s(7)])
        XCTAssertTrue(sent)
        XCTAssertEqual(state.sent.all, [nc("Nuovi traguardi!", "100 ore di musica e altri 2")])
    }

    func test_app_attiva_niente_notifica() async throws {
        let (notifier, state) = fake(active: true)
        let sent = try await notifier.notify([h(100)])
        XCTAssertFalse(sent)
        XCTAssertEqual(state.sent.all, [])
    }

    func test_app_tornata_attiva_durante_le_letture_niente_notifica() async throws {
        let state = FakeState()
        let notifier = MilestoneNotifier(MilestoneNotifierDeps(
            settings: state, permission: { state.active = true; return .granted }, isActive: { state.active },
            present: { state.sent.append($0) }), translator: { italian })
        let sent = try await notifier.notify([h(100)])
        XCTAssertFalse(sent)
        XCTAssertEqual(state.sent.all, [])
    }

    func test_nowfrog_anche_con_l_app_aperta_se_richiesto() async throws {
        // nowfrog: the celebration on screen does not replace the notification (it stays in Notification Center)
        let state = FakeState(active: true)
        let notifier = MilestoneNotifier(MilestoneNotifierDeps(
            settings: state, permission: { .granted }, isActive: { state.active },
            present: { state.sent.append($0) }), translator: { italian }, presentWhileActive: true)
        let sent = try await notifier.notify([h(100)])
        XCTAssertTrue(sent)
        XCTAssertEqual(state.sent.all, [nc("Nuovo traguardo!", "Hai ascoltato 100 ore di musica")])
        // the switch and the permission still count
        let off = MilestoneNotifier(MilestoneNotifierDeps(
            settings: FakeState(active: true, setting: "0"), permission: { .granted }, isActive: { true },
            present: { state.sent.append($0) }), translator: { italian }, presentWhileActive: true)
        let offSent = try await off.notify([h(100)])
        XCTAssertFalse(offSent)
    }

    func test_interruttore_spento_niente_notifica() async throws {
        let (notifier, state) = fake(setting: "0")
        let sent = try await notifier.notify([h(100)])
        XCTAssertFalse(sent)
        XCTAssertEqual(state.sent.all, [])
    }

    func test_permesso_negato_mai_chiesto_o_modulo_assente_niente_notifica() async throws {
        for permission in [NotificationPermission.denied, .undetermined, .unavailable] {
            let (notifier, state) = fake(permission: permission)
            let sent = try await notifier.notify([h(100)])
            XCTAssertFalse(sent)
            XCTAssertEqual(state.sent.all, [])
        }
    }

    func test_nessun_traguardo_niente_notifica() async throws {
        let (notifier, state) = fake()
        let sent = try await notifier.notify([])
        XCTAssertFalse(sent)
        XCTAssertEqual(state.sent.all, [])
    }
}
