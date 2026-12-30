// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import AstarCore
import AstarStation
import SwiftUI

/// Browse and search the cached reflector directory (astar-refl-ui).
///
/// A pane of the main window, reached and left the same way Settings is: a
/// Back chevron in a header, ⌘[ to leave (astar-5a41). It began as a sheet,
/// on the reasoning that a list of 3,000 reflectors should not grow a 330 pt
/// popover — but the window is resizable, Settings had already established
/// what a full-window pane looks like here, and a sheet over a popover is a
/// second layer of chrome for something that is not modal. Searching the
/// directory is browsing, not a decision the app is blocked on.
///
/// **Selecting a row fills the dial field and dismisses — it never
/// connects.** Dialling stays a deliberate second action, the same as
/// every other way of putting a target in that field.
///
/// Two steps, not one, for the module-bearing networks: pick a reflector,
/// then pick a room. That is not ceremony. On D-Star the module *is* the
/// room, the registry publishes none of them, and a picker that quietly
/// filled in "A" would put an operator into someone else's conversation
/// keyed up under their own callsign. The letter is asked for, out loud.
///
/// While EchoLink is logged in, the directory's EchoLink stations are
/// searched alongside the reflectors and the filter offers EchoLink. They
/// come from the login, not the reflector feed, so they leave the list
/// (and the filter) the moment the login ends. The search itself is
/// AstarCore's (`ReflectorDirectory.search(_:filter:echolink:)`).
struct ReflectorSearchPane: View {
    /// Pre-selects the network filter — whatever the dial field is set to
    /// dial right now. `nil` means the app network has no directory
    /// counterpart (AllStar), and the pane opens showing everything.
    let preferredNetwork: DirectorySearchNetwork?
    /// Hands back the finished dial text **and the network it belongs
    /// to**. The pane writes a string, not a target: the dial field stays
    /// the single source of truth for what will be dialled, so there is no
    /// second place holding half of it.
    ///
    /// The network travels with it because the filter can be changed. Pick
    /// a D-Star reflector while the picker sits on M17 and the text is
    /// perfectly good — it just resolves against the wrong network, finds
    /// nothing, and falls through to an address parser that fails. Handing
    /// the network back lets the caller switch to it, the same way the
    /// favorites menu already switches to a favorite's own network.
    /// Leave the pane.
    let onBack: () -> Void
    let onSelect: (String, DirectorySearchNetwork) -> Void

    @Environment(ReflectorDirectory.self) private var reflectors
    @Environment(AllStarDirectory.self) private var allstar
    @Environment(CallSession.self) private var session
    @Environment(\.dynamicTypeSize) private var textSize

    @State private var query = ""
    /// The filter the operator chose. Kept apart from the one shown so a
    /// brief EchoLink log-out does not lose it: while EchoLink is away the
    /// pane shows "All networks", and when the login returns it shows
    /// EchoLink again — unless the operator picked something else in the
    /// meantime, which replaces the choice.
    @State private var chosenFilter: DirectorySearchNetwork?
    /// Cached: the window re-renders at the poll rate, and with EchoLink
    /// logged in the two lists together run to thousands of rows, so the
    /// search runs only when one of its inputs changes.
    @State private var results: [DirectorySearchResult] = []
    /// The EchoLink station list made ready to search, rebuilt only when
    /// the list or the login changes, so a keystroke only filters. `nil`
    /// while EchoLink is not logged in.
    @State private var echolinkIndex: EchoLinkSearchIndex?
    /// How many AllStar nodes the current query matches, before the
    /// result limit cuts the list. Set by `refresh`, for the footer.
    @State private var allstarTotalMatches = 0
    /// The reflector whose module is being chosen — the second step. `nil`
    /// while browsing.
    @State private var choosingModuleFor: DirectoryEntry?
    @FocusState private var searchFocused: Bool

