import XCTest
@testable import NowfrogCore

final class FinanceParseTests: XCTestCase {
    let cal = calendar()
    func d(_ s: String) -> Decimal { Decimal(string: s)! }

    func testAmountsAsShortcutsAndBanksWriteThem() {
        func check(_ text: String, _ value: String, _ currency: String?, file: StaticString = #filePath, line: UInt = #line) {
            let r = FinanceParse.amount(text)
            XCTAssertEqual(r?.value, d(value), text, file: file, line: line)
            XCTAssertEqual(r?.currency, currency, text, file: file, line: line)
        }
        check("€12,50", "12.50", "EUR")
        check("12,50 €", "12.50", "EUR")
        check("€ 1.234,56", "1234.56", "EUR")
        check("$1,234.56", "1234.56", "USD")
        check("1,234", "1234", nil)
        check("12.5", "12.5", nil)
        check("-3,20", "-3.20", nil)
        check("−3,20", "-3.20", nil)
        check("CHF 7.00", "7.00", "CHF")
        check("7.00 usd", "7.00", "USD")
        check("£0.99", "0.99", "GBP")
        check("1 234,56", "1234.56", nil)
        check("1\u{00A0}234,56\u{00A0}€", "1234.56", "EUR")
        check("(5.00)", "-5.00", nil)
        XCTAssertNil(FinanceParse.amount(""))
        XCTAssertNil(FinanceParse.amount("abc"))
        XCTAssertNil(FinanceParse.amount("1.2.3,4,5"))
    }

