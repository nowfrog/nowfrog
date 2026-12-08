import SwiftUI
import NowfrogCore

struct LoginSheet: View {
    let service: ServiceID
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var error: String?
    @State private var working = false

    private var name: String { ServiceCatalog.descriptor(service).name }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .onSubmit(submit)
                } footer: {
                    Text("The password you use for \(name). It is sent once; nowfrog keeps only the login token, in the Keychain.")
                }
                if let error {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Log in to \(name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Log in", action: submit).disabled(password.isEmpty)
                    }
                }
            }
        }
    }

    private func submit() {
        guard !password.isEmpty, !working else { return }
        Task {
            working = true
            error = nil
            do {
                try await env.logIn(service, password: password)
                dismiss()
            } catch {
                self.error = AppEnvironment.describe(error)
            }
            working = false
        }
    }
}
