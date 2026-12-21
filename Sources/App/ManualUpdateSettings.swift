import Foundation
import SwiftUI

final class ManualUpdateSettings: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var changing = true
    @Published private(set) var problem: String?
    private weak var store: ShortcutStore?
    private let queue = DispatchQueue(label: "graft.manual-updates", qos: .utility)

    func start(watching store: ShortcutStore) {
        self.store = store
        update(nil)
    }

    /// After a shortcut is deleted, so what was written for it goes with it.
    func shortcutsChanged() { update(nil) }

    var canChange: Bool { !changing && store?.loadProblem == nil }

    func setEnabled(_ wanted: Bool) {
        guard canChange else { return }
        update(wanted)
    }

    private func update(_ wanted: Bool?) {
        guard let store else { return }
        changing = true
        let loadProblem = store.loadProblem
        let shortcuts = store.shortcuts
        queue.async {
            var problem = loadProblem
            // An unreadable list cannot tell us which shortcuts have been deleted.
            do {
                if loadProblem != nil {
                    try ManualUpdates.synchronize([Graft.mainProfile], protectOnly: true)
                } else {
                    let available = shortcuts.filter { $0.availableProfile != nil }
                    let profiles = [Graft.mainProfile] + available.filter { $0.installedName != nil }.map(\.profileDir)
                    let everyProfile = [Graft.mainProfile] + available.map(\.profileDir)
                    if let wanted { try ManualUpdates.setEnabled(wanted, profiles: profiles) }
                    else { try ManualUpdates.synchronize(profiles) }
                    try ManualUpdates.release(allBut: everyProfile)
                }
            } catch { problem = error.localizedDescription }
            let state = try? ManualUpdates.readState()
            DispatchQueue.main.async {
                self.enabled = state?.enabled ?? false
                self.problem = problem
                self.changing = false
            }
        }
    }
}

struct ManualUpdateControl: View {
    @ObservedObject private var settings = Shared.manualUpdates
    @ObservedObject private var updates = Shared.claudeUpdates

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Update Claude Desktop manually", isOn: Binding(
                get: { settings.enabled }, set: { settings.setEnabled($0) }))
                .disabled(!settings.canChange || updates.isUpdating)
                .help("Stops automatic updates for Claude and every shortcut from their next launch. Graft checks for new versions; use Update Claude when your work is finished.")
                .identified("manual-updates")
            // A failure stays on screen: a switch that did not take is not
            // something to find out about by hovering.
            if let problem = settings.problem {
                Text(problem).foregroundStyle(.red)
                    .identified("manual-updates.problem")
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}
