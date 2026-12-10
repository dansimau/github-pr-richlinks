import Foundation
import SQLite3

/// Looks up page titles in Google Chrome's browsing history.
///
/// Chrome records the title of every page it has shown, so a page that was opened
/// at some point can be titled without a tab being open now.
public enum ChromeHistory {
    public static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Google/Chrome")

    /// Returns the most recently recorded title for the page across every Chrome profile under `root`.
    public static func title(for link: PageLink, root: URL = defaultRoot) -> String? {
        for file in historyFiles(in: root) {
            do {
                if let title = try title(for: link, historyFile: file) { return title }
            } catch {
                Log.debug("could not read \(file.path): \(error)")
            }
        }
        return nil
    }

    /// The `History` database of each profile directory (`Default`, `Profile 1`, …).
    static func historyFiles(in root: URL) -> [URL] {
        let profiles = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return profiles
            .filter { $0.lastPathComponent == "Default" || $0.lastPathComponent.hasPrefix("Profile ") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { $0.appendingPathComponent("History") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func title(for link: PageLink, historyFile: URL) throws -> String? {
        // Chrome holds a lock on the database while it runs. `immutable=1` reads it without
        // taking locks; a read that races one of Chrome's writes fails or misses the newest
        // rows, which is no worse than the title not being in the history.
        var components = URLComponents(url: historyFile, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "immutable", value: "1")]
        guard let uri = components?.string else { return nil }

        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            throw HistoryError(db)
        }

        // The range on `url` is `LIKE '<prefix>%'` written so that it uses the index:
        // U+10FFFF sorts after anything that can follow the prefix.
        let sql = """
            SELECT url, title FROM urls
            WHERE url >= ?1 AND url < ?1 || char(1114111) AND instr(url, ?2) > 0
            ORDER BY last_visit_time DESC
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw HistoryError(db) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, link.origin, -1, transient)
        // The longest part of the page's identity narrows the rows; `matches` decides.
        sqlite3_bind_text(statement, 2, link.key.max { $0.count < $1.count } ?? "", -1, transient)

        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let url = sqlite3_column_text(statement, 0), let title = sqlite3_column_text(statement, 1),
                      link.matches(url: String(cString: url)),
                      let cleaned = link.site.clean(title: String(cString: title))
                else { continue }
                return cleaned
            case SQLITE_DONE:
                return nil
            default:
                throw HistoryError(db)
            }
        }
    }

    struct HistoryError: Error, CustomStringConvertible {
        let description: String

        init(_ db: OpaquePointer?) {
            description = db.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
        }
    }
}
