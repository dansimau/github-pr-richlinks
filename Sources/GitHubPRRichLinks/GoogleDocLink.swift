import Foundation

/// A Google Docs, Sheets or Slides URL as found on the clipboard.
public struct GoogleDocLink: Equatable, Sendable {
    /// The URL exactly as copied (whitespace trimmed), including any `/edit?tab=…#heading=…` tail.
    public let originalURL: String
    /// The editor's path segment: `document`, `spreadsheets` or `presentation`.
    public let kind: String
    /// The file id, i.e. the path segment after `/d/`.
    public let id: String

    public init(originalURL: String, kind: String, id: String) {
        self.originalURL = originalURL
        self.kind = kind
        self.id = id
    }

    /// The URL requested for the title: no account selector (`/u/1/`), query or fragment.
    public var canonicalURL: String {
        "https://docs.google.com/\(kind)/d/\(id)/edit"
    }

    private static let pattern =
        #/^https://docs\.google\.com/(document|spreadsheets|presentation)/(?:u/\d+/)?d/([\w-]+)(?:[/?#]\S*)?$/#

    /// Parses clipboard text into a `GoogleDocLink`, or returns nil if it isn't a Google Docs editor URL.
    public static func parse(_ text: String) -> GoogleDocLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.wholeMatch(of: pattern) else { return nil }
        // `/d/e/2PACX-…/pub` is a published copy, addressed by a different id.
        guard match.2 != "e" else { return nil }
        return GoogleDocLink(originalURL: trimmed, kind: String(match.1), id: String(match.2))
    }

    /// Whether a browser tab at `tabURL` is showing this file.
    public func matches(tabURL: String) -> Bool {
        guard let other = GoogleDocLink.parse(tabURL) else { return false }
        return other.kind == kind && other.id == id
    }
}

public enum GoogleDocError: Error, Equatable, CustomStringConvertible {
    case notPublic(String)
    case chromeFailed(String)
    case chromeNotRunning
    case tabNotFound
    case titleNotLoaded
    case noUsableTitle(String)

    public var description: String {
        switch self {
        case .notPublic(let detail): return "title is not publicly readable (\(detail))"
        case .chromeFailed(let detail): return "could not read Google Chrome's tabs: \(detail)"
        case .chromeNotRunning:
            return "file is not public and Google Chrome is not running, so it cannot be loaded to read its title"
        case .tabNotFound:
            return "file is not public and not open in a Google Chrome tab, so its title is unknown"
        case .titleNotLoaded: return "the file's Chrome tab has not loaded its title yet"
        case .noUsableTitle(let found):
            return "loading the file in Google Chrome gave no usable title (got \"\(found)\")"
        }
    }
}

/// Looks up the title of a Google Docs file.
public enum GoogleDocs {
    public static let defaultTimeout: TimeInterval = 10

    public typealias Source = (GoogleDocLink) throws -> String

    /// Returns the title of `link`, trying the least intrusive source first: Google itself
    /// if the file is readable without signing in, then the Chrome tab that has it open,
    /// then Chrome's history, and finally a hidden Chrome window that loads the file.
    /// Throws the last source's error if none has the title.
    public static func title(
        for link: GoogleDocLink,
        publicPage: Source = { try publicTitle(for: $0) },
        openTab: Source = { try ChromeTabs.title(for: $0) },
        history: (GoogleDocLink) -> String? = { ChromeHistory.title(for: $0) },
        backgroundWindow: Source = { try ChromeBackgroundWindow.title(for: $0) }
    ) throws -> String {
        do {
            return try publicPage(link)
        } catch {
            Log.debug("\(link.canonicalURL): \(error); trying Google Chrome's tabs")
        }
        do {
            return try openTab(link)
        } catch {
            Log.debug("no title from open tabs: \(error)")
        }
        if let title = history(link) {
            Log.info("file is not open in a tab; using its title from Chrome's history")
            return title
        }
        Log.info("file is not open in a tab or in Chrome's history; loading it in a hidden Chrome window")
        return try backgroundWindow(link)
    }

    /// Fetches the file's page without credentials and reads its title.
    ///
    /// Files shared with "anyone with the link" serve their page to anonymous clients.
    /// Restricted files answer 401 or redirect to the Google sign-in page instead.
    public static func publicTitle(for link: GoogleDocLink, timeout: TimeInterval = defaultTimeout) throws -> String {
        guard let url = URL(string: link.canonicalURL) else { throw GoogleDocError.notPublic("invalid URL") }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var result: Result<(Data, URLResponse), Error> = .failure(GoogleDocError.notPublic("no response"))
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: url) { data, response, error in
            if let data, let response {
                result = .success((data, response))
            } else if let error {
                result = .failure(GoogleDocError.notPublic(error.localizedDescription))
            }
            done.signal()
        }.resume()
        done.wait()

