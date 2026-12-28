import AppKit
import Combine
import SwiftUI

/// The status item, built with AppKit rather than SwiftUI's `MenuBarExtra`.
///
/// `MenuBarExtra` alongside a `WindowGroup` sends this version of SwiftUI into
/// a loop: every scene update rebuilds the main menu, and rebuilding it
/// invalidates the scene again. With a window open that pinned a core and grew
/// by roughly a gigabyte a minute. An `NSStatusItem` has no scene to churn.
@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private var item: NSStatusItem?
    private let popover = NSPopover()
    private var watches: Set<AnyCancellable> = []

    /// What the title was last built from, kept so the conversation's text
    /// can change without the usage figures being worked out again.
    private var parts: (icon: NSImage?, tag: NSImage?, figure: Graft.Usage.Headline?)?
    private var spokenTitle = ""
    /// The conversation on screen, running across the bar.
    private var newChat: UsagePoolController.Chat?
    /// A choice waiting for the next conversation in the Claude in front,
    /// which the bar names in place of the conversation on screen.
    private var nextChat: PoolNext?
    /// What the text is about: a conversation's session, or a choice waiting.
    private var tickerSubject: String?
    private var tickerText: String?
    /// What the text would say, drawn or not, so a conversation whose text
    /// gave way still has its account kept current for the spoken title.
    private var tickerWords: String?
    /// What the text was about when it was taken out for lack of room.
    private var tickerRefused: String?
    /// When the text began to move, kept across the pictures one
    /// conversation is shown with, so new words carry on where the old ones
    /// were rather than starting their pass again.
    private var tickerStarted: CFTimeInterval?
    private var tickerPicture: NewChatTicker.Picture? {
        didSet { if oldValue !== tickerPicture { oldValue?.strip?.removeFromSuperview() } }
    }
    /// The conversations open from the end of this item rather than from an
    /// item of their own, which macOS put at the far end of the status items.
    private let conversations: ConversationsBarController
    private var showsChats = false
    private var chatsMark: (font: NSFont, image: NSImage?)?

    private let store: ShortcutStore
    private let settings: AppSettings
    private let usage: UsageMonitor
    private let openMainWindow: () -> Void

    init(store: ShortcutStore,
         settings: AppSettings,
         usage: UsageMonitor,
         conversations: ConversationsBarController,
         openMainWindow: @escaping () -> Void) {
        self.store = store
        self.settings = settings
        self.usage = usage
        self.conversations = conversations
        self.openMainWindow = openMainWindow
        super.init()

        conversations.reachable = { [weak self] in self?.showsChats == true && self?.isShowing == true }
        conversations.$wanted
            .receive(on: RunLoop.main)
            .sink { [weak self] wanted in self?.showChats(wanted) }
            .store(in: &watches)

        settings.$showInMenuBar
            .receive(on: RunLoop.main)
            .sink { [weak self] wanted in wanted ? self?.install() : self?.remove() }
            .store(in: &watches)

        usage.$entries.combineLatest(usage.$accountEntries)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateTitle() }
            .store(in: &watches)

        Shared.claudeUpdates.$availableVersion.combineLatest(Shared.claudeUpdates.$isUpdating)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateTitle() }
            .store(in: &watches)

        Shared.updater.$availableVersion.combineLatest(Shared.updater.$isHolding)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateTitle() }
            .store(in: &watches)

        // The shortcuts too, so a new icon or name reaches the bar without
        // waiting for the next pass.
        Publishers.CombineLatest4(settings.$showFrontIcon, settings.$showFrontName,
                                  Shared.frontmost.$profile, store.$savedShortcuts)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // Switching apps need not change anything at the relay.
                self?.showNewChat()
                self?.updateTitle()
            }
            .store(in: &watches)

        settings.$showChatTitle
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.showNewChat() }
            .store(in: &watches)

        // Published values arrive before they are stored, so the check waits
        // a turn of the run loop to read what changed.
        Shared.usagePool.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateNewChat()
                // Which account answers the conversation in front comes from
                // the relay's passes too, and the strip lights it.
                DispatchQueue.main.async { self?.updateTitle() }
            }
            .store(in: &watches)
    }

    // MARK: - The item itself

    /// Whether there is actually something in the bar to go back to.
    ///
    /// Not `item != nil`. An item macOS had no room for is still an object and
    /// still reports itself visible, so that test says yes to a bar that has
    /// nowhere to put it — and cancelling a quit then leaves no window, no
    /// reachable item, and Force Quit as the only way out. `MenuBarPlacement`
    /// carries the rule and what it was measured against.
    var isShowing: Bool {
        guard let window = item?.button?.window else { return false }
        let screens = NSScreen.screens
        return MenuBarPlacement.isReachable(window.frame, onAnyOf: screens.map(\.frame),
                                            notches: screens.compactMap(MenuBarPlacement.notch))
    }

    func install() {
        guard item == nil else { updateTitle(); return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        // A right click moves the conversation on screen, or picks where the
        // next one starts.
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.imagePosition = .imageLeading
        item.button?.image = NSImage(systemSymbolName: StatusSymbol.idle,
                                     accessibilityDescription: "Claude Graft")
        // The only handle a script has on the item: its title is a figure
        // that changes on every pass, and the bar holds no other name for it.
        item.button?.setAccessibilityIdentifier("status-item")
        self.item = item
        updateTitle()
        showNewChat()
        offerChats()
    }

    private func showChats(_ wanted: Bool) {
        guard wanted != showsChats else { return }
        showsChats = wanted
        applyTitle()
        offerChats()
    }

    /// A click cannot say which end it means to assistive clients, so the
    /// conversations are one of the item's actions as well.
    private func offerChats() {
        item?.button?.setAccessibilityCustomActions(showsChats ? [
            NSAccessibilityCustomAction(name: L10n.text("Show Conversations"), target: self,
                                        selector: #selector(openChats)),
        ] : nil)
    }

    @objc private func openChats() -> Bool {
        guard let button = item?.button, let rect = chatsRect(in: button) else { return false }
        popover.performClose(nil)
        conversations.toggle(from: button, at: rect)
        return true
    }

    /// From the hairline to the end of the button. The bar sizes the button to
    /// its title and centres the title in it, so the bubbles end where it does.
    private func chatsRect(in button: NSStatusBarButton) -> NSRect? {
        guard showsChats, let mark = chatsMark?.image else { return nil }
        let bounds = button.bounds
        let title = button.cell?.titleRect(forBounds: bounds) ?? bounds
        let end = min(bounds.maxX, title.midX + button.attributedTitle.size().width / 2)
        let start = max(bounds.minX, end - mark.size.width + ChatsMark.gap)
        return NSRect(x: start, y: bounds.minY, width: bounds.maxX - start, height: bounds.height)
    }

    func remove() {
        // Forgotten with the item, or the item put back would find the same
        // conversation already named and never show its text again.
        newChat = nil
        nextChat = nil
        tickerSubject = nil
        tickerText = nil
        tickerWords = nil
        tickerRefused = nil
        tickerStarted = nil
        tickerPicture = nil
        popover.performClose(nil)
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    /// The five-hour figure for whichever account is being spent, or its week
    /// if it has no five-hour limit, with the rest behind the tooltip. With the
    /// Claude in front shown, the figure is that of the account answering the
    /// conversation on its screen, which is its own until it draws on another.
    private func updateTitle() {
        guard let button = item?.button else { return }
        let updates = Shared.claudeUpdates
        // Claude's own update outranks Graft's: it is the one that closes
        // work, and the one with a confirmation waiting behind it.
        let heldVersion = UpdatePolicy.showsInStatusItem(holding: Shared.updater.isHolding,
                                                         available: Shared.updater.availableVersion)
            ? Shared.updater.availableVersion : nil
        let alert = updates.isUpdating ? "arrow.triangle.2.circlepath"
            : updates.availableVersion != nil ? "exclamationmark.circle.fill"
            : heldVersion != nil ? "arrow.down.circle.fill" : nil
        let updateTip = updates.isUpdating ? L10n.text("Claude Desktop is updating")
            : updates.availableVersion.map { L10n.format("Claude Desktop %@ is available", $0) }
            ?? heldVersion.map { L10n.format("Claude Graft %@ is available", $0) }
        let wanted = settings.showFrontIcon || settings.showFrontName
        let named = usage.statusEntry(front: wanted ? Shared.frontmost.profile : nil)
            .flatMap { $0.named ? $0.entry : nil }
        let pool = Shared.usagePool
        // The conversation the bar names, so the lit account, the figure and
        // the words beside them are always about the same one: the one on
        // screen, or the next while an account waits for it.
        let members = named.map { pool.members(of: $0.key) } ?? []
        let waiting = named.flatMap { pool.nextConversation(in: $0.key)?.chosen }
        let answering = waiting ?? named.flatMap { entry in
            UsagePoolController.answering(
                pool.current(front: Shared.frontmost.profile).flatMap { $0.claude == entry.key ? $0 : nil },
                among: members, account: pool.accountUuid(of:))
        }
        var icon = named.flatMap { settings.showFrontIcon ? FrontIcon.image(for: preset(of: $0)) : nil }
        let drawing = icon == nil ? nil : poolInFront(members, answering: answering, waiting: waiting != nil)
        if let drawing { icon = drawing.strip }
        let tag = named.flatMap {
            settings.showFrontName ? FrontTag.image(name: $0.name, preset: preset(of: $0)) : nil
        }
        // A Claude nothing could be drawn for is not shown, and nor is its
        // figure, which would otherwise pass for the tightest window's.
        let front = icon != nil || tag != nil ? named : nil
        // The Claude in front already says whose item this is, so Graft's own
        // mark would only take room from a bar that has little to spare. An
        // update keeps its symbol: that is news the front Claude cannot carry.
        let symbol = alert ?? (front == nil ? StatusSymbol.idle : nil)
        button.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: "Claude Graft") }
        // Beside a Claude drawing on another account, its own figure read as
        // the one being spent while the other account's ran down unseen.
        let headline = FrontTitle.headline(front: front, answering: answering, entry: pool.entry(of:)) {
            usage.statusEntry(front: nil, besides: pool.accountsWeighed())?.entry
        }
        let figures = headline?.currentUsage
        parts = front != nil || figures != nil ? (icon, tag, figures?.headline) : nil
        // Pictures in a title read out as nothing, so the words go alongside:
        // whose figure it is, which on screen only the icon says, and the
        // update the symbol stands for, which only the symbol does.
        let spoken = headline.flatMap { entry in
            figures.map { FrontTitle.spoken(entry.name, $0) }
        } ?? front?.name
        let borrowed = front.flatMap { $0.id != headline?.id && figures != nil ? $0.name : nil }
        spokenTitle = [borrowed, spoken, drawing?.spoken, updateTip].compactMap { $0 }.joined(separator: ". ")
        applyTitle()
        guard let headline, let figures else {
            button.toolTip = updateTip ?? L10n.text("No usage reported yet")
            return
        }

        var lines = [FrontTitle.tooltipLine(headline.name, figures)]
        if headline.isRunning { lines[0] += L10n.text(" — open now") }
        // An account that is also a Claude here is one allowance, said once.
        let twin = headline.account.flatMap(pool.claude(sameAccountAs:))
        for entry in usage.entries where entry.id != headline.id && entry.key != twin {
            if let line = FrontTitle.tooltipLine(entry) { lines.append(line) }
        }
        for account in pool.accountsAlone where account.id != headline.id {
            if let entry = pool.entry(forAccount: account.id), let line = FrontTitle.tooltipLine(entry) {
                lines.append(line)
            }
        }
        if let updateTip { lines.append(updateTip) }
        button.toolTip = lines.joined(separator: "\n")
    }

    /// Built the same way with or without a Claude in front, so the figure is
    /// lowered in both and does not jump as one comes forward.
    private func applyTitle() {
        guard let button = item?.button else { return }
        let font = button.font ?? NSFont.menuBarFont(ofSize: 0)
        let picture = tickerText.map { text in
            tickerPicture.flatMap { $0.text == text && $0.font == font ? $0 : nil }
                ?? NewChatTicker.Picture(text, font: font, started: tickerStarted)
        }
        // Only a pass under way is carried on; text that stood still and has
        // grown too long starts its first pass from the beginning.
        tickerStarted = picture?.cycle == nil ? nil : picture?.started
        tickerPicture = picture
        if let picture, let strip = picture.strip {
            if strip.superview !== button { button.addSubview(strip) }
            picture.drawn = { [weak self, weak picture] in
                guard let picture, picture === self?.tickerPicture, let button = self?.item?.button else { return }
                picture.place(in: button)
            }
        }
        if chatsMark?.font != font { chatsMark = (font, ChatsMark.image(font: font)) }
        let chats = showsChats ? chatsMark?.image : nil
        if parts != nil || picture != nil || chats != nil {
            button.attributedTitle = FrontTitle.make(icon: parts?.icon, tag: parts?.tag,
                                                     figure: parts?.figure, font: font, ticker: picture?.image,
                                                     afterImage: button.image != nil, chats: chats)
        } else {
            button.title = ""
        }
        let chat = newChat.map { NewChatTicker.spoken(title: $0.title, account: answering($0)) }
        let next = nextChat.map { NewChatTicker.spokenNext(Shared.usagePool.name(of: $0.to)) }
        button.setAccessibilityTitle([spokenTitle, next, chat].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: ". "))
    }

    // MARK: - The conversation on screen

    /// As the dropdown says it, without the "Auto" the bar has no room for.
    /// Nothing for a conversation the relay has not carried and nobody has
    /// chosen an account for: no account answers it, and "Automatic" would
    /// say one was about to.
    private func answering(_ chat: UsagePoolController.Chat) -> String? {
        UsagePoolController.answeringKey(chat).map(Shared.usagePool.name(of:))
            ?? (chat.carried ? L10n.text("Automatic") : nil)
    }

    private func updateNewChat() {
        DispatchQueue.main.async { [weak self] in self?.showNewChat() }
    }

    private func showNewChat() {
        let pool = Shared.usagePool
        let chat = item == nil ? nil : pool.current(front: Shared.frontmost.profile)
        // Whoever has just chosen where the next conversation goes is about
        // to leave this one, and the bar says what they chose.
        let next = item == nil ? nil : pool.claudeKey(for: Shared.frontmost.profile).flatMap { pool.next(in: $0) }
        let words = next.map { NewChatTicker.next(pool.name(of: $0.to)) }
            ?? chat.map { NewChatTicker.text(title: $0.title, account: answering($0)) }
        let subject = next.map { "next." + $0.id } ?? chat?.id
        // Turned off, only the drawn text goes: the spoken title and the right
        // click still say which conversation the figure is about.
        let text = settings.showChatTitle && subject != tickerRefused ? words : nil
        guard chat?.id != newChat?.id || subject != tickerSubject || words != tickerWords || text != tickerText
        else { return }
        if subject != tickerSubject { tickerStarted = nil }
        if chat?.id != newChat?.id {
            // Which conversation the bar names, by the start of its id and never
            // its title, so a run can be checked against what was on screen.
            Diagnostics.note("menu.chat", ["session": chat.map { String($0.id.prefix(8)) } ?? "none",
                                           "chosen": chat?.assigned != nil,
                                           "carried": chat?.carried ?? true])
        }
        // Measured before the text goes in: an item already out of reach is
        // not one the text pushed there.
        let wasShowing = text != nil && text != tickerText && isShowing
        newChat = chat
        nextChat = next
        tickerSubject = subject
        tickerWords = words
        tickerText = text
        applyTitle()
        if wasShowing, let subject { keepReachable(subject) }
    }

    /// The text makes the item wider, and a bar with no room for the wider
    /// item does not refuse it: macOS puts it past the edge of the screen,
    /// where it still reports itself visible. On a full bar the item vanished
    /// for the two minutes the text ran and came back when it went, so the
    /// count, the dropdown and the right click went with it. A figure that can
    /// be reached matters more than the text, so the text gives way for that
    /// conversation, or that choice; its words stay in the item's spoken
    /// title, and the right click still offers the same choices.
    private func keepReachable(_ subject: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.tickerSubject == subject, self.tickerText != nil, !self.isShowing
            else { return }
            self.tickerRefused = subject
            self.tickerText = nil
            self.applyTitle()
            Diagnostics.note("menu.ticker withdrawn", ["reason": "no room in the menu bar"])
        }
    }

    /// The conversation on screen, with the same choices as its row in the
    /// dropdown, and where the next conversation in the Claude in front
    /// starts, both reached without opening the dropdown. Nil when there is
    /// neither, and the right click opens the dropdown as a left one does.
    private func rightClickMenu() -> NSMenu? {
        let pool = Shared.usagePool
        let profile = Shared.frontmost.profile
        // Read afresh: the bar keeps its copy while its words stay the same,
        // and choosing the account already answering changes no words.
        let chat = pool.current(front: profile)
        let next = pool.nextConversation(in: pool.claudeKey(for: profile))
        guard chat != nil || next != nil else { return nil }
        let menu = NSMenu()
        if let chat { addChoices(for: chat, to: menu) }
        if let next {
            if chat != nil { menu.addItem(.separator()) }
            addChoices(for: next, to: menu)
        }
        return menu
    }

    private func addChoices(for chat: UsagePoolController.Chat, to menu: NSMenu) {
        let pool = Shared.usagePool
        let heading = NSMenuItem(title: chat.title ?? L10n.text("New chat"), action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        menu.addItem(.separator())
        let automatic = NSMenuItem(title: pool.automaticTitle(chat), action: #selector(moveNewChat(_:)),
                                   keyEquivalent: "")
        automatic.target = self
        automatic.representedObject = [chat.id, ""]
        automatic.state = chat.assigned == nil ? .on : .off
        menu.addItem(automatic)
        menu.addItem(.separator())
        for choice in chat.choices {
            let entry = NSMenuItem(title: pool.name(of: choice), action: #selector(moveNewChat(_:)),
                                   keyEquivalent: "")
            entry.target = self
            entry.representedObject = [chat.id, choice]
            entry.state = chat.assigned == choice ? .on : .off
            entry.setAccessibilityIdentifier("new-chat.account.\(choice)")
            menu.addItem(entry)
        }
    }

    /// For the one conversation begun next; Automatic takes the choice back.
    private func addChoices(for next: UsagePoolController.NextConversation, to menu: NSMenu) {
        let pool = Shared.usagePool
        let heading = NSMenuItem(title: L10n.text("Start the next conversation in"), action: nil,
                                 keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        if let until = next.until {
            let note = NSMenuItem(title: L10n.format("Until %@", until.formatted(date: .omitted, time: .shortened)),
                                  action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
        }
        menu.addItem(.separator())
        let automatic = NSMenuItem(title: L10n.text("Automatic"), action: #selector(chooseNext(_:)),
                                   keyEquivalent: "")
        automatic.target = self
        automatic.representedObject = [next.claude, ""]
        automatic.state = next.chosen == nil ? .on : .off
        automatic.setAccessibilityIdentifier("next-chat.automatic")
        menu.addItem(automatic)
        menu.addItem(.separator())
        for choice in next.choices {
            let entry = NSMenuItem(title: pool.roomTitle(of: choice), action: #selector(chooseNext(_:)),
                                   keyEquivalent: "")
            entry.target = self
            entry.representedObject = [next.claude, choice]
            entry.state = next.chosen == choice ? .on : .off
            entry.setAccessibilityIdentifier("next-chat.account.\(choice)")
            menu.addItem(entry)
        }
    }

    /// Lent to the item for this one click, so macOS places it as it places
    /// any menu-bar menu. Popped up at a point in the button instead, it
    /// opened with its top above the screen and the conversation's title
    /// hidden behind a scroll arrow.
    private func showMenu(_ menu: NSMenu, from button: NSStatusBarButton) {
        item?.menu = menu
        button.performClick(nil)
        item?.menu = nil
    }

    @objc private func moveNewChat(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        Shared.usagePool.assign(pair[0], to: pair[1].isEmpty ? nil : pair[1])
    }

    @objc private func chooseNext(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        Shared.usagePool.startNext(in: pair[0], on: pair[1].isEmpty ? nil : pair[1])
    }

    /// The accounts a Claude in front draws on, as one picture, with the one
    /// answering the conversation on screen lit, or the one waiting for the
    /// next. Nil for a Claude that draws on nobody, which keeps its single icon.
    private func poolInFront(_ members: [String], answering: String?,
                             waiting: Bool = false) -> (strip: NSImage, spoken: String)? {
        let pool = Shared.usagePool
        guard members.count > 1 else { return nil }
        let lit = answering.flatMap(members.firstIndex(of:))
        guard let strip = PoolStrip.image(members.map(pool.preset(of:)), lit: lit) else { return nil }
        // A waiting account answers nothing yet; the text's words name it.
        let spoken = lit.flatMap { waiting ? nil : L10n.format("Answering now: %@", pool.name(of: members[$0])) }
            ?? L10n.format("Drawing on %@", members.map(pool.name(of:)).joined(separator: ", "))
        return (strip, spoken)
    }

    /// The main profile has no shortcut and so no icon of its own; it keeps
    /// Claude's, which is what the original preset is.
    private func preset(of entry: UsageMonitor.Entry) -> Shortcut.IconPreset {
        entry.shortcut.flatMap { store.shortcut($0) }?.iconPreset ?? .original
    }

    // MARK: - The popover

    @objc private func togglePopover() {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp,
           let menu = rightClickMenu(), let button = item?.button {
            popover.performClose(nil)
            conversations.close()
            showMenu(menu, from: button)
            return
        }
        guard let button = item?.button else { return }
        let chats = chatsRect(in: button)
        // Where the pointer is, not where the event says: a status item's
        // click did not arrive as a mouse-up in its own window, and every
        // click on the bubbles opened the dropdown.
        let pointer = button.window.map { button.convert($0.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil) }
        let onBubbles = chats.map { chats in pointer.map { $0.x >= chats.minX && $0.x <= chats.maxX + 2 } ?? false } ?? false
        if let chats {
            Diagnostics.note("menu.click", ["part": onBubbles ? "conversations" : "dropdown",
                                            "event": NSApp.currentEvent.map { Int($0.type.rawValue) } ?? -1,
                                            "x": Int(pointer?.x ?? -1), "from": Int(chats.minX)])
        }
        if let chats, onBubbles {
            popover.performClose(nil)
            conversations.toggle(from: button, at: chats)
            return
        }
        conversations.close()
        if popover.isShown { popover.performClose(nil); return }

        // Opening the dropdown is someone asking to see the figures, so it may
        // ask for the access those figures need — but not skip the backoff, or
        // every open would be another call to the endpoint.
        usage.mayPromptUnasked = true
        usage.refresh(store, prompting: .onceIfShut, freshness: .recent)
        // Cheap once the transcripts have been read once, and the dropdown is
        // where the line about what was recovered is shown.
        Shared.sessionRecords.sweep(store)
        // The popover hangs from the bar, so the screen's visible height is
        // all it has; the margin is the arrow and the popover's own inset.
        let screen = button.window?.screen ?? NSScreen.main
        let content = MenuBarContent(openMainWindow: { [weak self] in
            self?.popover.performClose(nil)
            self?.openMainWindow()
        }, maxHeight: screen.map { $0.visibleFrame.height - 40 } ?? .infinity)
        .environmentObject(store)
        .environmentObject(settings)
        .environmentObject(usage)

        popover.contentViewController = NSHostingController(rootView: content)
        popover.behavior = .transient
        popover.delegate = self
        let rest = chats.map { NSRect(x: 0, y: 0, width: $0.minX, height: button.bounds.height) }
        popover.show(relativeTo: rest ?? button.bounds, of: button, preferredEdge: .minY)
        Shared.usagePool.watch()
        guard let window = popover.contentViewController?.view.window else { return }
        window.makeKey()
        // The identifier is what a script asks for in every language.
        window.setAccessibilityIdentifier(ControlSurface.dropdown)
        // A popover has no title of its own, so VoiceOver announced a bare
        // "popover" and nothing could ask for this one by name. The window
        // server keeps its own copy of a window's name apart from the one
        // VoiceOver reads, and a client that compared the two refused to act
        // on a window where they disagreed, so both are set.
        let name = L10n.text("Claude Graft Menu")
        window.title = name
        window.setAccessibilityTitle(name)
        // AppKit hangs a popover under the status item and leaves it out of
        // the app's windows, which is the only list most assistive clients
        // search, so nothing inside the dropdown could be found or pressed.
        // Parented to the app it is listed there too while it is open, and
        // still reads as a popover. Replacing the list instead was measured
        // leaving the app with no windows at all once it was cleared again.
        window.setAccessibilityParent(NSApp)
    }

    /// Paired with the watch above here rather than in the view: a view's
    /// disappearance inside a popover is not reliably reported, and a watch
    /// that is never let go keeps the pool on its fast timer for good.
    func popoverDidClose(_ notification: Notification) {
        Shared.usagePool.unwatch()
    }
}

/// Graft's own mark, shown only when nothing else in the item says whose it is.
enum StatusSymbol {
    static let idle = "circle.lefthalf.filled"
}
