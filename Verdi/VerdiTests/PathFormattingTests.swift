import Testing
@testable import Verdi

@Suite("PathFormatting Tests")
struct PathFormattingTests {
    @Test("depth 0 returns filename only")
    func depthZero() {
        #expect(PathFormatting.shortenPath("a/b/c/file.swift", depth: 0) == "file.swift")
    }

    @Test("depth 1 returns parent and filename")
    func depthOne() {
        #expect(PathFormatting.shortenPath("a/b/c/file.swift", depth: 1) == "c/file.swift")
    }

    @Test("depth 2 returns grandparent, parent and filename")
    func depthTwo() {
        #expect(PathFormatting.shortenPath("a/b/c/file.swift", depth: 2) == "b/c/file.swift")
    }

    @Test("depth exceeding components returns full path")
    func depthExceedsComponents() {
        #expect(PathFormatting.shortenPath("a/file.swift", depth: 5) == "a/file.swift")
    }

    @Test("empty path returns empty string")
    func emptyPath() {
        #expect(PathFormatting.shortenPath("", depth: 1) == "")
    }

    @Test("single component returns as-is")
    func singleComponent() {
        #expect(PathFormatting.shortenPath("file.swift", depth: 1) == "file.swift")
    }

    @Test("real-world path with depth 1")
    func realWorldPath() {
        let path = "SampleApp/UI/Coordinators/Library/LibraryCoordinator.swift"
        #expect(PathFormatting.shortenPath(path, depth: 1) == "Library/LibraryCoordinator.swift")
    }
}
