import Foundation

// Undo, one occurrence, balance correction, holdings, and Recently Deleted for Notes and Voice Memos.

private struct CounterIdArgs: Decodable {
    let counterId: UUID
}

private struct OccurrenceArgs: Decodable {
    let eventId: UUID
    let day: EventDay
}

private struct BalanceArgs: Decodable {
    let accountId: UUID
    let balance: CommandAmount
    let day: EventDay
}

private struct HoldingArgs: Decodable {
    let holdingId: UUID
    let accountId: UUID?
    let name: String?
    let ticker: String?
    let isin: String?
    let units: CommandAmount?
    let price: CommandAmount?
    let currency: String?
    let costBasis: CommandAmount?
}

private struct TitleArgs: Decodable {
    let title: String
}

private struct MemoIdArgs: Decodable {
    let memoId: UUID
}

extension ClaudeCommandHandlers {
    /// The one item in Recently Deleted with that title (any case); none or several fail, nothing is guessed.
    static func onlyDeleted<T>(_ items: [T], title: String, _ titleOf: (T) -> String, what: String) throws -> T {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let hits = items.filter { titleOf($0).trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(t) == .orderedSame }
        guard !hits.isEmpty else { throw ClaudeCommandError.failed("no \(what) called “\(t)” in Recently Deleted") }
        guard hits.count == 1 else { throw ClaudeCommandError.failed("\(hits.count) \(what)s called “\(t)” in Recently Deleted: do it in the app") }
        return hits[0]
    }

