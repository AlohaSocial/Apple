// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

/// Where a post got to, server by server. Author only; the server refuses
/// anybody else, and the menu item only appears on your own posts.
public struct DeliverySheet: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    private let status: Status
    private let session: AccountSession

    @State private var report: DeliveryReport?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var loadID = UUID()

    public init(status: Status, session: AccountSession) {
        self.status = status
        self.session = session
    }

    public var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    errorRow(errorMessage)
                }

                if let report {
                    Section {
                        summary(report)
                    }
                    Section {
                        ForEach(report.instances) { instance in
                            row(instance)
                        }
                        if report.instances.isEmpty && errorMessage == nil {
                            Text(
                                "No servers to deliver to yet.", bundle: .module,
                                comment: "Delivery empty state"
                            )
                            .font(.footnote)
                            .foregroundStyle(palette.tertiaryLabel)
                        }
                    } header: {
                        Text("Servers", bundle: .module, comment: "Delivery section")
                    } footer: {
                        Text(
                            "Rows are kept for \(Duration.seconds(report.retention), format: .units(allowed: [.days, .hours], width: .wide)).",
                            bundle: .module, comment: "Delivery retention footer")
                    }
                } else if isLoading {
                    // The shape of the report arriving, not a spinner over
                    // nothing: three server rows.
                    SkeletonListRow(text: 3)
                }
            }
            .alohaGround(palette)
            .navigationTitle(Text("Delivery", bundle: .module, comment: "Screen title"))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Done", bundle: .module, comment: "Sheet action")
                    }
                }
            }
            .task { await load() }
            .alohaRefreshable { await load() }
        }
    }

    private func errorRow(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            Label(message, systemImage: AlohaSymbol.warning)
                .font(.footnote)
                .foregroundStyle(palette.destructive)
            Button {
                Task { await load() }
            } label: {
                Text("Retry", bundle: .module, comment: "Delivery retry action")
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.bordered)
            .disabled(isLoading)
        }
        .padding(.vertical, AlohaMetrics.space2)
    }

    // MARK: - Pieces

    private func summary(_ report: DeliveryReport) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            Text(
                "Delivered to ^[\(report.delivered) server](inflect: true) of \(report.total).",
                bundle: .module, comment: "Delivery summary line"
            )
            .font(.subheadline.weight(.semibold))

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)],
                alignment: .leading, spacing: AlohaMetrics.space2
            ) {
                if report.sending > 0 {
                    count(report.sending, state: .sending)
                }
                if report.waiting > 0 {
                    count(report.waiting, state: .waiting)
                }
                if report.failing > 0 {
                    count(report.failing, state: .failing)
                }
                if report.abandoned > 0 {
                    count(report.abandoned, state: .abandoned)
                }
            }
            .font(AlohaType.meta)
            .foregroundStyle(palette.secondaryLabel)
        }
        .padding(.vertical, AlohaMetrics.space1)
    }

    private func count(_ value: Int, state: DeliveryInstance.State) -> some View {
        HStack(spacing: 4) {
            dot(state)
            Text(value, format: .number)
            label(state)
        }
    }

    private func row(_ instance: DeliveryInstance) -> some View {
        HStack(spacing: AlohaMetrics.space3) {
            dot(instance.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(instance.host)
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: AlohaMetrics.space1) {
                    label(instance.state)
                    if instance.tries > 1 {
                        Text(verbatim: "·")
                        Text(
                            "^[\(instance.tries) try](inflect: true)", bundle: .module,
                            comment: "Delivery tries")
                    }
                    if let last = instance.last {
                        Text(verbatim: "·")
                        Text(last, format: .relative(presentation: .named))
                    }
                }
                .font(AlohaType.meta)
                .foregroundStyle(palette.secondaryLabel)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Colour and a word, never colour alone (docs/12 §3).
    private func label(_ state: DeliveryInstance.State) -> Text {
        switch state {
        case .delivered: Text("Delivered", bundle: .module, comment: "Delivery state")
        case .sending: Text("Sending", bundle: .module, comment: "Delivery state")
        case .waiting: Text("Waiting", bundle: .module, comment: "Delivery state")
        case .failing: Text("Failing", bundle: .module, comment: "Delivery state")
        case .abandoned: Text("Given up", bundle: .module, comment: "Delivery state")
        }
    }

    private func dot(_ state: DeliveryInstance.State) -> some View {
        Circle()
            .fill(colour(state))
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }

    private func colour(_ state: DeliveryInstance.State) -> Color {
        switch state {
        case .delivered: palette.boost
        case .sending: palette.favourite
        case .waiting: palette.secondaryLabel
        case .failing: palette.favourite.opacity(0.7)
        case .abandoned: palette.destructive
        }
    }

    private func load() async {
        let request = UUID()
        loadID = request
        isLoading = true
        errorMessage = nil
        defer { if loadID == request { isLoading = false } }
        do {
            let response = try await session.client.decode(
                DeliveryReport.self, from: Endpoint.statusExtras.delivery(status.id))
            guard !Task.isCancelled, loadID == request else { return }
            report = response
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, loadID == request else { return }
            await session.handle(error)
            guard !Task.isCancelled, loadID == request else { return }
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "Couldn't load delivery.", bundle: .module, comment: "Delivery error"
                )
        }
    }
}
