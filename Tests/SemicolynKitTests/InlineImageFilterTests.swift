// SPDX-FileCopyrightText: 2027 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

final class InlineImageFilterTests: XCTestCase {
    private func apc(_ body: String) -> String { "\u{1B}_G\(body)\u{1B}\\" }

    /// What the filter lets through for `stream`, as text.
    private func pictures(_ stream: String, payloadLimit: Int = InlineImageLimits.payloadBytes) -> [String] {
        var filter = InlineImageFilter(payloadLimit: payloadLimit)
        return filter.feed(Array(stream.utf8)).map { String(decoding: $0, as: UTF8.self) }
    }

    private let good = "a=T,U=1,q=2,f=100,i=77,c=22,r=7,p=1"
    private var goodOut: String { apc("a=T,U=1,q=2,t=d,f=100,i=77,c=22,r=7,p=1;QUJD") }

    // MARK: Accepted

    func testOneCommandPictureComesOutRebuilt() {
        XCTAssertEqual(pictures(apc("\(good);QUJD")), [goodOut])
    }

    func testChunksAreJoinedIntoOneCommand() {
        let stream = apc("\(good),m=1;QU") + apc("m=1,q=2;J") + apc("m=0,q=2;D")
        XCTAssertEqual(pictures(stream), [goodOut])
    }

    func testTextAroundAndBetweenChunksIsNotForwarded() {
        let stream = "secret\u{1B}[2J" + apc("\(good),m=1;QU") + "\u{1B}[31mred" + apc("m=0;JD") + "\u{1B}]52;c;eA==\u{07}"
        XCTAssertEqual(pictures(stream), [goodOut])
    }

    func testSplitAtEveryByteGivesTheSamePicture() {
        var filter = InlineImageFilter()
        var out: [[UInt8]] = []
        for byte in (apc("\(good),m=1;QU") + apc("m=0;JD")).utf8 { out += filter.feed([byte]) }
        XCTAssertEqual(out.map { String(decoding: $0, as: UTF8.self) }, [goodOut])
    }

    func testRawPixelsKeepTheirSizeAndCompression() {
        XCTAssertEqual(pictures(apc("a=T,U=1,f=24,s=2,v=3,o=z,i=5,c=1,r=1;QUJD")),
                       [apc("a=T,U=1,q=2,t=d,f=24,i=5,c=1,r=1,s=2,v=3,o=z;QUJD")])
    }

    func testTwoPicturesComeOutInOrder() {
        let second = apc("a=T,U=1,f=100,i=78,c=1,r=1;WFla")
        XCTAssertEqual(pictures(apc("\(good);QUJD") + second),
                       [goodOut, apc("a=T,U=1,q=2,t=d,f=100,i=78,c=1,r=1;WFla")])
    }

    func testQuietIsForcedWhateverWasAsked() {
        XCTAssertEqual(pictures(apc("a=T,U=1,q=0,f=100,i=77,c=22,r=7,p=1;QUJD")), [goodOut])
    }

    // MARK: Refused

    func testRefusedHeaders() {
        let refused: [(String, String)] = [
            ("reads a file", "a=T,U=1,f=100,i=7,c=2,r=2,t=f;L2V0Yy9wYXNzd2Q="),
            ("reads and deletes a file", "a=T,U=1,f=100,i=7,c=2,r=2,t=t;QUJD"),
            ("reads shared memory", "a=T,U=1,f=100,i=7,c=2,r=2,t=s;QUJD"),
            ("draws at the cursor", "a=T,f=100,i=7,c=2,r=2;QUJD"),
            ("U=0", "a=T,U=0,f=100,i=7,c=2,r=2;QUJD"),
            ("a query", "a=q,U=1,f=100,i=7,c=2,r=2;QUJD"),
            ("a delete", "a=d,d=A"),
            ("an animation frame", "a=f,i=7,r=2,c=2;QUJD"),
            ("unknown key", "a=T,U=1,f=100,i=7,c=2,r=2,z=1;QUJD"),
            ("a key twice", "a=T,U=1,f=100,i=7,i=8,c=2,r=2;QUJD"),
            ("no id", "a=T,U=1,f=100,c=2,r=2;QUJD"),
            ("id 0", "a=T,U=1,f=100,i=0,c=2,r=2;QUJD"),
            ("id past 32 bits", "a=T,U=1,f=100,i=4294967296,c=2,r=2;QUJD"),
            ("unknown format", "a=T,U=1,f=99,i=7,c=2,r=2;QUJD"),
            ("raw pixels without a size", "a=T,U=1,f=32,i=7,c=2,r=2;QUJD"),
            ("unknown compression", "a=T,U=1,f=100,o=x,i=7,c=2,r=2;QUJD"),
            ("bad m", "a=T,U=1,f=100,i=7,c=2,r=2,m=2;QUJD"),
            ("empty value", "a=T,U=1,f=100,i=,c=2,r=2;QUJD"),
            ("no payload", "a=T,U=1,f=100,i=7,c=2,r=2"),
            ("empty control", ";QUJD"),
        ]
        for (what, body) in refused {
            // The good picture after it proves the filter recovered, not just went quiet.
            XCTAssertEqual(pictures(apc(body) + apc("\(good);QUJD")), [goodOut], what)
        }
    }

