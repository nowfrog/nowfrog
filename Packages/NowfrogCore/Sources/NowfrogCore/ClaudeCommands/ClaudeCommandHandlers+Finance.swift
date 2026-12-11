import Foundation

private struct AccountArgs: Decodable {
    let accountId: UUID
    let name: String?
    let kind: FinanceAccountKind?
    let currency: String?
    let openingBalance: CommandAmount?
    let openingDay: EventDay?
    let notes: String?
    let archived: Bool?
}

private struct TransactionArgs: Decodable {
    let transactionId: UUID
    let accountId: UUID?
    let day: EventDay?
    let amount: CommandAmount?
    let payee: String?
    let category: String?
    let notes: String?
}

private struct TransferArgs: Decodable {
    let fromAccountId: UUID
    let toAccountId: UUID
    let amount: CommandAmount
    let receivedAmount: CommandAmount?
    let day: EventDay
    let notes: String?
}

private struct BudgetArgs: Decodable {
    let category: String
    let monthly: CommandAmount?
}

extension ClaudeCommandHandlers {
    static func finance(_ store: FinanceStore) -> [String: ClaudeCommandHandler] {
        var h: [String: ClaudeCommandHandler] = [:]

        @Sendable func account(_ id: UUID) async throws -> FinanceAccount {
            guard let a = await store.snapshot().file.accounts.first(where: { $0.id == id }) else {
                throw ClaudeCommandError.missing("account")
            }
            return a
        }
        @Sendable func transaction(_ id: UUID) async -> FinanceTransaction? {
            await store.snapshot().transactions.first { $0.id == id }
        }

        h["finance.account_create"] = { args, ctx in
            let a = try ctx.decode(AccountArgs.self, args)
            guard let name = a.name else { throw ClaudeCommandError.badArgument("missing \"name\"") }
            guard let kind = a.kind else { throw ClaudeCommandError.badArgument("missing \"kind\"") }
            guard let currency = a.currency else { throw ClaudeCommandError.badArgument("missing \"currency\"") }
            guard await !store.snapshot().file.accounts.contains(where: { $0.id == a.accountId }) else {
                throw ClaudeCommandError.failed("That account already exists.")
            }
            let draft = FinanceAccount(id: a.accountId, name: name, kind: kind, currency: currency,
                                       openingBalance: a.openingBalance?.value ?? 0,
                                       openingDate: ctx.startOfDay(a.openingDay ?? ctx.today), notes: a.notes ?? "")
            _ = try await store.addAccount(draft)
            return nil
        }
        h["finance.account_update"] = { args, ctx in
            let a = try ctx.decode(AccountArgs.self, args)
            var acc = try await account(a.accountId)
            if let v = a.name { acc.name = v }
            if let v = a.kind { acc.kind = v }
            if let v = a.notes { acc.notes = v }
            if let v = a.archived { acc.archived = v }
            try await store.updateAccount(acc)
            return nil
        }
        h["finance.account_delete"] = { args, ctx in
            let a = try ctx.decode(AccountArgs.self, args)
            _ = try await account(a.accountId)
            // As in the app: its transactions and holdings go with it.
            try await store.deleteAccount(a.accountId)
            return nil
        }
        h["finance.transaction_create"] = { args, ctx in
            let a = try ctx.decode(TransactionArgs.self, args)
            guard let accountId = a.accountId else { throw ClaudeCommandError.badArgument("missing \"accountId\"") }
            guard let day = a.day else { throw ClaudeCommandError.badArgument("missing \"day\"") }
            guard let amount = a.amount else { throw ClaudeCommandError.badArgument("missing \"amount\"") }
            _ = try await account(accountId)
            guard await transaction(a.transactionId) == nil else { throw ClaudeCommandError.failed("That transaction already exists.") }
            let t = FinanceTransaction(id: a.transactionId, accountId: accountId, date: ctx.noon(day), amount: amount.value,
                                       payee: a.payee ?? "", category: a.category ?? "", notes: a.notes ?? "", source: .manual)
            try await store.addTransaction(t)
            return nil
        }
        h["finance.transaction_update"] = { args, ctx in
            let a = try ctx.decode(TransactionArgs.self, args)
            guard var t = await transaction(a.transactionId) else { throw ClaudeCommandError.missing("transaction") }
            if let id = a.accountId {
                _ = try await account(id)
                t.accountId = id
            }
            if let d = a.day { t.date = ctx.noon(d) }
            if let v = a.amount { t.amount = v.value }
            if let v = a.payee { t.payee = v }
            if let v = a.category { t.category = v }
            if let v = a.notes { t.notes = v }
            try await store.updateTransaction(t)
            return nil
        }
        h["finance.transaction_delete"] = { args, ctx in
            let a = try ctx.decode(TransactionArgs.self, args)
            guard await transaction(a.transactionId) != nil else { throw ClaudeCommandError.missing("transaction") }
            try await store.deleteTransaction(a.transactionId)
            return nil
        }
        h["finance.transfer"] = { args, ctx in
            let a = try ctx.decode(TransferArgs.self, args)
            _ = try await account(a.fromAccountId)
            _ = try await account(a.toAccountId)
            try await store.addTransfer(from: a.fromAccountId, to: a.toAccountId, amount: a.amount.value,
                                        receivedAmount: a.receivedAmount?.value, date: ctx.noon(a.day), notes: a.notes ?? "")
            return nil
        }
        h["finance.budget_set"] = { args, ctx in
            let a = try ctx.decode(BudgetArgs.self, args)
            guard let category = a.category.commandText else { throw ClaudeCommandError.badArgument("missing \"category\"") }
            if let m = a.monthly, m.value < 0 { throw ClaudeCommandError.badArgument("a budget can't be negative") }
            try await store.setBudget(category, monthly: a.monthly?.value)
            return nil
        }
        return h
    }
}
