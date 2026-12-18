// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

#if os(macOS)
    import AstarCore
    import Foundation
    import Observation

    /// The panes the main window can show (astar-1f7d, astar-5a41).
    ///
    /// Not a navigation stack: astar's window is one level deep everywhere, so
    /// a flat enum says exactly what a stack would and cannot get out of step
    /// with itself. Back returns to `.call` unless the pane was entered through
    /// `show(_:)`, which remembers where it came from.
    enum AppPane: Equatable {
        /// The dial card, status and meters — astar's actual job.
        case call
        /// Devices, account, favorites, directory.
        case settings
        /// Browse and search the cached reflector directory.
        case reflectors
        /// Browse and search the EchoLink station list, entered from the dial
        /// card's magnifying glass while EchoLink is the selected network.
        case echolinkStations
        /// Live mic spectrum + the stay-silent characterization that saves a
        /// mic profile.
        case micAnalyzer
        /// The setup wizard: one question at a time, from the first launch
        /// or Settings' **Set up astar…**.
        case setupWizard

        /// A pane that is for setting astar up, so PTT buttons must not
        /// operate it while it is open (`SetupPaneButtonRule`).
        var isSetupPane: Bool { self == .settings || self == .setupWizard }

        /// Whether the 20 Hz poll runs on this pane whatever else is going
        /// on: the call card's meters, and the wizard's level bar and
        /// push-to-talk indicator (`PollPolicy`).
        var keepsPolling: Bool { self == .call || self == .setupWizard }
    }

    // `SettingsAnchor` lives in AstarCore (SettingsSections.swift) beside the
    // collapsible sections it opens, so its section mapping is unit-tested.

    /// Which pane the main window is showing (astar-1f7d).
    ///
    /// `MenuPopover` used to own this as private `@State`, which was fine while the
    /// only way into Settings was its own footer button. The main menu's
    /// `Settings…` item (⌘,) has to reach the same pane from outside the view
    /// tree, so the flag moved out here and the popover observes it.
    ///
    /// There is exactly ONE settings surface in astar, and this is what keeps it
    /// that way: ⌘, and the footer button drive the same pane rather than the menu
    /// opening a second, competing settings window.
    @MainActor
    @Observable
    final class AppNavigation {
        /// The pane on screen. Everything else here is a view onto this.
        var pane: AppPane = .call {
            didSet {
                if pane.isSetupPane != oldValue.isSetupPane {
                    onSetupPaneChange?(pane.isSetupPane)
                }
            }
        }

        /// Told when a setup pane (Settings, later the wizard) opens or
        /// closes. The app points it at `CallSession.setupPaneOpen`, so the
        /// PTT buttons follow `SetupPaneButtonRule`.
        @ObservationIgnored var onSetupPaneChange: ((Bool) -> Void)?

        /// True while the main window shows Settings instead of the call UI.
        ///
        /// Derived rather than stored — the menu bar and the footer button both
        /// speak in these terms, and a second stored flag is a second thing that
        /// can disagree with `pane`.
        var showsSettings: Bool {
            get { pane == .settings }
            set { pane = newValue ? .settings : .call }
        }

        /// One remembered "Back goes here instead of `.call`": the pane it applies
        /// to (`onPane`) and where Back should land from it (`returnsTo`).
        ///
        /// One slot, not a stack: astar's window is still one level deep. What
        /// changed is that a pane can be reached from *two* places (the mic
        /// analyzer opens from Settings and from Quick settings on the call card),
        /// and a Back that always went to `.call` threw the Settings context away.
        ///
        /// `onPane` is what keeps a stale target from firing: if something else
        /// moved the window on (⌘, while the analyzer is up, say), the recorded
        /// pane no longer matches and Back falls back to `.call`.
        @ObservationIgnored private var returnTarget: (onPane: AppPane, returnsTo: AppPane)?

        /// Where Settings should scroll to when it next appears, if anywhere.
        /// The Settings pane consumes it (sets it back to `nil`) once scrolled.
        var settingsAnchor: SettingsAnchor?

        /// Open Settings scrolled to `anchor`. Back returns to wherever the
        /// operator was, exactly as for any pane with more than one way in.
        func showSettings(at anchor: SettingsAnchor) {
            settingsAnchor = anchor
            show(.settings)
        }

        /// Show `pane`, remembering the pane on screen as where Back returns to.
        ///
        /// Only for panes with more than one way in. Entries that are always
        /// reached from the call card (`showsSettings`, the reflector directory)
        /// set `pane` directly and record nothing, so their Back still lands on
        /// `.call`.
        func show(_ pane: AppPane) {
            guard self.pane != pane else { return }
            returnTarget = (onPane: pane, returnsTo: self.pane)
            self.pane = pane
        }

        /// Back out of whatever pane is up — to whoever opened it, or the call
        /// card. One level either way, because there is only one.
        func goBack() {
            if let target = returnTarget, target.onPane == pane {
                pane = target.returnsTo
            } else {
                pane = .call
            }
            returnTarget = nil
        }

        /// Opens the SSTV Pictures window. A separate window, not a pane: a
        /// gallery wants room the call window does not have. Set by the
        /// status item controller, which owns the app's windows.
        @ObservationIgnored var sstvGalleryOpener: (() -> Void)?

        /// Show the SSTV Pictures window, from Settings → SSTV or the call
        /// card's picture panel.
        func showSstvGallery() { sstvGalleryOpener?() }
    }
#endif
