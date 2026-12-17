// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaStore
import SwiftUI

/// Search with the system keyboard and dictation (docs/09 §5): videos to
/// play, and people and hashtags whose videos open from here. The only text
/// entry the TV has besides sign-in.
struct TVSearchView: View {
    @Environment(TVModel.self) private var model

    @State private var query = ""
    @State private var results: SearchResults?
    @State private var searchedFor = ""
    @State private var failed = false
    @State private var isSearching = false

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 48) {
                if trimmed.isEmpty {
                    Text(
                        "Find videos, people and hashtags.",
                        comment: "tvOS search hint"
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                } else if failed {
                    TVRetryMessage(
                        text: String(
                            localized: "Search didn't work.", comment: "tvOS search failure")
                    ) {
                        await run(trimmed)
                    }
                    .frame(maxWidth: .infinity)
                } else if let results, searchedFor == trimmed {
                    resultsView(results)
                } else if isSearching {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(60)
        }
        .searchable(
            text: $query,
            prompt: Text("Videos, people and hashtags", comment: "tvOS search prompt")
        )
        .task(id: trimmed) {
            guard !trimmed.isEmpty else {
                results = nil
                failed = false
                return
            }
            // Typed on a remote, a query arrives a letter at a time: wait for
            // a pause before asking the server.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await run(trimmed)
        }
    }

    private func run(_ text: String) async {
        isSearching = true
        failed = false
        defer { isSearching = false }
        do {
            let found = try await model.search(text)
            guard text == trimmed else { return }
            results = found
            searchedFor = text
        } catch {
            guard text == trimmed, let failure = TVLoadFailure(error) else { return }
            failed = failure == .failed
            model.handle(error, notice: nil)
        }
    }

    @ViewBuilder
    private func resultsView(_ results: SearchResults) -> some View {
        if results.statuses.isEmpty && results.accounts.isEmpty && results.hashtags.isEmpty {
            ContentUnavailableView.search(text: searchedFor)
        }
        if !results.statuses.isEmpty {
            TVShelfRow(
                title: String(localized: "Videos", comment: "tvOS search section"),
                items: results.statuses.map { TVPlayback(status: $0) })
        }
        if !results.accounts.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                TVShelfTitle(title: String(localized: "People", comment: "tvOS search section"))
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 40) {
                        ForEach(results.accounts) { account in
                            NavigationLink(value: TVRoute.account(account)) {
                                TVPersonCard(account: account)
                            }
                            .buttonStyle(.card)
                        }
                    }
                    .padding(.vertical, 24)
                }
                .scrollClipDisabled()
            }
            .focusSection()
        }
        if !results.hashtags.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                TVShelfTitle(title: String(localized: "Hashtags", comment: "tvOS search section"))
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 32) {
                        ForEach(results.hashtags, id: \.name) { tag in
                            NavigationLink(value: TVRoute.hashtag(tag.name)) {
                                Text(verbatim: "#\(tag.name)")
                                    .font(.callout)
                                    .padding(.horizontal, 28)
                                    .padding(.vertical, 18)
                            }
                            .buttonStyle(.card)
                        }
                    }
                    .padding(.vertical, 24)
                }
                .scrollClipDisabled()
            }
            .focusSection()
        }
    }
}

struct TVPersonCard: View {
    let account: Account

    var body: some View {
        VStack(spacing: 12) {
            AsyncImage(url: account.avatar) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Rectangle().fill(.quaternary)
            }
            .frame(width: 200, height: 200)
            .clipped()
            Text(account.bestDisplayName)
                .font(.caption)
                .lineLimit(1)
                .frame(width: 200)
        }
        .padding(.bottom, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: account.bestDisplayName))
    }
}
