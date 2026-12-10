import AppKit
import Foundation

/// Loads a page in a hidden Google Chrome window to read its title.
///
/// The window belongs to the running Chrome, so the page loads with the user's signed-in
/// sessions. Chrome has no way to create a window without coming to the front and showing
/// it once a page loads, so the window is one pixel in a screen corner, hidden again
/// straight away, and the app that was in front is reactivated.
public enum ChromeBackgroundWindow {
    public static let defaultTimeout: TimeInterval = 10
    static let pollInterval: TimeInterval = 0.25

    /// Opens `url` in a new hidden window and returns the window's id, or nothing if Chrome
    /// is not running (asking that way does not launch it).
    static let openScript = """
        on run argv
            if application id "\(ChromeTabs.bundleIdentifier)" is not running then return ""
            tell application id "\(ChromeTabs.bundleIdentifier)"
                -- Chrome moves the window up to the bottom edge of the screen.
                set w to make new window with properties {visible:false, bounds:{0, 20000, 1, 20001}}
                try
                    set URL of active tab of w to item 1 of argv
                    set visible of w to false
                on error message number code
                    close w
                    error message number code
                end try
                return id of w
            end tell
        end run
        """

    /// Waits for the window's tab to get a title other than the given placeholders, closes
    /// the window and returns the tab's last URL and title on separate lines. Until a page
    /// has a title Chrome shows its URL without the scheme, which always contains a `/`.
    static let waitScript = """
        on run argv
            set polls to (item 2 of argv) as integer
            set loadingPrefix to item 3 of argv
            set placeholders to items 4 thru -1 of argv
            tell application id "\(ChromeTabs.bundleIdentifier)"
                set w to window id ((item 1 of argv) as integer)
                set tabTitle to ""
                set tabURL to ""
                try
                    repeat polls times
                        delay \(pollInterval)
                        set tabTitle to title of active tab of w
                        set tabURL to URL of active tab of w
                        if not (loading of active tab of w) and tabTitle is not in placeholders and tabTitle does not start with loadingPrefix then exit repeat
                    end repeat
                end try
                try
                    close w
                end try
                return tabURL & linefeed & tabTitle
            end tell
        end run
        """

    public static func title(for link: ArtifactLink, timeout: TimeInterval = defaultTimeout) throws -> String {
        let tab = try load(link.originalURL, placeholders: ChromeTabs.placeholders, timeout: timeout)
        guard link.matches(tabURL: tab.url), let title = ChromeTabs.clean(tab.title) else {
            throw ArtifactError.noUsableTitle(tab.title)
        }
        return title
    }

    /// Loads `url` in a hidden window and returns where the tab ended up (after redirects)
    /// and its title, once that is something other than `placeholders` or the timeout passes.
    static func load(_ url: String, placeholders: Set<String>, timeout: TimeInterval) throws -> ChromeTabs.Tab {
        let frontmost = NSWorkspace.shared.frontmostApplication

        let windowID = try runAppleScript(openScript, arguments: [url], timeout: timeout)
        guard !windowID.isEmpty else { throw ArtifactError.chromeNotRunning }
        if let frontmost, frontmost.bundleIdentifier != ChromeTabs.bundleIdentifier {
            frontmost.activate()
        }

        let polls = max(1, Int(timeout / pollInterval))
        let loadingPrefix = (URL(string: url)?.host ?? "") + "/"
        let output = try runAppleScript(
            waitScript,
            arguments: [windowID, String(polls), loadingPrefix] + placeholders.sorted(),
            // The script gives up by itself; this only catches Chrome not answering at all.
            timeout: timeout * 2
        )
        let lines = output.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        return ChromeTabs.Tab(url: String(lines[0]), title: lines.count > 1 ? String(lines[1]) : "")
    }

    static func runAppleScript(_ script: String, arguments: [String], timeout: TimeInterval) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, "--"] + arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        try process.run()

        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)

        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()

        guard process.terminationReason == .exit else {
            throw ArtifactError.chromeFailed("Google Chrome did not answer in time")
        }
        guard process.terminationStatus == 0 else {
            let detail = String(data: errData, encoding: .utf8) ?? ""
            throw ArtifactError.chromeFailed(
                detail.contains("-1743")
                    ? ChromeTabs.notAllowedMessage
                    : detail.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return (String(data: outData, encoding: .utf8) ?? "").trimmingCharacters(in: .newlines)
    }
}
