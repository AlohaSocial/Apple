// SPDX-License-Identifier: MIT

import AVKit
import AlohaDesign
import AlohaMedia
import AlohaModels
import AlohaNetwork
import OSLog
import QuickLook
import SwiftUI

/// One component, used from every mode and from the thread view. It knows
/// nothing about which mode opened it (docs/06 §8).
public struct MediaViewer: View {
    @Environment(\.dismiss) private var dismiss
    #if os(macOS)
        @FocusState private var hasKeyboardFocus: Bool
    #endif
    @Environment(\.alohaPalette) private var palette
    @Environment(\.alohaMetrics) private var metrics
    @Environment(\.mediaTransition) private var mediaTransition
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowAccountID) private var windowAccountID
    @Environment(AppEnvironment.self) private var environment

    private let attachments: [MediaAttachment]
    private let statusID: String
    private let apiBase: URL
    private let autoplay: Bool
    private let session: AccountSession?

    @State private var index: Int
    @State private var zoom: CGFloat = 1
    @State private var committedZoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    /// Where a pan started from: the offset the last one left.
    @State private var committedOffset: CGSize = .zero
    @State private var pageSize: CGSize = .zero
    @State private var dragOffset: CGSize = .zero
    @State private var isShowingAltText = false
    /// A tap on the picture puts the controls, the status bar and the home
    /// indicator away, so the photograph has the whole screen — and back.
    @State private var isChromeHidden = false
    /// The colours of the picture on show, for a deep backdrop in them
    /// instead of plain black — only from what the app already holds.
    @State private var photoColours: PhotoColours?
    /// "Save to Nextcloud", for the attachment on screen (docs/14 §7).
    @State private var saver = SaveToNextcloud()
    /// Pictures whose original is a spatial photo, by attachment id, with
    /// the copy Quick Look opens: it shows both eyes in depth on Vision Pro
    /// and as a spatial photo on iPhone and iPad.
    @State private var spatialFiles: [String: URL] = [:]
    @State private var quickLookURL: URL?
    #if os(visionOS)
        /// Flat photos the person asked to see as a spatial scene, by
        /// attachment id, with the original the scene is made from.
        @State private var sceneFiles: [String: URL] = [:]
        /// Spatial photos the person put back to flat, or that could not be
        /// shown in depth.
        @State private var flattened: Set<String> = []
        /// The original being fetched for a scene, by attachment id.
        @State private var fetchingScene: String?
        /// Said for a moment when a photo could not be made 3D.
        @State private var depthFailure: String?
    #endif

    public init(
        attachments: [MediaAttachment], startIndex: Int, statusID: String,
        apiBase: URL, autoplay: Bool, session: AccountSession? = nil
    ) {
        self.attachments = attachments
        self.statusID = statusID
        self.apiBase = apiBase
        self.autoplay = autoplay
        self.session = session
        _index = State(initialValue: startIndex)
    }

    public var body: some View {
        ZStack {
            backdrop
                .opacity(backdropOpacity)
                .ignoresSafeArea()
                .animation(.easeOut(duration: 0.2), value: backdropOpacity)

            TabView(selection: $index) {
                ForEach(Array(attachments.enumerated()), id: \.element.id) { offset, attachment in
                    page(attachment)
                        .tag(offset)
                }
            }
            // On visionOS too, where a `TabView` without it is a tab bar
            // rather than pages to swipe between.
            #if os(iOS) || os(visionOS)
                .tabViewStyle(
                    .page(
                        indexDisplayMode: attachments.count > 1 && !chromeHidden
                            ? .automatic : .never))
            #endif
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                pageSize = $0
            }

            controls
                .opacity(chromeHidden ? 0 : 1)
                .allowsHitTesting(!chromeHidden)

            // Over the chrome rather than part of it: a save under way stays
            // in sight when a tap puts the controls away.
            VStack {
                Spacer()
                if saver.phase != .idle {
                    SaveToNextcloudStatus(saver: saver)
                        .padding(.bottom, AlohaMetrics.space6)
                        .transition(
                            reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
                #if os(visionOS)
                    if let depthFailure {
                        Text(depthFailure)
                            .font(.callout)
                            .padding(.horizontal, AlohaMetrics.space4)
                            .padding(.vertical, AlohaMetrics.space2)
                            .glassBackgroundEffect()
                            .padding(.bottom, AlohaMetrics.space6)
                            .transition(.opacity)
                            .task {
                                try? await Task.sleep(for: .seconds(3))
                                self.depthFailure = nil
                            }
                    }
                #endif
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.3), value: saver.phase)
        }
        .animation(.easeInOut(duration: 0.2), value: chromeHidden)
        .loadsPhotoColours(of: tintAttachment, into: $photoColours, accountID: accountID)
        .offset(dragOffset)
        // The zoom transition already lets a swipe shrink the picture back
        // into its cell, following the finger. A second, home-made swipe on
        // top fought it, and fought the video's own scrubber; it is kept only
        // where there is no transition to do the job.
        .gesture(dismissGesture, including: allowsSwipeToDismiss ? .all : .subviews)
        .gesture(zoomGesture, including: isShowingPhoto ? .all : .subviews)
        // While zoomed, a drag moves the picture; it must not also start
        // closing the viewer underneath it.
        .interactiveDismissDisabled(zoom > 1)
        #if os(iOS)
            .statusBarHidden(chromeHidden)
            .persistentSystemOverlays(chromeHidden ? .hidden : .automatic)
        #endif
        .sheet(isPresented: $isShowingAltText) { altTextSheet }
        .quickLookPreview($quickLookURL)
        // Only the picture on screen is asked after, and each only once.
        .task(id: index) {
            guard let attachment = attachments[safe: index], spatialFiles[attachment.id] == nil,
                let file = await SpatialOriginal.previewFile(
                    for: attachment, accountID: accountID)
            else { return }
            spatialFiles[attachment.id] = file
        }
        #if os(macOS)
            // The keys below fire only for a focused view, and nothing in the
            // viewer took the focus, so ← → and Esc did nothing in it. The
            // viewer takes it itself, without a ring around the picture.
            .focusable()
            .focusEffectDisabled()
            .focused($hasKeyboardFocus)
            .onAppear { hasKeyboardFocus = true }
        #endif
        .accessibilityAction(.escape) { dismiss() }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            index = max(0, index - 1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            index = min(attachments.count - 1, index + 1)
            return .handled
        }
        .onChange(of: index) { _, _ in
            // The next picture starts whole, wherever the last was left.
            withAnimation(.spring(duration: 0.25)) {
                zoom = 1
                committedZoom = 1
                resetOffset()
            }
        }
        #if os(macOS)
            .frame(minWidth: 640, minHeight: 480)
        #endif
    }

    @ViewBuilder
    private func page(_ attachment: MediaAttachment) -> some View {
        if attachment.type.isPlayable {
            VideoAttachmentPlayer(
                attachment: attachment, statusID: statusID, apiBase: apiBase, autoplay: autoplay,
                startsMuted: VideoAttachmentPlayer.startsMuted(attachment, session: session),
                session: session)
        } else {
            #if os(visionOS)
                if let shown = inDepth(attachment) {
                    SpatialPicture(
                        file: shown.file, depth: shown.depth,
                        accessibilityText: attachment.description
                    ) {
                        depthFailed(attachment, shown.depth)
                    }
                    .onTapGesture { isChromeHidden.toggle() }
                } else {
                    flatPicture(attachment)
                }
            #else
                flatPicture(attachment)
            #endif
        }
    }

    private func flatPicture(_ attachment: MediaAttachment) -> some View {
        RemoteImage(
            url: attachment.displayImageURL,
            blurhash: attachment.blurhash,
            contentMode: .fit,
            accessibilityText: attachment.description
        )
        .modifier(ImageDragSource(url: attachment.url))
        // Inside the zoom, so selected text stays under the finger as
        // the picture is pinched and moved.
        .liveText(
            url: attachment.url ?? attachment.displayImageURL,
            previewURL: attachment.displayImageURL,
            isActive: attachments[safe: index]?.id == attachment.id,
            isChromeHidden: chromeHidden
        )
        .scaleEffect(zoom, anchor: .center)
        .offset(offset)
        .onTapGesture(count: 2) {
            withAnimation(AlohaMotion.zoom) {
                zoom = zoom > 1 ? 1 : MediaZoom.doubleTap
                committedZoom = zoom
                if zoom == 1 { resetOffset() }
            }
        }
        .onTapGesture {
            isChromeHidden.toggle()
        }
        // Only while zoomed: at full view a horizontal drag belongs to
        // the pager, which moves to the next picture.
        .gesture(panGesture(for: attachment), including: zoom > 1 ? .all : .subviews)
    }

    #if os(visionOS)
        /// What the picture is shown in depth from, if it is: a spatial
        /// photo's own file unless it was put back to flat, or the original a
        /// scene was asked for.
        private func inDepth(_ attachment: MediaAttachment) -> (file: URL, depth: PictureDepth)? {
            if let file = sceneFiles[attachment.id] { return (file, .scene) }
            if !flattened.contains(attachment.id), let file = spatialFiles[attachment.id] {
                return (file, .stereo)
            }
            return nil
        }

        private func depthFailed(_ attachment: MediaAttachment, _ depth: PictureDepth) {
            switch depth {
            case .stereo: flattened.insert(attachment.id)
            case .scene: sceneFiles[attachment.id] = nil
            }
            depthFailure = String(
                localized: "This photo couldn't be shown in 3D.",
                bundle: .module,
                comment: "Media viewer: a photo could not be shown in depth on Vision Pro")
        }

        /// Fetches the original of a flat photo and shows it as a spatial
        /// scene. The original rather than the server's preview: a scene made
        /// from a small JPEG has little depth to find.
        private func makeScene(of attachment: MediaAttachment) async {
            fetchingScene = attachment.id
            defer { fetchingScene = nil }
            guard let source = attachment.url ?? attachment.displayImageURL,
                let original = await ImageLoader.shared.original(
                    for: source, accountID: accountID),
                let file = await DepthFile.named(
                    original, id: attachment.id, accountID: accountID)
            else {
                depthFailed(attachment, .scene)
                return
            }
            flattened.remove(attachment.id)
            sceneFiles[attachment.id] = file
        }

        /// The one depth control on Vision Pro: "Flat" while the picture is
        /// in depth, "Spatial" for a spatial photo put back to flat, and "3D"
        /// to make a scene of any other photo.
        @ViewBuilder
        private var depthButton: some View {
            if let attachment = attachments[safe: index], !attachment.type.isPlayable {
                let isInDepth = inDepth(attachment) != nil
                let isSpatial = spatialFiles[attachment.id] != nil
                Button {
                    if isInDepth {
                        sceneFiles[attachment.id] = nil
                        flattened.insert(attachment.id)
                    } else if isSpatial {
                        flattened.remove(attachment.id)
                    } else {
                        Task { await makeScene(of: attachment) }
                    }
                } label: {
                    Label {
                        if isInDepth {
                            Text(
                                "Flat", bundle: .module,
                                comment: "Media viewer: show a 3D photo flat again")
                        } else if isSpatial {
                            Text(
                                "Spatial", bundle: .module, comment: "Badge on a spatial (3D) photo"
                            )
                        } else {
                            Text(
                                "3D", bundle: .module,
                                comment: "Media viewer: turn a flat photo into a 3D scene")
                        }
                    } icon: {
                        if fetchingScene == attachment.id {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: isInDepth ? "square" : "view.3d")
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .alohaGlassEffect(Self.controlGlass, in: Capsule())
                }
                .disabled(fetchingScene != nil)
                .accessibilityHint(
                    isInDepth
                        ? Text(
                            "Shows the photo flat.", bundle: .module,
                            comment: "Media viewer action hint")
                        : Text(
                            "Shows the photo in depth.",
                            bundle: .module, comment: "Media viewer action hint for a spatial photo"
                        ))
            }
        }
    #endif

    /// Black, or a deep shade of the picture's own colours, as Music puts a
    /// full-screen player in the colours of its album art. Plain black under
    /// Reduce Transparency and Increase Contrast, for a video, and for a
    /// picture there is nothing cached of yet.
    @ViewBuilder
    private var backdrop: some View {
        ZStack {
            Color.black
            if let tint = backdropTint {
                PhotoTintGround(tint)
                    .transition(.opacity)
            }
        }
    }

    /// The picture on show, when it is one. The viewer only opens on what
    /// the reader asked to see, so a sensitive picture here is already
    /// revealed and its colours are no secret.
    private var tintAttachment: MediaAttachment? {
        guard let attachment = attachments[safe: index], attachment.type == .image else {
            return nil
        }
        return attachment
    }

    private var backdropTint: PhotoTint? {
        guard tintAttachment != nil, let photoColours,
            PhotoTintSource.allows(reduceTransparency: reduceTransparency, contrast: contrast)
        else { return nil }
        return PhotoTint.backdrop(from: PhotoTintSource.swatches(photoColours))
    }

    /// Only where the account's Nextcloud is connected: saving is a WebDAV
    /// upload with its app password.
    private var canSaveToNextcloud: Bool {
        session?.hasNextcloudConnection == true
    }

    /// The controls stay for VoiceOver: hiding them would leave nothing to
    /// close the viewer with.
    private var chromeHidden: Bool { isChromeHidden && !isVoiceOverOn }

    private var accountID: UUID? {
        session?.id ?? environment.session(for: windowAccountID)?.id ?? windowAccountID
    }

    private var isShowingPhoto: Bool {
        attachments[safe: index].map { !$0.type.isPlayable } ?? false
    }

    /// The custom swipe down, where the system's is not there: no zoom
    /// transition (opened from somewhere without a source cell) and not the
    /// Mac, where a window does not close by being dragged.
    private var allowsSwipeToDismiss: Bool {
        #if os(macOS)
            false
        #else
            mediaTransition == nil && isShowingPhoto && zoom <= 1
        #endif
    }

    private func resetOffset() {
        offset = .zero
        committedOffset = .zero
    }

    private func clamped(_ proposed: CGSize, for attachment: MediaAttachment?) -> CGSize {
        MediaZoom.clampedOffset(
            proposed, zoom: zoom,
            content: MediaZoom.fittedSize(aspect: attachment?.aspectRatio, in: pageSize),
            container: pageSize)
    }

    /// Real Liquid Glass, tinted down so a white photograph behind it does
    /// not wash the glyph out — the reason these were a black circle under
    /// a material before.
    static let controlGlass = AlohaGlassStyle.regular.tint(.black.opacity(0.25)).interactive()

    private var controls: some View {
        VStack {
            // One container, so the three controls sample the picture as one
            // layer and merge as they should when they come close.
            AlohaGlassContainer {
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .padding(10)
                            .alohaGlassEffect(Self.controlGlass, in: Circle())
                    }
                    .accessibilityLabel(
                        Text("Close", bundle: .module, comment: "Media viewer action"))

                    Spacer()

                    #if os(visionOS)
                        // In the viewer itself, rather than Quick Look on top
                        // of it: this is the device that shows depth.
                        depthButton
                    #else
                        if let id = attachments[safe: index]?.id, let file = spatialFiles[id] {
                            Button {
                                quickLookURL = file
                            } label: {
                                Label {
                                    Text(
                                        "Spatial", bundle: .module,
                                        comment: "Badge on a spatial (3D) photo")
                                } icon: {
                                    Image(systemName: "view.3d")
                                }
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .alohaGlassEffect(Self.controlGlass, in: Capsule())
                            }
                            .accessibilityLabel(
                                Text(
                                    "Spatial photo", bundle: .module, comment: "Media viewer action"
                                )
                            )
                            .accessibilityHint(
                                Text(
                                    "Opens the photo in depth.",
                                    bundle: .module,
                                    comment: "Media viewer action hint for a spatial photo"))
                        }
                    #endif

                    if attachments.indices.contains(index), attachments[index].hasAltText {
                        Button {
                            isShowingAltText = true
                        } label: {
                            Text("ALT", bundle: .module, comment: "Alt text button")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .alohaGlassEffect(Self.controlGlass, in: Capsule())
                        }
                        .accessibilityLabel(
                            Text(
                                "Show description", bundle: .module, comment: "Media viewer action")
                        )
                    }

                    if canSaveToNextcloud, let attachment = attachments[safe: index],
                        attachment.url ?? attachment.remoteURL != nil
                    {
                        Button {
                            if let session {
                                saver.save(attachment, session: session, environment: environment)
                            }
                        } label: {
                            Image(systemName: "icloud.and.arrow.up")
                                .font(.body.weight(.semibold))
                                .padding(10)
                                .alohaGlassEffect(Self.controlGlass, in: Circle())
                        }
                        .disabled(saver.isWorking)
                        .accessibilityLabel(
                            Text(
                                "Save to Nextcloud", bundle: .module, comment: "Media viewer action"
                            )
                        )
                        .help(
                            Text(
                                "Save to Nextcloud", bundle: .module, comment: "Media viewer action"
                            ))
                    }

                    if let url = attachments[safe: index]?.url {
                        ShareLink(item: url) {
                            Image(systemName: AlohaSymbol.share)
                                .font(.body.weight(.semibold))
                                .padding(10)
                                .alohaGlassEffect(Self.controlGlass, in: Circle())
                        }
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(AlohaMetrics.space3)

            Spacer()
        }
    }

    private var altTextSheet: some View {
        NavigationStack {
            ScrollView {
                Text(attachments[safe: index]?.description ?? "")
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(Text("Description", bundle: .module, comment: "Alt text sheet title"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        isShowingAltText = false
                    } label: {
                        Text("Done", bundle: .module, comment: "Sheet action")
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Gestures

    private var backdropOpacity: Double {
        max(0.5, 1 - min(abs(dragOffset.height) / 400, 0.5))
    }

    private var dismissGesture: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .onChanged { value in
                guard zoom <= 1 else { return }
                dragOffset = CGSize(width: 0, height: value.translation.height)
            }
            .onEnded { value in
                if abs(value.translation.height) > 140
                    || (value.predictedEndTranslation.height > 200)
                {
                    dismiss()
                } else {
                    withAnimation(AlohaMotion.zoom) {
                        dragOffset = .zero
                    }
                }
            }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                zoom = min(MediaZoom.maximum, max(1, committedZoom * value.magnification))
            }
            .onEnded { _ in
                committedZoom = zoom
                withAnimation(AlohaMotion.zoom) {
                    if zoom <= 1 {
                        resetOffset()
                    } else {
                        // Pinching out can leave the picture past its own
                        // edge; it settles back inside.
                        offset = clamped(offset, for: attachments[safe: index])
                        committedOffset = offset
                    }
                }
            }
    }

    /// Moves a zoomed picture under the finger, as far as its edges.
    private func panGesture(for attachment: MediaAttachment) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                offset = clamped(
                    CGSize(
                        width: committedOffset.width + value.translation.width,
                        height: committedOffset.height + value.translation.height),
                    for: attachment)
            }
            .onEnded { _ in
                committedOffset = offset
            }
    }
}

/// Plays through the source ladder, falling to the next rung on failure.
public struct VideoAttachmentPlayer: View {
    private let attachment: MediaAttachment
    private let statusID: String
    private let apiBase: URL
    private let autoplay: Bool
    private let startsMuted: Bool
    private let session: AccountSession?
    /// Set to a position in seconds to jump there; cleared once done. How a
    /// chapter list reaches the player without owning it.
    @Binding private var seekRequest: Double?

    @State private var player: AVPlayer?
    @State private var sourceIndex = 0
    @State private var playbackError: String?
    /// What the last rung that was given up on said — the host and the
    /// player's own words. Shown under the error, because "could not be
    /// played" never told anybody whether the file, the network or the
    /// account was at fault.
    @State private var playbackDetail: String?
    /// The rungs this attempt will try, in the order it will try them. A
    /// property of the attempt rather than of the attachment, because the
    /// order depends on whether the media needs the account's token.
    @State private var ladder: [VideoSource] = []
    @State private var retryCount = 0
    @State private var ticker: Any?
    @State private var watcher: Task<Void, Never>?
    /// Whether there is a frame behind the poster yet. The player can be
    /// alive and loading long before it has anything to draw, and a picture
    /// of a rectangle in that window is what "black video" looks like.
    @State private var isRevealed = false
    /// Modern glass controls, auto-hidden so nothing covers the video.
    @State private var showControls = true
    @State private var controlsHideTask: Task<Void, Never>?

    /// Sound starts off unless the person turned Start muted off
    /// (`startsMuted(_:session:)`); the player's own controls turn it on.
    public init(
        attachment: MediaAttachment, statusID: String, apiBase: URL, autoplay: Bool,
        startsMuted: Bool = true, seekRequest: Binding<Double?> = .constant(nil),
        session: AccountSession? = nil
    ) {
        self.attachment = attachment
        self.statusID = statusID
        self.apiBase = apiBase
        self.autoplay = autoplay
        self.startsMuted = startsMuted
        self.session = session
        _seekRequest = seekRequest
    }

    private var sources: [VideoSource] {
        VideoSourceResolver.sources(
            for: attachment, statusID: statusID, apiBase: apiBase,
            isRemote: VideoSourceResolver.isRemote(attachment))
    }

    /// Whether this attachment starts without sound: the account's Start
    /// muted setting, on unless the person turned it off. An audio file is
    /// the exception — with nothing to look at, starting it muted would
    /// only look broken.
    static func startsMuted(_ attachment: MediaAttachment, session: AccountSession?) -> Bool {
        startsMuted(type: attachment.type, setting: session?.settings.startMuted ?? true)
    }

    nonisolated static func startsMuted(type: AttachmentKind, setting: Bool) -> Bool {
        type == .audio ? false : setting
    }

    @Environment(\.alohaPalette) private var palette
    @Environment(\.alohaMetrics) private var metrics

    public var body: some View {
        ZStack {
            if let player {
                PlayerSurface(player: player)
                    .gesture(
                        TapGesture(count: 1)
                            .onEnded { _ in
                                withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                                scheduleControlsHide()
                            }
                    )
            }
            if !isRevealed {
                RemoteImage(
                    url: attachment.previewURL, blurhash: attachment.blurhash, contentMode: .fit)
                if playbackError == nil { ProgressView() }
            }
            if let playbackError {
                VStack(spacing: 12) {
                    Text(playbackError)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                    if let playbackDetail {
                        Text(playbackDetail)
                            .font(.caption)
                            .foregroundStyle(palette.tertiaryLabel)
                            .multilineTextAlignment(.center)
                    }
                    Button {
                        sourceIndex = 0
                        retryCount += 1
                    } label: {
                        Text("Try again", bundle: .module, comment: "Retry media playback")
                    }
                    .alohaGlassButtonStyle()
                }
                .foregroundStyle(.primary)
                .padding(20)
                // Glass over the video, as the player's own controls are.
                .alohaGlassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
                .padding()
            }

            // Modern glass controls, over the video and out of its way.
            if showControls, playbackError == nil {
                VStack {
                    HStack {
                        Spacer()
                        if let video = SharedVideo(attachment, apiBase: apiBase) {
                            WatchTogetherButton(
                                activity: WatchTogetherActivity(
                                    kind: .video, videos: [video], startIndex: 0)
                            ) {
                                Image(systemName: "shareplay")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(10)
                                    .alohaGlassEffect(MediaViewer.controlGlass, in: Circle())
                            }
                        }
                        // A video with neither a file nor a poster has nothing
                        // to share, so the button is not drawn rather than
                        // pointing at a URL that isn't there.
                        if let shareURL = attachment.url ?? attachment.previewURL {
                            ShareLink(item: shareURL) {
                                Image(systemName: AlohaSymbol.share)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(10)
                                    .alohaGlassEffect(MediaViewer.controlGlass, in: Circle())
                            }
                            .accessibilityLabel(
                                Text("Share video", bundle: .module, comment: "Video action"))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(AlohaMetrics.space3)

                    Spacer()

                    #if !os(visionOS)
                        HStack {
                            Spacer()
                            VideoControlsOverlay(player: player)
                        }
                        .padding(AlohaMetrics.space3)
                    #endif
                }
            }
        }
        #if os(visionOS)
            // Below the window rather than over the picture, where visionOS
            // puts a player's transport.
            .ornament(
                visibility: player != nil && playbackError == nil ? .visible : .hidden,
                attachmentAnchor: .scene(.bottom), contentAlignment: .top
            ) {
                ornamentControls
            }
        #endif
        .task(id: "\(sourceIndex):\(retryCount)") { await prepare() }
        .onChange(of: seekRequest) { _, position in
            guard let position else { return }
            seek(to: position)
        }
        .onDisappear {
            stopWatching()
            releasePlayer()
        }
    }

    #if os(visionOS)
        private var ornamentControls: some View {
            VideoControlsOverlay(player: player)
                .padding(AlohaMetrics.space2)
                .glassBackgroundEffect()
        }
    #endif

    private func scheduleControlsHide() {
        controlsHideTask?.cancel()
        controlsHideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled {
                await MainActor.run {
                    withAnimation(.easeInOut(duration: 0.3)) { showControls = false }
                }
            }
        }
    }

    /// Jumps to a chapter and plays from there; a paused player that seeks
    /// and stays paused looks like nothing happened.
    private func seek(to position: Double) {
        guard let player else { return }
        Task { @MainActor in
            _ = await player.seek(
                to: CMTime(seconds: position, preferredTimescale: 600),
                toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled, self.player === player else { return }
            player.play()
            seekRequest = nil
        }
    }

    private func prepare() async {
        stopWatching()
        releasePlayer()
        isRevealed = false
        playbackError = nil
        playbackDetail = nil

        ladder = await rungs()
        for index in sourceIndex..<ladder.count {
            guard !Task.isCancelled else { return }
            let source = ladder[index]
            let headers = await session?.client.mediaRequestHeaders(for: source.url) ?? [:]
            // A media URL carries the post's and the account's ids, so it is
            // private in every line here (docs/12 §7).
            PlaybackLog.logger.info(
                "opening video rung \(index) \(source.url.absoluteString, privacy: .private)")

            switch await PlaybackReadiness.open(url: source.url, headers: headers, deadline: .zero)
            {
            case .playable(let newPlayer, let item, let isReady):
                guard !Task.isCancelled else {
                    newPlayer.replaceCurrentItem(with: nil)
                    return
                }
                newPlayer.isMuted = startsMuted
                player = newPlayer
                isRevealed = isReady
                if let pending = seekRequest {
                    if autoplay { newPlayer.play() }
                    seek(to: pending)
                } else if let handed = PlaybackHandover.shared.position(for: attachment.id) {
                    // The same video, a moment ago, in a player the shell
                    // has just rebuilt — an iPhone Duo folding.
                    resume(newPlayer, at: handed)
                } else if autoplay {
                    newPlayer.play()
                }
                scheduleControlsHide()
                startTicking(newPlayer, item: item)
                watch(item, at: index)
                PlaybackLog.logger.notice(
                    "video handed over ready=\(isReady) \(source.url.absoluteString, privacy: .private)"
                )
                // The first rung that opens is the one: carrying on would open
                // every rung after it and end on the failure card below.
                return
            case .rejected(let reason):
                PlaybackLog.logger.error("video rung rejected: \(reason, privacy: .public)")
                playbackDetail = reason
            }
        }

        playbackError = String(
            localized:
                "This video could not be played. Please check your connection and try again.",
            bundle: .module, comment: "Video playback failure")
    }

    /// The rungs, in the order this attempt should try them.
    ///
    /// A media file that needs the account's token is played as a plain file
    /// first. `AVURLAssetHTTPHeaderFieldsKey` is honoured for a file, but the
    /// HLS loader fetches the playlist and then every segment itself, without
    /// the header — so an authenticated ladder answers 200 to the master
    /// playlist and 401 to the first segment, which reaches the reader as
    /// "this video could not be played" even though the file behind it plays.
    /// The ladder is still tried when the file is refused too.
    private func rungs() async -> [VideoSource] {
        let all = sources
        guard all.contains(where: { $0.kind != .progressive }),
            let progressiveURL = PlaybackReadiness.progressiveSourceURL(in: all), let session
        else { return all }
        let headers = await session.client.mediaRequestHeaders(for: progressiveURL)
        return PlaybackReadiness.orderedSources(all, authenticated: !headers.isEmpty)
    }

    /// A rung that opens can still collapse later — a master playlist that
    /// answers 200 and a variant that then 404s — so the ladder keeps its
    /// place and moves on rather than freezing on a poster. The same stream
    /// is what lifts the poster the moment there is a frame to show.
    private func watch(_ item: AVPlayerItem, at rung: Int) {
        watcher = Task { @MainActor in
            // A rung that never answers is not a rung. A file AVFoundation
            // refuses reports `.failed`, but a playlist whose segments are
            // refused — or a host that never replies — can leave the item
            // saying `.unknown` for as long as the poster stays up, which
            // from the outside is "the video does not appear".
            let watchdog = Task { @MainActor in
                try? await Task.sleep(for: PlaybackReadiness.stallDeadline)
                guard !Task.isCancelled, !isRevealed else { return }
                PlaybackLog.logger.error(
                    "video rung stalled rung=\(rung) \(urlOf(rung).absoluteString, privacy: .private)"
                )
                giveUp(
                    on: rung,
                    because: PlaybackReadiness.describe(url: urlOf(rung), error: item.error))
            }
            defer { watchdog.cancel() }

            for await status in PlaybackReadiness.statuses(item) {
                guard !Task.isCancelled else { return }
                switch status {
                case .readyToPlay:
                    isRevealed = true
                    return
                case .failed:
                    PlaybackLog.logger.error(
                        "video failed after opening: \(item.error?.localizedDescription ?? "unknown", privacy: .public)"
                    )
                    giveUp(
                        on: rung,
                        because: PlaybackReadiness.describe(url: urlOf(rung), error: item.error))
                    return
                default:
                    break
                }
            }
        }
    }

    /// The URL of a rung, for a log line or an error, without an index that
    /// could be out of range.
    private func urlOf(_ rung: Int) -> URL {
        ladder.indices.contains(rung) ? ladder[rung].url : apiBase
    }

    /// This rung is not one. Move to the next, or say so on the last.
    private func giveUp(on rung: Int, because reason: String) {
        playbackDetail = reason
        releasePlayer()
        isRevealed = false
        if rung + 1 < ladder.count {
            sourceIndex = rung + 1
        } else {
            playbackError =
                String(
                    localized: "This video could not be played.",
                    bundle: .module, comment: "Video playback failure")
        }
    }

    private func stopWatching() {
        watcher?.cancel()
        watcher = nil
    }

    /// Picks up where the player this one replaces left off, playing only if
    /// that one was.
    private func resume(_ player: AVPlayer, at position: PlaybackHandover.Position) {
        Task { @MainActor in
            _ = await player.seek(
                to: CMTime(seconds: position.seconds, preferredTimescale: 600),
                toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled, self.player === player else { return }
            if position.wasPlaying { player.play() }
        }
    }

    private func releasePlayer() {
        stopTicking()
        guard let player else { return }
        PlaybackHandover.shared.record(
            player.currentTime().seconds, wasPlaying: player.rate > 0, for: attachment.id)
        self.player = nil
        // A video floating in Picture in Picture outlives the viewer that
        // started it; it is released when the floating window closes.
        PictureInPicture.release(player) {
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }

    // MARK: - Watch positions

    /// Reports as the video goes, coalesced well inside the server's
    /// 600-a-minute, so the Continue Watching shelf has something to show.
    private func startTicking(_ player: AVPlayer, item: AVPlayerItem) {
        guard let session, session.capabilities.watchPositions else { return }
        ticker = player.addPeriodicTimeObserver(
            forInterval: CMTime(
                seconds: WatchPositionRules.reportInterval, preferredTimescale: 600),
            queue: .main
        ) { time in
            let duration = item.duration.seconds
            guard duration.isFinite, duration > 0, time.seconds.isFinite else { return }
            _ = MainActor.assumeIsolated {
                Task {
                    await Self.report(
                        session, statusID: statusID, position: time.seconds, duration: duration)
                }
            }
        }
    }

    private func stopTicking() {
        if let ticker, let player { player.removeTimeObserver(ticker) }
        ticker = nil
    }

    static func report(
        _ session: AccountSession, statusID: String, position: Double, duration: Double
    ) async {
        guard session.capabilities.watchPositions,
            WatchPositionRules.shouldReport(position: position, duration: duration)
        else { return }
        try? await session.supportStore.recordWatchPosition(
            accountID: session.id, statusID: statusID, position: position, duration: duration)
        _ = try? await session.client.send(
            Endpoint.video.reportWatched(statusID, position: position, duration: duration))
    }
}

/// Minimal video controls overlay
private struct VideoControlsOverlay: View {
    let player: AVPlayer?
    @Environment(\.alohaPalette) private var palette

    var body: some View {
        HStack(spacing: 16) {
            AirPlayButton()
                .background(.black.opacity(0.3), in: Circle())
                .unifiedGlass(.subtle, in: Circle())
            Button {
                guard let player else { return }
                if player.rate > 0 { player.pause() } else { player.play() }
            } label: {
                Image(systemName: player?.rate ?? 0 > 0 ? "pause.fill" : "play.fill")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(12)
                    .alohaGlassEffect(MediaViewer.controlGlass, in: Circle())
            }
            .buttonStyle(.plain)
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
