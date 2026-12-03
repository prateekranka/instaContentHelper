import SwiftUI

struct MiraHomeProgressCard: View {
    let state: MiraHomeInsightsState
    let scope: MiraDailyNoteScope?

    var body: some View {
        switch state {
        case .loading(let owner, _) where owner == scope:
            HStack(spacing: 10) {
                ProgressView()
                Text("Checking Instagram insights")
                    .font(.subheadline)
                    .foregroundStyle(MiraTheme.secondaryInk)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MiraTheme.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MiraTheme.edge.opacity(0.45), lineWidth: 1))
        case .ready(let owner, let data) where owner == scope:
            let populated = data.metrics.filter { $0.value != nil }
            if !populated.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("How you're doing")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MiraTheme.secondaryInk)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        if let source = data.sourceLabel {
                            Text(source)
                                .font(.caption)
                                .foregroundStyle(MiraTheme.secondaryInk)
                        }
                    }
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(populated) { metric in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(metric.label)
                                    .font(.caption)
                                    .foregroundStyle(MiraTheme.secondaryInk)
                                Text(metric.value ?? "")
                                    .font(.headline.monospacedDigit())
                                if let change = metric.change, !change.isEmpty {
                                    Text(change)
                                        .font(.caption2)
                                        .foregroundStyle(MiraTheme.secondaryInk)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MiraTheme.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MiraTheme.edge.opacity(0.45), lineWidth: 1))
                .accessibilityIdentifier("mira.home.insightsSummary")
            } else {
                emptySummaryStrip
            }
        default:
            emptySummaryStrip
        }
    }

    private var emptySummaryStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "chart.bar")
                .font(.footnote)
                .foregroundStyle(MiraTheme.secondaryInk)
                .accessibilityHidden(true)
            Text("Instagram stats will appear here once you have post history.")
                .font(.footnote)
                .foregroundStyle(MiraTheme.secondaryInk)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MiraTheme.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MiraTheme.edge.opacity(0.35), lineWidth: 1))
        .accessibilityIdentifier("mira.home.insightsEmpty")
    }
}

struct MiraHomeWhatWorkedCards: View {
    let state: MiraHomeInsightsState
    let scope: MiraDailyNoteScope?
    let canPick: Bool
    var brandPillars: [String] = []
    let onPost: (MiraInsightPost) -> Void
    var onPillar: ((String) -> Void)? = nil
    var onOpenBrand: (() -> Void)? = nil

    var body: some View {
        if case .ready(let owner, let data) = state, owner == scope, !data.posts.isEmpty {
            MiraSectionTitle(text: "What worked")
            ForEach(data.posts.indices, id: \.self) { index in
                let post = data.posts[index]
                MiraFeedCard {
                    if let postType = post.postType {
                        Text(postType.label)
                            .font(.caption)
                            .foregroundStyle(MiraTheme.secondaryInk)
                            .accessibilityIdentifier("mira.home.whatWorked.type.\(index)")
                    }
                    Text(post.caption).font(.headline)
                    ForEach(post.counts, id: \.label) { metric in
                        LabeledContent(metric.label, value: metric.value.formatted())
                    }
                    Button(post.actionTitle) { onPost(post) }
                        .buttonStyle(MiraPrimaryStyle())
                        .disabled(!canPick)
                        .accessibilityIdentifier("mira.home.whatWorked.action.\(index)")
                }
            }
        } else if !brandPillars.isEmpty, let onPillar {
            MiraFeedCard {
                Text("From your brand")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MiraTheme.secondaryInk)
                    .accessibilityAddTraits(.isHeader)
                Text("Tap a pillar to spin up a fresh Reel angle.")
                    .font(.subheadline)
                    .foregroundStyle(MiraTheme.secondaryInk)
                MiraChipFlow(spacing: 8) {
                    ForEach(Array(brandPillars.prefix(4).enumerated()), id: \.offset) { index, pillar in
                        Button {
                            onPillar(pillar)
                        } label: {
                            Text(pillar)
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).frame(minHeight: 40)
                                .foregroundStyle(MiraTheme.ink)
                                .background(MiraTheme.field, in: Capsule())
                                .overlay(Capsule().strokeBorder(MiraTheme.edge.opacity(0.8), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(!canPick)
                        .accessibilityIdentifier("mira.home.brandPillar.\(index)")
                    }
                }
            }
            .accessibilityIdentifier("mira.home.brandHooks")
        } else if let onOpenBrand {
            MiraFeedCard {
                Text("Make Mira sound like you")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("Add your pillars and tone in My Brand so your home ideas match your style.")
                    .font(.subheadline)
                    .foregroundStyle(MiraTheme.secondaryInk)
                Button("Open My Brand", action: onOpenBrand)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityIdentifier("mira.home.openBrand")
            }
        }
    }
}

struct MiraDailyNoteText: View {
    let text: String

