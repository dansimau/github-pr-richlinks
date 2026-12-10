import AppKit
import Foundation
import Testing
@testable import GitHubPRRichLinks

@Suite("GoogleDocLink")
struct GoogleDocLinkTests {
    let url = "https://docs.google.com/document/d/195j9eDD3ccgjQRttHhJPymLJUCOUjs-jmwTrekvdjFE/edit?tab=t.0#heading=h.abc"

    @Test func parsesEditorURLs() throws {
        let link = try #require(GoogleDocLink.parse(" \(url)\n"))
        #expect(link == GoogleDocLink(
            originalURL: url, kind: "document", id: "195j9eDD3ccgjQRttHhJPymLJUCOUjs-jmwTrekvdjFE"))
        #expect(link.canonicalURL
            == "https://docs.google.com/document/d/195j9eDD3ccgjQRttHhJPymLJUCOUjs-jmwTrekvdjFE/edit")

        #expect(GoogleDocLink.parse("https://docs.google.com/document/d/abc")?.id == "abc")
        #expect(GoogleDocLink.parse("https://docs.google.com/document/u/1/d/abc/edit")?.id == "abc")
        #expect(GoogleDocLink.parse("https://docs.google.com/spreadsheets/d/abc/edit?gid=0#gid=0")?.kind == "spreadsheets")
        #expect(GoogleDocLink.parse("https://docs.google.com/presentation/d/abc/edit#slide=id.p")?.kind == "presentation")
    }

    @Test(arguments: [
        "https://docs.google.com/document/u/0/",
        "https://docs.google.com/document/d/",
        "https://docs.google.com/document/d/e/2PACX-1vQ/pub",
        "https://docs.google.com/forms/d/abc/edit",
        "https://drive.google.com/file/d/abc/view",
        "https://example.com/document/d/abc",
        "http://docs.google.com/document/d/abc",
        "see https://docs.google.com/document/d/abc",
        "https://docs.google.com/document/d/abc and more",
    ])
    func rejectsOtherText(text: String) {
        #expect(GoogleDocLink.parse(text) == nil)
    }

    @Test func matchesTabsShowingTheSameFile() throws {
        let link = try #require(GoogleDocLink.parse("https://docs.google.com/document/d/abc/edit"))
        #expect(link.matches(tabURL: "https://docs.google.com/document/d/abc/edit?tab=t.0"))
        #expect(link.matches(tabURL: "https://docs.google.com/document/u/2/d/abc/preview"))
        #expect(!link.matches(tabURL: "https://docs.google.com/document/d/abcd/edit"))
        #expect(!link.matches(tabURL: "https://docs.google.com/spreadsheets/d/abc/edit"))
        #expect(!link.matches(tabURL: "https://accounts.google.com/v3/signin/identifier"))
    }

    @Test func rendersHTML() throws {
        let link = try #require(GoogleDocLink.parse(url))
        #expect(RichLink.html(for: link, title: "Q&A <Plan>")
            == #":google: <a href="\#(url)">Q&amp;A &lt;Plan&gt;</a>"#)
    }
}