    func testCellCountBoundaries() {
        func columns(_ n: Int) -> Int { pictures(apc("a=T,U=1,f=100,i=7,c=\(n),r=1;QUJD")).count }
        func rows(_ n: Int) -> Int { pictures(apc("a=T,U=1,f=100,i=7,c=1,r=\(n);QUJD")).count }
        XCTAssertEqual([0, 1, 297, 298].map(columns), [0, 1, 1, 0])
        XCTAssertEqual([0, 1, 297, 298].map(rows), [0, 1, 1, 0])
    }

    func testIdBoundary() {
        XCTAssertEqual(pictures(apc("a=T,U=1,f=100,i=4294967295,c=1,r=1;QUJD")),
                       [apc("a=T,U=1,q=2,t=d,f=100,i=4294967295,c=1,r=1;QUJD")])
    }

    func testPayloadLimitCountsEveryChunk() {
        let chunks = apc("\(good),m=1;QU") + apc("m=0;JD")
        XCTAssertEqual(pictures(chunks, payloadLimit: 4), [goodOut])
        XCTAssertEqual(pictures(chunks, payloadLimit: 3), [])
    }

    func testControlTextLimit() {
        // An unknown-length run of digits must not grow without bound.
        let long = "a=T,U=1,f=100,c=1,r=1,i=" + String(repeating: "0", count: 231) + "7"
        XCTAssertEqual(long.utf8.count, 256)
        XCTAssertEqual(pictures(apc("\(long);QUJD")), [apc("a=T,U=1,q=2,t=d,f=100,i=7,c=1,r=1;QUJD")])
        XCTAssertEqual(pictures(apc("a=T,U=1,f=100,c=1,r=1,i=" + String(repeating: "0", count: 232) + "7;QUJD")), [])
    }

    func testEscapeInsideThePayloadDropsThePicture() {
        XCTAssertEqual(pictures("\u{1B}_G\(good);QU\u{1B}[2JJD\u{1B}\\"), [])
        XCTAssertEqual(pictures("\u{1B}_G\(good);QU\u{1B}" + "_G\(good);QUJD\u{1B}\\"), [goodOut],
                       "a new command right after a broken one still counts")
    }

    func testNonBase64PayloadDropsThePicture() {
        for bad in ["QU JD", "QU\nJD", "QU;JD", "QU\u{07}JD", "QUé"] {
            XCTAssertEqual(pictures(apc("\(good);\(bad)")), [], bad.debugDescription)
        }
    }

    func testContinuationWithoutAPictureIsIgnored() {
        XCTAssertEqual(pictures(apc("m=0;QUJD")), [])
    }

    func testContinuationForAnotherPictureDropsIt() {
        XCTAssertEqual(pictures(apc("\(good),m=1;QU") + apc("i=77,m=0;JD")), [goodOut])
        XCTAssertEqual(pictures(apc("\(good),m=1;QU") + apc("i=78,m=0;JD")), [])
    }

    func testContinuationMayNotChangeThePicture() {
        XCTAssertEqual(pictures(apc("\(good),m=1;QU") + apc("m=0,t=f;JD")), [])
    }

    func testUnfinishedPictureIsReplacedByTheNext() {
        XCTAssertEqual(pictures(apc("a=T,U=1,f=100,i=9,c=1,r=1,m=1;WFla") + apc("\(good);QUJD")), [goodOut])
    }

    func testUnfinishedPictureGivesNothing() {
        XCTAssertEqual(pictures(apc("\(good),m=1;QUJD")), [])
        XCTAssertEqual(pictures("\u{1B}_G\(good);QUJD"), [])
    }

    func testOtherApplicationCommandsAreIgnored() {
        XCTAssertEqual(pictures("\u{1B}_Xhello\u{1B}\\" + apc("\(good);QUJD")), [goodOut])
    }
}