    var body: some View {
        Text(text)
            .accessibilityIdentifier("mira.home.dailyNote.text")
    }
}

struct MiraDailyNoteCard: View {
    let state: MiraDailyNoteState
    let scope: MiraDailyNoteScope?
    let work: MiraDailyNoteWork
    let allowsInstagram: Bool
    let canPick: Bool
    let onAction: (MiraDailyNote.Action) -> Void

    var body: some View {
        switch state {
        case .loading(let owner, _) where owner == scope:
            MiraFeedCard { ProgressView("Mira is checking what matters today") }
        case .ready(let owner, let note, let usesInstagram) where owner == scope && (!usesInstagram || allowsInstagram):
            MiraFeedCard {
                MiraSectionTitle(text: "Mira noticed")
                MiraDailyNoteText(text: note.noticed)
                if note.canAct(in: work) {
                    Button(note.buttonText) { onAction(note.action) }
                        .buttonStyle(MiraPrimaryStyle())
                        .disabled(note.action.type == .makeIdea && !canPick)
                        .accessibilityIdentifier("mira.home.dailyNote.action")
                }
            }
        case .unavailable(let owner) where owner == scope:
            Text("Mira couldn’t check what matters today.").foregroundStyle(MiraTheme.secondaryInk)
                .accessibilityIdentifier("mira.home.dailyNote.unavailable")
        default:
            EmptyView()
        }
    }
}

extension InstagramInsightsReport {
    var homeInsightData: MiraHomeInsightData {
        let pair = Array((snapshots ?? []).suffix(2))
        let newest = pair.last
        let baseline = pair.count == 2 ? pair.first : nil
        let metrics = [
            ("followers", "Followers", newest?.followers, baseline?.followers),
            ("reach", "Reach", newest?.reach7d, baseline?.reach7d),
            ("saves", "Saves", newest?.saves7d, baseline?.saves7d),
        ].map { id, label, latest, earlier -> MiraHomeInsightMetric in
            let metric = headline.first { $0.id == id }
            let current = Self.count(latest) ?? Self.count(metric.flatMap { Self.parseDisplayCount($0.value) })
            let change: String?
            if let current, let earlier = Self.count(earlier) {
                let difference = current - earlier
                change = difference == 0 ? "No change this week" :
                    "\(difference > 0 ? "+" : "−")\(abs(difference).formatted()) this week"
            } else {
                change = metric?.delta
            }
            return .init(label: label, value: current?.formatted(), change: change)
        }
        let posts = Array((newest?.topPosts ?? []).filter { !$0.pattern.isEmpty && !$0.counts.isEmpty }.prefix(5))
        let fallback = MiraInsightSnapshot(followers: rawCount("followers"), reach7d: rawCount("reach"), saves7d: rawCount("saves"))
        let inputSnapshots = (pair.isEmpty ? [fallback] : pair).map { snapshot in
            let safePosts = snapshot.topPosts?.prefix(5).compactMap { post -> MiraInsightPost? in
                guard !post.pattern.isEmpty else { return nil }
                return .init(caption: String(decoding: post.caption.utf16.prefix(2200), as: UTF16.self),
                             views: Self.count(post.views), reach: Self.count(post.reach), likes: Self.count(post.likes),
                             comments: Self.count(post.comments), saves: Self.count(post.saves), shares: Self.count(post.shares))
            }
            return MiraInsightSnapshot(followers: Self.count(snapshot.followers), reach7d: Self.count(snapshot.reach7d),
                                       saves7d: Self.count(snapshot.saves7d), topPosts: safePosts)
        }.filter(\.hasResults)
        let sourceLabel = source == .api ? nil : (source == .sample ? "Sample data" : "Manually entered")
        return .init(metrics: metrics, snapshots: source == .api ? inputSnapshots : [], posts: posts, sourceLabel: sourceLabel)
    }

    private func rawCount(_ id: String) -> Int? {
        headline.first { $0.id == id }.flatMap { Self.parseDisplayCount($0.value) }
    }

    private static func parseDisplayCount(_ raw: String) -> Int? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .uppercased()
        if let direct = Int(cleaned) { return direct }
        if cleaned.hasSuffix("K"), let value = Double(cleaned.dropLast()) {
            return Int((value * 1_000).rounded())
        }
        if cleaned.hasSuffix("M"), let value = Double(cleaned.dropLast()) {
            return Int((value * 1_000_000).rounded())
        }
        return nil
    }

    private static func count(_ value: Int?) -> Int? {
        guard let value, (0...9_007_199_254_740_991).contains(value) else { return nil }
        return value
    }
}
