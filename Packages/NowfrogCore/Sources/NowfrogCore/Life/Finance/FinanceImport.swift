import Foundation

/// One transaction read from a bank file, before it is filed into an account.
public struct FinanceImportRow: Equatable, Sendable {
    public var date: Date
    /// Negative = money out.
    public var amount: Decimal
    public var payee: String
    public var category: String?
    public var notes: String
    /// When the file says which currency the row is in.
    public var currency: String?
    /// Stable across imports of the same file, so importing twice adds nothing.
    public var externalId: String
}

public struct FinanceImportResult: Equatable, Sendable {
    public var rows: [FinanceImportRow]
    /// 1-based record numbers (the header is 1) that could not be read.
    public var skippedLines: [Int]
    /// Why nothing could be read, when that is the case.
    public var problem: String?
}

/// Bank and app CSV exports (Italian banks, Revolut, generic): columns found by their header names.
public enum FinanceCSV {
    static let dateNames = ["completed date", "data contabile", "data operazione", "booking date", "transaction date", "date",
                            "data", "started date", "data valuta", "value date"]
    static let amountNames = ["amount", "importo", "importo (eur)", "amount (eur)", "importo eur", "ammontare", "valore", "betrag", "montant"]
    static let debitNames = ["debit", "debito", "addebiti", "addebito", "uscite", "uscita", "dare", "withdrawal", "paid out", "money out"]
    static let creditNames = ["credit", "credito", "accrediti", "accredito", "entrate", "entrata", "avere", "deposit", "paid in", "money in"]
    static let payeeNames = ["description", "descrizione", "descrizione operazione", "payee", "merchant", "esercente", "beneficiario",
                             "counterparty", "name", "nome", "causale", "details", "dettagli"]
    static let categoryNames = ["category", "categoria"]
    static let notesNames = ["notes", "note", "memo", "reference", "riferimento"]
    static let feeNames = ["fee", "fees", "commissione", "commissioni"]
    static let currencyNames = ["currency", "divisa", "currency code"]
    static let stateNames = ["state", "status", "stato"]
    static let skippedStates: Set<String> = ["declined", "reverted", "failed", "cancelled", "canceled", "pending", "rifiutato", "annullato"]

