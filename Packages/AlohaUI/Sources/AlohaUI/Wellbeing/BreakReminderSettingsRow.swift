// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import SwiftUI

/// "Break reminder" in Settings: how long without a break before the app
/// suggests one, or Off. Each person's own choice, for the account in front
/// (`AccountSession.setBreakReminderMinutes`): on Aloha Social it is kept on
/// the server and follows the person to every device; anywhere else it stays
/// on this one.
///
/// The picker moves at once and the running reminder takes the new limit at
/// once; if the server refuses, the choice goes back and a short line says
/// so.
struct BreakReminderSettingsRow: View {
    @Environment(\.alohaPalette) private var palette

    let session: AccountSession

    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        let current = session.settings.breakReminderMinutes
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            // The explanation goes under the picker rather than into its
            // label, where it would leave no room for the value.
            Picker(
                selection: Binding(
                    get: { current },
                    set: { minutes in Task { await save(minutes) } })
            ) {
                ForEach(BreakReminderMinutes.choices(including: current), id: \.self) {
                    minutes in
                    Self.title(for: minutes).tag(minutes)
                }
            } label: {
                Label {
                    Text("Break reminder", bundle: .module, comment: "Settings item")
                } icon: {
                    Image(systemName: "leaf")
                }
            }
            .disabled(isSaving)
            Text(
                "Suggest a break after this long without one. You can always dismiss it and keep scrolling.",
                bundle: .module,
                comment: "Break reminder setting explanation"
            )
            .font(.footnote)
            .foregroundStyle(palette.secondaryLabel)
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryLabel)
            }
        }
    }

    /// The name of one choice: Off, minutes, or the hours the list offers.
    static func title(for minutes: Int) -> Text {
        switch minutes {
        case ...0:
            Text("Off", bundle: .module, comment: "Break reminder choice: no reminder")
        case 60:
            Text("1 hour", bundle: .module, comment: "Break reminder choice")
        case 90:
            Text("1.5 hours", bundle: .module, comment: "Break reminder choice")
        case 120:
            Text("2 hours", bundle: .module, comment: "Break reminder choice")
        default:
            Text(
                "\(minutes) minutes", bundle: .module,
                comment: "Break reminder choice, in minutes")
        }
    }

    private func save(_ minutes: Int) async {
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        if await !session.setBreakReminderMinutes(minutes) {
            errorMessage = String(
                localized: "Couldn't save the break reminder.", bundle: .module,
                comment: "Break reminder setting: the server refused the change")
        }
    }
}
