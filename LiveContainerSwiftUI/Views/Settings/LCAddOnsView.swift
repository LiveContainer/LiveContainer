import SwiftUI

struct LCAddOnsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("LCAddOnsEnabled") private var enabled = true
    @State private var external: [LCAddOn] = []
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Toggle("lc.addOns.enable".loc, isOn: $enabled)
            } footer: {
                Text("lc.addOns.restart".loc)
            }

            Section {
                ForEach(LCAddOn.builtIns, id: \.identifier) { addOn in
                    addOnRow(addOn: addOn)
                }
            } header: {
                Text("lc.addOns.builtIn".loc)
            }

            Section {
                if external.isEmpty {
                    Text("lc.common.none".loc)
                        .foregroundStyle(.secondary)
                }
                ForEach(external, id: \.fileURL) { addOn in
                    addOnRow(addOn: addOn)
                }
            } header: {
                Text("lc.addOns.external".loc)
            } footer: {
                Text("lc.addOns.install".loc)
            }
        }
        .navigationTitle("lc.addOns.title".loc)
        .onAppear(perform: reload)
        .onChange(of: scenePhase) { phase in
            if phase == .active { reload() }
        }
        .alert("lc.common.error".loc, isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("lc.common.ok".loc, role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func reload() {
        do {
            external = try LCAddOn.externalAddOns()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @ViewBuilder
    private func addOnRow(addOn: LCAddOn) -> some View {
        let toggle = Toggle(isOn: Binding(
            get: { addOn.isEnabled },
            set: { value in
                do {
                    try addOn.setEnabled(value)
                } catch {
                    errorMessage = error.localizedDescription
                }
                reload()
            }
        )) {
            Text(addOn.title)
        }

        if let builder = LCUITweakHelper.settingsPage(forAddOn: addOn.identifier) {
            NavigationLink {
                LCAddOnSettingsPage(builder: builder)
                    .ignoresSafeArea(.container)
            } label: {
                toggle
            }
        } else {
            toggle
        }
    }
}

private struct LCAddOnSettingsPage: UIViewControllerRepresentable {
    let builder: LCUISettingsPageBuilder

    func makeUIViewController(context: Context) -> UIViewController {
        builder()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

struct LCTabManagementView: View {
    @EnvironmentObject private var model: SharedModel

    var body: some View {
        let visibleTabs = model.visibleTabs
        let startupID = model.tabLayout.startupTabID
        List {
            Section {
                Picker("lc.addOns.startupTab".loc, selection: $model.tabLayout.startupTabID) {
                    if !visibleTabs.contains(where: { $0.id == startupID }) {
                        let title = model.tabs.first { $0.id == startupID }?.title ?? startupID
                        Text(title)
                            .tag(startupID)
                            .disabled(true)
                    }
                    ForEach(visibleTabs) { tab in
                        Label(tab.title, systemImage: tab.systemImage).tag(tab.id)
                    }
                }
                .pickerStyle(.menu)
            }

            Section {
                ForEach(model.tabs) { tab in
                    if tab.id == "settings" {
                        Label(tab.title, systemImage: tab.systemImage)
                    } else {
                        Toggle(isOn: Binding(
                            get: { model.tabLayout.isVisible(tab.id) },
                            set: { visible in
                                model.tabLayout.setVisible(visible, for: tab.id)
                                if !visible && model.selectedTab == tab.id {
                                    model.selectStartupTab()
                                }
                            }
                        )) {
                            Label(tab.title, systemImage: tab.systemImage)
                        }
                    }
                }
                .onMove { offsets, destination in
                    var ids = model.tabs.map(\.id)
                    ids.move(fromOffsets: offsets, toOffset: destination)
                    model.tabLayout.saveOrder(ids)
                }
            } footer: {
                Text("lc.addOns.tabsHint".loc)
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("lc.addOns.tabs".loc)
    }
}
