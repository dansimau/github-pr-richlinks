import Foundation
import Testing
@testable import GitHubPRRichLinks

@Suite("Site")
struct SiteTests {
    let artifactURL = "https://claude.ai/artifact/T1LYkmCE7aXds8iHA4Lw8d?sk=oT0M_yWo0rurOEQxqc4JuA"
    let docURL = "https://docs.google.com/document/d/195j9eDD3ccgjQRttHhJPymLJUCOUjs-jmwTrekvdjFE/edit?tab=t.0#heading=h.abc"

    @Test func parsesArtifactURLs() throws {
        let link = try #require(PageLink.parse(" \(artifactURL)\n"))
        #expect(link.site.name == "Claude artifact")
        #expect(link.originalURL == artifactURL)
        #expect(link.key == ["T1LYkmCE7aXds8iHA4Lw8d"])
        #expect(PageLink.parse("https://claude.ai/artifact/abc")?.key == ["abc"])
        #expect(PageLink.parse("https://claude.ai/code/artifact/0a1b-2c3d/")?.key == ["0a1b-2c3d"])
    }

    @Test func parsesGoogleDocsURLs() throws {
        let link = try #require(PageLink.parse(docURL))
        #expect(link.site.name == "Google Docs file")
        #expect(link.key == ["document", "195j9eDD3ccgjQRttHhJPymLJUCOUjs-jmwTrekvdjFE"])
        #expect(PageLink.parse("https://docs.google.com/document/d/abc")?.key == ["document", "abc"])
        #expect(PageLink.parse("https://docs.google.com/document/u/1/d/abc/edit")?.key == ["document", "abc"])
        #expect(PageLink.parse("https://docs.google.com/spreadsheets/d/abc/edit?gid=0#gid=0")?.key == ["spreadsheets", "abc"])
        #expect(PageLink.parse("https://docs.google.com/presentation/d/abc/edit#slide=id.p")?.key == ["presentation", "abc"])
    }

    @Test(arguments: [
        "https://claude.ai/chat/T1LYkmCE7aXds8iHA4Lw8d",
        "https://claude.ai/artifact/",
        "https://example.com/artifact/abc",
        "http://claude.ai/artifact/abc",
        "see https://claude.ai/artifact/abc",
        "https://claude.ai/artifact/abc and more",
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
        #expect(PageLink.parse(text) == nil)
    }

    @Test func matchesOtherURLsOfTheSamePage() throws {
        let artifact = try #require(PageLink.parse(artifactURL))
        #expect(artifact.matches(url: "https://claude.ai/artifact/T1LYkmCE7aXds8iHA4Lw8d"))
        #expect(artifact.matches(url: "https://claude.ai/artifact/T1LYkmCE7aXds8iHA4Lw8d/?org=x#top"))
        #expect(!artifact.matches(url: "https://claude.ai/artifact/somethingElse"))
        #expect(!artifact.matches(url: "https://claude.ai/new"))

        let doc = try #require(PageLink.parse("https://docs.google.com/document/d/abc/edit"))
        #expect(doc.matches(url: "https://docs.google.com/document/d/abc/edit?tab=t.0"))
        #expect(doc.matches(url: "https://docs.google.com/document/u/2/d/abc/preview"))
        #expect(!doc.matches(url: "https://docs.google.com/document/d/abcd/edit"))
        #expect(!doc.matches(url: "https://docs.google.com/spreadsheets/d/abc/edit"))
        #expect(!doc.matches(url: "https://accounts.google.com/v3/signin/identifier"))
    }

    @Test func cleansArtifactTitles() {
        let site = Site.claudeArtifacts
        #expect(site.clean(title: "AI Task Force Tracker") == "AI Task Force Tracker")
        #expect(site.clean(title: " AI Task Force Tracker - Claude\n") == "AI Task Force Tracker")
        #expect(site.clean(title: "AI Task Force Tracker | Claude") == "AI Task Force Tracker")
        #expect(site.clean(title: "Notes - Claude vs GPT") == "Notes - Claude vs GPT")
        for notAName in ["Claude Artifact", "Claude", "", "Page not found - Claude", "Just a moment...",
                         "claude.ai/artifact/abc", "https://claude.ai/artifact/abc"] {
            #expect(site.clean(title: notAName) == nil)
        }
    }

    @Test func cleansGoogleDocsTitles() {
        let site = Site.googleDocs
        #expect(site.clean(title: "Roadmap - Google Docs") == "Roadmap")
        #expect(site.clean(title: "Roadmap - Google Documenten") == "Roadmap")
        #expect(site.clean(title: "Budget - Google Sheets") == "Budget")
        #expect(site.clean(title: "Notes - Google Stuff - Google Docs") == "Notes - Google Stuff")
        #expect(site.clean(title: "Untitled document - Google Docs") == "Untitled document")
        #expect(site.clean(title: "Plan v1.2/final") == "Plan v1.2/final")
        for notAName in ["Google Docs", "", "Access Denied", "Page Not Found",
                         "docs.google.com/document/d/abc/edit", "https://docs.google.com/document/d/abc/edit"] {
            #expect(site.clean(title: notAName) == nil)
        }
    }

    @Test func rendersHTMLWithTheSitesEmoji() throws {
        #expect(RichLink.html(for: try #require(PageLink.parse(artifactURL)), title: "Q&A <Tracker>")
            == #":claude: <a href="\#(artifactURL)">Q&amp;A &lt;Tracker&gt;</a>"#)
        #expect(RichLink.html(for: try #require(PageLink.parse(docURL)), title: "Plan")
            == #":google: <a href="\#(docURL)">Plan</a>"#)
    }

    @Test func aNewSiteIsOneTableEntry() throws {
        let wiki = Site(
            name: "wiki page", emoji: ":book:",
            pattern: #/^https://wiki\.example\.com/pages/(\d+)(?:[/?#]\S*)?$/#, titleSuffix: #/ \| Wiki$/#)
        let link = try #require(PageLink.parse("https://wiki.example.com/pages/42/edit", sites: Site.all + [wiki]))
        #expect(link.key == ["42"])
        #expect(link.matches(url: "https://wiki.example.com/pages/42?version=3"))
        #expect(RichLink.html(for: link, title: try #require(wiki.clean(title: "Onboarding | Wiki")))
            == #":book: <a href="https://wiki.example.com/pages/42/edit">Onboarding</a>"#)
    }
}
