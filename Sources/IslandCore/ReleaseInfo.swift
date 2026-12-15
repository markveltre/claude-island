import Foundation

/// Public-release facts shown in the app (About, menus, onboarding).
public enum AppInfo {
    public static let repoURL = URL(string: "https://github.com/markveltre/claude-island")!
    public static let readmeURL = URL(string: "https://github.com/markveltre/claude-island#readme")!
    public static let disclaimer = "Unofficial. Not affiliated with or endorsed by Anthropic. Claude and the Claude mascot are Anthropic's."
}

/// Whether this build may auto-update (Sparkle) from the public GitHub releases.
///
/// Only public release builds do: `scripts/release.sh` builds with CLAUDE_ISLAND_PUBLIC=1, which writes
/// `ClaudeIslandPublicBuild = YES` into the bundle's Info.plist. Local builds (signed with the owner's
/// development identity so macOS keeps its permissions across rebuilds) never get the key, so they
/// never replace themselves with an ad-hoc signed public build.
public enum UpdatePolicy {
    public static let publicBuildKey = "ClaudeIslandPublicBuild"

    public enum Decision: Equatable, Sendable {
        case enabled
        case disabled(String)

        public var isEnabled: Bool { self == .enabled }
    }

    public static func decide(info: [String: Any]) -> Decision {
        let flag = (info[publicBuildKey] as? Bool) ?? ((info[publicBuildKey] as? String).map { ["1", "yes", "true"].contains($0.lowercased()) } ?? false)
        guard flag else { return .disabled("local build (no \(publicBuildKey) in Info.plist): update checks off") }
        guard let feed = info["SUFeedURL"] as? String, let u = URL(string: feed), u.scheme == "https" else {
            return .disabled("public build without an https SUFeedURL: update checks off")
        }
        guard let key = info["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32 else {
            return .disabled("public build without a valid SUPublicEDKey: update checks off")
        }
        return .enabled
    }
}

/// The first-run tour: page order, navigation and when it opens by itself.
public enum OnboardingPage: String, CaseIterable, Sendable {
    case welcome, howItWorks, connect, reading, opening, quickKey, tidy, wardrobe, done

    public var title: String {
        switch self {
        case .welcome: "Welcome to Claude Island"
        case .howItWorks: "How it works"
        case .connect: "Connect to Claude Code"
        case .reading: "Reading the island"
        case .opening: "Opening it"
        case .quickKey: "When Claude needs you"
        case .tidy: "Tidy and quiet"
        case .wardrobe: "Make him yours"
        case .done: "You're all set"
        }
    }
}

public struct OnboardingNav: Equatable, Sendable {
    public static let pages = OnboardingPage.allCases
    public private(set) var index: Int

    public init(start: OnboardingPage = .welcome) {
        index = Self.pages.firstIndex(of: start) ?? 0
    }

    public var page: OnboardingPage { Self.pages[index] }
    public var isFirst: Bool { index == 0 }
    public var isLast: Bool { index == Self.pages.count - 1 }
    public var count: Int { Self.pages.count }

    /// Returns false when already on the last page (the caller closes the tour).
    @discardableResult public mutating func next() -> Bool {
        guard !isLast else { return false }
        index += 1
        return true
    }

    @discardableResult public mutating func back() -> Bool {
        guard !isFirst else { return false }
        index -= 1
        return true
    }

    public var accessibilityPosition: String { "Page \(index + 1) of \(count)" }
}

public enum OnboardingGate {
    /// UserDefaults key: the tour has been shown (or the install predates it).
    public static let shownKey = "onboarding.shown"

    public enum Action: Equatable, Sendable {
        /// First launch on this Mac: open the tour (and set the flag).
        case show
        /// An existing install (hooks already wired or usage data present): set the flag, stay quiet.
        case seed
        case nothing
    }

    /// `flag` = stored value of `shownKey` (nil if never written).
    public static func onLaunch(flag: Bool?, hooksInstalled: Bool, hasUsageData: Bool) -> Action {
        if flag == true { return .nothing }
        if flag == nil && (hooksInstalled || hasUsageData) { return .seed }
        return .show
    }

    /// Files the app writes once it has been used (Application Support): any of them means not first run.
    public static let usageFiles = ["stats.json", "estimates.json", "install-manifest.json"]

    public static func hasUsageData(support: URL, fileManager: FileManager = .default) -> Bool {
        usageFiles.contains { fileManager.fileExists(atPath: support.appendingPathComponent($0).path) }
    }
}
