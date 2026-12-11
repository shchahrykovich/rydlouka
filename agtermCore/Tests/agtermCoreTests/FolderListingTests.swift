import Foundation
import Testing
@testable import agtermCore

struct FolderListingTests {
    private let root: String

    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("listing-\(UUID().uuidString)").resolvingSymlinksInPath()
        for name in [".git", "b", "A/deep"] {
            try FileManager.default.createDirectory(at: url.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        for name in ["file10.txt", "File2.txt", "ReadMe.md", ".DS_Store", ".env", "A/deep/page.html"] {
            try Data("x".utf8).write(to: url.appendingPathComponent(name))
        }
        root = url.path
    }

    @Test func foldersComeFirstAndNumbersAreSortedAsNumbers() {
        #expect(FolderListing.entries(of: root).map(\.name) == ["A", "b", ".env", "File2.txt", "file10.txt", "ReadMe.md"])
        #expect(FolderListing.entries(of: root + "/gone").isEmpty)
    }

    @Test func aFolderOpensWithItsReadme() {
        #expect(FolderListing.firstFile(in: FolderListing.entries(of: root)) == root + "/ReadMe.md")
        #expect(FolderListing.firstFile(in: FolderListing.entries(of: root + "/A")) == nil)
    }

    @Test(arguments: [("a.md", FolderListing.Kind.markdown), ("a.HTML", .page), ("a.png", .picture), ("a.svg", .drawing),
                      ("a.pdf", .pdf), ("a.csv", .text), ("Makefile", .text)])
    func theNameSaysHowAFileIsShown(name: String, kind: FolderListing.Kind) {
        #expect(FolderListing.kind(ofFile: "/w/" + name) == kind)
    }

    @Test(arguments: [("clip.mp4", true), ("a.MOV", true), ("a.wav", true), ("index.ts", false), ("a.png", false), ("mp4", false)])
    func videosAndSoundsAreKnownByName(name: String, isMedia: Bool) {
        #expect(FolderListing.isMedia("/w/" + name) == isMedia)
    }

    @Test func onlyFilesInsideTheFolderAreFound() {
        #expect(FolderListing.path(of: "A/deep/page.html", in: root) == root + "/A/deep/page.html")
        #expect(FolderListing.path(of: root + "/File2.txt", in: root) == root + "/File2.txt")
        #expect(FolderListing.path(of: "../" + (root as NSString).lastPathComponent + "x", in: root) == nil)
        #expect(FolderListing.path(of: "/etc/hosts", in: root) == nil)
        #expect(FolderListing.path(of: "gone.txt", in: root) == nil)
    }

    @Test func theTreeOpensEveryFolderAboveAFile() {
        #expect(FolderListing.parents(of: root + "/A/deep/page.html", in: root) == [root + "/A", root + "/A/deep"])
        #expect(FolderListing.parents(of: root + "/File2.txt", in: root).isEmpty)
    }
}
