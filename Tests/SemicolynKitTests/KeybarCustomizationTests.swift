// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Three-region keybar model: sticky rules, region mutations, invariants,
/// Codable (v2 keys + v1 migration). Spec:
/// `2026-08-14-keybar-keyboard-redesign-design.md` Phase 2 (revised 2026-10-10).
final class KeybarCustomizationTests: XCTestCase {
    private let defaultMiddle: [KeybarSlot] =
        [.symbol("-"), .symbol("|"), .symbol("/"), .symbol("$"), .symbol("\""), .symbol("."), .fn]

    // MARK: - Default

    func testDefaultLayoutHasEscPadTabLeftSymbolsMiddleModifierRight() {
        XCTAssertEqual(KeybarLayout.default.left, [.escPill, .pad, .tab])
        XCTAssertEqual(KeybarLayout.default.middle, defaultMiddle)
        XCTAssertEqual(KeybarLayout.default.right, [.modifier])
        XCTAssertTrue(KeybarLayout.default.isValid)
    }

    // MARK: - Sticky-rule predicates

    func testOnlyEscPadAndModifierAreNotRemovable() {
        XCTAssertFalse(KeybarLayout.isRemovable(.escPill))
        XCTAssertFalse(KeybarLayout.isRemovable(.pad))
        // D-18: the Modifier is the only touch path to Ctrl, so it cannot be removed.
        XCTAssertFalse(KeybarLayout.isRemovable(.modifier))
        XCTAssertTrue(KeybarLayout.isRemovable(.tab))
        XCTAssertTrue(KeybarLayout.isRemovable(.fn))
        XCTAssertTrue(KeybarLayout.isRemovable(.symbol("/")))
    }

    func testEscAndPadAreAllowedOnlyInLockedRegions() {
        XCTAssertEqual(KeybarLayout.allowedRegions(for: .escPill), [.left, .right])
        XCTAssertEqual(KeybarLayout.allowedRegions(for: .pad), [.left, .right])
        XCTAssertTrue(KeybarLayout.isLockedOnly(.escPill))
        XCTAssertTrue(KeybarLayout.isLockedOnly(.pad))
    }

    func testOrdinarySlotsAreAllowedInAllRegions() {
        for slot in [KeybarSlot.modifier, .tab, .fn, .symbol("~")] {
            XCTAssertEqual(KeybarLayout.allowedRegions(for: slot), [.left, .middle, .right], "\(slot)")
            XCTAssertFalse(KeybarLayout.isLockedOnly(slot), "\(slot)")
        }
    }

    // MARK: - Lookup

    func testRegionOfFindsEachRegionAndNilWhenAbsent() {
        XCTAssertEqual(KeybarLayout.previousDefault.region(of: .escPill), .left)
        XCTAssertEqual(KeybarLayout.previousDefault.region(of: .fn), .middle)
        XCTAssertEqual(KeybarLayout.previousDefault.region(of: .pad), .right)
        XCTAssertNil(KeybarLayout.previousDefault.region(of: .symbol("#")))
    }

    func testSlotsInRegionReturnsThatRegion() {
        XCTAssertEqual(KeybarLayout.previousDefault.slots(in: .left), [.escPill, .modifier, .tab])
        XCTAssertEqual(KeybarLayout.previousDefault.slots(in: .middle), defaultMiddle)
        XCTAssertEqual(KeybarLayout.previousDefault.slots(in: .right), [.pad])
        XCTAssertEqual(KeybarLayout.previousDefault.allSlots, [.escPill, .modifier, .tab] + defaultMiddle + [.pad])
    }

    // MARK: - Remove

    func testRemovingLeftSlotDropsOnlyIt() {
        let result = KeybarLayout.previousDefault.removing(.tab)
        XCTAssertEqual(result, KeybarLayout(left: [.escPill, .modifier], middle: defaultMiddle, right: [.pad]))
    }

    func testRemovingMiddleSymbolDropsOnlyThatSymbol() {
        let result = KeybarLayout.previousDefault.removing(.symbol("$"))
        XCTAssertEqual(result?.middle,
                       [.symbol("-"), .symbol("|"), .symbol("/"), .symbol("\""), .symbol("."), .fn])
        XCTAssertEqual(result?.left, KeybarLayout.previousDefault.left)
        XCTAssertEqual(result?.right, KeybarLayout.previousDefault.right)
    }

    func testRemovingEscPillIsRefusedWithNil() {
        XCTAssertNil(KeybarLayout.previousDefault.removing(.escPill))
    }

    func testRemovingPadIsRefusedWithNil() {
        XCTAssertNil(KeybarLayout.previousDefault.removing(.pad))
    }

    // MARK: - Move between regions

