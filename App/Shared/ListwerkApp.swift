import SwiftUI
import ListwerkCore

@main
struct ListwerkApp: App {
    @State private var model: AppModel

    init() {
        SelfTest.runIfRequested()
        AppModel.applyStoredLanguage()
        let m = AppModel()
        AppModel.shared = m
        _model = State(initialValue: m)
        #if os(macOS)
        QuickEntryPanel.install(model: m)
        #endif
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environment(model)
                .task { await model.syncNow() }
                .onContinueUserActivity(SpotlightIndex.activityType) { model.reveal(SpotlightIndex.id(from: $0) ?? "") }
                .onOpenURL { model.open($0) }
        }
        #if os(macOS)
        .commands { SidebarCommands(); AppCommands(model: model) }
        #else
        .commands { AppCommands(model: model) }   // iPad mit Tastatur: ⌘-Taste halten zeigt die Kürzel
        #endif
        #if os(macOS)
        Settings {
            SettingsView().environment(model)
        }
        MenuBarExtra("ToDo-Listwerk", systemImage: "checklist") {
            MenuBarView().environment(model)
        }
        .menuBarExtraStyle(.window)
        #endif
    }
}
