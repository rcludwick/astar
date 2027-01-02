// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import SwiftUI

#if os(macOS)
    import AppKit
#endif

extension MainPanel {
    var devicesPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            settingsHeader
            Divider()
            // A List (not a ScrollView) so Audio configs get native drag-to-
            // reorder via .onMove; they sit at the top.
            // ScrollViewReader wraps it so Audio configs' + can scroll a
            // freshly created card into view.
            ScrollViewReader { proxy in
                List {
                    // The audio setup comes first: the audio configs
                    // are what gets changed most often, and the mic
                    // profiles they reference sit directly under them.
                    SetupsView(scroll: proxy)
                    MicProfilesView()
                    // App-wide, so it follows the audio configs
                    // rather than living inside one: every config
                    // transmits under the same time-out, whatever is
                    // keying.
                    TransmitTimeoutSettingsView()
                    // Who you are comes before the rest of what you own:
                    // the callsign and radio ID identify the operator
                    // (astar-c9d2).
                    StationIdentityView()
                    SettingsSection(.account) {
                        CredentialsView()
                            .listRowSeparator(.hidden)
                    }
                    // The other network you log in to, beside the first:
                    // the same callsign, password and auto-login the
                    // EchoLink pane's form uses.
                    EchoLinkSettingsView()
                    // Below the account, not beside the callsign: a DMR ID is
                    // one network's credential, and that network is not
                    // dialable yet (astar-a7c5).
                    DmrSettingsView()
                    // Its own section, not a second field in DMR's: NXDN ids
                    // are 16-bit and a registered DMR ID does not fit in one,
                    // so they are two numbers, not one shown twice.
                    NxdnSettingsView()
                    RadioIDSettingsView()
                    // Next to the network credentials it unlocks: D-Star,
                    // Fusion, NXDN and DMR all need a trusted stick.
                    HardwareSettingsView()
                    VocoderSettingsView()
                    FavoritesSettingsView(directoryRevision: $directoryRevision)
                    ReflectorSettingsView()
                    SpectrumSettingsView()
                    RecordingSettingsView()
                    SstvSettingsView()
                    // On a phone the App Store handles updates.
                    #if os(macOS)
                        UpdatesSettingsView()
                    #endif
                    ConfigTransferView(directoryRevision: $directoryRevision)
                }
                .listStyle(.inset)
                .astarCloseSections()
                .scrollContentBackground(.hidden)  // let the window's blur show through
                .environment(\.defaultMinListRowHeight, 4)
                // "Open Hardware Settings…" and friends: scroll to the
                // section they named, once, then forget it.
                .onAppear { scrollToSettingsAnchor(proxy) }
                .onChange(of: navigation.settingsAnchor) { _ in
                    scrollToSettingsAnchor(proxy)
                }
            }
        }
        // `focusNewID` is claimed only by the new card's own `onAppear`
        // (see `ConfigCard`) — if that row never mounts before Settings is
        // left (closed right after "+", or the row never scrolled into
        // view), the flag strands. Left set, the NEXT time that same card
        // appears it would spontaneously re-expand and steal the keyboard,
        // long after "new" stopped being true.
        .onDisappear { setups.focusNewID = nil }
        .environment(settingsDisclosure)
    }

    /// The Back chevron (⌘[) and the title that every pane's header starts with.
    private func paneTitle(_ title: String) -> some View {
        HStack(spacing: AstarSpace.gutter) {
            PaneBackButton(label: "Back") { navigation.goBack() }
                .keyboardShortcut("[", modifiers: .command)
            Text(title).font(.astar(.headline))
        }
    }

    /// On one line, or at large text with the buttons under the title.
    var settingsHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AstarSpace.gutter) {
                paneTitle("Settings").fixedSize()
                Spacer()
                settingsHeaderButtons.fixedSize()
            }
            VStack(alignment: .leading, spacing: 0) {
                paneTitle("Settings")
                settingsHeaderButtons
            }
        }
        .padding(.horizontal, AstarSpace.paneH)
        .padding(.vertical, PaneBackButton.headerEdge)
    }

    private var settingsHeaderButtons: some View {
        HStack(spacing: AstarSpace.gutter) {
            setUpAstarButton
            SettingsExpandAllButton()
        }
    }

    /// **Set up astar…**, at the top of Settings. Off during a call or a
    /// dial, because the wizard would close again as soon as it opened.
    private var setUpAstarButton: some View {
        let busy = isInCall || session.isConnecting
        return Button("Set up astar…") {
            wizard.open()
            navigation.show(.setupWizard)
        }
        .astarButton(size: .small)
        .disabled(busy)
        .help(
            busy
                ? "Setup is available when no call or dial is up. Hang up first."
                : "Go through the setup one step at a time")
    }

    /// Scroll Settings to the anchor something outside it asked for. On the
    /// next turn, so the List has laid its rows out first. A folded section
    /// has no rows to scroll to, so the anchor's section opens first, and
    /// the scroll waits a little longer for the rows that opening mounts.
    private func scrollToSettingsAnchor(_ proxy: ScrollViewProxy) {
        guard let anchor = navigation.settingsAnchor else { return }
        let opened = settingsDisclosure.reveal(anchor)
        DispatchQueue.main.asyncAfter(deadline: .now() + (opened ? 0.05 : 0)) {
            withAnimation(
                AstarMotion.animation(.easeInOut(duration: 0.25), reduceMotion: reduceMotion)
            ) {
                proxy.scrollTo(anchor, anchor: .top)
            }
            navigation.settingsAnchor = nil
        }
    }

    /// The reflector directory as a pane of this window (astar-5a41),
    /// entered from the dial card's magnifying glass and left the same way
    /// Settings is.
    var reflectorsPane: some View {
        ReflectorSearchPane(
            preferredNetwork: DirectorySearchNetwork.preferred(for: selectedNetwork),
            onBack: { navigation.goBack() },
            onSelect: { text, network in
                // Switch the picker to the chosen reflector's own network
                // before filling the field — the pane can browse past the
                // network the dial is set to, and text resolved against the
                // wrong one silently finds nothing. Same move the favorites
                // menu already makes, and an EchoLink station switches to
                // EchoLink. Unavailable networks cannot appear here:
                // `Network.resolve` refuses them, so this cannot select a
                // segment that is not offered.
                if let appNetwork = network.appNetwork,
                    availableNetworks.contains(appNetwork)
                {
                    dialer.networkRaw = appNetwork.rawValue
                }
                // The pane hands back dial text, not a target: the dial field
                // stays the single source of truth for what Connect will dial.
                // Selecting never connects — that is still a deliberate second
                // action.
                dialer.target = text
            }
        )
    }

    /// The EchoLink station list as a pane of this window, entered from
    /// the dial row's magnifying glass the way the reflector directory
    /// is. Choosing a station fills the dial field and returns; Connect is
    /// still the dial row's, a deliberate second action.
    var echolinkStationsPane: some View {
        EchoLinkStationsPane(
            onBack: { navigation.goBack() },
            onChoose: { text in
                // The pane is only reachable with EchoLink selected, but
                // say so anyway: the field's text means nothing elsewhere.
                dialer.networkRaw = Network.echolink.rawValue
                dialer.target = text
            },
            onOpenSettings: { navigation.showSettings(at: .echolink) })
    }

    /// The mic analyzer, with the same header chrome as Settings — a Back
    /// chevron (⌘[) and a title — so every pane is entered and left the same
    /// way. The analyzer's own controls carry no close button for that reason.
    var micAnalyzerPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: AstarSpace.gutter) {
                paneTitle("Mic Analyzer")
                Spacer()
                // Lets an operator characterize several mics in one visit
                // instead of backing out and re-entering the pane per mic.
                // `seedsFromProfile: false`: the mic on screen is a deliberate
                // choice already, not a gap to fill from the active profile.
                AddButton(help: "Add a mic profile") {
                    micAnalyzer.startNew(
                        input: micAnalyzer.vm.selectedInput, seedsFromProfile: false)
                }
            }
            .padding(.horizontal, AstarSpace.paneH)
            .padding(.vertical, PaneBackButton.headerEdge)
            Divider()
            // Scrolls like the other panes' lists do: at the window's 450 pt
            // minimum height the canvas, a three-row control fold and an error
            // line are at the budget. `minHeight: geo.size.height` keeps the
            // spectrum filling the pane whenever there IS room — without it a
            // ScrollView proposes nil and the canvas collapses to its 220 pt
            // minimum with dead space below.
            GeometryReader { geo in
                ScrollView {
                    // The view starts the monitor in `onAppear` and releases it
                    // in `onDisappear`; the switch above rebuilds it per visit,
                    // so the mic is open only while the pane is on screen.
                    MicAnalyzerView(vm: micAnalyzer.vm)
                        .frame(minHeight: geo.size.height)
                }
            }
        }
    }

    /// Default window width per pane. The user's own window size wins over
    /// all of these; they only set what a fresh window opens at.
    var idealPaneWidth: CGFloat {
        switch navigation.pane {
        // Wide enough for the regular six-segment network picker, so a fresh
        // window opens on the full control rather than its folded forms.
        // Measured on macOS 27: 440 still folds to the small control, 470
        // shows the regular one.
        case .call: return 470
        case .settings: return 390
        case .reflectors: return 390
        case .echolinkStations: return 420
        case .micAnalyzer: return 480
        case .setupWizard: return 390
        }
    }

    var idealPaneHeight: CGFloat {
        switch navigation.pane {
        case .call: return 550
        case .settings: return 670
        case .reflectors: return 620
        case .echolinkStations: return 620
        case .micAnalyzer: return 560
        case .setupWizard: return 620
        }
    }

    /// Collapsible "Quick settings" box under the dialing section: the simple
    /// config (Setup chooser, devices, volume/mic gain, VOX/processing) tucked
    /// behind an `AstarDisclosure` so the main page stays compact until you
    /// need it. Expansion is remembered across launches (`ui.quickSettingsExpanded`).
    var quickSettings: some View {
        AstarDisclosure(isExpanded: $quickSettingsExpanded) {
            QuickConfigView(networkContext: selectedNetwork)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, AstarMetrics.disclosureTail)
        } label: {
            Label("Quick settings", icon: .sliders)
                .font(.astar(.callout, .medium))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, AstarMetrics.disclosureEdge)
    }
}