    func testMovingModifierToMiddleAppendsItThere() {
        let result = KeybarLayout.previousDefault.moving(.modifier, to: .middle)
        XCTAssertEqual(result, KeybarLayout(left: [.escPill, .tab], middle: defaultMiddle + [.modifier], right: [.pad]))
    }

    func testMovingModifierToRightAppendsAfterPad() {
        let result = KeybarLayout.previousDefault.moving(.modifier, to: .right)
        XCTAssertEqual(result, KeybarLayout(left: [.escPill, .tab], middle: defaultMiddle, right: [.pad, .modifier]))
    }

    func testMovingMiddleSlotToLeftAppendsToLeft() {
        let result = KeybarLayout.previousDefault.moving(.fn, to: .left)
        XCTAssertEqual(result?.left, [.escPill, .modifier, .tab, .fn])
        XCTAssertEqual(result?.middle, Array(defaultMiddle.dropLast()))
    }

    func testMovingPadToLeftIsAllowed() {
        let result = KeybarLayout.previousDefault.moving(.pad, to: .left)
        XCTAssertEqual(result, KeybarLayout(left: [.escPill, .modifier, .tab, .pad], middle: defaultMiddle, right: []))
    }

    func testMovingEscToRightIsAllowed() {
        let result = KeybarLayout.previousDefault.moving(.escPill, to: .right)
        XCTAssertEqual(result, KeybarLayout(left: [.modifier, .tab], middle: defaultMiddle, right: [.pad, .escPill]))
    }

    func testMovingEscToMiddleIsRefusedWithNil() {
        XCTAssertNil(KeybarLayout.previousDefault.moving(.escPill, to: .middle))
    }

    func testMovingPadToMiddleIsRefusedWithNil() {
        XCTAssertNil(KeybarLayout.previousDefault.moving(.pad, to: .middle))
    }

    func testMovingToCurrentRegionLeavesOrderUnchanged() {
        // Review Focus 3: must not reshuffle Esc to the end of left.
        XCTAssertEqual(KeybarLayout.previousDefault.moving(.escPill, to: .left), KeybarLayout.previousDefault)
    }

    // MARK: - Append / filter

    func testAppendingNewSlotAddsToEndOfRegion() {
        let result = KeybarLayout.previousDefault.appending(.symbol("#"), to: .middle)
        XCTAssertEqual(result.middle, defaultMiddle + [.symbol("#")])
    }

    func testAppendingSlotAlreadyOnBarIsNoOp() {
        // Review Focus 4: re-adding must not duplicate.
        XCTAssertEqual(KeybarLayout.previousDefault.appending(.tab, to: .middle), KeybarLayout.previousDefault)
    }

    func testFilteringRemovesMatchesFromEveryRegion() {
        let layout = KeybarLayout(left: [.escPill, .fn], middle: [.symbol("/")], right: [.pad, .tab])
        let result = layout.filtering { $0 != .fn && $0 != .tab }
        XCTAssertEqual(result, KeybarLayout(left: [.escPill], middle: [.symbol("/")], right: [.pad]))
    }

    // MARK: - Reorder (within a region)

