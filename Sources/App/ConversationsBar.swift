import AppKit
import Combine
import SwiftUI

/// A second item in the menu bar for the conversations more than one account
/// can answer: each with the Claude it is in, or the command line, and the
/// account answering it. The first item's dropdown keeps to the figures. It is
/// there only while something draws on another account.
@MainActor
final class ConversationsBarController: NSObject, NSPopoverDelegate {
    private static weak var shown: ConversationsBarController?

    /// Whether the item is where it can be clicked, which is what lets the
    /// first item's dropdown leave the conversations to it.
    static var isReachable: Bool { shown?.isShowing == true }

    private var item: NSStatusItem?
    private let popover = NSPopover()
    private var watches: Set<AnyCancellable> = []
    private let openMainWindow: (UUID?) -> Void

    init(settings: AppSettings, openMainWindow: @escaping (UUID?) -> Void) {
        self.openMainWindow = openMainWindow
        super.init()
        Self.shown = self
        settings.$showConversations.combineLatest(Shared.usagePool.$sharing)
            .receive(on: RunLoop.main)
            .sink { [weak self] wanted, sharing in
                if wanted, sharing.lenders.values.contains(where: { !$0.isEmpty }) {
                    self?.install()
                } else {
                    self?.remove()
                }
            }
            .store(in: &watches)
    }

    var isShowing: Bool {
        guard let window = item?.button?.window else { return false }
        let screens = NSScreen.screens
        return MenuBarPlacement.isReachable(window.frame, onAnyOf: screens.map(\.frame),
                                            notches: screens.compactMap(MenuBarPlacement.notch))
    }

    private func install() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.image = NSImage(systemSymbolName: "bubble.left.and.bubble.right",
                                     accessibilityDescription: L10n.text("Conversations"))
        item.button?.toolTip = L10n.text("Conversations and the accounts answering them")
        item.button?.setAccessibilityIdentifier("conversations-item")
        self.item = item
    }

    private func remove() {
        popover.performClose(nil)
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil); return }
        guard let button = item?.button else { return }
        let screen = button.window?.screen ?? NSScreen.main
        let content = ConversationsView(openMainWindow: { [weak self] page in
            self?.popover.performClose(nil)
            self?.openMainWindow(page)
        }, maxHeight: screen.map { $0.visibleFrame.height - 40 } ?? 640)
        .environment(\.controlSurface, ControlSurface.conversations)
        popover.contentViewController = NSHostingController(rootView: content)
        popover.behavior = .transient
        popover.delegate = self
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        Shared.usagePool.watch()
        guard let window = popover.contentViewController?.view.window else { return }
        window.makeKey()
        // As the first item's dropdown is named and parented, for the same reasons.
        window.setAccessibilityIdentifier(ControlSurface.conversations)
        let name = L10n.text("Claude Graft Conversations")
        window.title = name
        window.setAccessibilityTitle(name)
        window.setAccessibilityParent(NSApp)
    }

    func popoverDidClose(_ notification: Notification) {
        Shared.usagePool.unwatch()
    }
}

/// Which conversations the list shows.
enum ConversationSource: String, CaseIterable, Identifiable {
    case all
    case desktop
    case commandLine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return L10n.text("All")
        case .desktop: return L10n.text("Desktop")
        case .commandLine: return L10n.text("CLI")
        }
    }

    func includes(_ chat: UsagePoolController.Chat) -> Bool { covers(chat.claude) }

    func covers(_ claude: String) -> Bool {
        switch self {
        case .all: return true
        case .desktop: return claude != UsagePoolController.commandLineKey
        case .commandLine: return claude == UsagePoolController.commandLineKey
        }
    }
}

/// Apart from where the rows come from, so the layout suite can draw it from
/// figures: in there no relay has carried anything.
struct ConversationsView: View {
    let openMainWindow: (UUID?) -> Void
    var maxHeight: CGFloat = 640
    var chats: [UsagePoolController.Chat]? = nil
    var next: [UsagePoolController.NextConversation]? = nil
    @ObservedObject private var pool = Shared.usagePool
    @ObservedObject private var frontmost = Shared.frontmost
    @State private var source = ConversationSource.all

