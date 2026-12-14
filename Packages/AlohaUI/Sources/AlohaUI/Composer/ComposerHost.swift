// SPDX-License-Identifier: MIT

import SwiftUI

/// How a composer ended: the host decides what that means for it.
public enum ComposerOutcome: Sendable, Equatable {
    case posted
    case cancelled
}

/// A composer hosted outside a SwiftUI presentation — the share extensions,
/// which put it at the root of a hosting controller.
///
/// There `dismiss` has nothing to dismiss, so a composer that only called it
/// would never let the extension finish its request; and on macOS the
/// window's toolbar belongs to the system's share sheet, so Cancel and Post
/// have to be drawn by the composer itself.
public struct ComposerHost {
    /// Cancel and Post as a row under the composer instead of toolbar items.
    public var showsInlineActions: Bool
    /// Called instead of `dismiss` when the composer is done.
    public var finish: @MainActor (ComposerOutcome) -> Void
    /// Hosted by an app extension. An extension's Info.plist carries none of
    /// the app's usage descriptions or sandbox entitlements, so the actions
    /// that need one — the camera (and its microphone), Apple Music, picking
    /// a file on the Mac — are left out rather than failing or crashing.
    public var isAppExtension: Bool

    public init(
        showsInlineActions: Bool, isAppExtension: Bool = false,
        finish: @escaping @MainActor (ComposerOutcome) -> Void
    ) {
        self.showsInlineActions = showsInlineActions
        self.isAppExtension = isAppExtension
        self.finish = finish
    }
}

extension EnvironmentValues {
    @Entry var composerHost: ComposerHost?
}

extension View {
    /// Hosts a composer outside a sheet: `finish` replaces `dismiss`,
    /// `showsInlineActions` draws Cancel and Post inside the composer, and
    /// `isAppExtension` hides what an extension has no permission for.
    public func composerHost(
        showsInlineActions: Bool = false, isAppExtension: Bool = false,
        finish: @escaping @MainActor (ComposerOutcome) -> Void
    ) -> some View {
        environment(
            \.composerHost,
            ComposerHost(
                showsInlineActions: showsInlineActions, isAppExtension: isAppExtension,
                finish: finish))
    }
}
