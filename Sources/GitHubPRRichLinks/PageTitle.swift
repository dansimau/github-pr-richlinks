import Foundation

public enum PageTitleError: Error, Equatable, CustomStringConvertible {
    case notFound(String)

    public var description: String {
        switch self {
        case .notFound(let detail):
            return "title unknown: page is not in Google Chrome's history and could not be fetched (\(detail))"
        }
    }
}

/// Finds the title of a page on a known site.
public enum PageTitle {
    public static let defaultTimeout: TimeInterval = 10

    /// Returns the title Chrome last recorded for the page, which works for pages that need
    /// the user's login; failing that, fetches the page without credentials and reads its title.
    public static func fetch(
        _ link: PageLink,
        history: (PageLink) -> String? = { ChromeHistory.title(for: $0) },
        web: (PageLink) throws -> String = { try webTitle(for: $0) }
    ) throws -> String {
        if let title = history(link) { return title }
        Log.debug("\(link.site.name) is not in Chrome's history; fetching it")
        return try web(link)
    }

    /// Fetches the page without credentials and reads its title.
    public static func webTitle(for link: PageLink, timeout: TimeInterval = defaultTimeout) throws -> String {
        guard let url = URL(string: link.originalURL) else { throw PageTitleError.notFound("invalid URL") }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var result: Result<(Data, URLResponse), Error> = .failure(PageTitleError.notFound("no response"))
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: url) { data, response, error in
            if let data, let response {
                result = .success((data, response))
            } else if let error {
                result = .failure(PageTitleError.notFound(error.localizedDescription))
            }
            done.signal()
        }.resume()
        done.wait()

        let (data, response) = try result.get()
        return try title(
            for: link, page: data, status: (response as? HTTPURLResponse)?.statusCode, finalURL: response.url)
    }

    /// Extracts the title from a fetched page, rejecting error pages and redirects to
    /// another page (typically a sign-in form, which answers 200).
    static func title(for link: PageLink, page: Data, status: Int?, finalURL: URL?) throws -> String {
        guard status == 200 else { throw PageTitleError.notFound("HTTP \(status.map(String.init) ?? "?")") }
        guard let finalURL, link.matches(url: finalURL.absoluteString) else {
            throw PageTitleError.notFound("redirected to \(finalURL?.host ?? "?")")
        }
        guard let title = pageTitle(in: String(decoding: page, as: UTF8.self)).flatMap(link.site.clean(title:)) else {
            throw PageTitleError.notFound("page has no title")
        }
        return title
    }

    private static let ogTitle = #/<meta\s+property="og:title"\s+content="([^"]*)"/#
    private static let titleElement = #/<title[^>]*>([^<]*)</title>/#.ignoresCase()

    /// The page's `og:title`, which usually carries no site suffix, else its `<title>`.
    static func pageTitle(in html: String) -> String? {
        let raw = html.firstMatch(of: ogTitle)?.1 ?? html.firstMatch(of: titleElement)?.1
        return raw.map { unescape(String($0)) }
    }

    private static let entity = #/&(?:#(\d+)|#[xX]([0-9a-fA-F]+)|(amp|lt|gt|quot|apos));/#
    private static let namedEntities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"]

    static func unescape(_ html: String) -> String {
        html.replacing(entity) { match in
            if let name = match.3 { return namedEntities[String(name)] ?? String(match.0) }
            let code = match.1.flatMap { UInt32($0) } ?? match.2.flatMap { UInt32($0, radix: 16) }
            return code.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? String(match.0)
        }
    }
}
