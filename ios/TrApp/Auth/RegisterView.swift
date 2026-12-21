import SwiftUI
import FirebaseAuth
import FirebaseFirestore

/// Profile fields shared by the e-mail registration and the Apple/Google "complete profile" form
/// (Android RegisterActivity: first/last name, nickname, username, birthdate, gender, terms).
struct ProfileFormState {
    var firstName = ""
    var lastName = ""
    var nickname = ""
    var username = ""
    var birthdate: Date?
    var genderIndex = 0           // 0 = not specified
    var termsAccepted = false
    /// doc → version shown in the legal links (logged with acceptLegalDocuments, source "register").
    var shownLegalVersions: [String: Int64] = [:]

    static let genderKeys = ["gender_not_specified", "gender_male", "gender_female"]

    var age: Int? {
        guard let b = birthdate else { return nil }
        return Calendar.current.dateComponents([.year], from: b, to: Date()).year
    }

    var birthdateString: String {
        guard let b = birthdate else { return "" }
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: b)
    }

    /// Android sends the (localized) option label; keep parity.
    var gender: String? { genderIndex == 0 ? nil : T(Self.genderKeys[genderIndex]) }

    /// Validation shared by both forms; returns the localized error or nil.
    func validate() -> String? {
        if [firstName, lastName, nickname, username].contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
            || birthdate == nil { return T("error_register_fields_empty") }
        if !termsAccepted { return T("error_terms_not_accepted") }
        guard let age, age >= 0 else { return T("error_invalid_birthdate") }
        if age < AppInfo.minimumAge { return T("error_too_young", AppInfo.minimumAge) }
        return nil
    }

    func payload(platform: String = "ios") -> [String: Any] {
        var d: [String: Any] = [
            "platform": platform,
            "firstName": firstName.trimmingCharacters(in: .whitespaces),
            "lastName": lastName.trimmingCharacters(in: .whitespaces),
            "username": username.trimmingCharacters(in: .whitespaces).lowercased(),
            "birthDate": birthdateString,
            "age": age ?? 0,
            "acceptedTerms": true,
            "acceptedTermsVersion": shownLegalVersions[LegalGate.docTerms].map { "v\($0)" } ?? "v1",
            "acceptedTermsAt": Int64(Date().timeIntervalSince1970 * 1000),
            "displayName": nickname.trimmingCharacters(in: .whitespaces),
        ]
        if let g = gender { d["gender"] = g } else { d["gender"] = NSNull() }
        return d
    }

    /// Writes users/{uid}, runs bootstrapProfile and logs the legal acceptance (Android order).
    /// Returns false when the server refused the age (failed-precondition "age_restricted", K1):
    /// Backend.call has then already signed out with the localized message.
    @discardableResult
    func saveProfile(uid: String) async -> Bool {
        let data = payload()
        _ = try? await Firestore.firestore().collection("users").document(uid).setData(data, merge: true)
        do {
            _ = try await Backend.call(.bootstrapProfile, data)
        } catch {
            if FunctionsFailure(error).message == "age_restricted" { return false }
        }
        if !shownLegalVersions.isEmpty {
            try? await LegalGate.shared.accept(shownLegalVersions, source: "register")
        }
        return true
    }
}

/// Birth date chosen actively (M2): year / month / day menus start EMPTY, no preset date is offered.
struct BirthDatePicker: View {
    @Binding var date: Date?
    @State private var year: Int?
    @State private var month: Int?
    @State private var day: Int?

