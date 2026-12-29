import AppKit

/// The pull requests on the clipboard, read from every flavour a copy carries. Copying a bulleted
/// list from Slack or a browser puts the titles in the plain text and the links only in the HTML,
/// so a text field that receives the plain text alone would see no PR at all.
@MainActor
enum ClipboardPullRequests {
    static func read(from pasteboard: NSPasteboard = .general) -> [PullRequestLink] {
        let flavours = texts(from: pasteboard)
        return PullRequestLinkExtractor.links(richTexts: flavours.rich, plainTexts: flavours.plain)
    }

    /// Pull request links on the clipboard that are not on github.com, so the sheet can say so
    static func otherHostLinkCount(from pasteboard: NSPasteboard = .general) -> Int {
        let flavours = texts(from: pasteboard)
        return PullRequestLinkExtractor.otherHostLinkCount(richTexts: flavours.rich, plainTexts: flavours.plain)
    }

    /// Markup is searched for URLs only; plain text also for `owner/repo#123`
    static func texts(from pasteboard: NSPasteboard) -> (rich: [String], plain: [String]) {
        var rich: [String] = []
        var plain: [String] = []
        if let html = pasteboard.string(forType: .html) { rich.append(html) }
        for type in [NSPasteboard.PasteboardType.rtf, .rtfd] {
            guard let data = pasteboard.data(forType: type) else { continue }
            let document = type == .rtfd
                ? NSAttributedString(rtfd: data, documentAttributes: nil)
                : NSAttributedString(rtf: data, documentAttributes: nil)
            guard let document else { continue }
            rich += linkTargets(in: document)
        }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] {
            rich += urls.filter { !$0.isFileURL }.map(\.absoluteString)
        }
        if let string = pasteboard.string(forType: .string) { plain.append(string) }
        return (rich, plain)
    }

    /// The URL behind each linked run of rich text, where the visible text is only a title
    static func linkTargets(in document: NSAttributedString) -> [String] {
        var targets: [String] = []
        document.enumerateAttribute(.link, in: NSRange(location: 0, length: document.length)) { value, _, _ in
            if let url = value as? URL {
                targets.append(url.absoluteString)
            } else if let string = value as? String {
                targets.append(string)
            }
        }
        return targets
    }
}
