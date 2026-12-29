// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaIntelligence
import AlohaModels
import SwiftUI
import UniformTypeIdentifiers

#if canImport(UIKit)
    import UIKit
#endif

#if canImport(ImagePlayground) && !os(tvOS) && !os(watchOS)
    import ImagePlayground
#endif

/// The tool row under the editor: media, poll, visibility, the menu of
/// everything else, and the pickers that open from it.
extension ComposerView {
    var toolbar: some View {
        HStack(spacing: AlohaMetrics.space3) {
            // Five tools always in reach and the rest, labelled, behind
            // More. A longer strip that scrolled without showing it put its
            // last tools — More among them — off a phone's screen. The
            // scroll view stays for the largest text sizes, where even five
            // can overflow.
            ScrollView(.horizontal) {
                HStack(spacing: isWideToolbar ? 8 : 4) {
                    ForEach(inlineTools, id: \.self) { tool in
                        toolButton(tool)
                    }
                    moreMenu
                }
                .buttonStyle(ComposerToolStyle())
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)

            #if os(macOS)
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { isShowingPreview.toggle() }
                } label: {
                    Image(systemName: isShowingPreview ? "eye.fill" : "eye")
                }
                .buttonStyle(ComposerToolStyle())
                .accessibilityLabel(Text("Preview", bundle: .module, comment: "Composer action"))
                .help(Text("Preview", bundle: .module, comment: "Composer action"))
            #endif

            if let remaining = model.remainingCharacters {
                #if os(macOS)
                    CharacterRing(remaining: remaining, limit: model.limits.maxStatusCharacters)
                        .fixedSize()
                        .accessibilityLabel(Self.counterLabel(remaining))
                #else
                    Text(remaining, format: .number)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(
                            remaining < 0 ? palette.destructive : palette.secondaryLabel
                        )
                        .fixedSize()
                        .accessibilityLabel(Self.counterLabel(remaining))
                #endif
            }
        }
        .font(.title3)
        .padding(.leading, AlohaMetrics.space2)
        .padding(.trailing, AlohaMetrics.space4)
        .padding(.vertical, AlohaMetrics.space1)
        .alohaGlassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .frame(maxWidth: 820)
        .padding(.horizontal, AlohaMetrics.space2)
        .padding(.vertical, AlohaMetrics.space2)
        #if os(iOS)
            .onAppear { refreshPasteboard() }
            .onReceive(
                NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)
            ) { _ in refreshPasteboard() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshPasteboard() }
            }
        #endif
    }

    /// What the counter says to VoiceOver: "5 characters left", and past the
    /// limit "5 characters over" rather than "-5 characters left".
    static func counterLabel(_ remaining: Int) -> Text {
        if remaining < 0 {
            let over = -remaining
            return Text(
                "^[\(over) character](inflect: true) over", bundle: .module,
                comment: "Composer counter, past the server's limit")
        }
        return Text(
            "^[\(remaining) character](inflect: true) left", bundle: .module,
            comment: "Composer counter")
    }

    /// Whether there is room for every tool in the row: a Mac, Vision Pro,
    /// or an iPad at a regular width and a text size that leaves room.
    var isWideToolbar: Bool {
        #if os(macOS) || os(visionOS)
            true
        #elseif os(iOS)
            horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize
        #else
            false
        #endif
    }

    /// The tools in the row, the rest being in More.
    var inlineTools: [ComposerTool] {
        ComposerTool.inline(isWide: isWideToolbar, hasPasteableMedia: pasteboardHasMedia)
            .filter(isAvailable)
    }

    /// Whether `tool` exists here at all: the camera on an iPhone or iPad
    /// app, the Finder's files on a Mac app, paste where there is a system
    /// paste button. The share extension's sandbox has neither the camera
    /// nor the open panel.
    func isAvailable(_ tool: ComposerTool) -> Bool {
        switch tool {
        case .camera:
            #if os(iOS)
                CameraCapture.isAvailable && !isInAppExtension
            #else
                false
            #endif
        case .files:
            #if os(macOS)
                !isInAppExtension
            #else
                false
            #endif
        case .paste:
            #if os(iOS) || os(macOS) || os(visionOS)
                true
            #else
                false
            #endif
        case .media, .poll, .contentWarning, .visibility, .emoji:
            true
        }
    }

    /// Whether `tool` is in More rather than the row.
    func isInMore(_ tool: ComposerTool) -> Bool {
        isAvailable(tool) && !inlineTools.contains(tool)
    }

    #if os(iOS)
        /// Whether a picture or a video is waiting on the pasteboard. Asked
        /// by type only, which shows no "allow paste" prompt; the contents
        /// are read by the system paste button, when it is pressed.
        func refreshPasteboard() {
            let pasteboard = UIPasteboard.general
            pasteboardHasMedia =
                pasteboard.hasImages
                || pasteboard.contains(pasteboardTypes: [
                    UTType.movie.identifier, UTType.mpeg4Movie.identifier,
                    UTType.quickTimeMovie.identifier,
                ])
        }
    #endif

    @ViewBuilder
    func toolButton(_ tool: ComposerTool) -> some View {
        switch tool {
        case .media:
            Button {
                model.isShowingMediaPicker = true
            } label: {
                Image(systemName: AlohaSymbol.media)
            }
            .disabled(!model.canAddMedia)
            .accessibilityLabel(Text("Add media", bundle: .module, comment: "Composer action"))
            .help(Text("Add media", bundle: .module, comment: "Composer action"))

        case .camera:
            Button {
                isShowingCamera = true
            } label: {
                Image(systemName: "camera")
            }
            .disabled(!model.canAddMedia)
            .accessibilityLabel(
                Text("Take a photo or video", bundle: .module, comment: "Composer action")
            )
            .help(Text("Take a photo or video", bundle: .module, comment: "Composer action"))

        case .paste:
            #if os(iOS) || os(macOS) || os(visionOS)
                // The system's paste button reads the pasteboard only when
                // tapped, so a copied picture is attached without the "allow
                // paste" prompt, and it greys itself out when nothing
                // pasteable is there.
                PasteButton(payloadType: DroppedMedia.self) { items in
                    Task { await attach(items) }
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
                .disabled(!model.canAddMedia)
            #endif

        case .files:
            #if os(macOS)
                // Photos is not where a Mac keeps most of its pictures: a
                // file from the Finder, the way every Mac app attaches one.
                Button {
                    isImportingFiles = true
                } label: {
                    Image(systemName: "paperclip")
                }
                .disabled(!model.canAddMedia)
                .accessibilityLabel(
                    Text("Attach Files…", bundle: .module, comment: "Composer action")
                )
                .help(Text("Attach Files…", bundle: .module, comment: "Composer action"))
            #endif

        case .poll:
            Button {
                if !model.hasPoll { model.togglePoll() }
                isShowingPollEditor = true
            } label: {
                Image(systemName: AlohaSymbol.poll)
            }
            .disabled(!model.attachments.isEmpty || !model.canEditPoll)
            .accessibilityLabel(Text("Add a poll", bundle: .module, comment: "Composer action"))
            .help(Text("Add a poll", bundle: .module, comment: "Composer action"))

        case .contentWarning:
            Button {
                model.showsContentWarningField.toggle()
            } label: {
                Image(
                    systemName: model.showsContentWarningField
                        ? "exclamationmark.triangle.fill" : AlohaSymbol.warning)
            }
            .accessibilityLabel(
                Text("Add content warning", bundle: .module, comment: "Composer action")
            )
            .accessibilityAddTraits(model.showsContentWarningField ? .isSelected : [])
            .help(Text("Add content warning", bundle: .module, comment: "Composer action"))

        case .visibility:
            visibilityMenu

        case .emoji:
            Button {
                isShowingEmojiPicker = true
            } label: {
                Image(systemName: "face.smiling")
            }
            .accessibilityLabel(
                Text("Add a custom emoji", bundle: .module, comment: "Composer action")
            )
            .help(Text("Add a custom emoji", bundle: .module, comment: "Composer action"))
            .composerPicker(isPresented: $isShowingEmojiPicker) {
                EmojiPicker(session: model.session) { insertAtCursor(":\($0.shortcode):") }
            }
        }
    }

    private var visibilityMenu: some View {
        Menu {
            Picker(selection: $model.visibility) {
                Label {
                    Text("Public", bundle: .module, comment: "Visibility")
                } icon: {
                    Image(systemName: AlohaSymbol.globe)
                }.tag(Visibility.public)
                Label {
                    Text("Unlisted", bundle: .module, comment: "Visibility")
                } icon: {
                    Image(systemName: "eye.slash")
                }.tag(Visibility.unlisted)
                Label {
                    Text("Followers", bundle: .module, comment: "Visibility")
                } icon: {
                    Image(systemName: AlohaSymbol.lock)
                }.tag(Visibility.private)
                Label {
                    Text("Direct message", bundle: .module, comment: "Visibility")
                } icon: {
                    Image(systemName: AlohaSymbol.directVisibility)
                }.tag(Visibility.direct)
            } label: {
                Text("Visibility", bundle: .module, comment: "Composer picker")
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: model.visibilitySymbol)
        }
        .accessibilityLabel(Text("Who can see this", bundle: .module, comment: "Composer action"))
        .help(Text("Who can see this", bundle: .module, comment: "Composer action"))
    }

    /// Everything not in the row, each with its name.
    private var moreMenu: some View {
        Menu {
            if model.canBeCard {
                Button {
                    showsCardOptions.toggle()
                } label: {
                    Label {
                        Text("Post it as a card", bundle: .module, comment: "Composer action")
                    } icon: {
                        Image(systemName: "rectangle.on.rectangle")
                    }
                }
                .accessibilityLabel(
                    Text("Post it as a card", bundle: .module, comment: "Composer card section")
                )
                .accessibilityValue(
                    showsCardOptions
                        ? Text("Expanded", bundle: .module, comment: "Accessibility state")
                        : Text("Collapsed", bundle: .module, comment: "Accessibility state"))
            }
            // The camera, when the row has no room for it. (The content
            // warning is always in the row now.)
            if isInMore(.camera) {
                Button {
                    isShowingCamera = true
                } label: {
                    Label {
                        Text("Take a photo or video", bundle: .module, comment: "Composer action")
                    } icon: {
                        Image(systemName: "camera")
                    }
                }
                .disabled(!model.canAddMedia)
            }

            Button {
                model.addThreadSegment()
            } label: {
                Label {
                    Text("Add to thread", bundle: .module, comment: "Composer action")
                } icon: {
                    Image(systemName: "text.append")
                }
            }
            // A thread and a time do not go together: a scheduled post has
            // nothing for the next one to reply to until it is out.
            // Nor an edit and a thread: only the post itself is saved, and
            // what was written after it would be gone.
            .disabled(model.scheduledAt != nil || model.editingStatus != nil)
            .accessibilityLabel(Text("Add to thread", bundle: .module, comment: "Composer action"))
            .help(Text("Add to thread", bundle: .module, comment: "Composer action"))

            Button {
                isShowingSchedule = true
            } label: {
                Label {
                    Text("Schedule this post", bundle: .module, comment: "Composer action")
                } icon: {
                    Image(systemName: model.scheduledAt == nil ? "clock" : "clock.fill")
                }
            }
            .disabled(model.isThread && model.scheduledAt == nil)
            .accessibilityLabel(
                Text("Schedule this post", bundle: .module, comment: "Composer action")
            )
            .help(Text("Schedule this post", bundle: .module, comment: "Composer action"))

            if model.capabilities.mediaFromNextcloudFiles {
                Button {
                    isShowingNextcloudFiles = true
                } label: {
                    Label {
                        Text(
                            "Attach from your Nextcloud", bundle: .module,
                            comment: "Composer action")
                    } icon: {
                        Image(systemName: "folder")
                    }
                }
                .disabled(!model.canAddMedia)
                .accessibilityLabel(
                    Text("Attach from your Nextcloud", bundle: .module, comment: "Composer action"))
            }

            if model.isNextcloud {
                Button {
                    isShowingGIFPicker = true
                } label: {
                    Label {
                        Text(
                            "Add a photo from the library", bundle: .module,
                            comment: "Composer action")
                    } icon: {
                        Image(systemName: AlohaSymbol.media)
                    }
                }
                .disabled(!model.canAddMedia)
                .accessibilityLabel(
                    Text(
                        "Add a photo from the library", bundle: .module, comment: "Composer action")
                )

                Button {
                    isShowingPlacePicker = true
                } label: {
                    Label {
                        Text("Add a place", bundle: .module, comment: "Composer action")
                    } icon: {
                        Image(
                            systemName: model.place == nil
                                ? "mappin.and.ellipse" : "mappin.circle.fill")
                    }
                }
                .accessibilityLabel(
                    Text("Add a place", bundle: .module, comment: "Composer action")
                )
                .help(Text("Add a place", bundle: .module, comment: "Composer action"))
            }

            if isInMore(.emoji) {
                Button {
                    isShowingEmojiPickerFromMore = true
                } label: {
                    Label {
                        Text("Add a custom emoji", bundle: .module, comment: "Composer action")
                    } icon: {
                        Image(systemName: "face.smiling")
                    }
                }
            }

            #if os(iOS) || os(visionOS)
                // Asks for Apple Music access, which the share extension has
                // no usage description for.
                if !isInAppExtension {
                    Button {
                        Task { await insertNowPlaying() }
                    } label: {
                        Label {
                            Text(
                                "Share what's playing", bundle: .module, comment: "Composer action")
                        } icon: {
                            Image(systemName: "music.note")
                        }
                    }
                    .accessibilityLabel(
                        Text(
                            "Share the song playing in Apple Music", bundle: .module,
                            comment: "Composer action"))
                }
            #endif

            Menu {
                LanguagePicker(language: $model.language, fallback: model.defaultLanguage)
            } label: {
                if let code = model.language, !code.isEmpty {
                    Text(LanguagePicker.short(for: code))
                        .font(.caption.weight(.bold))
                        .frame(minWidth: 24, minHeight: 24)
                } else {
                    Label {
                        Text("Language", bundle: .module, comment: "Composer action")
                    } icon: {
                        Image(systemName: "character.book.closed")
                    }
                }
            }
            .accessibilityLabel(Text("Language", bundle: .module, comment: "Composer action"))
            .help(Text("Language", bundle: .module, comment: "Composer action"))

            if model.canQuote, model.editingStatus == nil {
                Menu {
                    Picker(selection: $model.quotePolicy) {
                        Label {
                            Text("Anybody", bundle: .module, comment: "Quote policy")
                        } icon: {
                            Image(systemName: AlohaSymbol.globe)
                        }.tag(ComposerModel.QuotePolicy.public)
                        Label {
                            Text("People who follow me", bundle: .module, comment: "Quote policy")
                        } icon: {
                            Image(systemName: "person.2")
                        }.tag(ComposerModel.QuotePolicy.followers)
                        Label {
                            Text("Nobody but me", bundle: .module, comment: "Quote policy")
                        } icon: {
                            Image(systemName: AlohaSymbol.lock)
                        }.tag(ComposerModel.QuotePolicy.nobody)
                    } label: {
                        Text("Who may quote this", bundle: .module, comment: "Composer picker")
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label {
                        Text("Who may quote this", bundle: .module, comment: "Composer action")
                    } icon: {
                        Image(
                            systemName: model.quotePolicy == .public
                                ? "text.quote" : "text.badge.xmark")
                    }
                }
                .accessibilityLabel(
                    Text("Who may quote this", bundle: .module, comment: "Composer action")
                )
                .help(Text("Who may quote this", bundle: .module, comment: "Composer action"))
            }

            if model.isNextcloud, model.editingStatus == nil {
                Menu {
                    Picker(selection: $model.replyPolicy) {
                        ForEach(ReplyPolicy.allCases, id: \.self) { policy in
                            ReplyPolicyLabel(policy: policy).tag(policy)
                        }
                    } label: {
                        Text("Who can reply", bundle: .module, comment: "Composer picker")
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label {
                        Text("Who can reply", bundle: .module, comment: "Composer action")
                    } icon: {
                        Image(systemName: ReplyPolicyLabel.symbol(model.replyPolicy))
                    }
                }
                .accessibilityLabel(
                    Text("Who can reply", bundle: .module, comment: "Composer action")
                )
                .help(Text("Who can reply", bundle: .module, comment: "Composer action"))

                Toggle(isOn: $model.marksAsAIGenerated) {
                    Label {
                        Text("Made with AI", bundle: .module, comment: "Composer toggle")
                    } icon: {
                        Image(systemName: "wand.and.sparkles")
                    }
                }
                .accessibilityHint(
                    Text(
                        "Adds #AIgenerated, which readers can choose to filter.",
                        bundle: .module, comment: "Composer toggle hint"))
            }

            if !model.teams.isEmpty {
                Menu {
                    Picker(selection: $model.postAs) {
                        Text("Myself", bundle: .module, comment: "Post as option").tag(
                            TeamAccount?.none)
                        ForEach(model.teams) { team in
                            Text(team.name).tag(TeamAccount?.some(team))
                        }
                    } label: {
                        Text("Post as", bundle: .module, comment: "Composer picker")
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label {
                        Text("Post as", bundle: .module, comment: "Composer action")
                    } icon: {
                        Image(systemName: model.postAs == nil ? "person" : "person.3.fill")
                    }
                }
                .accessibilityLabel(Text("Post as", bundle: .module, comment: "Composer action"))
                .help(Text("Post as", bundle: .module, comment: "Composer action"))
            }

            #if canImport(ImagePlayground) && !os(tvOS) && !os(watchOS)
                if supportsImagePlayground {
                    Button {
                        isShowingImagePlayground = true
                    } label: {
                        Label {
                            Text("Create an image", bundle: .module, comment: "Composer action")
                        } icon: {
                            Image(systemName: "apple.image.playground")
                        }
                    }
                    .disabled(!model.canAddMedia)
                }
            #endif

            if environment.intelligence.availability.isAvailable {
                Menu {
                    ForEach(RewriteStyle.allCases) { style in
                        Button {
                            rewritingStyle = style
                        } label: {
                            Text(style.displayName)
                        }
                    }
                } label: {
                    Label {
                        Text("Writing help", bundle: .module, comment: "Composer action")
                    } icon: {
                        Image(systemName: AlohaSymbol.sparkles)
                    }
                }
                .disabled(model.text.isEmpty)
                .accessibilityLabel(
                    Text("Writing help", bundle: .module, comment: "Composer action")
                )
                .help(Text("Writing help", bundle: .module, comment: "Composer action"))
            }

            // Drafts were reachable only from Settings, which meant leaving
            // the composer to find one (docs/07 §5).
            if canOpenDrafts {
                Divider()
                Button {
                    isShowingDrafts = true
                } label: {
                    Label {
                        Text(
                            "Drafts", bundle: .module,
                            comment: "Composer action: open the saved drafts")
                    } icon: {
                        Image(systemName: "tray.full")
                    }
                }
                .accessibilityLabel(Text("Drafts", bundle: .module, comment: "Composer action"))
                .help(Text("Drafts", bundle: .module, comment: "Composer action"))
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(
            Text("More options", bundle: .module, comment: "Composer additional actions")
        )
        // Each picker comes out of the button it was chosen from: a popover
        // on an iPad or a Mac, where a full sheet over the composer hid the
        // post being written, and a sheet on a phone, where a popover would
        // be a postage stamp.
        .composerPicker(isPresented: $isShowingSchedule) {
            SchedulePicker(scheduledAt: $model.scheduledAt)
        }
        .composerPicker(isPresented: $isShowingPlacePicker) {
            // The composer's own account, which need not be the active one.
            PlacePicker(session: model.session) { model.place = $0 }
        }
        .composerPicker(isPresented: $isShowingGIFPicker) {
            GIFPicker(session: model.session) { entry in
                Task { await model.attachLibraryPicture(entry) }
            }
        }
        .composerPicker(isPresented: $isShowingEmojiPickerFromMore) {
            EmojiPicker(session: model.session) { insertAtCursor(":\($0.shortcode):") }
        }
        #if canImport(ImagePlayground) && !os(tvOS) && !os(watchOS)
            .imagePlaygroundSheet(
                isPresented: $isShowingImagePlayground,
                concepts: model.text.isEmpty ? [] : [.extracted(from: model.text, title: nil)]
            ) { url in
                Task { await attachPlaygroundImage(at: url) }
            }
        #endif
    }

    /// An image made in Image Playground goes up like any other picture, and
    /// the post is marked as made with AI where the server can carry that:
    /// the label is the honest default for a picture the person did not take.
    private func attachPlaygroundImage(at url: URL) async {
        guard let data = try? Data(contentsOf: url) else { return }
        let image = DroppedImage(data: data)
        await model.uploader.add(
            data: image.data, filename: image.filename, mimeType: image.mimeType)
        if model.isNextcloud { model.marksAsAIGenerated = true }
    }
}

/// The composer's tool row: tinted glyphs at the text size the person reads
/// at, each with a hit area that grows with it.
///
/// Glass is the navigation layer's material, not a control's inside the
/// content; a row of glass circles under the text read as a second toolbar
/// floating over the post. A fixed 18-point glyph also ignored Dynamic Type.
private struct ComposerToolStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.alohaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title3) private var side: CGFloat = 44

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.medium))
            .frame(minWidth: side, minHeight: side)
            .contentShape(Rectangle())
            // Quiet glyphs, one loud button: the tools are the same colour as
            // the words being written, and only Post wears the accent.
            .foregroundStyle(palette.label.opacity(0.88))
            .opacity(!isEnabled ? 0.4 : (configuration.isPressed ? AlohaMotion.pressOpacity : 1))
            .scaleEffect(configuration.isPressed && !reduceMotion ? AlohaMotion.pressScale : 1)
            .animation(reduceMotion ? nil : AlohaMotion.press, value: configuration.isPressed)
    }
}

