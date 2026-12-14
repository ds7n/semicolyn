// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SemicolynKit
import SwiftUI

/// The predictive-input row: a **constant-height** strip of full-height suggestion slots
/// above the keybar (predictor spec §"Suggestion surface"). Slots are equal while every
/// word fits; a long word borrows width from shorter ones (Kit `suggestionSlotWidths`),
/// and only a word that still cannot fit is truncated. The row is
/// ALWAYS present at a fixed height, empty when there are no suggestions, otherwise 3 or
/// 4 slots by width (Kit `suggestionSlotCount`; no scrolling). This is what "never reflows
/// the keybar" requires: the earlier design collapsed the row to zero when empty, so a
/// suggestion tick grew the whole input accessory (40→74pt) and jumped the terminal
/// (device 2026-07-24). A fixed height keeps the terminal grid constant in every
/// prediction state; words fade in/out WITHIN the reserved row, never resizing it.
/// With "Show suggestions" off the whole row is absent (no height at all) and nothing is
/// learned (Kit `resolvedLearningPause`).
struct PredictorStripView: View {
    /// Fixed row height (pt). Reserved whether or not suggestions are present, so the
    /// input-accessory height, and thus the terminal grid, never changes. Each slot is the
    /// full row height, so the whole strip is the touch target.
    static let rowHeight = CGFloat(PredictorStripLayout.rowHeight)

    /// Actions (accept a slot, forget the last line) still route through the VM;
    /// only the observed *suggestion state* comes from the split-out slice, so a
    /// suggestion tick re-renders this strip alone (Plan B §B1).
    let vm: ConnectionViewModel
    @ObservedObject var predictorVM: PredictorViewModel
    /// Read for "Show suggestions" (off removes the row).
    @ObservedObject var keybarSettings: KeybarSettingsStore
    @Environment(\.theme) private var theme
    /// Shared with the keybar: a suggestion is word text, the same size as Esc and macro names.
    @Environment(\.keybarTypography) private var typography

    @State private var showForgetToast = false
    /// The word under the finger since touch-down; a re-render mid-press cannot change it.
    @State private var pressedWord: String?

    private var hasSuggestions: Bool { !predictorVM.suggestions.isEmpty }

    var body: some View {
        if keybarSettings.settings.showSuggestions { row }
    }

    private var row: some View {
        GeometryReader { geo in
            strip(width: geo.size.width)
                // GeometryReader places its child top-leading; keep the slots vertically centred.
                .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
        }
        .frame(height: Self.rowHeight)                 // CONSTANT, reserved even when empty
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(theme.predictor.stripBg))
        .overlay(alignment: .trailing) {
            if showForgetToast {
                Text("Last line forgotten")
                    .font(.caption2)
                    .foregroundStyle(Color(theme.predictor.suggestionText))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color(theme.predictor.stripBg))
                    .clipShape(Capsule())
                    .padding(.trailing, CGFloat(PredictorStripLayout.eraserWidth) + 6)
                    .transition(.opacity)
            }
        }
        // Fade slots in/out WITHIN the fixed row, no height change, so the keybar and
        // terminal never reflow. (The old `.move(edge:.bottom)` transition combined with
        // a collapsing row was the reflow source.)
        .animation(.easeInOut(duration: 0.12), value: predictorVM.suggestions)
    }

    private func strip(width: CGFloat) -> some View {
        let available = PredictorStripLayout.slotWidth(stripWidth: Double(width), eraserShown: hasSuggestions)
        let count = suggestionSlotCount(width: available)
        let words = predictorVM.suggestions.map(\.text)
        // A 1 pt divider sits between two filled slots; the slots share what is left.
        let dividers = max(0, min(words.count, count) - 1)
        let widths = suggestionSlotWidths(ideal: words.prefix(count).map(naturalWidth),
                                          count: count,
                                          available: available - Double(dividers))
        return HStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { index in
                    // A divider only between two filled slots: none on an empty strip,
                    // none trailing after the last suggestion.
                    if index > 0 && index < words.count {
                        Rectangle()
                            .fill(Color(theme.text.secondary).opacity(0.25))
                            .frame(width: 1)
                            .padding(.vertical, 6)
                    }
                    slot(index: index, word: words.indices.contains(index) ? words[index] : nil,
                         width: CGFloat(widths.indices.contains(index) ? widths[index] : 0))
                }
            }
            .padding(.leading, CGFloat(PredictorStripLayout.leadingPadding))
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Trailing forget-last-line affordance (L7 surgical forget). Only tappable
            // when there is something learned to forget (i.e. suggestions present).
            if hasSuggestions {
                Button {
                    vm.forgetLastLine()
                    withAnimation { showForgetToast = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        withAnimation { showForgetToast = false }
                    }
                } label: {
                    // The glyph is small, the touch target is the full 44 pt width of the
                    // row, so the last suggestion sits well clear of it.
                    Image(systemName: "eraser")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(theme.predictor.suggestionText))
                        .frame(width: CGFloat(PredictorStripLayout.eraserWidth), height: Self.rowHeight)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Forget what I just typed")
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// One equal-width, full-height slot. An empty slot is blank and not a button. The tap
    /// accepts only if the slot still holds the word captured at touch-down (Kit `acceptedSuggestionIndex`).
    /// A word's natural slot width: its text in the suggestion font plus the slot's
    /// horizontal padding (6 pt each side).
    private func naturalWidth(_ word: String) -> Double {
        let font = UIFont.systemFont(ofSize: CGFloat(typography.suggestionSize))
        let text = (word as NSString).size(withAttributes: [.font: font]).width
        return Double(text.rounded(.up)) + 2 * Self.slotHorizontalPadding
    }

    /// Horizontal padding inside a suggestion slot (pt).
    private static let slotHorizontalPadding = 6.0

    @ViewBuilder
    private func slot(index: Int, word: String?, width: CGFloat) -> some View {
        if let word {
            Button {
                let current = predictorVM.suggestions.map(\.text)
                let pressed = pressedWord ?? word
                pressedWord = nil
                guard let accepted = acceptedSuggestionIndex(pressed: pressed, index: index, current: current)
                else { return }
                InputClickFeedback.play()
                vm.acceptSuggestion(index: accepted)
            } label: {
                Text(word)
                    // The normal app font, like the iOS keyboard's suggestion bar.
                    .font(.system(size: typography.suggestionSize))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(Color(theme.predictor.suggestionText))
                    .padding(.horizontal, CGFloat(Self.slotHorizontalPadding))
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SuggestionSlotButtonStyle(
                pressedBackground: Color(theme.predictor.suggestionBg),
                onPressStart: { pressedWord = word }))
        } else {
            Color.clear.frame(width: width).frame(maxHeight: .infinity)
        }
    }
}

/// Transparent on the strip until touched, then the suggestion background while pressed.
private struct SuggestionSlotButtonStyle: ButtonStyle {
    let pressedBackground: Color
    /// Called when the touch lands (isPressed turns true).
    let onPressStart: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? pressedBackground : Color.clear)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed { onPressStart() }
            }
    }
}
