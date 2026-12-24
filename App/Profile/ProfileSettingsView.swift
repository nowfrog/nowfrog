import SwiftUI
import NowfrogCore

/// Settings › Profile: photo, name, birth date and time, sex, and the life-expectancy questionnaire. Every change is saved at once.
struct ProfileSettingsView: View {
    let showsClockLink: Bool

    @Environment(AppEnvironment.self) private var env
    @State private var showQuestionnaire = false
    @State private var nameDraft = ""

    init(showsClockLink: Bool = true) {
        self.showsClockLink = showsClockLink
    }

    var body: some View {
        Form {
            if let profile = env.profile.profile {
                ProfilePhotoSection()
                nameSection
                birthSection(profile)
                estimateSection(profile)
                if showsClockLink {
                    Section {
                        NavigationLink {
                            LifeClockView()
                        } label: {
                            Label("Open Life Clock", systemImage: "hourglass")
                        }
                        NavigationLink {
                            WrappedArchiveView()
                        } label: {
                            Label("Your Wrapped", systemImage: "paintpalette")
                        }
                    }
                }
            } else {
                Section {
                    Button {
                        env.showSettings = false
                        Task {
                            // Let Settings close before the full-screen flow appears.
                            try? await Task.sleep(for: .milliseconds(450))
                            env.profile.showOnboarding()
                        }
                    } label: {
                        Label("Set up your profile", systemImage: "person.crop.circle.badge.plus")
                    }
                } footer: {
                    Text("Your birth date drives the Life Clock. It is saved in Files › nowfrog › Profile and backed up with your other files.")
                }
            }
            if let error = env.profile.lastError {
                Section {
                    Text(error).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Profile")
        .onAppear {
            env.profile.reload()
            nameDraft = env.profile.profile?.name ?? ""
        }
        .onDisappear { saveName() }
        .fullScreenCover(isPresented: $showQuestionnaire) {
            if let profile = env.profile.profile {
                QuestionnaireView(sex: profile.sex, birth: profile.birth, initial: profile.answers,
                                  onBack: { showQuestionnaire = false },
                                  onFinish: { answers in
                                      env.profile.update { $0.answers = answers }
                                      showQuestionnaire = false
                                  })
                    .background(Color(.systemBackground))
            }
        }
    }

    // MARK: Name

    private var nameSection: some View {
        Section {
            TextField("Name", text: $nameDraft)
                .textContentType(.name)
                .submitLabel(.done)
                .onSubmit { saveName() }
        } header: {
            Text("Name")
        } footer: {
            Text("Without a photo, its initials label the profile button at the top of each tab.")
        }
    }

    private func saveName() {
        let trimmed = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: String? = trimmed.isEmpty ? nil : trimmed
        guard env.profile.profile != nil, value != env.profile.profile?.name else { return }
        env.profile.update { $0.name = value }
    }

    // MARK: Birth

    private func birthSection(_ profile: Profile) -> some View {
        Section {
            DatePicker("Birth date", selection: dayBinding, in: ...Date.now, displayedComponents: .date)
            Toggle("I know the exact time", isOn: timeKnownBinding)
            if profile.birthTimeKnown {
                DatePicker("Birth time", selection: timeBinding, displayedComponents: .hourAndMinute)
            }
            Picker("Sex", selection: sexBinding) {
                Text(ProfileFormat.sex(.female)).tag(Sex?.some(.female))
                Text(ProfileFormat.sex(.male)).tag(Sex?.some(.male))
                Text(ProfileFormat.sex(.unspecified)).tag(Sex?.some(.unspecified))
                Text(ProfileFormat.sex(nil)).tag(Sex?.none)
            }
        } header: {
            Text("Birth")
        } footer: {
            Text(profile.birthTimeKnown
                 ? "Date and time are read in \(profile.timeZoneId)."
                 : "Without a time, 12:00 (\(profile.timeZoneId)) is used.")
        }
        // Show the birth instant in the zone it was entered in, whatever zone the phone is in now.
        .environment(\.timeZone, profile.timeZone)
    }

    private var dayBinding: Binding<Date> {
        Binding(get: { env.profile.profile?.birth ?? .now }, set: { day in
            env.profile.update { p in
                p.birth = ProfileFormat.birth(day: day, time: p.birth, timeKnown: p.birthTimeKnown, calendar: p.calendar)
            }
        })
    }

    private var timeBinding: Binding<Date> {
        Binding(get: { env.profile.profile?.birth ?? .now }, set: { time in
            env.profile.update { p in
                p.birth = ProfileFormat.birth(day: p.birth, time: time, timeKnown: true, calendar: p.calendar)
            }
        })
    }

    private var timeKnownBinding: Binding<Bool> {
        Binding(get: { env.profile.profile?.birthTimeKnown ?? false }, set: { known in
            env.profile.update { p in
                p.birthTimeKnown = known
                // Unknown time means 12:00; a newly known time starts from there too.
                p.birth = ProfileFormat.birth(day: p.birth, time: p.birth, timeKnown: false, calendar: p.calendar)
            }
        })
    }

    private var sexBinding: Binding<Sex?> {
        Binding(get: { env.profile.profile?.sex }, set: { sex in
            env.profile.update { $0.sex = sex }
        })
    }

    // MARK: Estimate

    private func estimateSection(_ profile: Profile) -> some View {
        let estimate = profile.estimate(now: Date())
        let answers = profile.answers ?? LongevityAnswers()
        return Section {
            LabeledContent("Life expectancy", value: "≈ \(ProfileFormat.years(estimate.years)) years")
            LabeledContent("Starting from", value: "\(ProfileFormat.years(estimate.base)) years")
            ForEach(estimate.contributions, id: \.question) { c in
                LabeledContent(LongevityCopy.answerLabel(c.question, in: answers), value: LongevityCopy.signed(c.years))
            }
            Button {
                showQuestionnaire = true
            } label: {
                Label(profile.answers == nil ? "Answer the questionnaire" : "Redo the questionnaire", systemImage: "list.bullet.clipboard")
            }
            if profile.answers != nil {
                Button(role: .destructive) {
                    env.profile.update { $0.answers = nil }
                } label: {
                    Label("Remove my answers", systemImage: "trash")
                }
            }
        } header: {
            Text("Life expectancy")
        } footer: {
            Text(LongevityCopy.disclaimer)
        }
    }
}
