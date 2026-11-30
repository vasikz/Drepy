import SwiftUI

struct DatabaseView: View {
    @EnvironmentObject private var cloud: WorkoutCloud
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                if cloud.ownerID == nil {
                    Section {
                        TextField("Email", text: $email)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                        Button("Connect database") {
                            let submittedPassword = password
                            password = ""
                            Task {
                                await cloud.connect(email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                                                    password: submittedPassword)
                            }
                        }
                        .disabled(cloud.busy || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                    } footer: {
                        Text("Use a Supabase account provided by the Drepy administrator.")
                    }
                } else {
                    Section {
                        if cloud.hasWorkout {
                            Button("Upload prepared workout") { Task { await cloud.upload() } }
                            Button("Discard prepared workout", role: .destructive) { cloud.discard() }
                        } else {
                            Text("Choose to prepare an upload before starting a workout.")
                        }
                        Button("Disconnect", role: .destructive) { cloud.disconnect() }
                    }
                    .disabled(cloud.busy)
                }
                if cloud.busy { ProgressView() }
                if !cloud.status.isEmpty { Text(cloud.status) }
            }
            .navigationTitle("Database")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
