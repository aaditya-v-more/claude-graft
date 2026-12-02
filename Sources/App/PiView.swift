import AppKit
import SwiftUI

/// Pi, the coding agent, drawing on other accounts the way a Claude's Code tab
/// does. Listed only where Pi is installed, or already draws on someone.
struct PiView: View {
    /// Switches the window to another page, by its sidebar id.
    var showPage: (UUID) -> Void = { _ in }
    @ObservedObject private var pool = Shared.usagePool
    /// Read as the page opens and on Check Again, rather than on every redraw.
    @State private var shaped = true

    /// The π that newer systems draw, and a terminal on the ones without it.
    static let symbol = NSImage(systemSymbolName: "pi", accessibilityDescription: nil) == nil ? "terminal" : "pi"

    private static let note = L10n.text("""
        Pi keeps its own Anthropic login, made with /login inside Pi. Graft reads \
        it only to know Pi's requests and whose login it is, and never signs Pi \
        in or out.
        """)

    var body: some View {
        Form {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: Self.symbol)
                        .frame(width: 28, height: 28)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: "Pi")
                        Text(login)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            // An address keeps to one line; what to do next is read whole.
                            .lineLimit(signedIn ? 1 : nil)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .spoken("Pi", value: login)
                    .identified("pi.login")
                    InfoButton(Self.note, about: "Pi", id: "pi-info")
                    Spacer()
                    state
                }
                if !shaped { needsShaping }
            }

            SharedUsageSection(claude: UsagePoolController.piKey)
                .disabled(!shaped && pool.lenders(of: UsagePoolController.piKey).isEmpty)

            Section {
                // One order for every borrower, changed where it is kept.
                LabeledContent {
                    Button("Change Order…") { showPage(ContentView.accountsID) }
                        .help("Choose the order accounts are used in, on the Accounts page")
                        .identified("pi.order.change")
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Order of use")
                        Text(orderLine)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .spoken(L10n.text("Order of use"), value: orderLine)
                    .identified("pi.order")
                }
                Text("""
                    New Pi sessions use these accounts as they start; one already running \
                    keeps what it started with, and goes straight to Anthropic whenever \
                    the relay is not running.
                    """)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .identified("pi.sessions")
            }

            // Without pi-anthropic-auth a pass takes the add-on out, so there is nothing to put back.
            if shaped, !pool.lenders(of: UsagePoolController.piKey).isEmpty { addOn }
        }
        .formStyle(.grouped)
        .navigationSubtitle("Pi")
        .onAppear {
            shaped = PiHarness.hasAnthropicAuth()
            pool.askAboutPi()
        }
    }

    private var addOn: some View {
        let note = L10n.text("Pi loads claude-graft.ts as it starts or on /reload; a Pi already running keeps the copy it loaded.")
        return Section {
            LabeledContent {
                Button("Reinstall Add-on") { pool.reinstallPiAddOn() }
                    .help("Take claude-graft.ts out of ~/.pi/agent/extensions and put this Graft's copy back")
                    .identified("pi.add-on.reinstall")
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add-on")
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .spoken(L10n.text("Add-on"), value: note)
                .identified("pi.add-on")
            }
        }
    }

    private var needsShaping: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("""
                Another account can answer Pi only through @gotgenes/pi-anthropic-auth, \
                which sends Pi's requests the way Anthropic takes them from a \
                subscription login. Install it in Pi, then check again.
                """)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text(verbatim: PiHarness.installAnthropicAuth)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .identified("pi.install-command")
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(PiHarness.installAnthropicAuth, forType: .string)
                }
                .accessibilityLabel(L10n.text("Copy the install command"))
                .identified("pi.copy-install")
                Button("Check Again") {
                    shaped = PiHarness.hasAnthropicAuth()
                    pool.sync()
                }
                .identified("pi.check-again")
            }
        }
    }

    private var login: String {
        guard PiHarness.isInstalled else { return L10n.text("Pi is not installed on this Mac.") }
        switch pool.pi {
        case .unread: return L10n.text("Reading Pi's login…")
        // pi-anthropic-auth is what lets a subscription login answer, so it comes first.
        case .signedOut where !shaped:
            return L10n.text("Not signed in to Anthropic. Install pi-anthropic-auth first, then run pi and use /login anthropic.")
        case .signedOut: return L10n.text("Not signed in to Anthropic. Run pi and use /login anthropic.")
        case .signedIn(let account): return account?.signedIn ?? L10n.text("Signed in")
        }
    }

    private var signedIn: Bool {
        if case .signedIn = pool.pi { return true }
        return false
    }

    /// In the words of the two choices the Accounts page offers.
    private var orderLine: String {
        pool.orderIsSet
            ? L10n.text("My order: the first account in the list with room answers")
            : L10n.text("By weekly reset: the account whose week starts again soonest answers")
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
            .identified("pi.state")
        }
    }

    private var stateWords: (text: String?, colour: Color) {
        guard !pool.lenders(of: UsagePoolController.piKey).isEmpty else {
            return (L10n.text("Not sharing"), Color.secondary.opacity(0.5))
        }
        switch pool.piState {
        case .on: return (L10n.text("Sharing"), .green)
        case .waiting: return (L10n.text("Starting"), .orange)
        case .needsShaping, .unwritable: return (L10n.text("Not shared"), .orange)
        case .off: return (nil, .clear)
        }
    }
}
