import Foundation

public enum CoachChatMarkdown {
    /// Render inline formatting without collapsing paragraph spacing or list lines.
    public static func render(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard var result = try? AttributedString(markdown: text, options: options) else {
            return AttributedString(text)
        }
        for run in result.runs {
            if let link = run.link, !isWebLink(link) {
                result[run.range].link = nil
            }
            if run.imageURL != nil {
                result[run.range].imageURL = nil
            }
        }
        return result
    }

    private static func isWebLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), url.host?.isEmpty == false else { return false }
        return scheme == "http" || scheme == "https"
    }
}
