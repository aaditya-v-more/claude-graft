import Charts
import SwiftUI

/// Claude Code's tokens on this Mac, read from its transcripts and put under
/// the account that answered each conversation.
final class TokenUsageCenter: ObservableObject {
    enum Period: String, CaseIterable, Identifiable {
        case today, week, month, all
        var id: Self { self }

        var title: String {
            switch self {
            case .today: return "Today"
            case .week: return "7 Days"
            case .month: return "30 Days"
            case .all: return "All Time"
            }
        }

        func start(now: Date = Date(), calendar: Calendar = .current) -> Date? {
            let today = calendar.startOfDay(for: now)
            switch self {
            case .today: return today
            case .week: return calendar.date(byAdding: .day, value: -6, to: today)
            case .month: return calendar.date(byAdding: .day, value: -29, to: today)
            case .all: return nil
            }
        }
    }

    @Published var period: Period = .week {
        didSet { if period != oldValue { summarize() } }
    }
    @Published private(set) var report = TokenReport()
    @Published private(set) var reading = false
    @Published private(set) var readAt: Date?

    private let ledger: TokenLedger?
    private let queue = DispatchQueue(label: "graft.token-usage", qos: .utility)
    // On `queue` alone.
    private var answers: [TokenAnswer] = []
    private var attribution = TokenAttribution()

    static var cacheFile: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: "graft.claude-graft/token-usage.json")
    }

    init() {
        ledger = TokenLedger(projects: Graft.claudeProjects, cacheFile: Self.cacheFile)
    }

    /// The layout suite's, which reads no transcripts.
    init(sample: TokenReport) {
        ledger = nil
        report = sample
        readAt = Date()
    }

    /// When the page is shown or refreshed, never on a timer: the first
    /// reading goes through every transcript there is.
    func refresh(pool: UsagePoolController) {
        guard let ledger, !reading else { return }
        reading = true
        var heard = pool.sharing.holders?.mapValues(\.to) ?? [:]
        for session in pool.status?.sessions ?? [] {
            if let served = session.servedBy { heard[session.id] = served }
        }
        var accounts: [String: String] = [:]
        for key in pool.claudes + pool.accounts.map(\.id) {
            if let uuid = pool.accountUuid(of: key) { accounts[key] = uuid }
        }
        let period = self.period
        queue.async { [weak self] in
            guard let self else { return }
            ledger.refresh(holders: heard)
            self.answers = ledger.answers()
            let allowances = Set(accounts.values)
            let login = Graft.commandLineLogin().map {
                TokenAttribution.name(account: $0.account, organization: $0.organization, among: allowances)
            }
            self.attribution = TokenAttribution(holders: ledger.holders.mapValues { accounts[$0] ?? $0 },
                                                records: TokenAttribution.readRecords(among: allowances),
                                                login: login)
            let report = TokenReport.make(self.answers, since: period.start(), attribution: self.attribution)
            DispatchQueue.main.async {
                self.reading = false
                self.readAt = Date()
                if self.period == period { self.report = report } else { self.summarize() }
            }
        }
    }

    private func summarize() {
        guard ledger != nil else { return }
        let period = self.period
        queue.async { [weak self] in
            guard let self else { return }
            let report = TokenReport.make(self.answers, since: period.start(), attribution: self.attribution)
            DispatchQueue.main.async {
                if self.period == period { self.report = report }
            }
        }
    }
}

struct TokenUsageView: View {
    @ObservedObject var center: TokenUsageCenter
    @ObservedObject private var pool = Shared.usagePool
    @State private var breakdown = Breakdown.accounts

    enum Breakdown: String, CaseIterable, Identifiable {
        case accounts, models, days
        var id: Self { self }
        var title: String {
            switch self {
            case .accounts: return "By account"
            case .models: return "By model"
            case .days: return "By day"
            }
        }
    }

