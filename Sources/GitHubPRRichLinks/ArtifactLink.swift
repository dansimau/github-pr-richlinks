import AppKit
import Foundation
import ScriptingBridge

/// A Claude artifact URL as found on the clipboard.
public struct ArtifactLink: Equatable, Sendable {
    /// The URL exactly as copied (whitespace trimmed), including any `?sk=…` share key.
    public let originalURL: String
    /// The path segment after `/artifact/`, e.g. `T1LYkmCE7aXds8iHA4Lw8d`.
    public let id: String

    public init(originalURL: String, id: String) {
        self.originalURL = originalURL
        self.id = id
    }

    private static let pattern = #/^https://claude\.ai/(?:code/)?artifact/([\w-]+)(?:[/?#]\S*)?$/#

    /// Parses clipboard text into an `ArtifactLink`, or returns nil if it isn't a Claude artifact URL.
    public static func parse(_ text: String) -> ArtifactLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.wholeMatch(of: pattern) else { return nil }
        return ArtifactLink(originalURL: trimmed, id: String(match.1))
    }

    /// Whether a browser tab at `tabURL` is showing this artifact.
    public func matches(tabURL: String) -> Bool {
        guard let other = ArtifactLink.parse(tabURL) else { return false }
        // claude.ai may prefix the id with a readable slug (`my-title-<id>`).
        return other.id == id || other.id.hasSuffix("-" + id) || id.hasSuffix("-" + other.id)
    }
}

public enum ArtifactError: Error, Equatable, CustomStringConvertible {
    case chromeFailed(String)
    case chromeNotRunning
    case tabNotFound
    case titleNotLoaded
    case noUsableTitle(String)

    public var description: String {
        switch self {
        case .chromeFailed(let detail): return "could not read Google Chrome's tabs: \(detail)"
        case .chromeNotRunning: return "Google Chrome is not running, so the artifact cannot be loaded to read its title"
        case .tabNotFound: return "artifact is not open in a Google Chrome tab, so its title is unknown"
        case .titleNotLoaded: return "the artifact's Chrome tab has not loaded its title yet"
        case .noUsableTitle(let found):
            return "loading the artifact in Google Chrome gave no usable title (got \"\(found)\")"
        }
    }
}

@objc private protocol ChromeApplication {
    @objc optional func windows() -> SBElementArray
}

@objc private protocol ChromeWindow {
    @objc optional func tabs() -> SBElementArray
}

extension SBApplication: ChromeApplication {}
extension SBObject: ChromeWindow {}

private final class EventFailureRecorder: NSObject, SBApplicationDelegate {
    var failure: String?

    func eventDidFail(_ event: UnsafePointer<AppleEvent>, withError error: Error) -> Any? {
        let nsError = error as NSError
        failure = nsError.code == -1743
            ? ChromeTabs.notAllowedMessage
            : "\(nsError.localizedDescription) (\(nsError.code))"
        return nil
    }
}

/// Looks up artifact titles from open Google Chrome tabs.
///
/// claude.ai does not expose artifact titles to non-browser clients, so the title is
/// taken from the tab the URL was (most likely) copied from.
public enum ChromeTabs {
    public struct Tab: Equatable, Sendable {
        public let url: String
        public let title: String

        public init(url: String, title: String) {
            self.url = url
            self.title = title
        }
    }

    public static let bundleIdentifier = "com.google.Chrome"
    public static let defaultTimeout: TimeInterval = 10
    static let notAllowedMessage =
        "not allowed to control Google Chrome; enable it under System Settings > Privacy & Security > Automation"

    /// Returns the title of the Chrome tab showing `link`.
    public static func title(for link: ArtifactLink, timeout: TimeInterval = defaultTimeout) throws -> String {
        let (tabs, failure) = openTabs(timeout: timeout)
        do {
            return try title(for: link, in: tabs)
        } catch ArtifactError.tabNotFound {
            if let failure { throw ArtifactError.chromeFailed(failure) }
            throw ArtifactError.tabNotFound
        }
    }

    /// Lists the tabs of every running Chrome instance, without launching Chrome.
    ///
    /// Each instance is addressed by pid: with several running (e.g. a browser-automation
    /// profile next to the everyday one) a by-name Apple event reaches only one of them.
    static func openTabs(timeout: TimeInterval) -> (tabs: [Tab], failure: String?) {
        var tabs: [Tab] = []
        var failure: String?
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier) {
            guard let app = SBApplication(processIdentifier: running.processIdentifier) else { continue }
            let recorder = EventFailureRecorder()
            app.delegate = recorder
            app.timeout = Int(timeout * 60)  // ticks

            for case let window as SBObject in (app as ChromeApplication).windows?() ?? [] {
                guard let windowTabs = (window as ChromeWindow).tabs?() else { continue }
                // One Apple event per property per window, rather than per tab.
                let urls = windowTabs.array(byApplying: NSSelectorFromString("URL")) as? [String] ?? []
                let titles = windowTabs.array(byApplying: NSSelectorFromString("title")) as? [String] ?? []
                // A tab opened or closed between the two events would misalign them.
                guard urls.count == titles.count else { continue }
                tabs += zip(urls, titles).map(Tab.init)
            }
            failure = recorder.failure ?? failure
        }
        return (tabs, failure)
    }

    public static func title(for link: ArtifactLink, in tabs: [Tab]) throws -> String {
        let matching = tabs.filter { link.matches(tabURL: $0.url) }
        guard !matching.isEmpty else { throw ArtifactError.tabNotFound }
        guard let title = matching.lazy.compactMap({ clean($0.title) }).first else {
            throw ArtifactError.titleNotLoaded
        }
        return title
    }

    private static let siteSuffix = #/\s+[-–—|]\s+Claude$/#
    static let placeholders: Set<String> = ["", "Claude", "Claude Artifact", "claude.ai"]

    /// Titles claude.ai shows instead of an artifact, e.g. for a deleted one.
    static let errorPages: Set<String> = ["Page not found"]

    /// Strips the ` - Claude` site suffix; returns nil for the placeholder shown while loading
    /// (a fixed name, or the URL with or without its scheme).
    public static func clean(_ tabTitle: String) -> String? {
        let title = tabTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(siteSuffix, with: "")
        return placeholders.contains(title) || errorPages.contains(title) || title.hasPrefix("https://") || title.hasPrefix("claude.ai/") ? nil : title
    }
}

/// Finds an artifact's title, trying the least intrusive source first.
public enum ArtifactTitle {
    public typealias Source = (ArtifactLink) throws -> String

    /// Looks in open Chrome tabs, then Chrome's history, and finally loads the artifact
    /// in a hidden Chrome window. Throws the last source's error if none has the title.
    public static func fetch(
        _ link: ArtifactLink,
        openTab: Source = { try ChromeTabs.title(for: $0) },
        history: (ArtifactLink) -> String? = { ChromeHistory.title(for: $0) },
        backgroundWindow: Source = { try ChromeBackgroundWindow.title(for: $0) }
    ) throws -> String {
        do {
            return try openTab(link)
        } catch {
            Log.debug("no title from open tabs: \(error)")
        }
        if let title = history(link) {
            Log.info("artifact is not open in a tab; using its title from Chrome's history")
            return title
        }
        Log.info("artifact is not open in a tab or in Chrome's history; loading it in a hidden Chrome window")
        return try backgroundWindow(link)
    }
}
