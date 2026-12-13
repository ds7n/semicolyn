// SPDX-FileCopyrightText: 2026 True Positive LLC
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import SemicolynKit

/// Settings → Suggestions & Privacy: the all-hosts "Don't learn from my typing"
/// default (the same Connection Defaults value; a host can still override it in its
/// editor), the "Learned words" count and the predictor panic-purge ("Clear Learned
/// Suggestions…"), and a read-only "Keystroke logging" row that links to Diagnostics,
/// where it is changed. Below those, the device-only privacy settings
/// (`PrivacyPreferences`): the app-switcher cover, clipboard sharing and expiry, and
/// third-party keyboards.
///
/// Purge wiring: `AppStores.shared.purgePredictorLearned()` resets the live
/// session's in-memory engine (via the `activePredictorSession` registration) BEFORE
/// deleting the on-disk store. So a purge is complete whether Settings is reached
/// from the host list (no session) or mid-session; there is no stale-write-back
/// window. The bundled seed suggestions (shipped app content, no secret) remain.
struct PrivacySettingsView: View {
    /// Edits the Defaults record live, like Connection Defaults.
    @StateObject private var defaultsVM = DefaultsEditorViewModel()
    @State private var confirming = false
    @State private var purged = false
    /// The "Learned words" row: nil until the first read finishes.
    @State private var learnedWords: LearnedWordsValue?

    @AppStorage(DiagnosticsContent.loggingEnabledKey) private var loggingEnabled = false
    @AppStorage(LogCategory.input.storageKey) private var inputCategoryOn = LogCategory.input.defaultOn
    @AppStorage(RemoteLogConfig.keystrokeContentKey) private var keystrokeContent = false

    @AppStorage(PrivacyPreferences.Key.hideInAppSwitcher)
    private var hideInAppSwitcher = PrivacyPreferences.Default.hideInAppSwitcher
    @AppStorage(PrivacyPreferences.Key.shareCopiesAcrossDevices)
    private var shareCopies = PrivacyPreferences.Default.shareCopiesAcrossDevices
    @AppStorage(PrivacyPreferences.Key.clearCopiedAfter)
    private var clearCopiedAfter = PrivacyPreferences.Default.clearCopiedAfter.rawValue
    @AppStorage(PrivacyPreferences.Key.allowThirdPartyKeyboards)
    private var allowThirdPartyKeyboards = PrivacyPreferences.Default.allowThirdPartyKeyboards

    /// For `openSessions`: Erase All Data is only offered with no session open.
    @ObservedObject private var stores = AppStores.shared

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(
                    get: { defaultsVM.defaults.semicolyn.value?.predictor?.incognito ?? false },
                    set: { newIncognito in
                        var cfg = defaultsVM.defaults.semicolyn.value ?? SemicolynConfig()
                        var predictor = cfg.predictor ?? PredictorConfig()
                        predictor.incognito = newIncognito
                        cfg.predictor = predictor
                        defaultsVM.defaults.semicolyn = .explicit(cfg)
                    }
                )) {
                    Text(privateModeLabel)
                }
            } header: {
                Text("Suggestions")
            } footer: {
                Text("Applies to every host unless the host changes it. Word suggestions still appear from the built-in dictionary.")
            }

            Section {
                LabeledContent("Learned words", value: learnedWordsText)
                Button(role: .destructive) { InputClickFeedback.play(); confirming = true } label: {
                    Label("Clear Learned Suggestions…", systemImage: "trash")
                }
                .confirmationDialog("Clear learned suggestions?",
                                    isPresented: $confirming, titleVisibility: .visible) {
                    Button("Clear", role: .destructive) {
                        InputClickFeedback.play()
                        do {
                            try AppStores.shared.purgePredictorLearned()
                            // The live engine's reset is queued on its actor, so reading it
                            // back now could race; a successful purge leaves nothing learned.
                            learnedWords = .count(0)
                        } catch {
                            Task { await refreshLearnedWords() }
                        }
                        purged = true
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This can't be undone. Built-in suggestions are kept.")
                }
            } footer: {
                Text("Removes words learned from your typing. Built-in suggestions stay.")
            }

            Section {
                Toggle("Hide screen in app switcher", isOn: $hideInAppSwitcher)
            } header: {
                Text("Screen")
            } footer: {
                Text("When you leave the app, the terminal is covered so the app switcher doesn't show it.")
            }

            Section {
                Toggle("Share copies with my other devices", isOn: $shareCopies)
                Picker("Clear copied text after", selection: $clearCopiedAfter) {
                    ForEach(ClipboardClearAfter.allCases, id: \.rawValue) { choice in
                        Text(choice.label).tag(choice.rawValue)
                    }
                }
            } header: {
                Text("Clipboard")
            } footer: {
                Text("When sharing is off, text you copy stays on this device instead of going to your other devices through Universal Clipboard. Text a server copies always stays on this device.")
            }

            Section {
                Toggle("Allow third-party keyboards", isOn: $allowThirdPartyKeyboards)
            } header: {
                Text("Keyboard")
            } footer: {
                Text("A third-party keyboard can see everything you type, including passwords. A change takes effect after the app restarts.")
            }

            Section {
                NavigationLink {
                    DiagnosticsSettingsView()
                } label: {
                    LabeledContent("Keystroke logging",
                                   value: keystrokeLoggingSummary(loggingEnabled: loggingEnabled,
                                                                  inputCategoryOn: inputCategoryOn,
                                                                  contentOn: keystrokeContent))
                }
            } footer: {
                Text("Change it in Diagnostics.")
            }

            Section {
                NavigationLink {
                    EraseAllDataView()
                } label: {
                    Label("Erase All Data", systemImage: "trash")
                        .foregroundStyle(stores.openSessions == 0 ? Color.red : Color.secondary)
                }
                .disabled(stores.openSessions > 0)
            } footer: {
                Text(stores.openSessions == 0
                     ? "Removes everything Semicolyn stores on this device."
                     : "Close your open sessions first.")
            }
        }
        .navigationTitle("Suggestions & Privacy")
        .task { await refreshLearnedWords() }
        .alert("Learned suggestions cleared", isPresented: $purged) {
            Button("OK", role: .cancel) { InputClickFeedback.play() }
        }
        .alert("Couldn't save", isPresented: Binding(
            get: { defaultsVM.saveError != nil },
            set: { if !$0 { defaultsVM.saveError = nil } }
        )) {
            Button("OK", role: .cancel) { InputClickFeedback.play(); defaultsVM.saveError = nil }
        } message: {
            Text(defaultsVM.saveError ?? "")
        }
    }

    /// What the "Learned words" row shows.
    private enum LearnedWordsValue {
        case count(Int)
        /// The sealed file exists but can't be read (device locked).
        case unavailable
    }

    private var learnedWordsText: String {
        switch learnedWords {
        case nil: return ""
        case .count(0)?: return "None"
        case let .count(n)?: return n.formatted()
        case .unavailable?: return "Unavailable while locked"
        }
    }

    /// Reads the learned word count: from the live session's engine when one is
    /// learning, otherwise from the sealed file (off the main actor; it decrypts
    /// about a megabyte).
    private func refreshLearnedWords() async {
        if let session = stores.activePredictorSession {
            let count = await session.learnedWordCount()
            learnedWords = .count(count)
            return
        }
        let store = stores.predictorLearnedStore()
        let load = await Task.detached(priority: .userInitiated) { store.load() }.value
        switch load {
        case let .found(state): learnedWords = .count(state.unigram.literalCount)
        case .absent: learnedWords = .count(0)
        case .unreadable: learnedWords = .unavailable
        }
    }
}