    static var explanation: String {
        L10n.format("""
            Counted from the transcripts Claude Code keeps on this Mac: the Code \
            tab of every Claude, and Claude Code in a terminal. The Chat tab \
            writes none, so it is not counted.

            Each conversation goes under the account that answered it: where \
            Claudes share usage, the one that answered it last; otherwise the \
            account of the Claude whose sidebar lists it; and outside Claude, the \
            account Claude Code is signed in to.

            API equivalent is what the same tokens would cost at Anthropic's API \
            prices of %@, not what a plan charges. Other providers' models are \
            counted but not priced.
            """, TokenPricing.asOf.formatted(.dateTime.month(.wide).year()))
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            Divider()
            if center.readAt == nil {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Reading Claude Code's transcripts…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .identified("analytics.reading")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationSubtitle(L10n.text("Claude Code tokens on this Mac"))
        .onAppear { center.refresh(pool: pool) }
    }

    // MARK: - The bar

    private var bar: some View {
        HStack(spacing: 8) {
            Image(systemName: "chart.bar")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Analytics").font(.headline)
            InfoButton(Self.explanation, about: "Analytics", id: "analytics-info")
            Spacer(minLength: 4)
            Picker(L10n.text("Period"), selection: $center.period) {
                ForEach(TokenUsageCenter.Period.allCases) { Text(L10n.text($0.title)).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .identified("analytics.period")
            Button { center.refresh(pool: pool) } label: {
                if center.reading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderless)
            .disabled(center.reading)
            .help("Read what Claude Code has written since")
            .accessibilityLabel(L10n.text("Refresh Analytics"))
            .identified("analytics.refresh")
        }
    }

    // MARK: - The figures

    private var content: some View {
        let total = center.report.total
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Tile(title: "Input", value: Self.tokens(total.counts.input), id: "analytics.input")
                Tile(title: "Output", value: Self.tokens(total.counts.output), id: "analytics.output")
                Tile(title: "Cache writes", value: Self.tokens(total.counts.cacheWrite), id: "analytics.cache-writes")
                Tile(title: "Cache reads", value: Self.tokens(total.counts.cacheRead), id: "analytics.cache-reads")
                Tile(title: "API equivalent", value: Self.dollars(total.cost), id: "analytics.cost", strong: true)
            }
            OneLineNote(text: summary(total), id: "analytics.summary")
            Picker(L10n.text("Show"), selection: $breakdown) {
                ForEach(Breakdown.allCases) { Text(L10n.text($0.title)).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .identified("analytics.breakdown")
            if total.answers == 0 {
                Text("No Claude Code use in this period.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .identified("analytics.empty")
            } else {
                switch breakdown {
                case .accounts: accountRows
                case .models: modelRows
                case .days: dayChart
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func summary(_ total: TokenTotals) -> String {
        var parts = [L10n.format("Sessions: %lld", center.report.sessions)]
        if let share = total.cacheShare {
            parts.append(L10n.format("From the cache: %@", share.formatted(.percent.precision(.fractionLength(0)))))
        }
        if total.unpriced > 0 {
            parts.append(L10n.format("Not priced: %@", Self.tokens(total.unpriced)))
        }
        return parts.joined(separator: " · ")
    }

    private var accountRows: some View {
        List {
            ForEach(Array(center.report.accounts.enumerated()), id: \.offset) { place, row in
                Row(name: name(of: row.account), detail: detail(of: row.account),
                    colour: colour(of: row.account), totals: row.totals)
                    .identified("analytics.account.\(place)")
            }
        }
        .listStyle(.inset)
    }

    private var modelRows: some View {
        List {
            ForEach(Array(center.report.models.enumerated()), id: \.offset) { place, row in
                Row(name: row.model, detail: nil, colour: nil, totals: row.totals)
                    .identified("analytics.model.\(place)")
            }
        }
        .listStyle(.inset)
    }

    private var dayChart: some View {
        Chart(Array(center.report.days.enumerated()), id: \.offset) { _, day in
            BarMark(x: .value(L10n.text("Day"), day.day, unit: .day),
                    y: .value(L10n.text("API equivalent"), day.totals.cost))
                .foregroundStyle(by: .value(L10n.text("Account"), name(of: day.account)))
        }
        .chartForegroundStyleScale(domain: legend.map { $0.name }, range: legend.map { $0.colour })
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel { if let cost = value.as(Double.self) { Text(Self.dollars(cost)) } }
            }
        }
        .chartLegend(position: .bottom, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel(L10n.text("API equivalent by day"))
        .identified("analytics.days")
    }

    /// One entry a name: two keys that turned out to be one account would
    /// otherwise give the scale the same name twice.
    private var legend: [(name: String, colour: Color)] {
        var named: Set<String> = []
        return center.report.accounts.compactMap { row -> (name: String, colour: Color)? in
            let label = self.name(of: row.account)
            return named.insert(label).inserted ? (label, colour(of: row.account) ?? .secondary) : nil
        }
    }

    // MARK: - Naming accounts

    /// Claudes on one account are one allowance, so they share a row.
    private func claudes(on account: String) -> [String] {
        pool.claudes.filter { $0 == account || pool.accountUuid(of: $0) == account }
    }

    private func signedIn(as account: String) -> PoolAccount? {
        pool.accounts.first { $0.id == account || pool.accountUuid(of: $0.id) == account }
    }

    func name(of account: TokenAccount) -> String {
        switch account {
        case .otherProvider: return L10n.text("Other providers")
        case .unknown: return L10n.text("Not matched to an account")
        case .account(let id):
            let names = claudes(on: id).map(pool.name(of:))
            if !names.isEmpty { return names.joined(separator: ", ") }
            if let account = signedIn(as: id) { return pool.name(of: account.id) }
            return L10n.format("Account %@", String(id.prefix(8)))
        }
    }

    private func detail(of account: TokenAccount) -> String? {
        guard case .account(let id) = account else { return nil }
        let key = claudes(on: id).first ?? signedIn(as: id)?.id
        // An account signed in here is already named by its address.
        return key.flatMap(pool.address(of:)).flatMap { $0 == name(of: account) ? nil : $0 }
    }

    private func colour(of account: TokenAccount) -> Color? {
        guard case .account(let id) = account else { return nil }
        guard let key = claudes(on: id).first ?? signedIn(as: id)?.id else { return nil }
        return Color(nsColor: pool.preset(of: key).accentColor)
    }

    // MARK: - Numbers

    static func tokens(_ count: Int) -> String {
        count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }

    static func dollars(_ amount: Double) -> String {
        amount.formatted(.currency(code: "USD").precision(.fractionLength(amount > 0 && amount < 1 ? 2...3 : 2...2)))
    }
}

private struct Tile: View {
    let title: String
    let value: String
    let id: String
    var strong = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(L10n.text(title))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(value)
                .font(.title3.weight(strong ? .semibold : .regular))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        .spoken(L10n.text(title), value: value)
        .identified(id)
    }
}

private struct Row: View {
    let name: String
    let detail: String?
    let colour: Color?
    let totals: TokenTotals

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(colour ?? Color.secondary.opacity(0.4))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            Text(breakdown)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
            Text(TokenUsageView.dollars(totals.cost))
                .monospacedDigit()
                .frame(minWidth: 70, alignment: .trailing)
        }
        .padding(.vertical, 2)
        .spoken(name, value: L10n.format("%@ tokens, %@ at API prices",
                                         TokenUsageView.tokens(totals.counts.total),
                                         TokenUsageView.dollars(totals.cost)))
    }

    private var breakdown: String {
        L10n.format("%@ in · %@ out · %@ cache", TokenUsageView.tokens(totals.counts.input),
                    TokenUsageView.tokens(totals.counts.output),
                    TokenUsageView.tokens(totals.counts.cacheWrite + totals.counts.cacheRead))
    }
}
