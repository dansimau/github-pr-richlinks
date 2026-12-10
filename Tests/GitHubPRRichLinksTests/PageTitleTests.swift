import AppKit
import Foundation
import SQLite3
import Testing
@testable import GitHubPRRichLinks

/// A temp Chrome user-data directory whose profiles have a `History` database.
struct FakeChromeProfiles {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("fake-chrome-\(UUID().uuidString)")

    /// `visits` are (url, title) pairs, oldest first.
    func addProfile(_ name: String, visits: [(String, String)]) throws {
        let dir = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(dir.appendingPathComponent("History").path, &db) == SQLITE_OK)
        var sql = "CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, last_visit_time INTEGER);"
        for (time, visit) in visits.enumerated() {
            let (url, title) = (visit.0.replacing("'", with: "''"), visit.1.replacing("'", with: "''"))
            sql += "INSERT INTO urls (url, title, last_visit_time) VALUES ('\(url)', '\(title)', \(time));"
        }
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

@Suite("ChromeHistory")
struct ChromeHistoryTests {
    let artifact = PageLink.parse("https://claude.ai/artifact/abc?sk=k")!
    let doc = PageLink.parse("https://docs.google.com/document/d/abc/edit")!
    let profiles = FakeChromeProfiles()

    @Test func findsTheMostRecentTitle() throws {
        defer { profiles.remove() }
        try profiles.addProfile("Default", visits: [
            ("https://claude.ai/artifact/abc", "Old name - Claude"),
            ("https://example.com/artifact/abc", "Elsewhere"),
            ("https://claude.ai/artifact/abcdef", "Another artifact"),
            ("https://claude.ai/artifact/abc?sk=k", "Tracker's new name - Claude"),
            ("https://claude.ai/artifact/abc?sk=other", "Claude Artifact"),
        ])
        #expect(ChromeHistory.title(for: artifact, root: profiles.root) == "Tracker's new name")
    }

    @Test func findsGoogleDocsTitles() throws {
        defer { profiles.remove() }
        try profiles.addProfile("Default", visits: [
            ("https://docs.google.com/document/d/abc/edit?tab=t.0", "Roadmap - Google Docs"),
            ("https://docs.google.com/spreadsheets/d/abc/edit", "A sheet - Google Sheets"),
            ("https://docs.google.com/document/d/abcdef/edit", "Another doc - Google Docs"),
            ("https://docs.google.com/document/u/1/d/abc/edit#heading=h.1", "Access Denied"),
        ])
        #expect(ChromeHistory.title(for: doc, root: profiles.root) == "Roadmap")
    }

    @Test func searchesEveryProfile() throws {
        defer { profiles.remove() }
        try profiles.addProfile("Default", visits: [("https://claude.ai/artifact/other", "Other")])
        try profiles.addProfile("Profile 2", visits: [("https://claude.ai/artifact/abc", "Tracker")])
        try profiles.addProfile("System Profile", visits: [("https://claude.ai/artifact/abc", "Ignored")])
        #expect(ChromeHistory.historyFiles(in: profiles.root).map { $0.deletingLastPathComponent().lastPathComponent }
            == ["Default", "Profile 2"])
        #expect(ChromeHistory.title(for: artifact, root: profiles.root) == "Tracker")
    }

    @Test func returnsNilWhenUnknownOrUnreadable() throws {
        defer { profiles.remove() }
        #expect(ChromeHistory.title(for: artifact, root: profiles.root) == nil)

        try profiles.addProfile("Default", visits: [("https://claude.ai/artifact/other", "Other")])
        let broken = profiles.root.appendingPathComponent("Profile 1")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: broken.appendingPathComponent("History"))
        #expect(ChromeHistory.title(for: artifact, root: profiles.root) == nil)
    }
}

