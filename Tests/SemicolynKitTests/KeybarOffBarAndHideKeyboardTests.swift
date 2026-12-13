// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import SemicolynKit

/// Keys that leave the bar stay available (KEYBAR-4), pinned macros are recognizable
/// (KEYBAR-7), and the Hide keyboard key is a real library slot (NEW-5).
final class KeybarOffBarAndHideKeyboardTests: XCTestCase {
    private func settings(layout: KeybarLayout = .default, slots: [CustomSlot] = [],
                          macros: [Macro] = []) -> KeybarSettings {
        KeybarSettings(layout: layout, library: KeybarLibrary(macros: macros, customSlots: slots))
    }

    private let macroA = Macro(id: MacroID("a"), name: "A", body: [MacroEvent(key: .char("a"))])
    private func gesture(_ id: String) -> CustomSlot {
        CustomSlot(id: CustomSlotID(id), tap: GestureBinding(macro: MacroID("a")))
    }

    // MARK: - off-bar gesture keys (KEYBAR-4)

    func testGestureKeyRemovedFromTheBarIsListedOffBar() {
        let on = gesture("on"), off = gesture("off")
        var layout = KeybarLayout.default
        layout = layout.appending(.custom(on.id), to: .middle)
        let s = settings(layout: layout, slots: [on, off], macros: [macroA])
        XCTAssertEqual(s.offBarCustomSlots.map(\.id), [off.id])
    }

    func testEveryGestureKeyIsOffBarAfterReset() {
        let key = gesture("k")
        let layout = KeybarLayout.default.appending(.custom(key.id), to: .middle)
        let reset = settings(layout: layout, slots: [key], macros: [macroA]).resettingKeepingLibrary()
        XCTAssertEqual(reset.offBarCustomSlots.map(\.id), [key.id], "Reset keeps the key; Add must offer it")
        XCTAssertEqual(reset.library.customSlots, [key])
    }

    func testNothingOffBarWhenAllGestureKeysAreOnTheBar() {
        let key = gesture("k")
        let layout = KeybarLayout.default.appending(.custom(key.id), to: .right)
        XCTAssertEqual(settings(layout: layout, slots: [key]).offBarCustomSlots, [])
        XCTAssertEqual(settings().offBarCustomSlots, [])
    }

    func testOffBarKeepsLibraryOrder() {
        let s = settings(slots: [gesture("z"), gesture("m"), gesture("a")])
        XCTAssertEqual(s.offBarCustomSlots.map(\.id.raw), ["z", "m", "a"])
    }

    // MARK: - pinned (KEYBAR-7)

    func testIsPinnedFollowsTheBar() {
        let layout = KeybarLayout.default.appending(.pinnedMacro(macroA.id), to: .middle)
        XCTAssertTrue(settings(layout: layout, macros: [macroA]).isPinned(macroA.id))
        XCTAssertFalse(settings(macros: [macroA]).isPinned(macroA.id))
        XCTAssertFalse(settings(layout: layout, macros: [macroA]).isPinned(MacroID("other")))
    }

    // MARK: - editing a macro keeps its id (KEYBAR-3)

    /// Saving an edit upserts under the same id: the name and body change, the macro
    /// stays pinned and bound, and no second copy appears.
    func testEditingAMacroKeepsItsKeysAndDoesNotDuplicate() {
        let key = gesture("k")   // binds macro "a" on tap
        let layout = KeybarLayout.default.appending(.pinnedMacro(macroA.id), to: .middle)
            .appending(.custom(key.id), to: .middle)
        var s = settings(layout: layout, slots: [key], macros: [macroA])
        XCTAssertEqual(s.keyCount(using: macroA.id), 2)

        let edited = Macro(id: macroA.id, name: "Deploy", body: [MacroEvent(key: .char("z"))])
        s.library.upsertMacro(edited)

        XCTAssertEqual(s.library.macros, [edited])
        XCTAssertEqual(s.library.macro(macroA.id)?.name, "Deploy")
        XCTAssertEqual(s.keyCount(using: macroA.id), 2, "both keys still use the edited macro")
        XCTAssertTrue(s.isPinned(macroA.id))
    }

    // MARK: - addable built-ins and Hide keyboard (NEW-5)

    func testHideKeyboardIsNotOnTheDefaultBarButIsAddable() {
        XCTAssertFalse(KeybarLayout.default.allSlots.contains(.hideKeyboard))
        XCTAssertEqual(KeybarSettings.default.addableBuiltIns, [.hideKeyboard])
    }

    func testAddableBuiltInsListsRemovedKeysInFixedOrder() {
        let layout = KeybarLayout.default.removing(.symbol("$"))!.removing(.tab)!
        XCTAssertEqual(KeybarSettings(layout: layout).addableBuiltIns,
                       [.symbol("$"), .tab, .hideKeyboard])
    }

    func testHideKeyboardDisappearsFromAddOnceOnTheBar() {
        let layout = KeybarLayout.default.appending(.hideKeyboard, to: .right)
        XCTAssertEqual(KeybarSettings(layout: layout).addableBuiltIns, [])
    }

    func testHideKeyboardSlotRoundTripsAndIsRemovableInAnyRegion() throws {
        let data = try JSONEncoder().encode(KeybarSlot.hideKeyboard)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"kind":"hideKeyboard"}"#)
        XCTAssertEqual(try JSONDecoder().decode(KeybarSlot.self, from: data), .hideKeyboard)
        XCTAssertTrue(KeybarLayout.isRemovable(.hideKeyboard))
        XCTAssertEqual(KeybarLayout.allowedRegions(for: .hideKeyboard), [.left, .middle, .right])
    }

    func testHideKeyboardIsNotOnTheCompactBar() {
        let layout = KeybarLayout.default.appending(.hideKeyboard, to: .right)
        let c = compactKeybarContent(layout: layout, fnEngaged: false)
        XCTAssertFalse(c.left.contains(.hideKeyboard))
        XCTAssertFalse(c.right.contains(.hideKeyboard))
    }

    func testHideKeyboardEditorTitle() {
        XCTAssertEqual(keybarEditorTitle(for: .hideKeyboard, library: .empty), "Hide keyboard")
    }

    /// After the key lowers the keyboard the terminal is no longer first responder; the
    /// existing tap-to-restore decision brings it back and consumes that tap.
    func testTapRestoresTheKeyboardAfterHideKeyboard() {
        let action = keyboardRestoreAction(isFirstResponder: false, keyboardVisible: false)
        XCTAssertEqual(action, .becomeFirstResponder)
        XCTAssertTrue(tapRestoresKeyboard(action: action, hardwareKeyboardConnected: false))
    }
}