    private static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = L10n.shared.locale
        return c
    }

    private var years: [Int] {
        let now = Self.calendar.component(.year, from: Date())
        return Array(stride(from: now, through: now - 110, by: -1))
    }

    private var title: String {
        T("label_birthdate").replacingOccurrences(of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline).foregroundStyle(Radar.textSec)
            HStack(spacing: 6) {
                Picker(T("ios_year"), selection: $year) {
                    Text(T("ios_year")).tag(Int?.none)
                    ForEach(years, id: \.self) { y in Text(String(y)).tag(Int?.some(y)) }
                }
                Picker(T("ios_month"), selection: $month) {
                    Text(T("ios_month")).tag(Int?.none)
                    ForEach(Array(1...12), id: \.self) { m in Text(Self.monthName(m)).tag(Int?.some(m)) }
                }
                Picker(T("ios_day"), selection: $day) {
                    Text(T("ios_day")).tag(Int?.none)
                    ForEach(Array(1...31), id: \.self) { d in Text(String(d)).tag(Int?.some(d)) }
                }
            }
            .pickerStyle(.menu)
            .tint(Radar.accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .radarField()
        .onAppear(perform: load)
        .onChange(of: year) { _, _ in sync() }
        .onChange(of: month) { _, _ in sync() }
        .onChange(of: day) { _, _ in sync() }
    }

    private static func monthName(_ m: Int) -> String {
        let names = calendar.standaloneMonthSymbols
        return names.indices.contains(m - 1) ? names[m - 1] : String(m)
    }

    private func load() {
        guard let date, year == nil, month == nil, day == nil else { return }
        let c = Self.calendar.dateComponents([.year, .month, .day], from: date)
        year = c.year; month = c.month; day = c.day
    }

    private func sync() {
        guard let year, let month, let day else { date = nil; return }
        let cal = Self.calendar
        // 31 → the last day of a shorter month (re-runs sync through onChange).
        if let first = cal.date(from: DateComponents(year: year, month: month, day: 1)),
           let days = cal.range(of: .day, in: .month, for: first)?.count, day > days {
            self.day = days
            return
        }
        guard let d = cal.date(from: DateComponents(year: year, month: month, day: day)), d <= Date() else {
            date = nil; return
        }
        date = d
    }
}

/// Fields + terms checkbox, reused by RegisterView and CompleteProfileView.
struct ProfileFormFields: View {
    @Binding var form: ProfileFormState
    @State private var legalDoc: String?

    var body: some View {
        VStack(spacing: 12) {
            TextField(T("hint_first_name"), text: $form.firstName).textContentType(.givenName).radarField()
            TextField(T("hint_last_name"), text: $form.lastName).textContentType(.familyName).radarField()
            TextField(T("label_display_name"), text: $form.nickname).textContentType(.nickname).radarField()
            TextField(T("label_username_field"), text: $form.username)
                .textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username).radarField()
            BirthDatePicker(date: $form.birthdate)
            Picker(T("label_gender"), selection: $form.genderIndex) {
                ForEach(ProfileFormState.genderKeys.indices, id: \.self) { i in
                    Text(T(ProfileFormState.genderKeys[i])).tag(i)
                }
            }
            .pickerStyle(.menu).tint(Radar.accent).frame(maxWidth: .infinity, alignment: .leading).radarField()

            Toggle(isOn: $form.termsAccepted) {
                Text(T("label_accept_terms_full")).font(.subheadline).foregroundStyle(Radar.text)
            }
            .tint(Radar.accent)
            HStack(spacing: 16) {
                Button(T("label_view_terms")) { legalDoc = LegalGate.docTerms }
                Button(T("legal_privacy_policy")) { legalDoc = LegalGate.docPrivacy }
            }
            .font(.footnote).foregroundStyle(Radar.accent).frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: Binding(get: { legalDoc.map(IdentifiedDoc.init) }, set: { legalDoc = $0?.doc })) { item in
            LegalDocumentView(doc: item.doc) { version in form.shownLegalVersions[item.doc] = version }
        }
        .task {
            // Same as Android: the versions shown at registration are the ones accepted.
            for doc in [LegalGate.docTerms, LegalGate.docPrivacy] where form.shownLegalVersions[doc] == nil {
                if let d = try? await LegalDocument.fetch(doc), d.version > 0 { form.shownLegalVersions[doc] = d.version }
            }
        }
    }
}

