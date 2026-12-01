import XCTest
import ZIPFoundation
@testable import BookReader

final class FileNameParserTests: XCTestCase {
    func testVolumeMarkers() {
        let a = FileNameParser.parse("Tidebreaker v06.cbz")
        XCTAssertEqual(a.series, "Tidebreaker")
        XCTAssertEqual(a.volume, 6)

        let b = FileNameParser.parse("[Hollow Orbit] Vol.04 (Digital).cbr")
        XCTAssertEqual(b.series, "Hollow Orbit")
        XCTAssertEqual(b.volume, 4)

        let c = FileNameParser.parse("senbazuru_v01.cbz")
        XCTAssertEqual(c.series, "Senbazuru")
        XCTAssertEqual(c.volume, 1)
    }

    func testChaptersSpecialsAndCopies() {
        let ch = FileNameParser.parse("TB_c021-026.cbz")
        XCTAssertEqual(ch.series, "TB")
        XCTAssertNil(ch.volume)
        XCTAssertEqual(ch.chapterRange, "21–26")

        let sp = FileNameParser.parse("Tidebreaker 05.5 Extra.cbz")
        XCTAssertEqual(sp.series, "Tidebreaker")
        XCTAssertEqual(sp.volume, 5.5)
        XCTAssertTrue(sp.isSpecial)

        let copy = FileNameParser.parse("Tidebreaker v06 (1).cbz")
        XCTAssertTrue(copy.looksLikeCopy)
        XCTAssertEqual(copy.volume, 6)
    }

    func testBareNumbersAndKeys() {
        let a = FileNameParser.parse("Snowfield Diary 01.pdf")
        XCTAssertEqual(a.series, "Snowfield Diary")
        XCTAssertEqual(a.volume, 1)
        XCTAssertEqual(FileNameParser.key(for: "Kitsune_Courier"), FileNameParser.key(for: "kitsune courier"))
        XCTAssertEqual(FileNameParser.parse("kitsune_courier_01-10.zip").series, "Kitsune Courier")
    }
}

final class TitleMatcherTests: XCTestCase {
    private func media(_ romaji: String, english: String? = nil, format: String = "MANGA") -> AniListMedia {
        AniListMedia(id: 1, title: .init(romaji: romaji, english: english, native: nil), synonyms: nil, format: format, status: nil,
                     volumes: nil, chapters: nil, startDate: nil, coverImage: nil, genres: nil, averageScore: nil, isAdult: nil,
                     description: nil, staff: nil, confidence: nil)
    }

    func testExactMatchIsConfident() {
        XCTAssertGreaterThanOrEqual(TitleMatcher.confidence(fileTitle: "Tidebreaker", media: media("Shiosai no Tsurugi", english: "Tidebreaker")), 0.95)
    }

    func testNovelRanksBelowManga() {
        let ranked = TitleMatcher.rank([media("Tidebreaker", format: "NOVEL"), media("Tidebreaker")], for: "Tidebreaker")
        XCTAssertEqual(ranked.first?.format, "MANGA")
    }

    func testDifferentTitleIsNotConfident() {
        XCTAssertLessThan(TitleMatcher.confidence(fileTitle: "Senbazuru", media: media("Iron Garden")), 0.5)
    }

    func testDiacriticsDontMatter() {
        XCTAssertGreaterThanOrEqual(TitleMatcher.similarity("Kudo Kido", "Kūdō Kidō"), 0.99)
    }

    func testAniListLinks() {
        XCTAssertEqual(AniListClient.mediaID(fromLink: "https://anilist.co/manga/105778/Chainsaw-Man/"), 105778)
    }
}

final class BookFormatTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    private func png() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 20, height: 30), format: format).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 30))
        }.pngData()!
    }

    func testCBZPagesAreInNaturalOrder() throws {
        let url = tmp.appendingPathComponent("Test v01.cbz")
        let archive = try Archive(url: url, accessMode: .create, pathEncoding: nil)
        for name in ["10.png", "2.png", "1.png", "__MACOSX/._1.png", "notes.txt"] {
            let data = name.hasSuffix(".png") ? png() : Data("x".utf8)
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), provider: { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            })
        }
        let book = try ZipBook(url: url, epub: false)
        XCTAssertEqual(book.pageCount, 3)
        XCTAssertNotNil(book.image(at: 0, maxPixel: 100))
        XCTAssertEqual(book.pixelSize(at: 2), CGSize(width: 20, height: 30))
    }

    func testFolderBook() throws {
        let folder = tmp.appendingPathComponent("Folder v02", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for i in 1...3 { try png().write(to: folder.appendingPathComponent("\(i).png")) }
        XCTAssertEqual(try BookOpener.kind(of: folder).get(), .folder)
        XCTAssertEqual(try FolderBook(url: folder).pageCount, 3)
    }

    func testUnsupportedFormats() {
        if case .failure(let e) = BookOpener.kind(of: tmp.appendingPathComponent("a.cbr")) {
            XCTAssertEqual(e, .unsupported("CBR and RAR aren’t supported yet"))
        } else {
            XCTFail("CBR should be unsupported")
        }
    }

    func testEPUBPathResolution() {
        XCTAssertEqual(EPUBOrder.resolve("../Images/p%201.jpg", from: "OEBPS/Text"), "OEBPS/Images/p 1.jpg")
        XCTAssertEqual(EPUBOrder.attributes(#"<item id="c1" href="a.xhtml" media-type='application/xhtml+xml'/>"#)["media-type"], "application/xhtml+xml")
    }
}

final class OPDSParserTests: XCTestCase {
    func testParsesNavigationAndAcquisition() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom" xmlns:opds="http://opds-spec.org/2010/catalog">
          <title>Komga</title>
          <link rel="next" href="/opds/v1.2/series?page=1" type="application/atom+xml"/>
          <entry>
            <title>Manga</title><id>lib-1</id>
            <link rel="subsection" href="/opds/v1.2/libraries/1" type="application/atom+xml;profile=opds-catalog;kind=navigation"/>
          </entry>
          <entry>
            <title>Sky Corsairs v02</title><id>book-9</id>
            <author><name>Mio Hara</name></author>
            <link rel="http://opds-spec.org/image/thumbnail" href="/api/v1/books/9/thumbnail" type="image/jpeg"/>
            <link rel="http://opds-spec.org/acquisition" href="/api/v1/books/9/file" type="application/zip"/>
          </entry>
        </feed>
        """
        let feed = try XCTUnwrap(OPDSParser(base: URL(string: "https://books.home.arpa/opds/v1.2/catalog")!).parse(Data(xml.utf8)))
        XCTAssertEqual(feed.title, "Komga")
        XCTAssertEqual(feed.entries.count, 2)
        XCTAssertEqual(feed.entries[0].navigationURL?.absoluteString, "https://books.home.arpa/opds/v1.2/libraries/1")
        XCTAssertTrue(feed.entries[1].isBook)
        XCTAssertEqual(feed.entries[1].author, "Mio Hara")
        XCTAssertNotNil(feed.nextURL)
        XCTAssertEqual(OPDSClient.catalogURL(for: "books.home.arpa/", kind: .komga)?.absoluteString, "https://books.home.arpa/opds/v1.2/catalog")
        XCTAssertEqual(OPDSClient.catalogURL(for: "gaming-desktop:25600", kind: .komga)?.absoluteString, "http://gaming-desktop:25600/opds/v1.2/catalog")
    }
}
