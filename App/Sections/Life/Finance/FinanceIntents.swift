import AppIntents
import Foundation
import NowfrogCore

/// For the Shortcuts automation "When I tap with Apple Pay": drops the payment in `Finance/Inbox/` (writable while the
/// phone is locked); nowfrog files it into the right account the next time it opens.
/// Deliberately silent and without Siri phrases: financial data stays out of Siri, Spotlight and widgets.
struct LogApplePayPaymentIntent: AppIntent {
    static var title: LocalizedStringResource { "Log Apple Pay Payment" }
    static var description: IntentDescription {
        IntentDescription("Adds an Apple Pay payment to nowfrog Finance. Use it in a Transaction automation with the Amount, Merchant and Card or Pass.")
    }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Amount")
    var amount: String

    @Parameter(title: "Merchant")
    var merchant: String?

    @Parameter(title: "Card or Pass")
    var card: String?

    func perform() async throws -> some IntentResult {
        guard FinanceParse.amount(amount) != nil else {
            throw LogPaymentError.unreadableAmount(amount)
        }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let inbox = FinanceInbox.directory(in: documents.appendingPathComponent(UserFolder.finance.rawValue, isDirectory: true))
        try FinanceInbox.write(FinanceInboxEntry(at: Date(), amount: amount, merchant: merchant ?? "", card: card ?? ""), to: inbox)
        return .result()
    }
}

enum LogPaymentError: Error, CustomLocalizedStringResourceConvertible {
    case unreadableAmount(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .unreadableAmount(let text): return "nowfrog couldn't read the amount “\(text)”."
        }
    }
}