    public static func parse(_ text: String, calendar: Calendar) -> FinanceImportResult {
        var body = text
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        let firstLine = body.prefix { !$0.isNewline }
        let delimiter = detectDelimiter(String(firstLine))
        let records = records(body, delimiter: delimiter)
        guard let header = records.first else {
            return FinanceImportResult(rows: [], skippedLines: [], problem: "The file is empty.")
        }
        let names = header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func column(_ wanted: [String], contains: [String] = []) -> [Int] {
            var out: [Int] = []
            for w in wanted { if let i = names.firstIndex(of: w), !out.contains(i) { out.append(i) } }
            for (i, n) in names.enumerated() where !out.contains(i) && contains.contains(where: { n.contains($0) }) { out.append(i) }
            return out
        }
        let dates = column(dateNames, contains: ["date", "data"])
        let amount = column(amountNames, contains: ["amount", "importo"]).first
        let debit = column(debitNames).first
        let credit = column(creditNames).first
        let payee = column(payeeNames, contains: ["descri", "payee"]).first
        let category = column(categoryNames).first
        let notes = column(notesNames).first
        let fee = column(feeNames).first
        let currency = column(currencyNames).first
        let state = column(stateNames).first
        guard !dates.isEmpty, amount != nil || debit != nil || credit != nil else {
            return FinanceImportResult(rows: [], skippedLines: [],
                                       problem: "Couldn't find the date and amount columns. The first line should name them, like Date, Description, Amount.")
        }

        var rows: [FinanceImportRow] = []
        var skipped: [Int] = []
        var seen: [String: Int] = [:]
        for (index, record) in records.enumerated().dropFirst() {
            let line = index + 1
            func field(_ i: Int?) -> String {
                guard let i, i < record.count else { return "" }
                return record[i].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if record.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { continue }
            if skippedStates.contains(field(state).lowercased()) {
                skipped.append(line)
                continue
            }
            guard let date = dates.lazy.compactMap({ FinanceDates.parse(field($0), calendar: calendar) }).first else {
                skipped.append(line)
                continue
            }
            var value: Decimal
            var rowCurrency = field(currency).isEmpty ? nil : field(currency).uppercased()
            if let amount, let parsed = FinanceParse.amount(field(amount)) {
                value = parsed.value
                rowCurrency = rowCurrency ?? parsed.currency
            } else if let out = FinanceParse.amount(field(debit)), out.value != 0 {
                value = -abs(out.value)
            } else if let inn = FinanceParse.amount(field(credit)) {
                value = abs(inn.value)
            } else {
                skipped.append(line)
                continue
            }
            if let f = FinanceParse.amount(field(fee))?.value { value -= abs(f) }
            let name = field(payee)
            let key = "\(FinanceDates.dayKey(date, calendar))|\(value)|\(name.lowercased())"
            let n = (seen[key] ?? 0) + 1
            seen[key] = n
            let cat = field(category)
            rows.append(FinanceImportRow(date: date, amount: value, payee: name.isEmpty ? "—" : name,
                                         category: cat.isEmpty ? nil : cat, notes: field(notes), currency: rowCurrency,
                                         externalId: "csv:\(key)|\(n)"))
        }
        return FinanceImportResult(rows: rows, skippedLines: skipped, problem: rows.isEmpty && skipped.isEmpty ? "No transactions found." : nil)
    }

    static func detectDelimiter(_ line: String) -> Character {
        var counts: [Character: Int] = [",": 0, ";": 0, "\t": 0]
        var quoted = false
        for c in line {
            if c == "\"" { quoted.toggle() } else if !quoted, counts[c] != nil { counts[c]! += 1 }
        }
        var best: Character = ","
        for c in [";", "\t"] as [Character] where counts[c]! > counts[best]! { best = c }
        return best
    }

    /// Splits CSV text into records; quoted fields may hold delimiters, doubled quotes and line breaks.
    static func records(_ text: String, delimiter: Character) -> [[String]] {
        var out: [[String]] = []
        var record: [String] = []
        var field = ""
        var quoted = false
        var chars = Array(text)
        chars.append("\n")
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 1
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(c)
                }
            } else if c == "\"" {
                quoted = true
            } else if c == delimiter {
                record.append(field)
                field = ""
            } else if c == "\n" || c == "\r" || c == "\r\n" {
                if c == "\r", i + 1 < chars.count, chars[i + 1] == "\n" { i += 1 }
                record.append(field)
                field = ""
                if !(record.count == 1 && record[0].isEmpty) { out.append(record) }
                record = []
            } else {
                field.append(c)
            }
            i += 1
        }
        return out
    }
}

/// OFX / QFX statements (SGML or XML): every `<STMTTRN>`.
public enum FinanceOFX {
    public static func parse(_ text: String, calendar: Calendar) -> FinanceImportResult {
        let currency = value("CURDEF", in: Substring(text))?.uppercased()
        var rows: [FinanceImportRow] = []
        var skipped: [Int] = []
        var seen: [String: Int] = [:]
        var search = text.startIndex
        var number = 0
        while let open = text.range(of: "<STMTTRN>", options: .caseInsensitive, range: search..<text.endIndex) {
            number += 1
            let close = text.range(of: "</STMTTRN>", options: .caseInsensitive, range: open.upperBound..<text.endIndex)
            let next = text.range(of: "<STMTTRN>", options: .caseInsensitive, range: open.upperBound..<text.endIndex)
            let end = [close?.lowerBound, next?.lowerBound].compactMap { $0 }.min() ?? text.endIndex
            search = close?.upperBound ?? end
            let block = text[open.upperBound..<end]
            guard let posted = value("DTPOSTED", in: block), let date = parseDate(posted, calendar: calendar),
                  let amountText = value("TRNAMT", in: block), let amount = FinanceParse.amount(amountText)?.value else {
                skipped.append(number)
                continue
            }
            let name = value("NAME", in: block) ?? ""
            let memo = value("MEMO", in: block) ?? ""
            let payee = name.isEmpty ? (memo.isEmpty ? "—" : memo) : name
            var id: String
            if let fitid = value("FITID", in: block), !fitid.isEmpty {
                id = "ofx:\(fitid)"
            } else {
                let key = "\(FinanceDates.dayKey(date, calendar))|\(amount)|\(payee.lowercased())"
                let n = (seen[key] ?? 0) + 1
                seen[key] = n
                id = "ofx:\(key)|\(n)"
            }
            rows.append(FinanceImportRow(date: date, amount: amount, payee: payee, category: nil,
                                         notes: name.isEmpty || memo == name ? "" : memo, currency: currency, externalId: id))
        }
        return FinanceImportResult(rows: rows, skippedLines: skipped,
                                   problem: rows.isEmpty && skipped.isEmpty ? "No transactions found in this file." : nil)
    }