    func testReorderingLeftMovesSlotToNewIndex() {
        // Move Tab (index 2) to the front (offset 0).
        let result = KeybarLayout.previousDefault.reordering(.left, fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertEqual(result.left, [.tab, .escPill, .modifier])
        XCTAssertEqual(result.middle, defaultMiddle, "reorder leaves other regions untouched")
        XCTAssertEqual(result.right, [.pad])
    }

    func testReorderingMiddleMovesSlotToEnd() {
        // Move "-" (index 0) past the last element (offset 7).
        let result = KeybarLayout.previousDefault.reordering(.middle, fromOffsets: IndexSet(integer: 0), toOffset: 7)
        XCTAssertEqual(result.middle,
                       [.symbol("|"), .symbol("/"), .symbol("$"), .symbol("\""), .symbol("."), .fn, .symbol("-")])
    }

    func testReorderingRightPermutesRight() {
        let layout = KeybarLayout(left: [.escPill], middle: [], right: [.pad, .tab])
        let result = layout.reordering(.right, fromOffsets: IndexSet(integer: 1), toOffset: 0)
        XCTAssertEqual(result.right, [.tab, .pad])
    }

    // MARK: - Invariants

    func testLayoutMissingEscPillIsInvalid() {
        XCTAssertFalse(KeybarLayout(left: [.modifier], middle: [.fn], right: [.pad]).isValid)
    }

    func testLayoutWithTwoEscPillsIsInvalid() {
        XCTAssertFalse(KeybarLayout(left: [.escPill], middle: [], right: [.pad, .escPill]).isValid)
    }

    func testLayoutMissingPadIsInvalid() {
        XCTAssertFalse(KeybarLayout(left: [.escPill], middle: [.fn], right: []).isValid)
    }

    func testLayoutWithEscPillInMiddleIsInvalid() {
        XCTAssertFalse(KeybarLayout(left: [.modifier], middle: [.escPill], right: [.pad]).isValid)
    }

    func testLayoutWithPadInMiddleIsInvalid() {
        XCTAssertFalse(KeybarLayout(left: [.escPill], middle: [.pad], right: []).isValid)
    }

    func testLayoutWithEscAndPadBothRightIsValid() {
        XCTAssertTrue(KeybarLayout(left: [], middle: [.fn], right: [.pad, .escPill]).isValid)
    }

    func testLayoutWithDuplicateAcrossRegionsIsInvalid() {
        XCTAssertFalse(KeybarLayout(left: [.escPill, .tab], middle: [.tab], right: [.pad]).isValid)
    }

    // MARK: - v1 migration (pure)

    func testFromV1NonMirroredMovesPadRightKeepsOrder() {
        let result = KeybarLayout.fromV1(locked: [.escPill, .pad, .modifier, .tab],
                                         scroll: defaultMiddle, mirrored: false)
        XCTAssertEqual(result, KeybarLayout(left: [.escPill, .modifier, .tab], middle: defaultMiddle, right: [.pad]))
    }

    func testFromV1NonMirroredWithoutPadLeavesRightEmpty() {
        let result = KeybarLayout.fromV1(locked: [.escPill, .tab], scroll: [.fn], mirrored: false)
        XCTAssertEqual(result, KeybarLayout(left: [.escPill, .tab], middle: [.fn], right: []))
    }

    func testFromV1MirroredPutsReversedLockedRight() {
        let result = KeybarLayout.fromV1(locked: [.escPill, .pad, .modifier, .tab],
                                         scroll: [.fn], mirrored: true)
        XCTAssertEqual(result, KeybarLayout(left: [], middle: [.fn], right: [.tab, .modifier, .pad, .escPill]))
    }

    // MARK: - Codable

    func testLayoutCodableRoundTripPreservesDefault() throws {
        let data = try JSONEncoder().encode(KeybarLayout.previousDefault)
        XCTAssertEqual(try JSONDecoder().decode(KeybarLayout.self, from: data), KeybarLayout.previousDefault)
    }

    func testCustomizedLayoutCodableRoundTrip() throws {
        let custom = KeybarLayout.previousDefault.removing(.tab)!.moving(.modifier, to: .right)!
        let data = try JSONEncoder().encode(custom)
        XCTAssertEqual(try JSONDecoder().decode(KeybarLayout.self, from: data), custom)
    }

    func testEncodedLayoutUsesV2KeysOnly() throws {
        let data = try JSONEncoder().encode(KeybarLayout.previousDefault)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["left", "middle", "right"])
    }

    func testV1LayoutJSONDecodesAsNonMirroredMigration() throws {
        let json = Data("""
        {"locked":[{"kind":"escPill"},{"kind":"pad"},{"kind":"tab"}],
         "scroll":[{"kind":"symbol","value":"/"}]}
        """.utf8)
        let decoded = try JSONDecoder().decode(KeybarLayout.self, from: json)
        XCTAssertEqual(decoded, KeybarLayout(left: [.escPill, .tab], middle: [.symbol("/")], right: [.pad]))
    }

    func testLayoutJSONWithNeitherSchemaFailsWithKeyNotFound() {
        let json = Data(#"{"other":[]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(KeybarLayout.self, from: json)) { error in
            guard case DecodingError.keyNotFound = error else {
                return XCTFail("expected keyNotFound, got \(error)")
            }
        }
    }

