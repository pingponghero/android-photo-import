import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import TransferKit

final class DateResolverTests: XCTestCase {
    func testSamsungFilenames() {
        let d = DateResolver.dateFromFilename("20250720_143022.jpg")
        XCTAssertEqual(d, ResolvedDate(year: 2025, month: 7, day: 20, source: .filename))
        XCTAssertEqual(DateResolver.dateFromFilename("20250720_143022.mp4")?.month, 7)
    }
    func testBurstSuffixAndScreenshotNames() {
        XCTAssertEqual(DateResolver.dateFromFilename("20250720_143022_001.jpg")?.day, 20)
        XCTAssertEqual(DateResolver.dateFromFilename("Screenshot_20251231_235959_Chrome.jpg")?.year, 2025)
    }
    func testRejectsNonDates() {
        XCTAssertNil(DateResolver.dateFromFilename("IMG_0001.jpg"))
        XCTAssertNil(DateResolver.dateFromFilename("20251320_143022.jpg"))     // month 13
        XCTAssertNil(DateResolver.dateFromFilename("20250732_143022.jpg"))     // day 32
        XCTAssertNil(DateResolver.dateFromFilename("1234520250720.jpg"))       // part of a longer number
    }
    func testMTimeFallbackUsesGivenCalendar() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let d = DateResolver.dateFromMTime(Date(timeIntervalSince1970: 1_752_969_600), calendar: cal) // 2025-07-20
        XCTAssertEqual([d.year, d.month, d.day], [2025, 7, 20])
        XCTAssertEqual(d.source, .mtime)
    }
    func testEXIFFallbackFromJPEGHead() throws {
        let jpeg = try makeJPEG(exifDate: "2024:03:09 08:15:00")
        let d = DateResolver.dateFromEXIF(jpeg)
        XCTAssertEqual(d, ResolvedDate(year: 2024, month: 3, day: 9, source: .exif))
    }
    func testResolveOrderFilenameThenEXIFThenMTime() async throws {
        let t = FakeTransport()
        t.add("/p/IMG_1.jpg", bytes: 10)
        t.heads["/p/IMG_1.jpg"] = try makeJPEG(exifDate: "2024:03:09 08:15:00")
        t.add("/p/IMG_2.jpg", bytes: 10)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let r = DateResolver()
        let f1 = RemoteFile(path: "/p/IMG_1.jpg", size: 10, mtime: Date())
        let f2 = RemoteFile(path: "/p/IMG_2.jpg", size: 10, mtime: Date(timeIntervalSince1970: 1_752_969_600))
        let f3 = RemoteFile(path: "/p/20230102_1.jpg", size: 10, mtime: Date())
        let d1 = await r.resolve(f1, transport: t, calendar: cal)
        let d2 = await r.resolve(f2, transport: t, calendar: cal)
        let d3 = await r.resolve(f3, transport: t, calendar: cal)
        XCTAssertEqual(d1.source, .exif)
        XCTAssertEqual(d2.source, .mtime)
        XCTAssertEqual(d3.source, .filename)
    }

    func makeJPEG(exifDate: String) throws -> Data {
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!,
            [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: exifDate]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }
}

final class FolderTemplateTests: XCTestCase {
    private let july = ResolvedDate(year: 2025, month: 7, day: 5, source: .filename)

    func testDefaultMatchesExistingLibrary() throws {
        XCTAssertEqual(try FolderTemplate().render(july), "2025/[7] July")
        XCTAssertEqual(try FolderTemplate().render(.init(year: 2026, month: 12, day: 1, source: .mtime)), "2026/[12] December")
    }
    func testOtherTokens() throws {
        XCTAssertEqual(try FolderTemplate("{YYYY}-{MM}-{DD}").render(july), "2025-07-05")
        XCTAssertEqual(try FolderTemplate("{YYYY}/{MMM} {D}, '{YY}").render(july), "2025/Jul 5, '25")
    }
    func testRejectsBadTemplates() {
        for bad in ["", "/abs/{YYYY}", "{BOGUS}", "{YYYY", "../{YYYY}"] {
            XCTAssertThrowsError(try FolderTemplate(bad), bad)
        }
    }
}

final class ListingParserTests: XCTestCase {
    func testParsesRecords() throws {
        let out = "100 1700000000 /sdcard/DCIM/Camera/20250720_143022.jpg\n5 1700000001 /sdcard/DCIM/Camera/with space.jpg\n"
        let files = try ListingParser.parse(out)
        XCTAssertEqual(files.map(\.size), [100, 5])
        XCTAssertEqual(files[1].name, "with space.jpg")
        XCTAssertEqual(files[0].mtime, Date(timeIntervalSince1970: 1_700_000_000))
    }
    func testNewlineInFilenameAndCRLF() throws {
        let out = "7 1700000000 /sdcard/a\nb.jpg\r\n8 1700000000 /sdcard/c.jpg\r\n"
        let files = try ListingParser.parse(out)
        XCTAssertEqual(files.map(\.path), ["/sdcard/a\nb.jpg", "/sdcard/c.jpg"])
    }
    func testEmptyAndGarbage() throws {
        XCTAssertEqual(try ListingParser.parse("").count, 0)
        XCTAssertThrowsError(try ListingParser.parse("find: no such directory\n"))
    }
    func testDeviceStates() {
        let h = "List of devices attached\n"
        XCTAssertEqual(ListingParser.parseDevices(h), .noDevice)
        XCTAssertEqual(ListingParser.parseDevices(h + "R5CT123\tdevice usb:1 product:x model:SM_S911U device:y\n"),
                       .connected(DeviceInfo(serial: "R5CT123", model: "SM_S911U")))
        XCTAssertEqual(ListingParser.parseDevices(h + "R5CT123\tunauthorized usb:1\n"),
                       .unauthorized(DeviceInfo(serial: "R5CT123", model: nil)))
        XCTAssertEqual(ListingParser.parseDevices(h + "R5CT123\toffline\n"), .offline(DeviceInfo(serial: "R5CT123", model: nil)))
        if case .multiple(let d) = ListingParser.parseDevices(h + "A\tdevice\nB\tdevice\n") { XCTAssertEqual(d.count, 2) }
        else { XCTFail("expected multiple") }
        XCTAssertEqual(ListingParser.parseDevices("* daemon not running; starting now\n* daemon started successfully\nList of devices attached\n"), .noDevice)
    }
    func testShellQuoting() {
        XCTAssertEqual(AdbTransport.quote("/sdcard/it's here"), #"'/sdcard/it'\''s here'"#)
    }
}
