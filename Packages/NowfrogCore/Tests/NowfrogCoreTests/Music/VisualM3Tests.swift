import XCTest
@testable import NowfrogCore

/// SF `visual/appearance.test.ts`, `press.test.ts`, `coverSwipe.test.ts`, `coverFlight.test.ts` and the source-title
/// cases of `player/progress.test.ts`.
final class AppearanceTests: XCTestCase {
    func testDefaults() {
        XCTAssertEqual(Appearance.parse([:]), Appearance(aurora: true, glass: true, coverPulse: false, waves: false, fullCover: false, intensity: 0.5))
    }
    func testReadsSaved() {
        let a = Appearance.parse(["appearance.aurora": "0", "appearance.glass": "0", "appearance.coverPulse": "1", "appearance.waves": "1",
                                  "appearance.fullCover": "1", "appearance.intensity": "0.8"])
        XCTAssertEqual(a, Appearance(aurora: false, glass: false, coverPulse: true, waves: true, fullCover: true, intensity: 0.8))
    }
    func testInvalidGivesDefaults() {
        let a = Appearance.parse(["appearance.aurora": "si", "appearance.glass": "", "appearance.coverPulse": "2", "appearance.waves": "true",
                                  "appearance.intensity": "1.5"])
        XCTAssertEqual(a, .defaults)
        XCTAssertEqual(Appearance.parse(["appearance.intensity": "-0.1"]).intensity, 0.5)
        XCTAssertEqual(Appearance.parse(["appearance.intensity": "abc"]).intensity, 0.5)
        XCTAssertEqual(Appearance.parse(["appearance.intensity": "NaN"]).intensity, 0.5)
        XCTAssertEqual(Appearance.parse(["appearance.intensity": "0"]).intensity, 0)
        XCTAssertEqual(Appearance.parse(["appearance.intensity": "1"]).intensity, 1)
    }
    func testIntensityValue() {
        XCTAssertEqual(Appearance.intensityValue(0.123456), "0.12")
        XCTAssertEqual(Appearance.intensityValue(3), "1")
        XCTAssertEqual(Appearance.intensityValue(-2), "0")
        XCTAssertEqual(Appearance.intensityValue(.nan), "0.5")
    }
    let all = Appearance(aurora: true, glass: true, coverPulse: true, waves: true, fullCover: true, intensity: 0.7)
    func testEffectsFollowSettings() {
        XCTAssertEqual(effectiveEffects(all, EffectsEnv(reduceMotion: false, lowPower: false)),
                       Effects(auroraAnimated: true, auroraVisible: true, glassInteractive: true, coverPulse: true, waves: true, fullCover: true, intensity: 0.7, transitions: .full))
    }
    func testEffectsRespectSwitchesOff() {
        var off = all; off.aurora = false; off.glass = false; off.coverPulse = false; off.waves = false
        let e = effectiveEffects(off, EffectsEnv(reduceMotion: false, lowPower: false))
        XCTAssertFalse(e.auroraAnimated || e.auroraVisible || e.glassInteractive || e.coverPulse || e.waves)
    }
    func testReducedEffects() {
        for env in [EffectsEnv(reduceMotion: true, lowPower: false), EffectsEnv(reduceMotion: false, lowPower: true), EffectsEnv(reduceMotion: true, lowPower: true)] {
            XCTAssertEqual(effectiveEffects(all, env),
                           Effects(auroraAnimated: false, auroraVisible: true, glassInteractive: true, coverPulse: false, waves: false, fullCover: true, intensity: 0.7, transitions: .fade))
        }
    }
    func testAuroraSpeed() {
        XCTAssertEqual(auroraSpeed(0), 0.25); XCTAssertEqual(auroraSpeed(0.5), 0.625); XCTAssertEqual(auroraSpeed(1), 1)
        XCTAssertEqual(auroraSpeed(-1), 0.25); XCTAssertEqual(auroraSpeed(3), 1); XCTAssertEqual(auroraSpeed(.nan), 0.625)
    }
    func testKeysInBackupWhitelist() {
        XCTAssertEqual(Appearance.keys.sorted(), ["appearance.aurora", "appearance.coverPulse", "appearance.fullCover", "appearance.glass",
                                                  "appearance.intensity", "appearance.waves"])
        for k in Appearance.keys { XCTAssertTrue(SpotifrogBackup.settingKeys.contains(k), k) }
    }
    func testTransitionsFor() {
        XCTAssertEqual(transitionsFor(EffectsEnv(reduceMotion: false, lowPower: false)), .full)
        XCTAssertEqual(transitionsFor(EffectsEnv(reduceMotion: true, lowPower: false)), .fade)
        XCTAssertEqual(transitionsFor(EffectsEnv(reduceMotion: false, lowPower: true)), .fade)
        XCTAssertEqual(transitionsFor(EffectsEnv(reduceMotion: true, lowPower: true)), .fade)
    }
}

