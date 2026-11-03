import Foundation

public enum DesktopDirection: String, CaseIterable, Sendable {
    case previous, next

    public var keyCode: UInt32 { self == .previous ? 123 : 124 }
    public var shortcut: String { self == .previous ? "⇧⌥⌘←" : "⇧⌥⌘→" }
}

/// A WindowServer Space identifier, distinct from an accessibility window ID.
public struct DesktopSpaceID: RawRepresentable, Hashable, Sendable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) { self.rawValue = rawValue }
}

public struct DesktopSpace: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case desktop
        case fullScreen
        case other(Int32)
    }

    public let id: DesktopSpaceID
    public let kind: Kind

    public init(id: DesktopSpaceID, kind: Kind) {
        self.id = id
        self.kind = kind
    }
}

/// `spaces` retains the order supplied by Mission Control, including spaces
/// which cannot be a window-move destination. Numeric IDs are never sorted.
public struct DesktopDisplay: Equatable, Sendable {
    public let identifier: String
    public let spaces: [DesktopSpace]

    public init(identifier: String, spaces: [DesktopSpace]) {
        self.identifier = identifier
        self.spaces = spaces
    }
}

public struct DesktopMovePlan: Equatable, Sendable {
    public let source: DesktopSpaceID
    public let destination: DesktopSpaceID
    public let sourceDisplayIdentifier: String
    /// Zero-based position among the ordinary desktops on the source display.
    public let destinationIndex: Int
    public let desktopCount: Int

    public var isNoOp: Bool { source == destination }
}

public enum DesktopCycleError: Error, Equatable, Sendable {
    case noDisplays
    case invalidTopology
    case noWindowSpace
    case multipleWindowSpaces
    case unknownWindowSpace
    case nonDesktopWindowSpace
    case ambiguousDisplay
}

/// Selects a destination only; it performs no system reads or window actions.
public enum DesktopCycle {
    public static func plan(displays: [DesktopDisplay],
                            windowSpaces: [DesktopSpaceID],
                            direction: DesktopDirection,
                            separateSpaces: Bool) throws -> DesktopMovePlan {
        guard !displays.isEmpty else { throw DesktopCycleError.noDisplays }
        guard Set(displays.map(\.identifier)).count == displays.count,
              displays.allSatisfy({ !$0.identifier.isEmpty && !$0.spaces.isEmpty }) else {
            throw DesktopCycleError.invalidTopology
        }
        for display in displays {
            let ids = display.spaces.map(\.id)
            guard ids.allSatisfy({ $0.rawValue != 0 }), Set(ids).count == ids.count else {
                throw DesktopCycleError.invalidTopology
            }
        }
        guard !windowSpaces.isEmpty else { throw DesktopCycleError.noWindowSpace }
        guard windowSpaces.allSatisfy({ $0.rawValue != 0 }) else {
            throw DesktopCycleError.invalidTopology
        }
        // A sticky/all-desktops window must not be assigned an arbitrary source.
        guard windowSpaces.count == 1 else { throw DesktopCycleError.multipleWindowSpaces }
        let source = windowSpaces[0]
        let candidates = displays.filter { display in display.spaces.contains { $0.id == source } }
        guard let display = candidates.first else { throw DesktopCycleError.unknownWindowSpace }
        guard candidates.allSatisfy({ candidate in
            candidate.spaces.first(where: { $0.id == source })?.kind == .desktop
        }) else { throw DesktopCycleError.nonDesktopWindowSpace }

        let desktops = display.spaces.filter { $0.kind == .desktop }.map(\.id)
        if candidates.count > 1 {
            guard !separateSpaces else { throw DesktopCycleError.ambiguousDisplay }
            // With shared Spaces, WindowServer may repeat the same ordered
            // desktop list for several displays. Different lists are unsafe.
            guard candidates.dropFirst().allSatisfy({ candidate in
                candidate.spaces.filter { $0.kind == .desktop }.map(\.id) == desktops
            }) else { throw DesktopCycleError.ambiguousDisplay }
        }
        guard let position = desktops.firstIndex(of: source) else {
            throw DesktopCycleError.unknownWindowSpace
        }
        let destinationIndex: Int
        switch direction {
        case .previous: destinationIndex = position == 0 ? desktops.count - 1 : position - 1
        case .next: destinationIndex = position + 1 == desktops.count ? 0 : position + 1
        }
        return DesktopMovePlan(source: source, destination: desktops[destinationIndex],
                               sourceDisplayIdentifier: display.identifier,
                               destinationIndex: destinationIndex, desktopCount: desktops.count)
    }
}
