import Foundation
import SQLite3

/// Looks up page titles in Google Chrome's browsing history.
///
/// Chrome records the title of every page it has shown, so a page that was opened
/// at some point can be titled without a tab being open now.
public enum ChromeHistory {
    public static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Google/Chrome")

    /// What to look for: visited URLs that start with `urlPrefix`, contain `id` and satisfy
    /// `matches`. `clean` turns a recorded tab title into the page's name, or nil to skip it.
    struct Query {
        let urlPrefix: String
        let id: String
        let matches: (String) -> Bool
        let clean: (String) -> String?
    }

    /// Returns the most recently recorded title for `link` across every Chrome profile under `root`.
    public static func title(for link: ArtifactLink, root: URL = defaultRoot) -> String? {
        title(
            for: Query(urlPrefix: "https://claude.ai/", id: link.id, matches: link.matches(tabURL:), clean: ChromeTabs.clean),
            root: root)
    }

    static func title(for query: Query, root: URL) -> String? {
        for file in historyFiles(in: root) {
            do {
                if let title = try title(for: query, historyFile: file) { return title }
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

    static func title(for query: Query, historyFile: URL) throws -> String? {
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
        sqlite3_bind_text(statement, 1, query.urlPrefix, -1, transient)
        sqlite3_bind_text(statement, 2, query.id, -1, transient)

        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                guard let url = sqlite3_column_text(statement, 0), let title = sqlite3_column_text(statement, 1),
                      query.matches(String(cString: url)),
                      let cleaned = query.clean(String(cString: title))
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