    static func countersMore(_ store: CounterStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]
        h["counters.undo"] = { args, ctx in
            let a = try ctx.decode(CounterIdArgs.self, args)
            guard await store.counter(a.counterId) != nil else { throw ClaudeCommandError.missing("counter") }
            guard try await store.undoLast(a.counterId) else { return "nothing to undo today" }
            return nil
        }
        return h
    }

    static func calendarMore(_ store: CalendarStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]
        h["calendar.occurrence_delete"] = { args, ctx in
            let a = try ctx.decode(OccurrenceArgs.self, args)
            guard let e = await store.event(a.eventId) else { throw ClaudeCommandError.missing("event") }
            // Never the whole series by accident: the store deletes a single event outright.
            guard e.recurrence != nil else { throw ClaudeCommandError.failed("the event does not repeat") }
            try await store.deleteOccurrence(seriesId: a.eventId, day: a.day, scope: .thisEvent)
            return nil
        }
        return h
    }

    static func financeMore(_ store: FinanceStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

        @Sendable func requireAccount(_ id: UUID) async throws {
            guard await store.snapshot().file.accounts.contains(where: { $0.id == id }) else { throw ClaudeCommandError.missing("account") }
        }
        @Sendable func holding(_ id: UUID) async -> FinanceHolding? {
            await store.snapshot().file.holdings.first { $0.id == id }
        }

        h["finance.set_balance"] = { args, ctx in
            let a = try ctx.decode(BalanceArgs.self, args)
            try await requireAccount(a.accountId)
            try await store.setBalance(of: a.accountId, to: a.balance.value, on: ctx.noon(a.day))
            return nil
        }
        h["finance.holding_create"] = { args, ctx in
            let a = try ctx.decode(HoldingArgs.self, args)
            guard let accountId = a.accountId else { throw ClaudeCommandError.badArgument("missing \"accountId\"") }
            guard let name = a.name?.commandText else { throw ClaudeCommandError.badArgument("missing \"name\"") }
            guard let units = a.units else { throw ClaudeCommandError.badArgument("missing \"units\"") }
            guard let currency = a.currency else { throw ClaudeCommandError.badArgument("missing \"currency\"") }
            try await requireAccount(accountId)
            guard await holding(a.holdingId) == nil else { throw ClaudeCommandError.failed("That holding already exists.") }
            let draft = FinanceHolding(id: a.holdingId, accountId: accountId, name: name, ticker: a.ticker ?? "", isin: a.isin ?? "",
                                       units: units.value, price: a.price?.value, currency: currency,
                                       priceAt: a.price == nil ? nil : ctx.now, costBasis: a.costBasis?.value)
            _ = try await store.addHolding(draft)
            return nil
        }
        h["finance.holding_update"] = { args, ctx in
            let a = try ctx.decode(HoldingArgs.self, args)
            guard var x = await holding(a.holdingId) else { throw ClaudeCommandError.missing("holding") }
            if let v = a.name?.commandText { x.name = v }
            if let v = a.ticker { x.ticker = v }
            if let v = a.isin { x.isin = v }
            if let v = a.units { x.units = v.value }
            if let v = a.price {
                x.price = v.value
                x.priceAt = ctx.now
            }
            if let v = a.currency { x.currency = v }
            if let v = a.costBasis { x.costBasis = v.value }
            try await store.updateHolding(x)
            return nil
        }
        h["finance.holding_delete"] = { args, ctx in
            let a = try ctx.decode(HoldingArgs.self, args)
            guard await holding(a.holdingId) != nil else { throw ClaudeCommandError.missing("holding") }
            try await store.deleteHolding(a.holdingId)
            return nil
        }
        return h
    }

    static func notesMore(_ store: NotesStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]
        @Sendable func deleted(_ title: String) async throws -> Note {
            let n = try onlyDeleted(await store.snapshot().deleted, title: title, \.title, what: "note")
            // A locked note is never touched from outside, not even in Recently Deleted.
            guard !n.locked else { throw ClaudeCommandError.failed("the note is locked") }
            return n
        }
        h["notes.restore"] = { args, ctx in
            let a = try ctx.decode(TitleArgs.self, args)
            _ = try await store.restore(try await deleted(a.title).id)
            return nil
        }
        h["notes.erase"] = { args, ctx in
            let a = try ctx.decode(TitleArgs.self, args)
            try await store.erase(try await deleted(a.title).id)
            return nil
        }
        return h
    }

    static func voiceMemosMore(_ store: VoiceMemoStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]
        h["voiceMemos.duplicate"] = { args, ctx in
            let a = try ctx.decode(MemoIdArgs.self, args)
            guard let m = await store.memo(a.memoId), m.deletedAt == nil else { throw ClaudeCommandError.missing("voice memo") }
            _ = try await store.duplicate(a.memoId)
            return nil
        }
        h["voiceMemos.restore"] = { args, ctx in
            let a = try ctx.decode(TitleArgs.self, args)
            let m = try onlyDeleted(await store.recentlyDeleted(), title: a.title, \.title, what: "voice memo")
            _ = try await store.restore(m.id)
            return nil
        }
        h["voiceMemos.erase"] = { args, ctx in
            let a = try ctx.decode(TitleArgs.self, args)
            let m = try onlyDeleted(await store.recentlyDeleted(), title: a.title, \.title, what: "voice memo")
            try await store.erase(m.id)
            return nil
        }
        return h
    }
}

// MARK: - Saved

private struct SavedArgs: Decodable {
    let itemId: String
    let tags: [String]?
    let read: Bool?
    let favorite: Bool?
    let title: String?
}

extension ClaudeCommandHandlers {
    static func saved(_ store: SavedStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]
        h["saved.update"] = { args, ctx in
            let a = try ctx.decode(SavedArgs.self, args)
            guard a.tags != nil || a.read != nil || a.favorite != nil || a.title?.commandText != nil else { return "nothing to change" }
            let tags = a.tags.map { SavedQuery.parseTags($0.joined(separator: ", ")) }
            let title = a.title?.commandText.map { String($0.prefix(300)) }
            let updated = try await store.update(a.itemId) { item in
                if let tags { item.tags = tags }
                if let v = a.read { item.isRead = v }
                if let v = a.favorite { item.isFavorite = v }
                if let title { item.title = title }
            }
            guard updated != nil else { throw ClaudeCommandError.missing("saved item") }
            return nil
        }
        h["saved.delete"] = { args, ctx in
            let a = try ctx.decode(SavedArgs.self, args)
            guard await store.item(a.itemId) != nil else { throw ClaudeCommandError.missing("saved item") }
            try await store.delete(a.itemId)
            return nil
        }
        return h
    }
}
