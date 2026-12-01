// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct LocalControllerProfile: Codable, Identifiable {
    let id: UUID
    var name: String
    var mapping: [Int]
    var deadZone: Double

    static let buttons = ["A", "B", "X", "Y", "Left Shoulder", "Right Shoulder", "Options",
                          "Menu", "Left Stick Click", "Right Stick Click", "Home"]
    static let standard = Self(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)),
                               name: "Default", mapping: Array(buttons.indices), deadZone: 0)

    func guestButton(for index: Int) -> Int {
        guard mapping.indices.contains(index), (-1..<Self.buttons.count).contains(mapping[index]) else { return index }
        return mapping[index]
    }
}

struct LocalControllerSettings: Codable {
    static let key = "windows.controller.profiles"
    let defaultProfile = LocalControllerProfile.standard
    var profiles: [LocalControllerProfile] = []
    var assignments: [String: UUID] = [:]

    enum CodingKeys: String, CodingKey { case profiles, assignments }

    static var current: Self {
        guard let data = UserDefaults.standard.data(forKey: key),
              let settings = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return settings
    }

    func selection(for controller: String?) -> UUID {
        controller.flatMap { assignments[$0] } ?? assignments[""] ?? defaultProfile.id
    }

    func profile(for controller: String?) -> LocalControllerProfile {
        profiles.first { $0.id == selection(for: controller) } ?? defaultProfile
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    func apply(to controller: String?) {
        let selected = profile(for: controller)
        let mapping = LocalControllerProfile.buttons.indices.map { NSNumber(value: selected.guestButton(for: $0)) }
        WinIOSBridge.shared.configureControllerButtons(mapping, deadZone: selected.deadZone)
    }
}

struct LocalControllerProfilesView: View {
    @ObservedObject var vm: VMViewModel
    @State private var settings = LocalControllerSettings.current
    @State private var makingProfile = false
    @State private var newName = ""
    @State private var confirmDeletion = false

    var body: some View {
        LocalSettingsPage(title: "Controller Profiles") {
            let profile = settings.profile(for: vm.gameControllerName)
            LocalSettingsCard(
                title: vm.gameControllerName ?? "Default for controllers",
                footer: "Choose a profile when you switch games. Each connected controller can have its own selection."
            ) {
                Menu {
                    Picker("Active Profile", selection: Binding(
                        get: { profile.id },
                        set: { id in
                            settings.assignments[vm.gameControllerName ?? ""] = id
                            commit()
                        }
                    )) {
                        Text(settings.defaultProfile.name).tag(settings.defaultProfile.id)
                        ForEach(settings.profiles) { item in Text(item.name).tag(item.id) }
                    }
                } label: {
                    LocalSettingsRow(title: "Active Profile", symbol: "gamecontroller", value: profile.name,
                                     indicator: "chevron.up.chevron.down")
                }
                LocalSettingsDivider()
                Button {
                    newName = ""
                    makingProfile = true
                } label: {
                    LocalSettingsRow(title: "New Profile", symbol: "plus")
                }
            }

            if let index = settings.profiles.firstIndex(where: { $0.id == profile.id }) {
                deadZoneCard(index)
                remapsCard(index)
                Button("Delete Profile", systemImage: "trash", role: .destructive) { confirmDeletion = true }
                    .foregroundStyle(.red)
                    .padding(.horizontal, 6)
            }
        }
        .buttonStyle(.plain)
        .alert("New Controller Profile", isPresented: $makingProfile) {
            TextField("Game or controller", text: $newName)
            Button("Create") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                newName = ""
                guard !name.isEmpty else { return }
                var profile = LocalControllerProfile(id: UUID(), name: String(name.prefix(80)),
                                                     mapping: LocalControllerProfile.standard.mapping, deadZone: 0)
                let current = settings.profile(for: vm.gameControllerName)
                profile.mapping = current.mapping
                profile.deadZone = current.deadZone
                settings.profiles.append(profile)
                settings.assignments[vm.gameControllerName ?? ""] = profile.id
                commit()
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this controller profile?", isPresented: $confirmDeletion, titleVisibility: .visible) {
            Button("Delete Profile", role: .destructive) {
                let id = settings.selection(for: vm.gameControllerName)
                settings.profiles.removeAll { $0.id == id }
                settings.assignments = settings.assignments.filter { $0.value != id }
                commit()
            }
        }
    }

    private func deadZoneCard(_ index: Int) -> some View {
        let value = Binding(
            get: { min(max(settings.profiles[index].deadZone, 0), 0.4) },
            set: {
                settings.profiles[index].deadZone = $0
                commit()
            }
        )
        return LocalSettingsCard(title: "Stick Dead Zone", footer: "Raise the dead zone if the cursor drifts when you let go.") {
            LocalSettingsRow(title: "Center Dead Zone", symbol: "scope",
                             value: value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
            Slider(value: value, in: 0...0.4, step: 0.01)
                .accessibilityLabel("Stick dead zone")
                .padding(.horizontal, 22)
                .padding(.bottom, 16)
        }
    }

    private func remapsCard(_ index: Int) -> some View {
        LocalSettingsCard(title: "Button Remaps") {
            ForEach(LocalControllerProfile.buttons.indices, id: \.self) { button in
                let label = LocalControllerProfile.buttons[button]
                let target = settings.profiles[index].guestButton(for: button)
                if button > 0 { LocalSettingsDivider() }
                Menu {
                    Picker(label, selection: Binding(
                        get: { settings.profiles[index].guestButton(for: button) },
                        set: { newTarget in
                            let previous = settings.profiles[index]
                            settings.profiles[index].mapping = LocalControllerProfile.buttons.indices.map {
                                $0 == button ? newTarget : previous.guestButton(for: $0)
                            }
                            commit()
                        }
                    )) {
                        Text("Disabled").tag(-1)
                        ForEach(LocalControllerProfile.buttons.indices, id: \.self) { output in
                            Text(LocalControllerProfile.buttons[output]).tag(output)
                        }
                    }
                } label: {
                    LocalSettingsRow(title: label, symbol: "circle.circle", value: target < 0 ? "Disabled" : LocalControllerProfile.buttons[target],
                                     indicator: "chevron.up.chevron.down")
                }
            }
        }
    }

    private func commit() {
        settings.save()
        settings.apply(to: vm.gameControllerName)
    }
}
