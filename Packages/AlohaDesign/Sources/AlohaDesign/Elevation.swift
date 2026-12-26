// SPDX-License-Identifier: MIT

import SwiftUI

/// How far a surface sits above the page: the app's depth language, in one
/// place.
///
/// Most of the interface is flat on purpose — rows, cards and lists do not
/// float, and the chrome over content is the system's own glass. A shadow
/// is only for the few things that genuinely sit above the page: a toast, a
/// floating pill, a card that lifts under the pointer. Those few agree on the
/// same four steps instead of each choosing a blur and an alpha.
public nonisolated enum AlohaElevation: Int, Sendable, CaseIterable, Comparable {
    /// Flat on the page. No shadow.
    case none = 0
    /// A card or tile resting on a surface.
    case card = 1
    /// Something raised over its neighbours: a lifted card, a menu anchor.
    case raised = 2
    /// A temporary layer over the whole screen: a toast, a floating pill.
    case floating = 3

    /// How wide the shadow spreads.
    public var radius: Double {
        switch self {
        case .none: 0
        case .card: 6
        case .raised: 12
        case .floating: 20
        }
    }

    /// How far the shadow falls below its source.
    public var y: Double {
        switch self {
        case .none: 0
        case .card: 2
        case .raised: 5
        case .floating: 10
        }
    }

    /// The shadow's strongest alpha, at its source. Deliberately low: a
    /// shadow in this app is a hint of depth, never a black halo.
    public var opacity: Double {
        switch self {
        case .none: 0
        case .card: 0.08
        case .raised: 0.12
        case .floating: 0.18
        }
    }

    public static func < (lhs: AlohaElevation, rhs: AlohaElevation) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

extension View {
    /// Draws `elevation` as a soft shadow of `color`.
    public func alohaShadow(_ elevation: AlohaElevation, color: Color = .black) -> some View {
        shadow(color: color.opacity(elevation.opacity), radius: elevation.radius, y: elevation.y)
    }
}