@Suite("PageTitle")
struct PageTitleTests {
    let link = PageLink.parse("https://docs.google.com/document/d/abc/edit?tab=t.0")!
    let docURL = URL(string: "https://docs.google.com/document/d/abc/edit?tab=t.0")
    let page = Data(#"""
        <html><head><title>Q&amp;A Plan - Google Documenten</title>
        <meta property="og:title" content="Q&amp;A &quot;Plan&quot; &#39;26 &#x2014; draft"><meta property="og:type" content="article">
        </head></html>
        """#.utf8)

    @Test func prefersChromesHistory() throws {
        let title = try PageTitle.fetch(
            link, history: { _ in "From history" }, web: { _ in Issue.record("should not be called"); return "" })
        #expect(title == "From history")
    }

    @Test func fallsBackToFetchingThePage() throws {
        #expect(try PageTitle.fetch(link, history: { _ in nil }, web: { _ in "From the web" }) == "From the web")
        #expect(throws: PageTitleError.notFound("HTTP 401")) {
            try PageTitle.fetch(link, history: { _ in nil }, web: { _ in throw PageTitleError.notFound("HTTP 401") })
        }
    }

    @Test func readsTheTitleFromAFetchedPage() throws {
        #expect(try PageTitle.title(for: link, page: page, status: 200, finalURL: docURL) == #"Q&A "Plan" '26 — draft"#)
        // Without `og:title`, the `<title>` is used and the site's suffix stripped.
        #expect(try PageTitle.title(
            for: link, page: Data("<TITLE>Roadmap - Google Docs</TITLE>".utf8), status: 200, finalURL: docURL) == "Roadmap")
    }

    @Test func rejectsPagesThatAreNotThePage() {
        // Restricted to an organisation.
        #expect(throws: PageTitleError.notFound("HTTP 401")) {
            try PageTitle.title(for: link, page: Data(), status: 401, finalURL: docURL)
        }
        // Redirected to the sign-in page, which answers 200.
        #expect(throws: PageTitleError.notFound("redirected to accounts.google.com")) {
            try PageTitle.title(
                for: link, page: page, status: 200, finalURL: URL(string: "https://accounts.google.com/v3/signin/identifier"))
        }
        #expect(throws: PageTitleError.notFound("page has no title")) {
            try PageTitle.title(for: link, page: Data("<title>Google Docs</title>".utf8), status: 200, finalURL: docURL)
        }
        #expect(throws: PageTitleError.notFound("page has no title")) {
            try PageTitle.title(
                for: link, page: Data(#"<meta property="og:title" content="Google Docs">"#.utf8), status: 200, finalURL: docURL)
        }
        #expect(throws: PageTitleError.notFound("page has no title")) {
            try PageTitle.title(for: link, page: Data("<html></html>".utf8), status: 200, finalURL: docURL)
        }
    }

    @Test func unescapesEntities() {
        #expect(PageTitle.unescape("a &amp;amp; b &lt;c&gt; &#233; &bogus; &#xZZ;") == "a &amp; b <c> é &bogus; &#xZZ;")
    }
}

@Suite("ClipboardWatcher pages", .serialized)
@MainActor
struct ClipboardWatcherPageTests {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("github-pr-richlinks-test-\(UUID().uuidString)"))
    let artifactURL = "https://claude.ai/artifact/T1LYkmCE7aXds8iHA4Lw8d?sk=oT0M_yWo0rurOEQxqc4JuA"
    let docURL = "https://docs.google.com/document/d/abc/edit?tab=t.0"

    func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func makeWatcher(title: @escaping ClipboardWatcher.PageTitleFetcher) -> ClipboardWatcher {
        ClipboardWatcher(
            pasteboard: pasteboard,
            fetch: { _ in Issue.record("PR fetch should not be called"); throw GitHubError.emptyTitle },
            fetchPageTitle: title
        )
    }

    @Test func rewritesPageURLsWithHTMLAndPlainText() async throws {
        let watcher = makeWatcher { link in link.site.name == "Claude artifact" ? "AI Task Force Tracker" : "Roadmap" }

        copy(artifactURL)
        await (try #require(watcher.tick())).value
        #expect(pasteboard.string(forType: .html)
            == #":claude: <a href="\#(artifactURL)">AI Task Force Tracker</a>"#)
        #expect(pasteboard.string(forType: .string) == artifactURL)
        #expect(watcher.tick() == nil)

        copy(docURL)
        await (try #require(watcher.tick())).value
        #expect(pasteboard.string(forType: .html) == #":google: <a href="\#(docURL)">Roadmap</a>"#)
        #expect(pasteboard.string(forType: .string) == docURL)
        pasteboard.releaseGlobally()
    }

    @Test func leavesPasteboardAloneWhenTitleIsUnknown() async throws {
        let watcher = makeWatcher { _ in throw PageTitleError.notFound("HTTP 401") }
        copy(docURL)
        await watcher.tick()?.value

        #expect(pasteboard.string(forType: .string) == docURL)
        #expect(pasteboard.string(forType: .html) == nil)
        pasteboard.releaseGlobally()
    }
}