final class PressAndSwipeTests: XCTestCase {
    func testPressedScaleFull() {
        XCTAssertEqual(Press.pressedScale(.full, Press.scale), 0.96)
        XCTAssertEqual(Press.pressedScale(.full, Press.rowScale), 0.98)
        XCTAssertEqual(Press.pressedScale(.full, Press.glassContentScale), 0.92)
    }
    func testPressedScaleFade() {
        XCTAssertEqual(Press.pressedScale(.fade, Press.scale), 1); XCTAssertEqual(Press.pressedScale(.fade, 0.5), 1)
    }
    func testPressedScaleInvalid() {
        for v in [Double.nan, .infinity, 0, -0.5] { XCTAssertEqual(Press.pressedScale(.full, v), 1) }
    }
    func testGlassPressScale() {
        XCTAssertEqual(Press.glassPressScale(true), 1); XCTAssertEqual(Press.glassPressScale(false), Press.scale)
    }
    let w = 400.0
    func testSwipeBeyondThreshold() {
        XCTAssertEqual(CoverSwipe.direction(translationX: -w * CoverSwipe.fraction - 1, velocityX: 0, width: w), 1)
        XCTAssertEqual(CoverSwipe.direction(translationX: w * CoverSwipe.fraction + 1, velocityX: 0, width: w), -1)
    }
    func testSwipeShortAndSlow() {
        XCTAssertEqual(CoverSwipe.direction(translationX: -w * CoverSwipe.fraction + 1, velocityX: -100, width: w), 0)
        XCTAssertEqual(CoverSwipe.direction(translationX: 30, velocityX: 200, width: w), 0)
    }
    func testSwipeFlick() {
        XCTAssertEqual(CoverSwipe.direction(translationX: -20, velocityX: -CoverSwipe.velocity - 1, width: w), 1)
        XCTAssertEqual(CoverSwipe.direction(translationX: 20, velocityX: CoverSwipe.velocity + 1, width: w), -1)
    }
    func testSwipeFlickAgainstMovement() {
        XCTAssertEqual(CoverSwipe.direction(translationX: -w * 0.4, velocityX: CoverSwipe.velocity + 1, width: w), 0)
        XCTAssertEqual(CoverSwipe.direction(translationX: w * 0.4, velocityX: -CoverSwipe.velocity - 1, width: w), 0)
    }
}