        let (data, response) = try result.get()
        return try title(fromPage: data, status: (response as? HTTPURLResponse)?.statusCode, finalURL: response.url)
    }

    /// Extracts the title from a fetched page, rejecting sign-in redirects and error pages.
    static func title(fromPage data: Data, status: Int?, finalURL: URL?) throws -> String {
        guard status == 200 else { throw GoogleDocError.notPublic("HTTP \(status.map(String.init) ?? "?")") }
        guard finalURL?.host == "docs.google.com" else {
            throw GoogleDocError.notPublic("redirected to \(finalURL?.host ?? "?")")
        }
        guard let title = pageTitle(in: String(decoding: data, as: UTF8.self)) else {
            throw GoogleDocError.notPublic("page has no title")
        }
        return title
    }

    private static let ogTitle = #/<meta property="og:title" content="([^"]*)"/#

    /// The file's name from the page's `og:title`, which — unlike `<title>` — carries no
    /// localised ` - Google Docs` suffix.
    static func pageTitle(in html: String) -> String? {
        guard let match = html.firstMatch(of: ogTitle) else { return nil }
        let title = unescape(String(match.1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return placeholders.contains(title) ? nil : title
    }

    // ` - Google Docs`, ` - Google Sheets`, or a localised form such as ` - Google Documenten`.
    private static let siteSuffix = #/\s+[-–—]\s+Google \S+$/#
    static let placeholders: Set<String> = [
        "", "Google Docs", "Google Sheets", "Google Slides", "Loading…", "Loading...",
    ]
    /// Titles Google shows instead of a file the signed-in account cannot open.
    static let errorPages: Set<String> = ["Access Denied", "Page Not Found", "Page not found"]

    /// Strips the ` - Google Docs` site suffix from a tab title; returns nil for the
    /// placeholder shown while loading.
    public static func clean(tabTitle: String) -> String? {
        let title = tabTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(siteSuffix, with: "")
        return placeholders.contains(title) || errorPages.contains(title)
            || title.hasPrefix("https://") || title.hasPrefix("docs.google.com/") ? nil : title
    }

    private static let entity = #/&(?:#(\d+)|#[xX]([0-9a-fA-F]+)|(amp|lt|gt|quot|apos));/#
    private static let namedEntities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"]

    static func unescape(_ html: String) -> String {
        html.replacing(entity) { match in
            if let name = match.3 { return namedEntities[String(name)] ?? String(match.0) }
            let code = match.1.flatMap { UInt32($0) } ?? match.2.flatMap { UInt32($0, radix: 16) }
            return code.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(match.0)
        }
    }
}

extension ChromeTabs {
    /// Returns the title of the Chrome tab showing `link`.
    public static func title(for link: GoogleDocLink, timeout: TimeInterval = defaultTimeout) throws -> String {
        let (tabs, failure) = openTabs(timeout: timeout)
        do {
            return try title(for: link, in: tabs)
        } catch GoogleDocError.tabNotFound {
            if let failure { throw GoogleDocError.chromeFailed(failure) }
            throw GoogleDocError.tabNotFound
        }
    }

    public static func title(for link: GoogleDocLink, in tabs: [Tab]) throws -> String {
        let matching = tabs.filter { link.matches(tabURL: $0.url) }
        guard !matching.isEmpty else { throw GoogleDocError.tabNotFound }
        guard let title = matching.lazy.compactMap({ GoogleDocs.clean(tabTitle: $0.title) }).first else {
            throw GoogleDocError.titleNotLoaded
        }
        return title
    }
}

extension ChromeHistory {
    /// Returns the most recently recorded title for `link` across every Chrome profile under `root`.
    public static func title(for link: GoogleDocLink, root: URL = defaultRoot) -> String? {
        title(
            for: Query(
                urlPrefix: "https://docs.google.com/\(link.kind)/", id: link.id,
                matches: link.matches(tabURL:), clean: GoogleDocs.clean(tabTitle:)),
            root: root)
    }
}

extension ChromeBackgroundWindow {
    /// Loads `link` in a hidden Chrome window and returns its title.
    public static func title(for link: GoogleDocLink, timeout: TimeInterval = defaultTimeout) throws -> String {
        let tab: ChromeTabs.Tab
        do {
            tab = try load(link.originalURL, placeholders: GoogleDocs.placeholders, timeout: timeout)
        } catch ArtifactError.chromeNotRunning {
            throw GoogleDocError.chromeNotRunning
        } catch ArtifactError.chromeFailed(let detail) {
            throw GoogleDocError.chromeFailed(detail)
        }
        // A file the account cannot open redirects to a sign-in or error page.
        guard link.matches(tabURL: tab.url), let title = GoogleDocs.clean(tabTitle: tab.title) else {
            throw GoogleDocError.noUsableTitle(tab.title)
        }
        return title
    }
}
