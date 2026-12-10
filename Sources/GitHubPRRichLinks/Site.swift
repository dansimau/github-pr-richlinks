import Foundation

/// A website whose page URLs are rewritten as titled links.
///
/// Supporting another site means adding an entry to `Site.all`; finding the title works
/// the same way for all of them (see `PageTitle`).
public struct Site: @unchecked Sendable {
    /// What a page on this site is called in log messages, e.g. `Claude artifact`.
    public let name: String
    /// The Slack emoji placed before the link, e.g. `:claude:`.
    public let emoji: String
    /// Matches a whole page URL. Its capture groups identify the page: two URLs whose
    /// captures are equal show the same page, whatever else differs (query, fragment, …).
    let pattern: Regex<AnyRegexOutput>
    /// Matches what the site appends to the page's name in the browser title, e.g. ` - Claude`.
    let titleSuffix: Regex<AnyRegexOutput>
    /// Titles that are not a page's name: shown while loading, or on an error page.
    let ignoredTitles: Set<String>

    public init(
        name: String,
        emoji: String,
        pattern: some RegexComponent,
        titleSuffix: some RegexComponent,
        ignoredTitles: Set<String> = []
    ) {
        self.name = name
        self.emoji = emoji
        self.pattern = Regex(pattern.regex)
        self.titleSuffix = Regex(titleSuffix.regex)
        self.ignoredTitles = ignoredTitles
    }

    public static let all: [Site] = [claudeArtifacts, googleDocs]

    public static let claudeArtifacts = Site(
        name: "Claude artifact",
        emoji: ":claude:",
        pattern: #/^https://claude\.ai/(?:code/)?artifact/([\w-]+)(?:[/?#]\S*)?$/#,
        titleSuffix: #/\s+[-–—|]\s+Claude$/#,
        ignoredTitles: ["Claude", "Claude Artifact", "claude.ai", "Page not found", "Just a moment..."]
    )

    /// Google Docs, Sheets and Slides. `/d/e/2PACX-…/pub` is a published copy, addressed
    /// by a different id, and `/u/1/` only selects the signed-in account.
    public static let googleDocs = Site(
        name: "Google Docs file",
        emoji: ":google:",
        pattern: #/^https://docs\.google\.com/(document|spreadsheets|presentation)/(?:u/\d+/)?d/(?!e/)([\w-]+)(?:[/?#]\S*)?$/#,
        // ` - Google Docs`, ` - Google Sheets`, or a localised form such as ` - Google Documenten`.
        titleSuffix: #/\s+[-–—]\s+Google \S+$/#,
        ignoredTitles: [
            "Google Docs", "Google Sheets", "Google Slides", "Loading…", "Loading...",
            "Access Denied", "Page Not Found", "Page not found",
        ]
    )

    /// The captures of `pattern` in `url`, or nil if `url` is not a page on this site.
    func key(for url: String) -> [String]? {
        guard let match = try? pattern.wholeMatch(in: url) else { return nil }
        return match.output.dropFirst().map { $0.substring.map(String.init) ?? "" }
    }

    /// Turns a browser or page title into the page's name: strips the site's suffix and
    /// returns nil for titles that are not a name (a placeholder, an error page, or the
    /// URL, which browsers show until a page has a title).
    public func clean(title: String) -> String? {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines).replacing(titleSuffix, with: "")
        let isURL = title.wholeMatch(of: #/(?:https?://)?[\w.-]+\.[a-z]+/\S*/#) != nil
        return title.isEmpty || isURL || ignoredTitles.contains(title) ? nil : title
    }
}

/// A URL of a page on a known site, as found on the clipboard.
public struct PageLink: Sendable {
    public let site: Site
    /// The URL exactly as copied (whitespace trimmed).
    public let originalURL: String
    /// What identifies the page on its site; see `Site.pattern`.
    public let key: [String]

    /// Parses clipboard text into a `PageLink`, or returns nil if it isn't a page on one of `sites`.
    public static func parse(_ text: String, sites: [Site] = Site.all) -> PageLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for site in sites {
            if let key = site.key(for: trimmed) { return PageLink(site: site, originalURL: trimmed, key: key) }
        }
        return nil
    }

    /// Whether `url` shows the same page as this link.
    public func matches(url: String) -> Bool {
        site.key(for: url) == key
    }

    /// `https://host/`, which every URL of the page starts with.
    var origin: String {
        URL(string: originalURL).flatMap { url in url.host.map { "https://\($0)/" } } ?? originalURL
    }
}
