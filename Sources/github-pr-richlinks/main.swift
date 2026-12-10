import AppKit
import Foundation
import GitHubPRRichLinks

let usage = """
usage: github-pr-richlinks [--interval SECONDS] [--verbose]
       github-pr-richlinks render URL
       github-pr-richlinks --help

Watches the clipboard for GitHub pull request, Claude artifact and Google Docs
URLs. When one is copied, the clipboard is rewritten so that rich-text contexts
get
  :pull-request: (repo) <a href="URL">Title [+added -removed]</a>
  :claude: <a href="URL">Artifact title</a>
  :google: <a href="URL">Document title</a>
while plain-text contexts still get the raw URL. Artifact titles are read from
the Google Chrome tab that has the artifact open, else from Chrome's history,
else by loading the artifact in a hidden Chrome window. Google Docs titles are
read the same way, so they work for files that are not readable without signing in.

Options:
  --interval SECONDS  Poll interval (default 0.5)
  --verbose, -v       Log every clipboard change, not just recognised URLs
  render URL          Look up the PR, artifact or doc and print the HTML fragment, then exit
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("github-pr-richlinks: \(message)\n".data(using: .utf8)!)
    exit(1)
}

var interval: TimeInterval = 0.5
var renderURL: String?

var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let arg = args.removeFirst()
    switch arg {
    case "--help", "-h":
        print(usage)
        exit(0)
    case "--verbose", "-v":
        Log.verbose = true
    case "--interval":
        guard !args.isEmpty, let value = TimeInterval(args.removeFirst()), value > 0 else {
            fail("--interval requires a positive number of seconds")
        }
        interval = value
    case "render":
        guard !args.isEmpty else { fail("render requires a URL") }
        renderURL = args.removeFirst()
    default:
        fail("unknown argument '\(arg)'\n\n\(usage)")
    }
}

if let renderURL {
    do {
        if let link = PRLink.parse(renderURL) {
            print(RichLink.html(for: link, info: try GitHub.fetch(link)))
        } else if let link = ArtifactLink.parse(renderURL) {
            print(RichLink.html(for: link, title: try ArtifactTitle.fetch(link)))
        } else if let link = GoogleDocLink.parse(renderURL) {
            print(RichLink.html(for: link, title: try GoogleDocs.title(for: link)))
        } else {
            fail("not a GitHub PR, Claude artifact or Google Docs URL: \(renderURL)")
        }
        exit(0)
    } catch {
        fail("\(error)")
    }
}

let watcher = MainActor.assumeIsolated { ClipboardWatcher(interval: interval) }
MainActor.assumeIsolated { watcher.start() }

signal(SIGINT) { _ in exit(0) }
signal(SIGTERM) { _ in exit(0) }

RunLoop.main.run()