/// E-mail registration (Android RegisterActivity).
struct RegisterView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss
    @State private var form = ProfileFormState()
    @State private var email = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                ProfileFormFields(form: $form)
                TextField(T("label_email"), text: $email)
                    .keyboardType(.emailAddress).textContentType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().radarField()
                SecureField(T("label_password"), text: $password).textContentType(.newPassword).radarField()
                SecureField(T("label_confirm_password"), text: $confirm).textContentType(.newPassword).radarField()
                if let message { Text(message).font(.footnote).foregroundStyle(Radar.trapSoft) }
                Button(T("action_register")) { Task { await register() } }
                    .buttonStyle(RadarButtonStyle()).disabled(busy)
            }
            .padding(24)
        }
        .radarBackground()
        .navigationTitle(T("action_register"))
        .overlay { if busy { ProgressView().tint(Radar.accent) } }
    }

    private func register() async {
        message = nil
        if let err = form.validate() { message = err; return }
        let mail = email.trimmingCharacters(in: .whitespaces)
        if mail.isEmpty || password.isEmpty { message = T("error_register_fields_empty"); return }
        if password.count < 8 { message = T("error_password_too_short"); return }
        if password != confirm { message = T("error_passwords_dont_match"); return }

        busy = true; defer { busy = false }
        do {
            message = T("status_checking_username")
            let avail = try await Backend.call(.checkUsernameAvailability, ["username": form.username.lowercased()])
            guard avail.bool("available") else { message = T("error_username_taken"); return }
        } catch {
            message = T("error_username_verify_failed", ServerErrorText.of(error)); return
        }
        do {
            message = T("status_registering")
            let result = try await Auth.auth().createUser(withEmail: mail, password: password)
            try? await AuthService.sendVerification(user: result.user)
            guard await form.saveProfile(uid: result.user.uid) else {
                // Under 18 (server side too): no account to verify; Backend.call signed out.
                AuthService.signOut()
                message = T("safety_age_restricted")
                return
            }
            if let ref = session.pendingReferral {
                _ = try? await Backend.call(.claimReferral, ["referralCode": ref])
                session.pendingReferral = nil
            }
            AuthService.signOut()
            Toaster.shared.show(T("msg_verification_email_sent"), seconds: 5)
            dismiss()
        } catch {
            message = ServerErrorText.of(error, fallback: "error_registration_failed_plain")
        }
    }
}

/// Apple / Google accounts: the same profile data before the first game.
struct CompleteProfileView: View {
    @EnvironmentObject private var session: Session
    @State private var form = ProfileFormState()
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    Text(T("ios_complete_profile_intro")).font(.subheadline).foregroundStyle(Radar.textSec)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ProfileFormFields(form: $form)
                    if let message { Text(message).font(.footnote).foregroundStyle(Radar.trapSoft) }
                    Button(T("action_continue")) { Task { await save() } }
                        .buttonStyle(RadarButtonStyle()).disabled(busy)
                    Button(T("action_logout")) { session.signOut() }
                        .font(.footnote).foregroundStyle(Radar.textMuted)
                }
                .padding(24)
            }
            .radarBackground()
            .navigationTitle(T("ios_complete_profile_title"))
            .overlay { if busy { ProgressView().tint(Radar.accent) } }
            .onAppear(perform: prefill)
        }
    }

    private func prefill() {
        guard let user = Auth.auth().currentUser else { return }
        let d = UserDefaults.standard
        if form.firstName.isEmpty { form.firstName = d.string(forKey: "pendingFirstName.\(user.uid)") ?? "" }
        if form.lastName.isEmpty { form.lastName = d.string(forKey: "pendingLastName.\(user.uid)") ?? "" }
        if form.nickname.isEmpty { form.nickname = user.displayName ?? form.firstName }
    }

    private func save() async {
        message = nil
        if let err = form.validate() { message = err; return }
        guard let uid = Auth.auth().currentUser?.uid else { return }
        busy = true; defer { busy = false }
        do {
            let avail = try await Backend.call(.checkUsernameAvailability, ["username": form.username.lowercased()])
            guard avail.bool("available") else { message = T("error_username_taken"); return }
        } catch {
            message = T("error_username_verify_failed", ServerErrorText.of(error)); return
        }
        guard await form.saveProfile(uid: uid) else { return }   // age_restricted: already signed out
        if let ref = session.pendingReferral {
            _ = try? await Backend.call(.claimReferral, ["referralCode": ref])
            session.pendingReferral = nil
        }
        session.profileCompleted()
    }
}