extension View {
    /// A composer picker: a popover in regular width and on the Mac, a sheet
    /// in compact width, sized so a search field and a grid of results have
    /// room either way.
    fileprivate func composerPicker<Content: View>(
        isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        popover(isPresented: isPresented, arrowEdge: .bottom) {
            content()
                .frame(minWidth: 320, idealWidth: 400, minHeight: 420, idealHeight: 560)
                .presentationCompactAdaptation(.sheet)
                .presentationDetents([.medium, .large])
        }
    }
}

/// A tool the composer's row can show.
enum ComposerTool: Hashable, CaseIterable {
    case media, camera, paste, files, poll, contentWarning, visibility, emoji

    /// The tools in the row, in order; the rest are in More. Five where room
    /// is short — media, poll, content warning, audience, emoji — and a
    /// picture or video waiting on the pasteboard takes the emoji's place,
    /// since the paste button cannot live in a menu. Where there is room,
    /// the camera, paste and a Mac's files join them.
    static func inline(isWide: Bool, hasPasteableMedia: Bool) -> [ComposerTool] {
        if isWide {
            return [.media, .camera, .paste, .files, .poll, .contentWarning, .visibility, .emoji]
        }
        if hasPasteableMedia {
            return [.media, .paste, .poll, .contentWarning, .visibility]
        }
        return [.media, .poll, .contentWarning, .visibility, .emoji]
    }
}
