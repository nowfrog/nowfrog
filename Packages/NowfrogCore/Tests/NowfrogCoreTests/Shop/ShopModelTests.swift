import XCTest
@testable import NowfrogCore

final class ShopModelTests: XCTestCase {
    func testDecodesMirrorRowsWithItalianKeysAndExactMoney() throws {
        let json = #"""
        {"adesso":"2026-12-08T10:00:00.000Z","completo":1,
         "righe":{
          "recipiente":[{"id":3,"numero":"23","nome":"Lego","gruppo":null,"pos_x":1.5,"pos_y":0.2,"pos_z":3,"forma":"scatola","aggiornato_il":"x"}],
          "oggetto":[{"id":7,"titolo":"Felpa","recipiente_id":3,"stato":"in_vendita","lotti":2,"e_lego":1,"note":null,
                      "creato_il":"2026-09-28T12:00:00.000Z","assorbito_il":null,"cestinato_il":null,"stato_manuale":0,
                      "prezzo_finale":null,"aggiornato_il":"2026-10-01T00:00:00.000Z"}],
          "annuncio":[{"id":9,"piattaforma":"vinted","id_esterno":12345,"url":"https://www.vinted.it/items/12345","titolo":"Felpa blu",
                       "prezzo":12.99,"prezzo_finale":7.9,"valuta":"EUR","stato":"attivo","origine":"api","visto_il":"2026-09-01T00:00:00Z"}],
          "oggetto_annuncio":[{"oggetto_id":7,"annuncio_id":9,"aggiornato_il":"x"}],
          "foto":[{"id":100,"annuncio_id":9,"recipiente_id":null,"oggetto_id":null,"ordine":0,"aggiornato_il":"x"}]},
         "cancellazioni":[{"tabella":"oggetto","riga_id":"5","cancellato_il":"y"}]}
        """#
        let r = try JSONFileStore.makeDecoder().decode(FrogShopAPI.MirrorResponse.self, from: Data(json.utf8))
        XCTAssertTrue(r.completo)
        XCTAssertEqual(r.righe.recipiente.first?.number, "23")
        XCTAssertEqual(r.righe.recipiente.first?.posZ, 3)
        let item = try XCTUnwrap(r.righe.oggetto.first)
        XCTAssertEqual(item.title, "Felpa")
        XCTAssertEqual(item.containerId, 3)
        XCTAssertEqual(item.lots, 2)
        XCTAssertTrue(item.isLego)
        XCTAssertFalse(item.manualState)
        XCTAssertEqual(item.status, .forSale)
        let listing = try XCTUnwrap(r.righe.annuncio.first)
        XCTAssertEqual(listing.externalId, "12345")
        XCTAssertEqual(listing.price, Decimal(string: "12.99"))
        XCTAssertEqual(listing.finalPrice, Decimal(string: "7.9"))
        XCTAssertEqual(listing.platformKind, .vinted)
        XCTAssertEqual(r.righe.oggetto_annuncio.first?.key, "7-9")
        XCTAssertEqual(r.righe.foto.first?.listingId, 9)
        XCTAssertEqual(r.cancellazioni.first?.riga_id, "5")
    }

    func testItemRoundTripsThroughTheMirrorFile() throws {
        let item = ShopItem(id: -3, title: "Nuovo", containerId: nil, lots: 1, isLego: false, note: "n",
                            createdAt: "2026-12-08T10:00:00.000Z", trashedAt: "2026-12-08T11:00:00.000Z",
                            manualState: true, finalPrice: Decimal(string: "19.90"), previousState: "in_vendita")
        let data = try JSONFileStore.makeEncoder().encode([item])
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode([ShopItem].self, from: data), [item])
        let photo = ShopPhoto(id: -4, itemId: -3, order: 2, localFile: "a.jpg")
        let p = try JSONFileStore.makeEncoder().encode(photo)
        XCTAssertEqual(try JSONFileStore.makeDecoder().decode(ShopPhoto.self, from: p), photo)
    }

    func testTrashMeaning() {
        let sold = ShopItem(id: 1, title: "a", state: "venduto", trashedAt: "t")
        let thrown = ShopItem(id: 2, title: "b", state: "non_listato", trashedAt: "t")
        XCTAssertTrue(sold.isSold)
        XCTAssertFalse(sold.isDiscarded)
        XCTAssertTrue(thrown.isDiscarded)
        XCTAssertEqual(ShopItemStatus(raw: "boh"), .other)
    }

    func testMoneyParsing() {
        XCTAssertEqual(ShopMoney.parse("12,50"), Decimal(string: "12.5"))
        XCTAssertEqual(ShopMoney.parse("€ 7.9"), Decimal(string: "7.9"))
        XCTAssertEqual(ShopMoney.parse("1.234,56"), Decimal(string: "1234.56"))
        XCTAssertEqual(ShopMoney.parse("1,234.56"), Decimal(string: "1234.56"))
        XCTAssertEqual(ShopMoney.parse("0.105"), Decimal(string: "0.11"))
        XCTAssertEqual(ShopMoney.parse("20"), 20)
        XCTAssertNil(ShopMoney.parse(""))
        XCTAssertNil(ShopMoney.parse("-3"))
        XCTAssertNil(ShopMoney.parse("abc"))
        XCTAssertNil(ShopMoney.parse("1.2.3"))
        XCTAssertEqual(ShopMoney.plain(Decimal(string: "7.9")!), "7.90")
        XCTAssertEqual(ShopMoney.plain(12), "12.00")
        XCTAssertEqual(ShopMoney.plain(Decimal(string: "12.345")!), "12.35")
    }

    func testDates() {
        let d = ShopDate.parse("2026-09-28T12:00:00.000Z")
        XCTAssertEqual(d, Date(timeIntervalSince1970: 1_790_596_800))
        XCTAssertEqual(ShopDate.parse("2026-09-28T12:00:00Z"), d)
        XCTAssertEqual(ShopDate.string(d!), "2026-09-28T12:00:00.000Z")
        XCTAssertNil(ShopDate.parse(nil))
    }

    func testListingOpenURLOnlyHttp() {
        XCTAssertNotNil(ShopListing(id: 1, platform: "ebay", url: "https://www.ebay.it/itm/1").openURL)
        XCTAssertNil(ShopListing(id: 1, platform: "ebay", url: "javascript:alert(1)").openURL)
        XCTAssertNil(ShopListing(id: 1, platform: "ebay", url: nil).openURL)
    }

    func testLinkParserMatchesTheServer() throws {
        XCTAssertEqual(try ShopLinkParser.parse("https://www.vinted.it/items/4567-felpa-blu?ref=x"),
                       .init(platform: "vinted", externalId: "4567", url: "https://www.vinted.it/items/4567-felpa-blu"))
        XCTAssertEqual(try ShopLinkParser.parse("es.wallapop.com/item/bici-rossa-98765/").externalId, "98765")
        XCTAssertEqual(try ShopLinkParser.parse("https://www.ebay.it/itm/1234567890").externalId, "1234567890")
        XCTAssertThrowsError(try ShopLinkParser.parse("https://www.vinted.it/member/12")) {
            XCTAssertEqual($0 as? ShopLinkParser.Failure, .notAListing("vinted"))
        }
        XCTAssertThrowsError(try ShopLinkParser.parse("https://subito.it/x")) {
            XCTAssertEqual($0 as? ShopLinkParser.Failure, .unknownSite)
        }
        XCTAssertThrowsError(try ShopLinkParser.parse("  ")) { XCTAssertEqual($0 as? ShopLinkParser.Failure, .empty) }
    }

    func testAPIClientReadsItalianErrorMessages() {
        XCTAssertEqual(APIClient.message(Data(#"{"errore":"serve un titolo"}"#.utf8)), "serve un titolo")
    }

    func testSessionCookieFromSetCookie() {
        XCTAssertEqual(FrogShopAPI.sessionCookie(in: ["set-cookie": "sessione=v1.abc.def; HttpOnly; Secure; Path=/; Max-Age=2592000"]),
                       "v1.abc.def")
        XCTAssertNil(FrogShopAPI.sessionCookie(in: ["Set-Cookie": "sessione=; Max-Age=0"]))
        XCTAssertNil(FrogShopAPI.sessionCookie(in: ["Content-Type": "x"]))
    }
}
