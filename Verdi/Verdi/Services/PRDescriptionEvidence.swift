import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The PR description and the screenshots and videos its author attached, staged for the review
/// agents. Agents run without `gh` and without a token, so the app reads the description, downloads
/// the media and writes it beside the diff before they start.
struct ReviewDescriptionEvidence: Equatable, Sendable {
    enum Kind: String, Sendable { case image, video }

    struct Item: Equatable, Sendable {
        var kind: Kind
        /// Names inside `directory`: one image, or a video's still frames in time order
        var files: [String]
        /// The author's alt text, when there is any
        var label: String?
    }

    /// What a finished review remembers of it, saved in the context pack
    struct Summary: Codable, Equatable, Sendable {
        var images = 0
        var videos = 0
        /// Media named in the description that the agents did not get
        var skipped = 0

        var notice: String {
            var parts: [String] = []
            if images > 0 { parts.append("\(images) screenshot\(images == 1 ? "" : "s")") }
            if videos > 0 { parts.append("\(videos) video\(videos == 1 ? "" : "s") as still frames") }
            let media = parts.isEmpty ? "" : " with " + parts.joined(separator: " and ")
            let skippedNote = skipped > 0 ? "; \(skipped) media item\(skipped == 1 ? "" : "s") not inspected" : ""
            return "Read the PR description\(media)\(skippedNote)."
        }
    }

    var body: String
    /// Where `items` live; nil when nothing was staged
    var directory: URL?
    var items: [Item] = []
    /// One reason per piece of media left out
    var skipped: [String] = []

    var summary: Summary {
        Summary(images: items.filter { $0.kind == .image }.count,
                videos: items.filter { $0.kind == .video }.count, skipped: skipped.count)
    }
}

/// An image or a video named in GitHub's rendered description
struct PRDescriptionMediaReference: Equatable, Sendable {
    var kind: ReviewDescriptionEvidence.Kind
    var url: URL
    var label: String?
}

enum PRDescriptionMediaParser {
    /// Media in GitHub's rendered description (`body_html`), in document order, each URL once.
    /// Only GitHub's own attachment hosts count: an image from anywhere else reaches the page
    /// through GitHub's proxy, is usually a badge, and is never fetched from here.
    static func references(inHTML html: String) -> [PRDescriptionMediaReference] {
        var seen = Set<String>()
        var references: [PRDescriptionMediaReference] = []
        for tag in html.matches(of: #/<(img|video|source)\b[^>]*>/#.ignoresCase()) {
            let text = String(tag.output.0)
            guard let source = attribute("src", in: text), let url = URL(string: source), isAttachment(url),
                  !text.contains("class=\"emoji\""), seen.insert(url.path).inserted else { continue }
            let isImage = tag.output.1.lowercased() == "img"
            let label = isImage ? attribute("alt", in: text).flatMap { $0.isEmpty ? nil : $0 } : nil
            references.append(.init(kind: isImage ? .image : .video, url: url, label: label))
        }
        return references
    }

    static func isAttachment(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host()?.lowercased() else { return false }
        if host == "github.com" { return url.path.hasPrefix("/user-attachments/assets/") }
        return ["private-user-images.githubusercontent.com", "user-images.githubusercontent.com"].contains(host)
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let pattern = try? Regex("\\b\(name)=\"([^\"]*)\""), let match = tag.firstMatch(of: pattern),
              let value = match.output[1].substring else { return nil }
        return String(value).replacing("&amp;", with: "&").replacing("&quot;", with: "\"")
            .replacing("&lt;", with: "<").replacing("&gt;", with: ">")
    }
}

/// The description as written and as GitHub renders it
struct PRDescriptionPayload: Decodable, Sendable {
    var body: String?
    var bodyHTML: String?

    private enum CodingKeys: String, CodingKey {
        case body
        case bodyHTML = "body_html"
    }
}

enum PRDescriptionEvidenceStager {
    static let folderName = "description"
    static let maxImages = 8
    static let maxVideos = 3
    static let framesPerVideo = 6
    static let maxImageBytes = 8_000_000
    static let maxVideoBytes = 80_000_000
    /// Characters of the description pasted into the prompt
    static let bodyLimit = 6_000

    struct Dependencies: Sendable {
        /// The description as written and as GitHub renders it (PR number, "owner/repo")
        var fetchDescription: @Sendable (String, String) async -> PRDescriptionPayload?
        /// Downloads to a temporary file, or nil when the fetch fails or exceeds the byte limit
        var download: @Sendable (URL, Int) async -> URL?
        /// Still frames of a video file, in time order, as JPEG data
        var frames: @Sendable (URL, Int) async -> [Data]