    /// The text after `<TAG>` up to the next tag or line end, entities decoded.
    static func value(_ tag: String, in block: Substring) -> String? {
        guard let r = block.range(of: "<\(tag)>", options: .caseInsensitive) else { return nil }
        let rest = block[r.upperBound...]
        let end = rest.firstIndex { $0 == "<" || $0 == "\n" || $0 == "\r" } ?? rest.endIndex
        let raw = rest[..<end].trimmingCharacters(in: .whitespaces)
        return raw.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// `YYYYMMDD[HHMMSS[.XXX]][[+-]H:TZ]`: with a time and an offset, that offset; without a time, noon on the day.
    static func parseDate(_ text: String, calendar: Calendar) -> Date? {
        let digits = text.prefix { $0.isNumber }
        guard digits.count >= 8, let y = Int(digits.prefix(4)), let m = Int(digits.dropFirst(4).prefix(2)),
              let d = Int(digits.dropFirst(6).prefix(2)) else { return nil }
        guard digits.count >= 12, let h = Int(digits.dropFirst(8).prefix(2)), let mi = Int(digits.dropFirst(10).prefix(2)) else {
            return FinanceDates.make(y, m, d, nil, calendar)
        }
        let s = digits.count >= 14 ? Int(digits.dropFirst(12).prefix(2)) ?? 0 : 0
        var cal = calendar
        if let open = text.firstIndex(of: "["), let close = text.firstIndex(of: "]"), open < close {
            let inside = text[text.index(after: open)..<close]
            let offset = inside.prefix { $0 != ":" }
            if let hours = Double(offset), let zone = TimeZone(secondsFromGMT: Int(hours * 3600)) { cal.timeZone = zone }
        }
        return FinanceDates.make(y, m, d, (h, mi, s), cal)
    }
}

enum FinanceDates {
    /// "2026-03-05", "2026-03-05 10:22:11", "05/03/2026", "05.03.26"… (day before month when the year comes last).
    /// Without a time: noon on that day in the calendar's zone, so the day never shifts.
    static func parse(_ text: String, calendar: Calendar) -> Date? {
        let groups = text.split { !$0.isNumber }.map(String.init)
        guard groups.count >= 3 else { return nil }
        var y: Int, m: Int, d: Int
        if groups[0].count == 4 {
            guard let a = Int(groups[0]), let b = Int(groups[1]), let c = Int(groups[2]) else { return nil }
            (y, m, d) = (a, b, c)
        } else if groups[2].count == 4 || groups[2].count == 2, groups[0].count <= 2 {
            guard let a = Int(groups[0]), let b = Int(groups[1]), let c = Int(groups[2]) else { return nil }
            (d, m, y) = (a, b, c < 100 ? 2000 + c : c)
        } else {
            return nil
        }
        var time: (Int, Int, Int)?
        if groups.count >= 5, let h = Int(groups[3]), let mi = Int(groups[4]) {
            time = (h, mi, groups.count >= 6 ? Int(groups[5]) ?? 0 : 0)
        }
        return make(y, m, d, time, calendar)
    }

    static func make(_ y: Int, _ m: Int, _ d: Int, _ time: (Int, Int, Int)?, _ calendar: Calendar) -> Date? {
        guard (1...12).contains(m), (1...31).contains(d), (1900...2200).contains(y) else { return nil }
        let (h, mi, s) = time ?? (12, 0, 0)
        guard (0...23).contains(h), (0...59).contains(mi), (0...60).contains(s) else { return nil }
        guard let date = calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: mi, second: s)) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        guard back.year == y, back.month == m, back.day == d else { return nil }
        return date
    }

    static func dayKey(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
