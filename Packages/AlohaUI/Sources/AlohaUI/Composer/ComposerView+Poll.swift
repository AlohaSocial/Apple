// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import SwiftUI

/// The poll editor, shown in its own sheet.
extension ComposerView {
    var pollEditor: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
            Text(
                "Add at least two choices. People can vote after you publish the post.",
                bundle: .module, comment: "Poll editor guidance"
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            ForEach(model.pollOptions.indices, id: \.self) { index in
                HStack {
                    TextField(
                        text: Binding(
                            get: {
                                model.pollOptions.indices.contains(index)
                                    ? model.pollOptions[index] : ""
                            },
                            set: { value in
                                guard model.pollOptions.indices.contains(index) else { return }
                                model.pollOptions[index] = value
                            }),
                        prompt: Text(
                            "Choice \(index + 1)", bundle: .module,
                            comment: "Poll option placeholder")
                    ) {
                        Text("Choice", bundle: .module, comment: "Poll option label")
                    }
                    .textFieldStyle(.roundedBorder)
                    .frame(minHeight: 44)
                    optionCounter(index)
                    Button(role: .destructive) {
                        guard model.pollOptions.count > 2,
                            model.pollOptions.indices.contains(index)
                        else { return }
                        model.pollOptions.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.pollOptions.count <= 2)
                    .accessibilityLabel(
                        Text("Remove choice", bundle: .module, comment: "Poll editor action"))
                }
            }

            HStack {
                Button {
                    model.addPollOption()
                } label: {
                    Text("Add choice", bundle: .module, comment: "Poll action")
                }
                .disabled(model.pollOptions.count >= model.limits.maxPollOptions)
                .buttonStyle(.bordered)

                Spacer()

                // The server's own ceiling, said before the button greys out.
                Text(
                    "Up to \(model.limits.maxPollOptions) choices",
                    bundle: .module, comment: "Poll editor: the server's maximum number of choices"
                )
                .foregroundStyle(.secondary)
            }
            .font(.footnote)

            if let problem = model.pollProblem {
                Label {
                    Text(problem.message)
                } icon: {
                    Image(systemName: AlohaSymbol.warning)
                }
                .font(.footnote)
                .foregroundStyle(palette.destructive)
            }

            Picker(selection: pollDuration) {
                if model.keepsPollEnd {
                    Text(
                        "As before", bundle: .module,
                        comment: "Poll duration option when editing a post: the end stays as it is"
                    )
                    .tag(Int?.none)
                }
                ForEach(model.pollDurations, id: \.self) { seconds in
                    Text(PollRules.label(for: seconds)).tag(Int?.some(seconds))
                }
            } label: {
                Text("Ends after", bundle: .module, comment: "Poll duration picker")
            }
            Toggle(isOn: $model.pollMultiple) {
                Text("Multiple choice", bundle: .module, comment: "Poll option")
            }
            .toggleStyle(.switch)
            Toggle(isOn: $model.pollHideTotals) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hide results until it ends", bundle: .module, comment: "Poll option")
                    Text(
                        "Voters see the counts only once the poll has closed.",
                        bundle: .module, comment: "Poll option detail"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            pollEditNotes
        }
        .padding(AlohaMetrics.space3)
        // A draft from another server, or the default on one that caps polls
        // at an hour, is moved onto a duration this server offers, so the
        // picker never shows a blank choice.
        .onAppear {
            guard !model.keepsPollEnd else { return }
            model.pollExpiresIn = PollRules.closestDuration(
                to: model.pollExpiresIn, within: model.limits)
        }
    }

    /// The duration, or nil for the end a poll being edited already has.
    private var pollDuration: Binding<Int?> {
        Binding(
            get: { model.keepsPollEnd ? nil : model.pollExpiresIn },
            set: { seconds in
                guard let seconds else { return }
                model.pollExpiresIn = seconds
                model.keepsPollEnd = false
            })
    }

    /// What saving the edit does to a poll that people may have voted in,
    /// said before it happens.
    @ViewBuilder
    var pollEditNotes: some View {
        ForEach(model.pollEditConsequences, id: \.self) { consequence in
            Group {
                switch consequence {
                case .removesPoll:
                    Text(
                        "Saving removes the poll and its votes.", bundle: .module,
                        comment: "Composer note when editing a post took its poll off")
                case .resetsVotes:
                    Text(
                        "Changing the poll resets its votes.", bundle: .module,
                        comment: "Composer note when editing a post changed its poll's choices")
                case .reopens(let seconds):
                    Text(
                        "This poll has ended. Saving opens it again for \(PollRules.label(for: seconds)).",
                        bundle: .module,
                        comment:
                            "Composer note when editing a post whose poll is over. The argument is a duration, such as 5 minutes."
                    )
                }
            }
            .font(.caption)
            .foregroundStyle(palette.secondaryLabel)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AlohaMetrics.space2)
            .padding(.bottom, AlohaMetrics.space1)
        }
    }

    /// Characters left in one choice, shown as it nears the server's
    /// `max_characters_per_option` and in red past it.
    @ViewBuilder
    private func optionCounter(_ index: Int) -> some View {
        let option = model.pollOptions.indices.contains(index) ? model.pollOptions[index] : ""
        let remaining = PollRules.remaining(in: option, limits: model.limits)
        if remaining <= 10 {
            Text(remaining, format: .number)
                .font(.caption.monospacedDigit())
                .foregroundStyle(remaining < 0 ? palette.destructive : palette.secondaryLabel)
                .fixedSize()
                .accessibilityLabel(
                    Text(
                        "^[\(remaining) character](inflect: true) left",
                        bundle: .module, comment: "Poll option counter"))
        }
    }
}