        static let live = Dependencies(
            fetchDescription: { await PRDescriptionEvidenceStager.fetchDescription(prNumber: $0, repoPath: $1) },
            download: { await PRDescriptionEvidenceStager.download($0, maxBytes: $1) },
            frames: { await PRDescriptionEvidenceStager.frames(of: $0, count: $1) }
        )
    }

    /// Removes media a previous review left in a reused worktree slot. Removal never follows a
    /// link, so a PR that tracks this path as a symlink cannot send the delete elsewhere.
    static func clear(in contextDirectory: URL) {
        try? FileManager.default.removeItem(at: contextDirectory.appending(path: folderName))
    }

    /// Reads the description and stages its media under `<contextDirectory>/description`.
    /// Returns nil when the description cannot be read or is empty. A failed download costs only
    /// that item. Nothing here sends a token: the rendered description carries signed links.
    static func stage(
        prNumber: String, repoPath: String, into contextDirectory: URL?, readsImages: Bool = true,
        dependencies: Dependencies = .live
    ) async -> ReviewDescriptionEvidence? {
        guard let description = await dependencies.fetchDescription(prNumber, repoPath),
              let body = description.body?.trimmingCharacters(in: .whitespacesAndNewlines), !body.isEmpty
        else { return nil }
        var evidence = ReviewDescriptionEvidence(body: body)
        let references = PRDescriptionMediaParser.references(inHTML: description.bodyHTML ?? "")
        guard !references.isEmpty else { return evidence }
        guard readsImages, let contextDirectory else {
            let reason = readsImages ? "no folder to stage it in" : "this provider cannot read images"
            evidence.skipped = references.map { "\($0.kind == .image ? "an image" : "a video"): \(reason)" }
            return evidence
        }

        let directory = contextDirectory.appending(path: folderName)
        let fileManager = FileManager.default
        clear(in: contextDirectory)
        guard (try? fileManager.createDirectory(at: directory, withIntermediateDirectories: false)) != nil else {
            evidence.skipped = references.map { _ in "the staging folder could not be created" }
            return evidence
        }
        let fetched = await fetchAll(references, dependencies: dependencies)
        write(references, fetched: fetched, to: directory, into: &evidence)
        if evidence.items.isEmpty {
            clear(in: contextDirectory)
        } else {
            evidence.directory = directory
        }
        return evidence
    }

    /// Downloads the references within the limits together; the rest are marked as skipped
    private static func fetchAll(
        _ references: [PRDescriptionMediaReference], dependencies: Dependencies
    ) async -> [Int: Fetched] {
        // Which references are within the limits is decided first, so the downloads can run together
        var images = 0, videos = 0
        var wanted: [(index: Int, reference: PRDescriptionMediaReference)] = []
        var skipped: [Int: Fetched] = [:]
        for (index, reference) in references.enumerated() {
            switch reference.kind {
            case .image where images < maxImages:
                images += 1
                wanted.append((index, reference))
            case .video where videos < maxVideos:
                videos += 1
                wanted.append((index, reference))
            case .image: skipped[index] = .skipped("an image beyond the first \(maxImages)")
            case .video: skipped[index] = .skipped("a video beyond the first \(maxVideos)")
            }
        }
        return await withTaskGroup(of: (Int, Fetched).self) { group in
            for item in wanted {
                group.addTask { (item.index, await fetch(item.reference, dependencies: dependencies)) }
            }
            return await group.reduce(into: skipped) { $0[$1.0] = $1.1 }
        }
    }

    /// Writes what was fetched in the description's order, so file numbers follow the page
    private static func write(
        _ references: [PRDescriptionMediaReference], fetched: [Int: Fetched], to directory: URL,
        into evidence: inout ReviewDescriptionEvidence
    ) {
        var images = 0, videos = 0
        for (index, reference) in references.enumerated() {
            switch fetched[index] {
            case .image(let data, let ext):
                let name = "image-\(images + 1).\(ext)"
                guard (try? data.write(to: directory.appending(path: name), options: .withoutOverwriting)) != nil
                else { continue }
                images += 1
                evidence.items.append(.init(kind: .image, files: [name], label: reference.label))
            case .frames(let frames):
                var names: [String] = []
                for frame in frames {
                    let name = "video-\(videos + 1)-frame-\(names.count + 1).jpg"
                    if (try? frame.write(to: directory.appending(path: name), options: .withoutOverwriting)) != nil {
                        names.append(name)
                    }
                }
                guard !names.isEmpty else { continue }
                videos += 1
                evidence.items.append(.init(kind: .video, files: names, label: nil))
            case .skipped(let reason): evidence.skipped.append(reason)
            case nil: evidence.skipped.append("media the review was stopped before reading")
            }
        }
    }

