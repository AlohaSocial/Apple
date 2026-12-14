// SPDX-License-Identifier: MIT

#if os(iOS)
    import AVFoundation
    import AlohaDesign
    import SwiftUI
    import UIKit

    /// The story's canvas as a live camera: the viewfinder fills the same
    /// 9:16 frame the story will be shared in, and the shutter takes the
    /// picture straight into the editor. Choosing a file from the library
    /// stays one tap away for when the camera is pointed at the wrong thing.
    struct StoryCameraCanvas: View {
        let onCapture: (Data) -> Void
        let onPickLibrary: () -> Void

        @StateObject private var camera = StoryCameraController()
        @State private var isCapturing = false

        var body: some View {
            ZStack {
                StoryCameraPreview(session: camera.session)
                    .opacity(camera.isReady ? 1 : 0)

                LinearGradient(
                    colors: [.black.opacity(0.5), .clear, .black.opacity(0.6)],
                    startPoint: .top, endPoint: .bottom)

                if !camera.isReady {
                    VStack(spacing: AlohaMetrics.space2) {
                        Image(systemName: camera.isDenied ? "camera.badge.ellipsis" : "camera")
                            .font(.system(size: 38, weight: .light))
                        Text(
                            camera.isDenied
                                ? String(
                                    localized: "Camera access is off",
                                    bundle: .module, comment: "Story camera state")
                                : String(
                                    localized: "Starting camera…",
                                    bundle: .module, comment: "Story camera state")
                        )
                        .font(.footnote.weight(.medium))
                        if camera.isDenied {
                            Button(
                                String(
                                    localized: "Choose from library", bundle: .module,
                                    comment: "Story camera action"), action: onPickLibrary
                            )
                            .buttonStyle(.bordered)
                            .tint(.white)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(AlohaMetrics.space4)
                }

                VStack {
                    HStack {
                        Button(action: onPickLibrary) {
                            Image(systemName: "photo.on.rectangle")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(.black.opacity(0.28), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            Text(
                                "Choose from library", bundle: .module,
                                comment: "Story camera action"))

                        Spacer()

                        Text("LIVE", bundle: .module, comment: "Story camera badge")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.28), in: Capsule())
                            .accessibilityHidden(true)
                    }
                    .padding(AlohaMetrics.space3)

                    Spacer()

                    Button {
                        capture()
                    } label: {
                        ZStack {
                            Circle()
                                .strokeBorder(.white, lineWidth: 4)
                                .frame(width: 70, height: 70)
                            Circle()
                                .fill(.white)
                                .frame(width: 56, height: 56)
                            if isCapturing { ProgressView().tint(.black) }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!camera.isReady || isCapturing)
                    .opacity(camera.isReady ? 1 : 0.4)
                    .accessibilityLabel(
                        Text("Take a photo", bundle: .module, comment: "Story camera action")
                    )
                    .padding(.bottom, AlohaMetrics.space4)
                }
            }
            .background(.black)
            .clipShape(RoundedRectangle(cornerRadius: AlohaMetrics.cornerLarge, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AlohaMetrics.cornerLarge, style: .continuous)
                    .strokeBorder(.white.opacity(0.18), lineWidth: 1)
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel(
                Text("Live camera preview", bundle: .module, comment: "Short camera")
            )
            .accessibilityIdentifier("story.camera")
            .task { await camera.start() }
            .onDisappear { camera.stop() }
        }

        private func capture() {
            guard !isCapturing else { return }
            isCapturing = true
            Task {
                if let data = await camera.capture() { onCapture(data) }
                isCapturing = false
            }
        }
    }

    private struct StoryCameraPreview: UIViewRepresentable {
        let session: AVCaptureSession

        func makeUIView(context: Context) -> StoryCameraPreviewView {
            let view = StoryCameraPreviewView()
            view.previewLayer.session = session
            view.previewLayer.videoGravity = .resizeAspectFill
            return view
        }

        func updateUIView(_ uiView: StoryCameraPreviewView, context: Context) {
            if uiView.previewLayer.session !== session {
                uiView.previewLayer.session = session
            }
        }
    }

    private final class StoryCameraPreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer {
            // The layer class above is the only one this view can have.
            layer as! AVCaptureVideoPreviewLayer
        }
    }

    /// The capture session behind the story camera.
    ///
    /// `startRunning` and `stopRunning` block for as long as the camera takes
    /// to come up or go down, so they — and the configuration and the
    /// capture itself — run on a serial queue of their own, as AVFoundation
    /// asks, and never on the main thread, where they hitched the sheet.
    @MainActor
    private final class StoryCameraController: NSObject, ObservableObject,
        AVCapturePhotoCaptureDelegate
    {
        /// Touched on `sessionQueue` only, apart from the preview layer
        /// being pointed at it, which AVFoundation allows from the main
        /// thread.
        nonisolated(unsafe) let session = AVCaptureSession()
        @Published private(set) var isReady = false
        @Published private(set) var isDenied = false

        private nonisolated(unsafe) let output = AVCapturePhotoOutput()
        /// On `sessionQueue`, like everything else about the session.
        private nonisolated(unsafe) var isConfigured = false
        private nonisolated let sessionQueue = DispatchQueue(
            label: "social.aloha.app.story-camera")
        private var pending: CheckedContinuation<Data?, Never>?
        /// Whether the camera should be running: false from `stop()` on, so
        /// a start that was still on its way does not report ready after it.
        private var wantsRunning = false

        func start() async {
            wantsRunning = true
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                break
            case .notDetermined:
                guard await AVCaptureDevice.requestAccess(for: .video) else {
                    isDenied = true
                    return
                }
            default:
                isDenied = true
                return
            }
            guard wantsRunning else { return }
            let running = await withCheckedContinuation { continuation in
                sessionQueue.async { [self] in
                    continuation.resume(returning: startSession())
                }
            }
            // Ready only while it is wanted; a stop that came meanwhile has
            // been queued behind the start and turns it off again.
            isReady = running && wantsRunning
        }

        /// Configures the session the first time, and starts it every time:
        /// a camera stopped when the canvas went away starts again when it
        /// comes back. On `sessionQueue`.
        private nonisolated func startSession() -> Bool {
            if !isConfigured {
                isConfigured = true
                session.beginConfiguration()
                session.sessionPreset = .photo
                let device =
                    AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                    ?? AVCaptureDevice.default(
                        .builtInWideAngleCamera, for: .video, position: .front)
                if let device, let input = try? AVCaptureDeviceInput(device: device),
                    session.canAddInput(input)
                {
                    session.addInput(input)
                }
                if session.canAddOutput(output) { session.addOutput(output) }
                session.commitConfiguration()
            }
            guard !session.inputs.isEmpty else { return false }
            if !session.isRunning { session.startRunning() }
            return session.isRunning
        }

        func capture() async -> Data? {
            guard isReady, pending == nil else { return nil }
            return await withCheckedContinuation { continuation in
                pending = continuation
                sessionQueue.async { [self] in
                    // Stopped since the tap: no connection to take a picture
                    // with, and asking anyway raises.
                    guard session.isRunning,
                        output.connection(with: .video)?.isActive == true
                    else {
                        Task { @MainActor in self.finishCapture(nil) }
                        return
                    }
                    output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
                }
            }
        }

        func stop() {
            wantsRunning = false
            isReady = false
            // A capture still on its way would otherwise wait forever.
            finishCapture(nil)
            sessionQueue.async { [self] in
                if session.isRunning { session.stopRunning() }
            }
        }

        private func finishCapture(_ data: Data?) {
            pending?.resume(returning: data)
            pending = nil
        }

        nonisolated func photoOutput(
            _ output: AVCapturePhotoOutput,
            didFinishProcessingPhoto photo: AVCapturePhoto,
            error: Error?
        ) {
            let data = error == nil ? photo.fileDataRepresentation() : nil
            Task { @MainActor in self.finishCapture(data) }
        }
    }
#endif