final class CoverFlightTests: XCTestCase {
    typealias R = FlightRect
    let window = WindowSize(width: 390, height: 844)
    let mini = R(x: 26, y: 742, width: 36, height: 36)
    var miniArt: MiniArtwork { MiniArtwork(rect: mini, radius: 8) }
    func r(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> R { R(x: x, y: y, width: w, height: h) }

    func testAcceptsMini() {
        XCTAssertTrue(CoverFlight.isUsableMiniRect(mini, window))
        XCTAssertTrue(CoverFlight.isUsableMiniRect(r(20, 790, 28, 28), window))
    }
    func testRejectsEmptyOrImplausible() {
        XCTAssertFalse(CoverFlight.isUsableMiniRect(r(0, 0, 0, 0), window))
        XCTAssertFalse(CoverFlight.isUsableMiniRect(r(.nan, 742, 36, 36), window))
        XCTAssertFalse(CoverFlight.isUsableMiniRect(r(26, 742, .infinity, 36), window))
        XCTAssertFalse(CoverFlight.isUsableMiniRect(r(26, 742, 8, 8), window))
        XCTAssertFalse(CoverFlight.isUsableMiniRect(r(26, 600, 200, 200), window))
    }
    func testRejectsNonSquare() {
        XCTAssertFalse(CoverFlight.isUsableMiniRect(r(26, 742, 36, 20), window))
        XCTAssertTrue(CoverFlight.isUsableMiniRect(r(26, 742, 36, 37.5), window))
    }
    func testRejectsOutsideOrTopHalf() {
        XCTAssertFalse(CoverFlight.isUsableMiniRect(r(26, 830, 36, 36), window))
        XCTAssertFalse(CoverFlight.isUsableMiniRect(r(-20, 742, 36, 36), window))
        XCTAssertFalse(CoverFlight.isUsableMiniRect(r(370, 742, 36, 36), window))
        XCTAssertFalse(CoverFlight.isUsableMiniRect(r(26, 10, 36, 36), window))
    }
    func testPassageFade() {
        XCTAssertEqual(CoverFlight.playerPassage(.fade, miniArt, window), .fade)
        XCTAssertEqual(CoverFlight.playerPassage(.fade, nil, window), .fade)
    }
    func testPassageFlight() { XCTAssertEqual(CoverFlight.playerPassage(.full, miniArt, window), .flight) }
    func testPassageSlide() {
        XCTAssertEqual(CoverFlight.playerPassage(.full, nil, window), .slide)
        XCTAssertEqual(CoverFlight.playerPassage(.full, MiniArtwork(rect: r(0, 0, 0, 0), radius: 8), window), .slide)
    }
    func testSquareAt() { XCTAssertEqual(CoverFlight.squareAt(195, 300, 334), r(28, 133, 334, 334)) }
    func testScaleAboutCenter() {
        let big = CoverFlight.squareAt(195, 300, 300)
        XCTAssertEqual(CoverFlight.scaleRectAboutCenter(big, 1), big)
        let p = CoverFlight.scaleRectAboutCenter(big, 1.04)
        XCTAssertEqual(p.width, 312, accuracy: 1e-9); XCTAssertEqual(p.height, 312, accuracy: 1e-9)
        XCTAssertEqual(p.x + p.width / 2, 195, accuracy: 1e-9); XCTAssertEqual(p.y + p.height / 2, 300, accuracy: 1e-9)
    }
    func testOffset() { XCTAssertEqual(CoverFlight.offsetRect(mini, 0, 120), r(26, 862, 36, 36)) }
    func testLerp() {
        XCTAssertEqual(CoverFlight.lerp(8, 14, 0), 8); XCTAssertEqual(CoverFlight.lerp(8, 14, 1), 14); XCTAssertEqual(CoverFlight.lerp(8, 14, 0.5), 11)
        XCTAssertEqual(CoverFlight.lerp(0, 10, 1.1), 11, accuracy: 0.005)
        let big = CoverFlight.squareAt(195, 300, 334)
        XCTAssertEqual(CoverFlight.lerpRect(mini, big, 0), mini)
        XCTAssertEqual(CoverFlight.lerpRect(mini, big, 1), big)
        XCTAssertEqual(CoverFlight.lerpRect(mini, big, 0.5), r(27, 437.5, 185, 185))
    }
    let side = 334.0
    func testTransformAtRest() {
        let t = CoverFlight.coverTransform(baseSide: side, visual: CoverFlight.squareAt(195, 300, side))
        XCTAssertEqual(t.translateX, 28); XCTAssertEqual(t.translateY, 133); XCTAssertEqual(t.scale, 1)
    }
    func testTransformOnMini() {
        let t = CoverFlight.coverTransform(baseSide: side, visual: mini)
        XCTAssertEqual(t.translateX, 44 - 167, accuracy: 0.005); XCTAssertEqual(t.translateY, 760 - 167, accuracy: 0.005)
        XCTAssertEqual(t.scale, 36 / side, accuracy: 0.005)
    }
    func testTransformMidFlight() {
        let big = CoverFlight.squareAt(195, 300, side * 0.8)
        let m = CoverFlight.coverTransform(baseSide: side, visual: CoverFlight.lerpRect(mini, big, 0.5))
        XCTAssertEqual(m.translateX + side / 2, (44 + 195) / 2, accuracy: 0.005)
        XCTAssertEqual(m.translateY + side / 2, (760 + 300) / 2, accuracy: 0.005)
        XCTAssertEqual(m.scale * side, (36 + side * 0.8) / 2, accuracy: 0.005)
    }
    func testTransformInvalidBase() {
        for b in [0, Double.nan] {
            let t = CoverFlight.coverTransform(baseSide: b, visual: mini)
            XCTAssertEqual(t.translateX, 0); XCTAssertEqual(t.translateY, 0); XCTAssertEqual(t.scale, 1)
        }
    }
    func testBaseRadius() {
        let s = 36.0 / 334
        XCTAssertEqual(CoverFlight.baseRadius(8, s) * s, 8, accuracy: 0.005)
        XCTAssertEqual(CoverFlight.baseRadius(14, 1), 14)
        XCTAssertEqual(CoverFlight.baseRadius(8, 0), 8); XCTAssertEqual(CoverFlight.baseRadius(8, .nan), 8)
    }
    func testFlightVelocity() {
        XCTAssertEqual(CoverFlight.flightVelocity(1800, 400, 760), 5, accuracy: 0.005)
        XCTAssertEqual(CoverFlight.flightVelocity(360, 400, 760), 1, accuracy: 0.005)
    }
    func testFlightVelocityNoPush() {
        XCTAssertEqual(CoverFlight.flightVelocity(0, 400, 760), 0)
        XCTAssertEqual(CoverFlight.flightVelocity(-900, 400, 760), 0)
        XCTAssertEqual(CoverFlight.flightVelocity(900, 800, 760), 0)
        XCTAssertEqual(CoverFlight.flightVelocity(1500, 760, 760.5), 0)
        XCTAssertEqual(CoverFlight.flightVelocity(.nan, 400, 760), 0)
        XCTAssertEqual(CoverFlight.flightVelocity(1500, .nan, 760), 0)
    }
    func testFlightVelocityCapped() { XCTAssertEqual(CoverFlight.flightVelocity(20000, 400, 760), CoverFlight.maxFlightVelocity) }
}

final class SourceTitleTests: XCTestCase {
    let it = SFTranslator(language: .it, locale: "it-IT")
    let en = SFTranslator(language: .en, locale: "en-US")
    func ctx(_ type: ContextType, _ id: String? = nil, _ title: String) -> PlayContext { PlayContext(type: type, id: id, title: title) }
    func tr(_ id: String) -> Track { Track(id: id, title: id, artists: ["A"], durationSec: 100) }

