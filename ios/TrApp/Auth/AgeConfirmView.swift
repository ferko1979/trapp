import SwiftUI
import FirebaseFunctions

/// K1/M2 (VEDELEM-ATNEZES-2026-12-06, real 18+): an existing account without a stored birth date
/// confirms it once. The server (confirmAge) checks the age: under 18 it answers failed-precondition
/// "age_restricted", locks the account, and Backend.call signs out with the localized message.
struct AgeConfirmView: View {
    @EnvironmentObject private var session: Session
    @State private var birthdate: Date?
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Text(T("safety_age_msg")).font(.subheadline).foregroundStyle(Radar.textSec)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    BirthDatePicker(date: $birthdate)
                    if let message { Text(message).font(.footnote).foregroundStyle(Radar.trapSoft) }
                    Button(T("action_continue")) { Task { await submit() } }
                        .buttonStyle(RadarButtonStyle()).disabled(busy || birthdate == nil)
                    Button(T("action_logout")) { session.signOut() }
                        .font(.footnote).foregroundStyle(Radar.textMuted)
                }
                .padding(24)
            }
            .radarBackground()
            .navigationTitle(T("safety_age_title"))
            .overlay { if busy { ProgressView().tint(Radar.accent) } }
        }
    }

    private func submit() async {
        message = nil
        var form = ProfileFormState()
        form.birthdate = birthdate
        guard birthdate != nil else { message = T("error_register_fields_empty"); return }
        guard let age = form.age, age >= 0 else { message = T("error_invalid_birthdate"); return }
        busy = true
        defer { busy = false }
        do {
            _ = try await Backend.call(.confirmAge, ["birthDate": form.birthdateString])
            session.ageConfirmed()
        } catch {
            let f = FunctionsFailure(error)
            if f.message == "age_restricted" {
                session.restrictAge()   // Backend.call already did it; idempotent
                return
            }
            if f.code == .notFound || f.code == .unimplemented {
                // confirmAge not deployed yet: the same 18+ rule locally, asked again never.
                if age < AppInfo.minimumAge { session.restrictAge() } else { session.ageConfirmed() }
                return
            }
            message = ServerErrorText.of(error)
        }
    }
}