    private let memory = ReflectorModuleMemory()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let entry = choosingModuleFor {
                modulePicker(for: entry)
            } else {
                browser
            }
        }
        .onAppear {
            rebuildEchoLinkIndex()
            chosenFilter = preferredNetwork
            refresh()
            searchFocused = true
        }
        // The EchoLink rows follow the login: a refreshed station list
        // re-runs the search, and a log-out takes EchoLink out of the
        // filter, showing "All networks" until the login returns.
        .onChange(of: session.echolinkStations) { _ in
            rebuildEchoLinkIndex()
            refresh()
        }
        .onChange(of: session.echolinkLogin) { _ in
            rebuildEchoLinkIndex()
            refresh()
        }
        // A node list that finishes loading or syncing while the pane is
        // open adds the AllStar filter and its rows.
        .onChange(of: allstar.index.count) { _ in refresh() }
    }

    // MARK: - Step one: find the reflector

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                backButton("Back to the call", action: onBack)
                Text(
                    filter == .allstar
                        ? "AllStar nodes"
                        : echolinkStations == nil
                            ? "Reflectors"
                            : "Reflectors and EchoLink"
                )
                .font(.astar(.headline))
                Spacer()
            }
            .padding(.horizontal, AstarSpace.paneH)
            .padding(.vertical, PaneBackButton.headerEdge)

            SearchAndFilterLayout(leastSearch: echolinkStations == nil ? 180 : 225) {
                HStack(spacing: Self.searchGap) {
                    AstarIconView(.search)
                        .foregroundStyle(AstarTone.secondary)
                        .accessibilityHidden(true)
                    AstarTextField(
                        echolinkStations == nil
                            ? "Name, place or sponsor" : "Name, place, callsign or node",
                        text: $query, bordered: false
                    )
                    .disableAutocorrection(true)
                    .focused($searchFocused)
                    .accessibilityLabel(
                        echolinkStations == nil
                            ? "Search reflectors" : "Search reflectors and EchoLink stations")
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            AstarIconView(.cancelFill)
                                .foregroundStyle(AstarTone.secondary)
                        }
                        .astarIconButton(gap: Self.searchGap)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 7)
                .frame(minHeight: AstarMetrics.fieldHeight)
                .background(
                    AstarColor.wellFaint, in: RoundedRectangle(cornerRadius: AstarRadius.well)
                )
                .frame(minHeight: AstarMetrics.touchTarget)
                // A pop-up, not segments: six networks plus "All" will not
                // fit across a 330 pt popover, and the filter is a
                // narrowing tool rather than a mode.
                AstarPickerRow(
                    "Network filter",
                    selection: Binding(get: { filter }, set: { chosenFilter = $0 }),
                    options: filterOptions)
            }
            .padding(.horizontal, AstarSpace.paneH)
            .padding(.bottom, 8)
            .onChange(of: query) { _ in refresh() }
            .onChange(of: chosenFilter) { _ in refresh() }

            Divider()

            if results.isEmpty {
                if filter == .echolink && (echolinkStations ?? []).isEmpty {
                    emptyState(
                        "Waiting for the station list", "EchoLink’s directory is on its way.")
                } else if filter == .allstar {
                    emptyState("No matches", "No AllStar node matches “\(query)”.")
                } else if reflectors.entries.isEmpty && (echolinkStations ?? []).isEmpty {
                    emptyState(
                        "No directory yet",
                        "astar could not load a reflector list. Try Sync Now in Settings.")
                } else {
                    emptyState("No matches", "Nothing in the directory matches “\(query)”.")
                }
            } else {
                List(results) { result in
                    Group {
                        switch result {
                        case .reflector(let entry): row(for: entry)
                        case .echolink(let station): row(for: station)
                        case .allstar(let node): row(for: node)
                        }
                    }
                    .listRowSeparator(.visible)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }

            Divider()
            footer
        }
    }

    /// The EchoLink stations to search: the directory's list while
    /// logged in, `nil` (none, and no EchoLink filter) otherwise.
    private var echolinkStations: [EchoLinkStationEntry]? {
        session.echolinkLogin == .loggedIn ? session.echolinkStations : nil
    }

    /// The filter in effect: the chosen one while it is on offer, and
    /// "All networks" (`nil`) while it is not — EchoLink while logged out.
    private var filter: DirectorySearchNetwork? {
        DirectorySearchNetwork.keeping(chosenFilter, available: availableNetworks)
    }

    /// The filter's choices: the networks the loaded feed actually
    /// contains, then EchoLink while logged in. See
    /// `DirectorySearchNetwork.available`.
    private var availableNetworks: [DirectorySearchNetwork] {
        DirectorySearchNetwork.available(
            reflectors: reflectors.entries, echolinkLoggedIn: echolinkStations != nil,
            allstarAvailable: allstarIndex != nil)
    }

    /// The AllStar node list to search: `nil` until one is loaded, so the
    /// filter is not offered with nothing behind it.
    private var allstarIndex: AllStarIndex? {
        allstar.index.count > 0 ? allstar.index : nil
    }

    private func refresh() {
        let counted = reflectors.searchCountingAllStar(
            query, filter: filter, echolink: echolinkIndex, allstar: allstarIndex)
        results = counted.results
        allstarTotalMatches = counted.allstarTotalMatches
    }

    private func rebuildEchoLinkIndex() {
        echolinkIndex = echolinkStations.map(EchoLinkSearchIndex.init)
    }

    /// An EchoLink station: callsign, node number, the EchoLink label and
    /// its location and free/busy status. Always choosable — the
    /// directory lists only stations that are on the air.
    private func row(for station: EchoLinkStationEntry) -> some View {
        let subtitle = echolinkSubtitle(for: station)
        return Button {
            onSelect(echolinkDialText(for: station), .echolink)
            onBack()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                rowHeader {
                    // Directory text is written by whoever runs the
                    // station: shown verbatim, never as markup.
                    Text(verbatim: station.call)
                        .font(.astar(.callout, .medium))
                        .lineLimit(headerLines)
                    Text(verbatim: String(station.node))
                        .font(.astar(.caption, face: .mono))
                        .foregroundStyle(AstarTone.secondary)
                        .lineLimit(headerLines)
                } tags: {
                    networkBadge(DirectorySearchNetwork.echolink.displayName)
                }
                Text(verbatim: subtitle)
                    .font(.astar(.caption))
                    .foregroundStyle(AstarTone.secondary)
                    .lineLimit(subtitleLines)
            }
        }
        .astarListRowButton()
        .accessibilityLabel(Text(verbatim: station.call))
        .accessibilityValue(
            Text(verbatim: "EchoLink, node \(station.node), \(subtitle)")
        )
        .accessibilityHint("Fills the dial field")
    }

    /// Location text, then whether the station is free or busy.
    private func echolinkSubtitle(for station: EchoLinkStationEntry) -> String {
        let place = station.description.trimmingCharacters(in: .whitespacesAndNewlines)
        return [place, station.status.spokenName].filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// An AllStar node: number, callsign, then description and location.
    private func row(for node: AllStarNode) -> some View {
        let subtitle = [node.description, node.location]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return Button {
            onSelect(node.node, .allstar)
            onBack()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                rowHeader {
                    Text(verbatim: "\(node.node)  \(node.callsign)")
                        .font(.astar(.callout, .medium))
                        .lineLimit(headerLines)
                } tags: {
                    networkBadge(DirectorySearchNetwork.allstar.displayName)
                }
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.astar(.caption))
                        .foregroundStyle(AstarTone.secondary)
                        .lineLimit(subtitleLines)
                }
            }
        }
        .astarListRowButton()
        .accessibilityLabel(Text(verbatim: "\(node.node) \(node.callsign)"))
        .accessibilityValue(Text(verbatim: "AllStar, \(subtitle)"))
        .accessibilityHint("Fills the dial field")
    }

    /// A row's first line: what it is called, and its tags at the far end. At
    /// the iPhone's accessibility text sizes each has a line of its own, or two
    /// reflectors whose ids differ at the end would read the same.
    @ViewBuilder
    private func rowHeader(
        @ViewBuilder _ names: () -> some View, @ViewBuilder tags: () -> some View
    ) -> some View {
        if textSize.isAccessibilitySize {
            names()
            HStack(spacing: 6) { tags() }
        } else {
            HStack(spacing: 6) {
                names()
                Spacer(minLength: 6)
                tags()
            }
        }
    }

    /// nil is as many as it takes.
    private var headerLines: Int? { textSize.isAccessibilitySize ? nil : 1 }
    private var subtitleLines: Int? { textSize.isAccessibilitySize ? nil : 2 }

    /// The capsule naming a row's network, the same on both kinds of row.
    private func networkBadge(_ name: String) -> some View {
        Text(name)
            .font(.astar(.caption2))
            .foregroundStyle(AstarTone.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(AstarTone.tag, in: Capsule())
    }

    /// Between what is in the search field.
    private static let searchGap: CGFloat = 5

    /// The filter's choices. A network that ships in testing carries the same
    /// test-tube symbol and words as the popover's "In testing" tag, on the
    /// closed picker too while it is chosen.
    private var filterOptions: [AstarOption<DirectorySearchNetwork?>] {
        [AstarOption(value: nil, title: "All networks")]
            + availableNetworks.map { network in
                let name = network.displayName
                guard network.appNetwork?.isInTesting == true else {
                    return AstarOption(value: network, title: name)
                }
                return AstarOption(
                    value: network, title: "\(name) · In testing", icon: .inTesting,
                    spoken: "\(name), in testing")
            }
    }

    /// The app network a row would dial on, when it ships in testing.
    private func inTestingNetwork(for entry: DirectoryEntry) -> Network? {
        Network.matching(entry.network).flatMap { $0.isInTesting ? $0 : nil }
    }

    /// What selecting a dialable row does, plus what a network in testing
    /// is — the spoken counterpart of the row's tag.
    private func dialableHint(for entry: DirectoryEntry) -> String {
        guard let network = inTestingNetwork(for: entry) else { return "Fills the dial field" }
        return "Fills the dial field. \(network.displayName) is in testing and receive only."
    }

    @ViewBuilder
    private func row(for entry: DirectoryEntry) -> some View {
        // The feed's word AND this build's: a P25 row in a build without
        // P25 is listed, greyed, and says why (`directoryRefusal`).
        let dialable = entry.isDialable && session.directoryRefusal(for: entry) == nil
        Button {
            select(entry)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                rowHeader {
                    Text(entry.name)
                        .font(.astar(.callout, .medium))
                        .lineLimit(headerLines)
                    // The id only when it is not already the name — for
                    // D-Star they are the same string and printing it
                    // twice is noise.
                    if entry.name.caseInsensitiveCompare(entry.id) != .orderedSame {
                        Text(entry.id)
                            .font(.astar(.caption, face: .mono))
                            .foregroundStyle(AstarTone.secondary)
                            .lineLimit(headerLines)
                    }
                } tags: {
                    if let testing = inTestingNetwork(for: entry) {
                        InTestingTag(network: testing)
                    }
                    networkBadge(entry.network.displayName)
                }
                if let subtitle = subtitle(for: entry) {
                    Text(subtitle)
                        .font(.astar(.caption))
                        .foregroundStyle(AstarTone.secondary)
                        .lineLimit(subtitleLines)
                }
                // Listed but not dialable is a published state astar is
                // required to honour: show the entry, say why Connect is
                // off, refuse to dial it. Hiding these would make the app
                // look wrong rather than honest.
                if !dialable {
                    Text(unavailableReason(for: entry))
                        .font(.astar(.caption2))
                        .foregroundStyle(AstarTone.tertiary)
                }
            }
        }
        .astarListRowButton()
        .disabled(!dialable)
        .accessibilityLabel(entry.name)
        .accessibilityValue(
            [entry.network.displayName, subtitle(for: entry)]
                .compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityHint(dialable ? dialableHint(for: entry) : unavailableReason(for: entry))
    }

    private func subtitle(for entry: DirectoryEntry) -> String? {
        let parts = [entry.country, entry.plainDescription ?? entry.plainSponsor]
        let joined = parts.compactMap { $0 }.joined(separator: " · ")
        return joined.isEmpty ? nil : joined
    }

    private func unavailableReason(for entry: DirectoryEntry) -> String {
        if let refusal = session.directoryRefusal(for: entry) { return refusal }
        guard let dial = entry.dial else { return "Listed with no way to connect" }
        return "astar can’t dial \(dial.kind) yet"
    }

    /// Fill the field — or ask for the room first.
    private func select(_ entry: DirectoryEntry) {
        guard entry.isDialable, session.directoryRefusal(for: entry) == nil else { return }
        if ReflectorModuleOptions.options(for: entry.dial).isEmpty {
            onSelect(entry.id, .reflector(entry.network))
            onBack()
        } else {
            choosingModuleFor = entry
        }
    }

    // MARK: - Step two: pick the room

    @ViewBuilder
    private func modulePicker(for entry: DirectoryEntry) -> some View {
        let options = ReflectorModuleOptions.options(for: entry.dial)
        let remembered = memory.module(for: entry)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                backButton("Back to the reflector list") { choosingModuleFor = nil }
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name).font(.astar(.headline))
                    Text("Choose a module")
                        .font(.astar(.caption)).foregroundStyle(AstarTone.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, AstarSpace.paneH)
            .padding(.vertical, PaneBackButton.headerEdge)
            Divider()

            ScrollView {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: 6),
                        // Four leave a letter room at the largest text.
                        count: textSize.isAccessibilitySize ? 4 : 6),
                    spacing: 6
                ) {
                    ForEach(options, id: \.self) { letter in
                        moduleButton(letter, for: entry, remembered: remembered)
                    }
                }
                .padding(14)
            }

            Divider()
            VStack(alignment: .leading, spacing: 4) {
                if let remembered {
                    Text("You last used module \(String(remembered)) here.")
                        .font(.astar(.caption))
                        .foregroundStyle(AstarTone.secondary)
                } else {
                    // Said plainly, because the honest answer is that
                    // astar does not know. The registry publishes no
                    // module list, so anything else here would be a guess
                    // wearing a caption.
                    Text(
                        "astar can’t tell which modules are active — ask the reflector’s "
                            + "sponsor or its dashboard."
                    )
                    .font(.astar(.caption))
                    .foregroundStyle(AstarTone.secondary)
                }
                if let dashboard = entry.dashboard, let url = URL(string: dashboard) {
                    Link("Open the reflector dashboard", destination: url)
                        .font(.astar(.caption))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private func moduleButton(
        _ letter: Character, for entry: DirectoryEntry, remembered: Character?
    ) -> some View {
        let isRemembered = letter == remembered
        return Button {
            // A recollection, written down only because the operator
            // actually chose it. Nothing reads this at dial time.
            memory.remember(letter, for: entry)
            onSelect(
                ReflectorDialText.applying(module: letter, to: entry.id),
                .reflector(entry.network))
            onBack()
        } label: {
            Text(String(letter))
                .font(.astar(.callout, isRemembered ? .bold : .regular, face: .mono))
                .foregroundStyle(isRemembered ? AstarColor.link : AstarColor.primary)
                .frame(maxWidth: .infinity, minHeight: 28)
        }
        .astarButton()
        .accessibilityLabel("Module \(String(letter))")
        .accessibilityHint(isRemembered ? "Last used here" : "")
    }

    // MARK: - Chrome

    /// The same chevron Settings uses, with the same ⌘[ — both levels of
    /// this pane go back, and "back" should mean one keystroke everywhere
    /// in this window rather than one per surface.
    private func backButton(
        _ label: String, action: @escaping () -> Void
    ) -> some View {
        PaneBackButton(label: label, action: action)
            .keyboardShortcut("[", modifiers: .command)
    }

    private func emptyState(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .center, spacing: 6) {
            Spacer()
            Text(title).font(.astar(.callout, .medium))
            Text(detail)
                .font(.astar(.caption))
                .foregroundStyle(AstarTone.secondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
    }

    /// The count, and the credit. CC BY requires the attribution wherever
    /// the data appears, and this pane is the place it most obviously
    /// appears — a credit that lives only in Settings is one refactor from
    /// being the only copy, and then from being gone.
    private var countLine: String {
        let limit = AllStarIndex.resultLimit
        let allstarClause =
            allstarTotalMatches > limit
            ? "Showing \(limit) of \(allstarTotalMatches.formatted()) AllStar nodes — type to narrow"
            : "\(allstarRowCount.formatted()) of \((allstarIndex?.count ?? 0).formatted()) AllStar nodes"
        if filter == .allstar { return allstarClause }
        let others = results.count - allstarRowCount
        let base: String
        if let echolinkStations {
            let total = reflectors.entries.count + echolinkStations.count
            base =
                "\(others.formatted()) of \(total.formatted()) reflectors and EchoLink stations"
        } else {
            base = "\(others.formatted()) of \(reflectors.entries.count.formatted()) reflectors"
        }
        return allstarRowCount > 0 ? "\(base) · \(allstarClause)" : base
    }

    private var allstarRowCount: Int {
        results.reduce(0) { count, result in
            if case .allstar = result { return count + 1 }
            return count
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(countLine)
                .font(.astar(.caption2))
                .foregroundStyle(AstarTone.secondary)
            if allstarRowCount > 0 || filter == .allstar, !allstar.feed.attribution.isEmpty {
                Text(allstar.feed.attribution)
                    .font(.astar(.caption2))
                    .foregroundStyle(AstarTone.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if allstarRowCount < results.count || filter != .allstar,
                let attribution = reflectors.attribution
            {
                // Not line-limited: a truncated credit is a broken one,
                // and this is the surface where the data is most visibly
                // being used.
                Text(attribution)
                    .font(.astar(.caption2))
                    .foregroundStyle(AstarTone.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

/// The search field and the network filter: side by side, or the filter below
/// where the field would be too short for its prompt. That is always so on the
/// iPhone. On the Mac it depends on the window and on the longest network
/// offered. The field is the same view either way, so it keeps the keyboard.
private struct SearchAndFilterLayout: Layout {
    /// The narrowest the field can be and still show its whole prompt.
    let leastSearch: CGFloat

    private static let gap = AstarSpace.gutter
    /// The iPhone's filter has room of its own above it.
    private static let isPhone = AstarMetrics.touchTarget > 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 390, height: 0)).width
        let frames = frames(width: width, subviews)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        for (subview, frame) in zip(subviews, frames(width: bounds.width, subviews)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }

    private func frames(width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        func height(_ index: Int, _ width: CGFloat) -> CGFloat {
            subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        let filterWidth = min(width, subviews[1].sizeThatFits(.unspecified).width)
        let filterHeight = height(1, filterWidth)
        let beside = width - Self.gap - filterWidth
        if !Self.isPhone && beside >= leastSearch {
            return [
                CGRect(x: 0, y: 0, width: beside, height: height(0, beside)),
                CGRect(x: beside + Self.gap, y: 0, width: filterWidth, height: filterHeight),
            ]
        }
        let search = height(0, width)
        return [
            CGRect(x: 0, y: 0, width: width, height: search),
            CGRect(
                x: 0, y: search + (Self.isPhone ? 0 : Self.gap), width: filterWidth,
                height: filterHeight),
        ]
    }
}