    func testSlotDecodesFromStableJSONSchema() throws {
        let fn = try JSONDecoder().decode(KeybarSlot.self, from: Data(#"{"kind":"fn"}"#.utf8))
        XCTAssertEqual(fn, .fn)
        let sym = try JSONDecoder().decode(KeybarSlot.self, from: Data(#"{"kind":"symbol","value":"~"}"#.utf8))
        XCTAssertEqual(sym, .symbol("~"))
    }

    // MARK: - Settings + v1 direction migration

    func testDefaultSettingsUseDefaultLayout() {
        XCTAssertEqual(KeybarSettings.default.layout, .default)
    }

    func testSettingsCodableRoundTrip() throws {
        let settings = KeybarSettings(layout: KeybarLayout.previousDefault.moving(.tab, to: .right)!)
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(KeybarSettings.self, from: data), settings)
    }

    func testSavedPreviousDefaultDecodesAsTheNewDefault() throws {
        let saved = try JSONEncoder().encode(KeybarSettings(layout: .previousDefault))
        XCTAssertEqual(try JSONDecoder().decode(KeybarSettings.self, from: saved).layout, .default)
    }

    func testSavedCustomLayoutIsKeptAsIs() throws {
        // One step from the old default (Tab and Esc swapped) is a customization: kept.
        let custom = KeybarLayout.previousDefault.reordering(.left, fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertNotEqual(custom, .previousDefault)
        let saved = try JSONEncoder().encode(KeybarSettings(layout: custom))
        XCTAssertEqual(try JSONDecoder().decode(KeybarSettings.self, from: saved).layout, custom)
    }

    func testSavedNewDefaultStaysTheDefault() throws {
        let saved = try JSONEncoder().encode(KeybarSettings(layout: .default))
        XCTAssertEqual(try JSONDecoder().decode(KeybarSettings.self, from: saved).layout, .default)
    }

    func testEncodedSettingsHaveNoDirectionKey() throws {
        let data = try JSONEncoder().encode(KeybarSettings.default)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["direction"])
        XCTAssertNotNil(object["layout"])
    }

    private let v1Locked = #"[{"kind":"escPill"},{"kind":"pad"},{"kind":"modifier"},{"kind":"tab"}]"#
    private let v1Scroll = #"[{"kind":"symbol","value":"/"},{"kind":"fn"}]"#

    private func v1Blob(direction: String?) -> Data {
        let dir = direction.map { #","direction":"\#($0)""# } ?? ""
        return Data(#"{"layout":{"locked":\#(v1Locked),"scroll":\#(v1Scroll)}\#(dir)}"#.utf8)
    }

    func testV1LockedLeftBlobMigratesPadRight() throws {
        let decoded = try JSONDecoder().decode(KeybarSettings.self, from: v1Blob(direction: "lockedLeft"))
        XCTAssertEqual(decoded.layout, KeybarLayout(left: [.escPill, .modifier, .tab],
                                                    middle: [.symbol("/"), .fn], right: [.pad]))
    }

    func testV1BlobWithoutDirectionMigratesAsLockedLeft() throws {
        let decoded = try JSONDecoder().decode(KeybarSettings.self, from: v1Blob(direction: nil))
        XCTAssertEqual(decoded.layout.right, [.pad])
        XCTAssertEqual(decoded.layout.left, [.escPill, .modifier, .tab])
    }

    func testV1LockedRightBlobKeepsBarPhysicallyIdentical() throws {
        let decoded = try JSONDecoder().decode(KeybarSettings.self, from: v1Blob(direction: "lockedRight"))
        XCTAssertEqual(decoded.layout, KeybarLayout(left: [], middle: [.symbol("/"), .fn],
                                                    right: [.tab, .modifier, .pad, .escPill]))
        XCTAssertTrue(decoded.layout.isValid)
    }

    func testMigratedLockedRightSurvivesReencodeWithoutDoubleMirror() throws {
        // Review Focus 1.
        let first = try JSONDecoder().decode(KeybarSettings.self, from: v1Blob(direction: "lockedRight"))
        let second = try JSONDecoder().decode(KeybarSettings.self, from: try JSONEncoder().encode(first))
        XCTAssertEqual(second, first)
    }

    func testV1BlobWithUnknownDirectionMigratesAsLockedLeft() throws {
        // Review Focus 2: an unrecognized value must not throw (which would reset the layout).
        let decoded = try JSONDecoder().decode(KeybarSettings.self, from: v1Blob(direction: "sideways"))
        XCTAssertEqual(decoded.layout.right, [.pad])
        XCTAssertEqual(decoded.layout.left, [.escPill, .modifier, .tab])
    }

    func testV2BlobWithStrayLockedRightDirectionIsNotMirrored() throws {
        // A v2 layout is never re-migrated, even if a direction key is present.
        let blob = Data(#"{"layout":{"left":[{"kind":"escPill"}],"middle":[],"right":[{"kind":"pad"}]},"direction":"lockedRight"}"#.utf8)
        let decoded = try JSONDecoder().decode(KeybarSettings.self, from: blob)
        XCTAssertEqual(decoded.layout, KeybarLayout(left: [.escPill], middle: [], right: [.pad]))
    }

    // D-18: removing the Modifier is refused, but it still moves between regions.
    func testModifierRemovalRefusedButMoveAllowed() {
        XCTAssertNil(KeybarLayout.previousDefault.removing(.modifier))
        XCTAssertEqual(KeybarLayout.allowedRegions(for: .modifier), [.left, .middle, .right])
        XCTAssertEqual(KeybarLayout.previousDefault.moving(.modifier, to: .right)?.right, [.pad, .modifier])
    }
}