    var body: some View {
        let listed = chats ?? pool.conversations()
        let shown = listed.filter(source.includes)
        let upcoming = (next ?? offered).filter { source.covers($0.claude) }
        // Held to the screen as the first item's dropdown is: the list keeps the
        // height it asks for, and scrolls only once the screen runs out.
        DropdownColumn(maxHeight: maxHeight, width: 380) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Conversations")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .identified("conversations.heading")
                    Spacer()
                    Text("Last 24 hours")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button { pool.refresh() } label: {
                        Image(systemName: "arrow.clockwise").font(.subheadline)
                    }
                    .buttonStyle(.borderless)
                    .help("Look for new conversations now")
                    .accessibilityLabel(L10n.text("Refresh Conversations"))
                    .identified("conversations.refresh")
                }
                SourcePicker(source: $source, counts: Dictionary(uniqueKeysWithValues: ConversationSource.allCases.map {
                    ($0, listed.filter($0.includes).count)
                }))
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)
            Divider()
        } list: {
            if shown.isEmpty {
                if !upcoming.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(upcoming, id: \.claude) { NextConversationRow(next: $0) }
                    }
                    .padding(.vertical, 4)
                    Divider()
                }
                empty
            } else {
                VStack(spacing: 0) {
                    ForEach(upcoming, id: \.claude) { NextConversationRow(next: $0) }
                    ForEach(shown) { chat in
                        ConversationRow(chat: chat)
                    }
                }
                .padding(.vertical, 4)
            }
        } foot: {
            Divider()
            HStack(spacing: 8) {
                Text("A move applies from the next message.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                Button("Open Claude Graft") { openMainWindow(nil) }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .fixedSize()
                    .identified("conversations.open")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    /// A new conversation begins in the Claude in front or on the command
    /// line, so theirs are the next ones that can be sent somewhere.
    private var offered: [UsagePoolController.NextConversation] {
        guard chats == nil else { return [] }
        return [pool.claudeKey(for: frontmost.profile), UsagePoolController.commandLineKey]
            .compactMap { pool.nextConversation(in: $0) }
    }

    private var commandLineDrawsOnNobody: Bool {
        pool.lenders(of: UsagePoolController.commandLineKey).isEmpty
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: source == .commandLine ? "terminal" : "bubble.left.and.bubble.right")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 2)
                .accessibilityHidden(true)
            Text("No conversations yet")
                .font(.callout.weight(.medium))
                .identified("conversations.empty")
            Text(emptyDetail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if source == .commandLine, commandLineDrawsOnNobody {
                Button("Set Up Claude Code CLI…") { openMainWindow(ContentView.commandLineID) }
                    .controlSize(.small)
                    .padding(.top, 4)
                    .identified("conversations.set-up-command-line")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .padding(.horizontal, 28)
    }

    private var emptyDetail: String {
        switch source {
        case .commandLine where commandLineDrawsOnNobody:
            return L10n.text("Claude Code in a terminal draws on no other account yet.")
        case .commandLine:
            return L10n.text("A conversation shows here once Claude Code sends its first request.")
        case .all, .desktop:
            return L10n.text("A conversation shows here once a Claude that draws on other accounts sends its first request.")
        }
    }
}

/// Three choices that read as one control, built from buttons so each keeps
/// an identifier of its own; a segmented picker gives them none.
private struct SourcePicker: View {
    @Binding var source: ConversationSource
    let counts: [ConversationSource: Int]
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ConversationSource.allCases) { option in
                let count = counts[option] ?? 0
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { source = option }
                } label: {
                    HStack(spacing: 5) {
                        Text(option.title)
                            .fontWeight(source == option ? .semibold : .regular)
                        Text(verbatim: "\(count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .background {
                        if source == option {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                                .shadow(color: .black.opacity(0.14), radius: 1, y: 0.5)
                                .matchedGeometryEffect(id: "selection", in: selection)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityValue(L10n.format("%ld conversations", count))
                .accessibilityAddTraits(source == option ? .isSelected : [])
                .identified("conversations.source.\(option.rawValue)")
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

private struct ConversationRow: View {
    let chat: UsagePoolController.Chat
    @ObservedObject private var pool = Shared.usagePool
    @State private var hovering = false

    var body: some View {
        let title = chat.title ?? L10n.text("Untitled conversation")
        // Each line pairs with its own neighbour, so the title gives way only
        // to the time and not to a chip that names a long account.
        HStack(alignment: .top, spacing: 10) {
            ClaudeMark(claude: chat.claude)
                .frame(width: 18, height: 18)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(title)
                        .spoken(title, value: detail)
                        .identified("conversation.\(chat.id)")
                    Spacer(minLength: 8)
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(Self.ago(chat.lastAt, now: context.date))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                HStack(alignment: .center, spacing: 8) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(chat.passedOver ? Color.orange : Color.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)
                    Spacer(minLength: 8)
                    AnsweringChip(chat: chat, title: title)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(hovering ? Color.primary.opacity(0.05) : Color.clear))
        .padding(.horizontal, 4)
        .onHover { hovering = $0 }
    }

    private var detail: String {
        if chat.passedOver, let assigned = chat.assigned {
            return L10n.format("%@ had no room", pool.name(of: assigned))
        }
        return L10n.format("in %@", pool.name(of: chat.claude))
    }

    static func ago(_ date: Date, now: Date) -> String {
        guard now.timeIntervalSince(date) >= 60 else { return L10n.text("Just now") }
        // Short, not abbreviated: Russian's abbreviated form drops "ago" for a minus sign.
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

/// The Claude's own icon, in the colour the first item lights it in, or a
/// terminal for the command line.
private struct ClaudeMark: View {
    let claude: String
    @ObservedObject private var pool = Shared.usagePool

    var body: some View {
        if claude == UsagePoolController.commandLineKey {
            Image(systemName: "terminal")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
        } else if let image = FrontIcon.image(for: pool.preset(of: claude)) {
            Image(nsImage: image).resizable()
        } else {
            Image(systemName: "app.dashed").foregroundStyle(.secondary)
        }
    }
}

/// The next conversation begun in a Claude, or on the command line, and the
/// account it starts on. The choice is for that one conversation alone.
private struct NextConversationRow: View {
    let next: UsagePoolController.NextConversation
    @ObservedObject private var pool = Shared.usagePool

    var body: some View {
        let title = L10n.text("Next conversation")
        HStack(alignment: .top, spacing: 10) {
            ClaudeMark(claude: next.claude)
                .frame(width: 18, height: 18)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .spoken(title, value: detail)
                        .identified("next-conversation.\(next.claude)")
                    Spacer(minLength: 8)
                    if next.chosen != nil {
                        Button { pool.startNext(in: next.claude, on: nil) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Go by the order again")
                        .accessibilityLabel(L10n.format("Cancel the choice for the next conversation in %@", claudeName))
                        .identified("next-conversation.\(next.claude).cancel")
                    }
                }
                HStack(alignment: .center, spacing: 8) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)
                    Spacer(minLength: 8)
                    chip
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .padding(.horizontal, 4)
    }

    private var chip: some View {
        Menu {
            Section(L10n.format("Accounts %@ draws on", claudeName)) {
                Picker(selection: Binding(get: { next.chosen ?? "" },
                                          set: { pool.startNext(in: next.claude, on: $0.isEmpty ? nil : $0) })) {
                    Text("Automatic").tag("")
                    ForEach(next.choices, id: \.self) { choice in
                        Text(pool.roomTitle(of: choice)).tag(choice)
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        } label: {
            HStack(spacing: 4) {
                if next.chosen == UsagePoolController.commandLineKey {
                    Image(nsImage: TerminalMark.image).frame(width: 14, height: 14)
                } else if let key = next.chosen, let icon = FrontIcon.image(for: pool.preset(of: key)) {
                    Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                }
                Text(chosen).font(.caption.weight(.medium))
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .help("Which account the next conversation starts on")
        .accessibilityLabel(L10n.format("Account the next conversation in %@ starts on", claudeName))
        .accessibilityValue(chosen)
        .identified("next-conversation.\(next.claude).account")
    }

    private var claudeName: String { pool.name(of: next.claude) }

    private var chosen: String { next.chosen.map(pool.name(of:)) ?? L10n.text("Automatic") }

    private var detail: String {
        let place = L10n.format("in %@", claudeName)
        guard let until = next.until else { return place }
        return place + " · " + L10n.format("Until %@", until.formatted(date: .omitted, time: .shortened))
    }
}

/// The command line's mark, drawn rather than taken as a symbol: a symbol in a
/// menu's label is read out in place of the menu's own name, hidden or not.
private enum TerminalMark {
    static let image: NSImage = {
        let symbol = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        let image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            guard let symbol else { return false }
            symbol.draw(in: NSRect(x: rect.midX - symbol.size.width / 2, y: rect.midY - symbol.size.height / 2,
                                   width: symbol.size.width, height: symbol.size.height))
            return true
        }
        image.isTemplate = true
        return image
    }()
}

/// The account answering a conversation, as a chip whose menu moves it. The
/// menu holds only the accounts the conversation's own Claude draws on.
private struct AnsweringChip: View {
    let chat: UsagePoolController.Chat
    let title: String
    @ObservedObject private var pool = Shared.usagePool

    var body: some View {
        Menu {
            Section(L10n.format("Accounts %@ draws on", pool.name(of: chat.claude))) {
                // A picker, so the menu draws the choice with its own checkmark.
                Picker(selection: Binding(get: { chat.assigned ?? "" },
                                          set: { pool.assign(chat.id, to: $0.isEmpty ? nil : $0) })) {
                    Text(pool.automaticTitle(chat)).tag("")
                    ForEach(chat.choices, id: \.self) { choice in
                        Text(pool.roomTitle(of: choice)).tag(choice)
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        } label: {
            HStack(spacing: 4) {
                if UsagePoolController.answeringKey(chat) == UsagePoolController.commandLineKey {
                    Image(nsImage: TerminalMark.image).frame(width: 14, height: 14)
                } else if let key = UsagePoolController.answeringKey(chat),
                          let icon = FrontIcon.image(for: pool.preset(of: key)) {
                    Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                }
                Text(answering).font(.caption.weight(.medium))
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .help("Which account answers this conversation")
        .accessibilityLabel(L10n.format("Account answering “%@”", title))
        .accessibilityValue(answering)
        .identified("conversation.\(chat.id).account")
    }

    private var answering: String {
        guard let key = UsagePoolController.answeringKey(chat) else { return L10n.text("Automatic") }
        return chat.assigned == nil ? L10n.format("Auto · %@", pool.name(of: key)) : pool.name(of: key)
    }
}