@Suite("GoogleDocs")
struct GoogleDocsTests {
    let link = GoogleDocLink(originalURL: "https://docs.google.com/document/d/abc/edit", kind: "document", id: "abc")
    let docURL = URL(string: "https://docs.google.com/document/d/abc/edit")
    let page = Data(#"""
        <html><head><title>Q&amp;A Plan - Google Documenten</title>
        <meta property="og:title" content="Q&amp;A &quot;Plan&quot; &#39;26 &#x2014; draft"><meta property="og:type" content="article">
        </head></html>
        """#.utf8)

    @Test func readsTheTitleFromAPublicPage() throws {
        #expect(try GoogleDocs.title(fromPage: page, status: 200, finalURL: docURL) == #"Q&A "Plan" '26 — draft"#)
    }

    @Test func rejectsPagesThatAreNotTheDocument() {
        // Restricted to an organisation.
        #expect(throws: GoogleDocError.notPublic("HTTP 401")) {
            try GoogleDocs.title(fromPage: Data(), status: 401, finalURL: docURL)
        }
        // Redirected to the sign-in page, which answers 200.
        #expect(throws: GoogleDocError.notPublic("redirected to accounts.google.com")) {
            try GoogleDocs.title(
                fromPage: page, status: 200, finalURL: URL(string: "https://accounts.google.com/v3/signin/identifier"))
        }
        #expect(throws: GoogleDocError.notPublic("page has no title")) {
            try GoogleDocs.title(fromPage: Data("<title>Google Docs</title>".utf8), status: 200, finalURL: docURL)
        }
        #expect(throws: GoogleDocError.notPublic("page has no title")) {
            try GoogleDocs.title(
                fromPage: Data(#"<meta property="og:title" content="Google Docs">"#.utf8), status: 200, finalURL: docURL)
        }
    }

    @Test func unescapesEntities() {
        #expect(GoogleDocs.unescape("a &amp;amp; b &lt;c&gt; &#233; &bogus; &#xZZ;") == "a &amp; b <c> é &bogus; &#xZZ;")
    }

    @Test func cleansTabTitles() {
        #expect(GoogleDocs.clean(tabTitle: "Roadmap - Google Docs") == "Roadmap")
        #expect(GoogleDocs.clean(tabTitle: "Roadmap - Google Documenten") == "Roadmap")
        #expect(GoogleDocs.clean(tabTitle: "Budget - Google Sheets") == "Budget")
        #expect(GoogleDocs.clean(tabTitle: "Notes - Google Stuff - Google Docs") == "Notes - Google Stuff")
        #expect(GoogleDocs.clean(tabTitle: "Untitled document - Google Docs") == "Untitled document")
        #expect(GoogleDocs.clean(tabTitle: "Google Docs") == nil)
        #expect(GoogleDocs.clean(tabTitle: "https://docs.google.com/document/d/abc/edit") == nil)
        #expect(GoogleDocs.clean(tabTitle: "") == nil)
        #expect(GoogleDocs.clean(tabTitle: "docs.google.com/document/d/abc/edit") == nil)
        #expect(GoogleDocs.clean(tabTitle: "Access Denied") == nil)
        #expect(GoogleDocs.clean(tabTitle: "Page Not Found") == nil)
    }

    @Test func picksTheMatchingTab() throws {
        let tabs: [ChromeTabs.Tab] = [
            .init(url: "https://docs.google.com/document/d/other/edit", title: "Other - Google Docs"),
            .init(url: "https://docs.google.com/document/d/abc/edit", title: "Google Docs"),
            .init(url: "https://docs.google.com/document/u/0/d/abc/edit?tab=t.0", title: "Roadmap - Google Docs"),
        ]
        #expect(try ChromeTabs.title(for: link, in: tabs) == "Roadmap")
    }

    @Test func reportsMissingOrUnloadedTabs() {
        #expect(throws: GoogleDocError.tabNotFound) {
            try ChromeTabs.title(for: link, in: [.init(url: "https://docs.google.com/document/d/other/edit", title: "Other")])
        }
        #expect(throws: GoogleDocError.titleNotLoaded) {
            try ChromeTabs.title(for: link, in: [.init(url: "https://docs.google.com/document/d/abc/edit", title: "Google Docs")])
        }
    }
}

@Suite("ClipboardWatcher Google Docs", .serialized)
@MainActor
struct ClipboardWatcherGoogleDocTests {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("github-pr-richlinks-test-\(UUID().uuidString)"))
    let url = "https://docs.google.com/document/d/abc/edit?tab=t.0"

    func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func makeWatcher(title: @escaping ClipboardWatcher.DocTitleFetcher) -> ClipboardWatcher {
        ClipboardWatcher(
            pasteboard: pasteboard,
            fetch: { _ in Issue.record("PR fetch should not be called"); throw GitHubError.emptyTitle },
            fetchArtifactTitle: { _ in Issue.record("artifact fetch should not be called"); throw ArtifactError.tabNotFound },
            fetchDocTitle: title
        )
    }

    @Test func rewritesDocURLWithHTMLAndPlainText() async throws {
        let watcher = makeWatcher { link in
            #expect(link.id == "abc")
            return "Roadmap"
        }
        copy(url)
        await (try #require(watcher.tick())).value

        #expect(pasteboard.string(forType: .html) == #":google: <a href="\#(url)">Roadmap</a>"#)
        #expect(pasteboard.string(forType: .string) == url)
        #expect(watcher.tick() == nil)
        pasteboard.releaseGlobally()
    }

    @Test func leavesPasteboardAloneWhenTitleIsUnknown() async throws {
        let watcher = makeWatcher { _ in throw GoogleDocError.tabNotFound }
        copy(url)
        await watcher.tick()?.value

        #expect(pasteboard.string(forType: .string) == url)
        #expect(pasteboard.string(forType: .html) == nil)
        pasteboard.releaseGlobally()
    }
}
