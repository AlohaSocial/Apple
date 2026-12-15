// SPDX-License-Identifier: MIT

import SwiftUI

#if os(iOS) || os(visionOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || os(macOS)
    #if os(macOS)
        typealias PlatformWindow = NSWindow
    #else
        typealias PlatformWindow = UIWindow
    #endif

    /// The window a shell is drawn in, for the few things UIKit or AppKit
    /// present themselves — the share sheet's fallback.
    ///
    /// Asking the app for "the" window picked the first scene in the
    /// foreground, and in Split View or Stage Manager both iPad windows are:
    /// the sheet could open in the window that did not ask for it.
    final class HostWindow {
        weak var window: PlatformWindow?
    }

    /// Leaves the window this view is in with `host`, and keeps it current
    /// as the view moves between windows.
    struct HostWindowReader {
        let host: HostWindow
    }

    #if os(macOS)
        extension HostWindowReader: NSViewRepresentable {
            func makeNSView(context: Context) -> ReaderView {
                let view = ReaderView()
                view.host = host
                return view
            }

            func updateNSView(_ view: ReaderView, context: Context) {
                view.host = host
                host.window = view.window
            }

            final class ReaderView: NSView {
                var host: HostWindow?

                override func viewDidMoveToWindow() {
                    super.viewDidMoveToWindow()
                    host?.window = window
                }
            }
        }
    #else
        extension HostWindowReader: UIViewRepresentable {
            func makeUIView(context: Context) -> ReaderView {
                let view = ReaderView()
                view.host = host
                view.isUserInteractionEnabled = false
                return view
            }

            func updateUIView(_ view: ReaderView, context: Context) {
                view.host = host
                host.window = view.window
            }

            final class ReaderView: UIView {
                var host: HostWindow?

                override func didMoveToWindow() {
                    super.didMoveToWindow()
                    host?.window = window
                }
            }
        }
    #endif
#endif
