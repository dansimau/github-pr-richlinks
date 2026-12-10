# github-pr-richlinks

[![Coded with Claude Code](https://vibecoded.fyi/badges/flat/agents/claude-code.svg)](https://vibecoded.fyi/)

A small macOS daemon that watches the clipboard for GitHub pull request URLs
(and Claude artifact and Google Docs URLs) and rewrites them as rich links. Copy

    https://github.com/org/repo/pull/123

and the clipboard becomes:

| Pasteboard type        | Content                                                                      |
| ---------------------- | ---------------------------------------------------------------------------- |
| `public.html`          | `:pull-request: (repo) <a href="https://github.com/org/repo/pull/123">Title [+52 -20]</a>` |
| `public.utf8-plain-text` | `https://github.com/org/repo/pull/123`                                     |

Rich-text destinations (Slack, Notes, Google Docs, Mail) paste the titled link
with the diff stats; plain-text destinations (terminals, editors, URL bars)
still get the raw URL.

### Other sites

Page links on a few other sites get the same treatment, with the site's emoji
and the page's title:

| Copied URL | Rich-text paste |
| ---------- | --------------- |
| `https://claude.ai/artifact/T1LYkmCE7aXds8iHA4Lw8d?sk=…` | `:claude: <a href="…">AI Task Force Tracker</a>` |
| `https://docs.google.com/document/d/195j9…/edit?tab=t.0` (also Sheets and Slides) | `:google: <a href="…">Docs API Quickstart</a>` |

The title is found the same way for every site:

1. **Google Chrome's browsing history.** Chrome records the title of every
   page it shows, so any page you have opened in Chrome (in any profile) has
   its title there, including pages that need your login. The title is the one
   Chrome last saw, so a since-renamed page gets its old name. Chrome saves
   history every few seconds, so a page opened for the first time a moment ago
   may not be there yet.
2. **Fetching the page**, without credentials, and reading its `og:title` or
   `<title>`. This works for public pages only, e.g. a Google Doc shared with
   "anyone with the link". Claude artifacts never serve their title this way.

If neither yields a title, the clipboard is left as the plain URL.

A site is one entry in `Site.all` (`Sources/GitHubPRRichLinks/Site.swift`):
its emoji, a URL pattern whose capture groups identify the page, the suffix
the site appends to browser titles (` - Google Docs`), and titles to ignore
(placeholders and error pages).

## Requirements

- macOS 13+
- Swift toolchain (Xcode or Command Line Tools)
- [GitHub CLI](https://cli.github.com) (`gh`), authenticated via `gh auth login`
  or `GITHUB_TOKEN`. Looked up on `PATH`, then `/opt/homebrew/bin` and `/usr/local/bin`.
- Google Chrome, for links to pages that are not public (its history is only read, Chrome need not be running)

## Usage

```sh
swift build
.build/debug/github-pr-richlinks            # poll every 500ms, log to stderr
.build/debug/github-pr-richlinks --verbose  # also log unrecognised clipboard changes
.build/debug/github-pr-richlinks --interval 1
.build/debug/github-pr-richlinks render https://github.com/cli/cli/pull/1   # print HTML and exit
```

## Tests

```sh
swift test
```

## Run at login

```sh
make install   # builds release, installs to ~/.local/bin and ~/Library/LaunchAgents
make start     # launchctl bootstrap
make log       # tail ~/Library/Logs/github-pr-richlinks/github-pr-richlinks.log
make stop / make restart / make uninstall
```

Set `PREFIX` to install elsewhere, e.g. `make install PREFIX=/usr/local`.

If you previously used the Maccy trigger from `github-pr.sh`, disable it
first; otherwise both will rewrite the clipboard and Maccy's version (without
the plain-text URL or diff stats) wins the race.