    func testECBDailyXML() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
        <gesmes:subject>Reference rates</gesmes:subject>
        <Cube>
        <Cube time='2026-12-08'>
        <Cube currency='USD' rate='1.0812'/>
        <Cube currency='JPY' rate='162.35'/>
        <Cube currency='GBP' rate='0.85710'/>
        </Cube></Cube></gesmes:Envelope>
        """
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let r = try XCTUnwrap(FinanceParse.ecb(Data(xml.utf8), fetchedAt: now))
        XCTAssertEqual(r.day, "2026-12-08")
        XCTAssertEqual(r.perEUR, ["USD": d("1.0812"), "JPY": d("162.35"), "GBP": d("0.85710")])
        XCTAssertEqual(r.fetchedAt, now)
        XCTAssertNil(FinanceParse.ecb(Data("<html>maintenance</html>".utf8), fetchedAt: now))
    }

    func testYahooChartAndSearch() throws {
        let chart = """
        {"chart":{"result":[{"meta":{"currency":"EUR","symbol":"VWCE.DE","regularMarketPrice":123.45000000000002,
        "regularMarketTime":1765000000}}],"error":null}}
        """
        let q = try XCTUnwrap(FinanceParse.yahooQuote(Data(chart.utf8)))
        XCTAssertEqual(q.price, d("123.45"))
        XCTAssertEqual(q.currency, "EUR")
        XCTAssertEqual(q.symbol, "VWCE.DE")
        XCTAssertEqual(q.at, Date(timeIntervalSince1970: 1_765_000_000))
        XCTAssertNil(FinanceParse.yahooQuote(Data(#"{"chart":{"result":null,"error":{"code":"Not Found"}}}"#.utf8)))

        let search = #"{"quotes":[{"symbol":"VWCE.DE","quoteType":"ETF"},{"symbol":"VWCE.MI","quoteType":"ETF"}]}"#
        XCTAssertEqual(FinanceParse.yahooSymbol(Data(search.utf8)), "VWCE.DE")
        XCTAssertNil(FinanceParse.yahooSymbol(Data(#"{"quotes":[]}"#.utf8)))
        // GBp (pence) quotes are turned into pounds.
        let pence = #"{"chart":{"result":[{"meta":{"currency":"GBp","symbol":"VUSA.L","regularMarketPrice":8150.5}}]}}"#
        let p = try XCTUnwrap(FinanceParse.yahooQuote(Data(pence.utf8)))
        XCTAssertEqual(p.price, d("81.505"))
        XCTAssertEqual(p.currency, "GBP")
    }

    func testItalianBankCSVWithSemicolonsAndDecimalCommas() {
        let csv = """
        Data operazione;Data valuta;Descrizione;Importo;Categoria
        05/01/2026;06/01/2026;"PAGAMENTO POS; BAR ROMA";-3,50;Bar
        05/01/2026;06/01/2026;PAGAMENTO POS BAR ROMA;-3,50;
        07/01/2026;07/01/2026;STIPENDIO;1.850,00;Stipendio
        nonsense;;;;
        """
        let r = FinanceCSV.parse(csv, calendar: cal)
        XCTAssertEqual(r.rows.count, 3)
        XCTAssertEqual(r.skippedLines, [5])
        XCTAssertEqual(r.rows[0].payee, "PAGAMENTO POS; BAR ROMA")
        XCTAssertEqual(r.rows[0].amount, d("-3.50"))
        XCTAssertEqual(wall(r.rows[0].date, cal), "2026-01-05 12:00")
        XCTAssertEqual(r.rows[0].category, "Bar")
        XCTAssertEqual(r.rows[2].amount, d("1850.00"))
        // Same day, amount and payee twice: both kept, each with its own id; importing again finds the same ids.
        XCTAssertNotEqual(r.rows[0].externalId, r.rows[1].externalId)
        XCTAssertEqual(FinanceCSV.parse(csv, calendar: cal).rows.map(\.externalId), r.rows.map(\.externalId))
    }

    func testRevolutCSVWithFeesStatesAndCurrency() {
        let csv = """
        Type,Product,Started Date,Completed Date,Description,Amount,Fee,Currency,State,Balance
        CARD_PAYMENT,Current,2026-02-03 10:22:11,2026-02-04 09:00:00,Coop,-12.40,0.00,EUR,COMPLETED,100.00
        EXCHANGE,Current,2026-02-05 10:00:00,2026-02-05 10:00:01,Exchanged to USD,-50.00,0.25,EUR,COMPLETED,49.75
        CARD_PAYMENT,Current,2026-02-06 10:00:00,,Amazon,-9.99,0.00,EUR,DECLINED,
        """
        let r = FinanceCSV.parse(csv, calendar: cal)
        XCTAssertEqual(r.rows.map(\.payee), ["Coop", "Exchanged to USD"])
        XCTAssertEqual(r.rows.map(\.amount), [d("-12.40"), d("-50.25")])
        XCTAssertEqual(r.rows.map(\.currency), ["EUR", "EUR"])
        XCTAssertEqual(wall(r.rows[0].date, cal), "2026-02-04 09:00")     // the completed date wins
        XCTAssertEqual(r.skippedLines, [4])
    }

    func testDebitCreditColumns() {
        let csv = "Date,Description,Debit,Credit\n2026-03-01,Rent,\"1,200.00\",\n2026-03-02,Refund,,15.00\n"
        let r = FinanceCSV.parse(csv, calendar: cal)
        XCTAssertEqual(r.rows.map(\.amount), [d("-1200.00"), d("15.00")])
    }

    func testCSVWithoutUsableColumnsSaysSo() {
        let r = FinanceCSV.parse("a,b\n1,2\n", calendar: cal)
        XCTAssertTrue(r.rows.isEmpty)
        XCTAssertNotNil(r.problem)
    }

    func testOFX() {
        let ofx = """
        OFXHEADER:100
        <OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><CURDEF>EUR
        <BANKTRANLIST>
        <STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20260110120000.000[+1:CET]<TRNAMT>-23.45<FITID>A1<NAME>ESSELUNGA<MEMO>Spesa</STMTTRN>
        <STMTTRN>
        <TRNTYPE>CREDIT
        <DTPOSTED>20260111
        <TRNAMT>100,00
        <FITID>A2
        <MEMO>Bonifico &amp; rimborso
        </STMTTRN>
        </BANKTRANLIST></STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>
        """
        let r = FinanceOFX.parse(ofx, calendar: cal)
        XCTAssertEqual(r.rows.count, 2)
        XCTAssertEqual(r.rows[0].amount, d("-23.45"))
        XCTAssertEqual(r.rows[0].payee, "ESSELUNGA")
        XCTAssertEqual(r.rows[0].notes, "Spesa")
        XCTAssertEqual(r.rows[0].externalId, "ofx:A1")
        XCTAssertEqual(r.rows[0].currency, "EUR")
        XCTAssertEqual(wall(r.rows[0].date, cal), "2026-01-10 12:00")
        XCTAssertEqual(r.rows[1].payee, "Bonifico & rimborso")
        XCTAssertEqual(r.rows[1].amount, d("100.00"))
    }
}
