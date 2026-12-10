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
    let link = ArtifactLink(originalURL: "https://claude.ai/artifact/abc?sk=k", id: "abc")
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
        #expect(ChromeHistory.title(for: link, root: profiles.root) == "Tracker's new name")
    }

    @Test func searchesEveryProfile() throws {
        defer { profiles.remove() }
        try profiles.addProfile("Default", visits: [("https://claude.ai/artifact/other", "Other")])
        try profiles.addProfile("Profile 2", visits: [("https://claude.ai/artifact/abc", "Tracker")])
        try profiles.addProfile("System Profile", visits: [("https://claude.ai/artifact/abc", "Ignored")])
        #expect(ChromeHistory.historyFiles(in: profiles.root).map { $0.deletingLastPathComponent().lastPathComponent }
            == ["Default", "Profile 2"])
        #expect(ChromeHistory.title(for: link, root: profiles.root) == "Tracker")
    }

    @Test func findsGoogleDocsTitles() throws {
        defer { profiles.remove() }
        let doc = GoogleDocLink(originalURL: "https://docs.google.com/document/d/abc/edit", kind: "document", id: "abc")
        try profiles.addProfile("Default", visits: [
            ("https://docs.google.com/document/d/abc/edit?tab=t.0", "Roadmap - Google Docs"),
            ("https://docs.google.com/spreadsheets/d/abc/edit", "A sheet - Google Sheets"),
            ("https://docs.google.com/document/d/abcdef/edit", "Another doc - Google Docs"),
            ("https://docs.google.com/document/u/1/d/abc/edit#heading=h.1", "Access Denied"),
        ])
        #expect(ChromeHistory.title(for: doc, root: profiles.root) == "Roadmap")
    }

    @Test func returnsNilWhenUnknownOrUnreadable() throws {
        defer { profiles.remove() }
        #expect(ChromeHistory.title(for: link, root: profiles.root) == nil)

        try profiles.addProfile("Default", visits: [("https://claude.ai/artifact/other", "Other")])
        let broken = profiles.root.appendingPathComponent("Profile 1")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: broken.appendingPathComponent("History"))
        #expect(ChromeHistory.title(for: link, root: profiles.root) == nil)
    }
}

@Suite("ArtifactTitle")
struct ArtifactTitleTests {
    let link = ArtifactLink(originalURL: "https://claude.ai/artifact/abc", id: "abc")
    let unused: ArtifactTitle.Source = { _ in Issue.record("should not be called"); return "unused" }

    @Test func prefersTheOpenTab() throws {
        let title = try ArtifactTitle.fetch(
            link, openTab: { _ in "From tab" }, history: { _ in Issue.record("should not be called"); return nil },
            backgroundWindow: unused)
        #expect(title == "From tab")
    }

    @Test func fallsBackToHistory() throws {
        let title = try ArtifactTitle.fetch(
            link, openTab: { _ in throw ArtifactError.tabNotFound }, history: { _ in "From history" },
            backgroundWindow: unused)
        #expect(title == "From history")
    }

    @Test func fallsBackToABackgroundWindow() throws {
        let title = try ArtifactTitle.fetch(
            link, openTab: { _ in throw ArtifactError.chromeFailed("denied") }, history: { _ in nil },
            backgroundWindow: { _ in "From window" })
        #expect(title == "From window")
    }

    @Test func throwsTheLastErrorWhenNothingHasTheTitle() {
        #expect(throws: ArtifactError.chromeNotRunning) {
            try ArtifactTitle.fetch(
                link, openTab: { _ in throw ArtifactError.tabNotFound }, history: { _ in nil },
                backgroundWindow: { _ in throw ArtifactError.chromeNotRunning })
        }
    }
}

@Suite("GoogleDocs title sources")
struct GoogleDocsTitleSourceTests {
    let link = GoogleDocLink(originalURL: "https://docs.google.com/document/d/abc/edit", kind: "document", id: "abc")
    let unused: GoogleDocs.Source = { _ in Issue.record("should not be called"); return "unused" }
    let noHistory: (GoogleDocLink) -> String? = { _ in Issue.record("should not be called"); return nil }

    @Test func prefersThePublicPage() throws {
        let title = try GoogleDocs.title(
            for: link, publicPage: { _ in "Public" }, openTab: unused, history: noHistory, backgroundWindow: unused)
        #expect(title == "Public")
    }

    @Test func fallsBackToTabThenHistoryThenBackgroundWindow() throws {
        let notPublic: GoogleDocs.Source = { _ in throw GoogleDocError.notPublic("HTTP 401") }
        let noTab: GoogleDocs.Source = { _ in throw GoogleDocError.tabNotFound }

        #expect(try GoogleDocs.title(
            for: link, publicPage: notPublic, openTab: { _ in "From tab" }, history: noHistory,
            backgroundWindow: unused) == "From tab")
        #expect(try GoogleDocs.title(
            for: link, publicPage: notPublic, openTab: noTab, history: { _ in "From history" },
            backgroundWindow: unused) == "From history")
        #expect(try GoogleDocs.title(
            for: link, publicPage: notPublic, openTab: noTab, history: { _ in nil },
            backgroundWindow: { _ in "From window" }) == "From window")
        #expect(throws: GoogleDocError.noUsableTitle("Page Not Found")) {
            try GoogleDocs.title(
                for: link, publicPage: notPublic, openTab: noTab, history: { _ in nil },
                backgroundWindow: { _ in throw GoogleDocError.noUsableTitle("Page Not Found") })
        }
    }
}