    func testShowsTitles() {
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.liked, nil, "Brani che ti piacciono"), it), "Brani che ti piacciono")
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.album, "a", "Evergreen"), it), "Evergreen")
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.artist, "x", "Calcutta"), it), "Calcutta")
    }
    func testNothingForSearchOrBlank() {
        XCTAssertNil(PlayerProgress.sourceTitle(ctx(.search, nil, "piazza rossa"), it))
        XCTAssertNil(PlayerProgress.sourceTitle(nil, it))
        XCTAssertNil(PlayerProgress.sourceTitle(ctx(.recent, nil, "  "), it))
    }
    func testStableTitlesInActiveLanguage() {
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.liked, nil, "Brani che ti piacciono"), en), "Favorite Songs")
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.recent, nil, "Ascoltati di recente"), en), "Recently Played")
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.downloads, nil, "Scaricati"), en), "Downloaded")
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.mix, "weekly", "Scoperte della settimana"), en), "Weekly Discoveries")
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.mix, "daily:2", "Mix 2"), en), "Mix 2")
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.radio, "mine", "La tua radio"), en), "Your Radio")
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.radio, "artist:UC1", "Radio · Calcutta"), en), "Radio · Calcutta")
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.album, "a", "Evergreen"), en), "Evergreen")
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.stats, "topTracks", "Top brani"), en), "Top Songs")
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.stats, "labels", "Statistiche"), en), "Stats")
        XCTAssertEqual(PlayerProgress.sourceTitle(ctx(.stats, "altro", "Salvato"), en), "Salvato")
    }
    func testNowPlayingSourceEnglish() {
        XCTAssertEqual(PlayerProgress.nowPlayingSource(.start([tr("a")], at: 0, context: ctx(.liked, nil, "Brani che ti piacciono")), en), "Playing from Favorite Songs")
        XCTAssertEqual(PlayerProgress.nowPlayingSource(.start([tr("a")], at: 0, context: ctx(.radio, "mine", "La tua radio")), en), "Your Radio")
    }
    func testNowPlayingSourceItalian() {
        XCTAssertEqual(PlayerProgress.nowPlayingSource(.start([tr("a")], at: 0, context: ctx(.album, "x", "Evergreen")), it), "Da · Evergreen")
        XCTAssertEqual(PlayerProgress.nowPlayingSource(.start([tr("a")], at: 0, context: ctx(.radio, "artist:UC1", "Radio · Calcutta")), it), "Radio · Calcutta")
        XCTAssertEqual(PlayerProgress.nowPlayingSource(.start([tr("a")], at: 0, context: ctx(.radio, "mine", "La tua radio")), it), "La tua radio")
        let q = PlayQueue.start([tr("a")], at: 0, context: ctx(.playlist, "1", "Mia")).appendToContext([tr("b")], autoplay: true)
        XCTAssertEqual(PlayerProgress.nowPlayingSource(q, it), "Da · Mia")
        XCTAssertEqual(PlayerProgress.nowPlayingSource(q.advance(.ended), it), "Autoplay")
        XCTAssertNil(PlayerProgress.nowPlayingSource(.start([tr("a")], at: 0, context: ctx(.search, nil, "piazza")), it))
        XCTAssertNil(PlayerProgress.nowPlayingSource(PlayQueue(), it))
    }
}