    private enum Fetched: Sendable {
        case image(Data, ext: String)
        case frames([Data])
        case skipped(String)
    }

    private static func fetch(_ reference: PRDescriptionMediaReference, dependencies: Dependencies) async -> Fetched {
        switch reference.kind {
        case .image:
            guard let file = await dependencies.download(reference.url, maxImageBytes) else {
                return .skipped("an image that could not be downloaded or is over 8 MB")
            }
            defer { try? FileManager.default.removeItem(at: file) }
            guard let data = try? Data(contentsOf: file), let ext = imageExtension(of: data) else {
                return .skipped("an image in a format that is not PNG, JPEG, GIF or WebP")
            }
            return .image(data, ext: ext)
        case .video:
            guard let file = await dependencies.download(reference.url, maxVideoBytes) else {
                return .skipped("a video that could not be downloaded or is over 80 MB")
            }
            defer { try? FileManager.default.removeItem(at: file) }
            // A still screen gives the same frame twice; one copy says as much and costs less to read
            var frames: [Data] = []
            for frame in await dependencies.frames(file, framesPerVideo) where frame != frames.last {
                frames.append(frame)
            }
            return frames.isEmpty ? .skipped("a video whose frames could not be read") : .frames(frames)
        }
    }

    /// PNG, JPEG, GIF or WebP by the file's first bytes; nil for anything else. The name in the
    /// link is the author's, and SVG is text that could carry instructions, so neither is trusted.
    static func imageExtension(of data: Data) -> String? {
        let head = [UInt8](data.prefix(12))
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if head.starts(with: Array("GIF8".utf8)) { return "gif" }
        if head.count == 12, head.starts(with: Array("RIFF".utf8)), Array(head[8...]) == Array("WEBP".utf8) {
            return "webp"
        }
        return nil
    }

    // MARK: - Live dependencies

    private static func fetchDescription(prNumber: String, repoPath: String) async -> PRDescriptionPayload? {
        guard let ghPath = ExecutableFinder.find("gh") else { return nil }
        let process = Process()
        process.executableURL = ghPath
        // The "full" media type adds body_html, whose attachment links are signed for a few minutes
        process.arguments = ["api", "repos/\(repoPath)/pulls/\(prNumber)",
                             "-H", "Accept: application/vnd.github.full+json"]
        ExecutableFinder.configureGitHubEnvironment(for: process, repoPath: repoPath)
        guard let output = try? await AsyncProcessRunner.shared.run(process), output.status == 0 else { return nil }
        return try? JSONDecoder().decode(PRDescriptionPayload.self, from: output.stdout)
    }

    /// No credentials and no cookies: the link itself is the permission. The host is checked
    /// again here so no caller can point the download somewhere else.
    private static func download(_ url: URL, maxBytes: Int) async -> URL? {
        guard PRDescriptionMediaParser.isAttachment(url) else { return nil }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpShouldHandleCookies = false
        guard let (file, response) = try? await session.download(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let size = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int
        guard let size, size > 0, size <= maxBytes else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        // AVFoundation chooses a reader by extension; the link's own extension is the best hint
        let ext = url.pathExtension.isEmpty ? "bin" : url.pathExtension.lowercased()
        let named = file.deletingPathExtension().appendingPathExtension(ext)
        guard (try? FileManager.default.moveItem(at: file, to: named)) != nil else { return file }
        return named
    }

    /// Frames spread evenly over the video, away from its first and last instant
    private static func frames(of file: URL, count: Int) async -> [Data] {
        let asset = AVURLAsset(url: file)
        guard let duration = try? await asset.load(.duration), duration.seconds.isFinite, duration.seconds > 0
        else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        var frames: [Data] = []
        for index in 0..<count {
            guard !Task.isCancelled else { break }
            let seconds = duration.seconds * (Double(index) + 0.5) / Double(count)
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            guard let image = try? await generator.image(at: time).image, let data = jpeg(image) else { continue }
            frames.append(data)
        }
        return frames
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image,
                                   [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
