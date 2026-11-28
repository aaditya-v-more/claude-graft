import AppKit
import SwiftUI

/// Claude Code run outside Claude — in a terminal, an editor, or an app such as
/// T3 Code — drawing on other accounts the way a Claude's Code tab does. Every
/// copy of it on this Mac shares one login, so this is one page, not one per app.
struct CommandLineView: View {
    @ObservedObject private var pool = Shared.usagePool

    private static let note = L10n.text("""
        Every copy of Claude Code on this Mac that is not inside Claude reads the \
        same login and the same settings, whichever app started it: a terminal, \
        an editor, or T3 Code and apps like it. Graft never signs it in or out.
        """)

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "terminal")
                        .frame(width: 28, height: 28)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Claude Code CLI")
                        Text(login)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .spoken(L10n.text("Claude Code CLI"), value: login)
                    .identified("command-line.login")
                    InfoButton(Self.note, about: L10n.text("Claude Code CLI"), id: "command-line-info")
                    Spacer()
                    state
                }
            }

            SharedUsageSection(claude: UsagePoolController.commandLineKey)

            Section {
                Text("""
                    New sessions use these accounts as they start; one already running \
                    keeps what it started with. Move a conversation from the \
                    conversations menu in the menu bar.
                    """)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .identified("command-line.sessions")
            }
        }
        .formStyle(.grouped)
        .navigationSubtitle(L10n.text("Claude Code CLI"))
    }

    private var login: String {
        guard let account = pool.commandLine else {
            return L10n.text("Not signed in. Run claude in a terminal and sign in first.")
        }
        if let email = account.email {
            return account.organizationName.map { L10n.format("Signed in as %@ · %@", email, $0) }
                ?? L10n.format("Signed in as %@", email)
        }
        return L10n.text("Signed in")
    }

    @ViewBuilder
    private var state: some View {
        if let text = stateWords.text {
            HStack(spacing: 5) {
                Circle().fill(stateWords.colour).frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .spoken(L10n.text("Shared usage"), value: text)
            .identified("command-line.state")
        }
    }

    private var stateWords: (text: String?, colour: Color) {
        guard !pool.lenders(of: UsagePoolController.commandLineKey).isEmpty else {
            return (L10n.text("Not sharing"), Color.secondary.opacity(0.5))
        }
        switch pool.commandLineState {
        case .on: return (L10n.text("Sharing"), .green)
        case .waiting: return (L10n.text("Starting"), .orange)
        case .conflict, .unreadable: return (L10n.text("Not shared"), .orange)
        case .off: return (nil, .clear)
        }
    }
}
