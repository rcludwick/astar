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
    /// The network picker in one of its shapes; `connectControls` picks
    /// whichever fits the row.
    ///
    /// A network that ships in testing (P25) carries the words in its
    /// spoken name in every shape. A segment has room for neither a second
    /// line nor a capsule, so the segmented shapes show the tag under the
    /// picker instead, while that network is selected — see
    /// `inTestingDialNote`.
    private func networkOptions(inRow: Bool = false) -> [AstarOption<String>] {
        availableNetworks.map { network in
            let name = network.displayName
            return AstarOption(
                value: network.rawValue,
                title: inRow && network.isInTesting ? "\(name) (in testing)" : name,
                // At the two largest text sizes the words need its room.
                icon: inRow && textSize >= .accessibility4 ? nil : network.icon,
                spoken: network.isInTesting ? "\(name), in testing" : nil)
        }
    }

    private func networkSegments(_ size: AstarButtonStyle.Size) -> some View {
        AstarSegmented(
            "Network", selection: networkSelection, options: networkOptions(), size: size)
    }

    /// The third shape, for a row too narrow for either segmented one. It has
    /// room for the words "in testing", so they are in the option's title.
    private var networkRow: some View {
        AstarPickerRow(
            "Network", selection: networkSelection, options: networkOptions(inRow: true))
    }

    /// Between the dial field, its icons and Connect. Closer on the iPhone, or
    /// the field is too short for its prompt.
    private static let dialRowGap: CGFloat = AstarMetrics.touchTarget > 0 ? 6 : 8

    /// Between controls one under the other. The iPhone's bring the room
    /// between them, a finger's reach, until large text fills that.
    private var stackedControlGap: CGFloat {
        AstarMetrics.touchTarget > 0 && !textSize.isAccessibilitySize ? 0 : 6
    }

    var connectControls: some View {
        @Bindable var dialer = dialer
        return VStack(alignment: .leading, spacing: stackedControlGap) {
            // Network picker (astar-9b3e): latent until a second network is
            // available — hidden entirely today so the dial form is
            // pixel-identical to pre-9b3e.
            if availableNetworks.count > 1 {
                // On the Mac all eight networks need 632 pt as regular
                // segments and 544 pt as small ones; six need 474 and 408. The
                // window can be 310 pt wide, 48 of them margins, and the
                // ScrollView this sits in clips a row it cannot fit rather
                // than pushing the window wider. So it folds: the regular
                // segments where they fit, the small ones where those fit,
                // and a picker row below that. Every network stays reachable
                // at every width; only the presentation changes.
                ViewThatFits(in: .horizontal) {
                    networkSegments(.regular)
                    networkSegments(.small)
                    networkRow
                }
            }
            // What a network in testing is and is not, said where it is
            // picked: the tag, and in one line what to expect of it.
            if !isInCall, selectedNetwork.isInTesting {
                inTestingDialNote
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            // M17 callsign prompt (astar-c2e5 Task 9): M17 sends this
            // verbatim in every frame, so ask once, up front, only when
            // it's still unset. `CallSession.init` already prefilled
            // `m17Callsign` from the AllStarLink portal user when it's
            // shaped like a callsign (Task 8) — so this shows only when
            // that prefill didn't apply and nothing's been saved yet.
            if needsM17Callsign {
                m17CallsignField
                    // Fade/slide in-out on the network switch rather than
                    // popping; the driving `.animation(value: networkRaw)`
                    // lives on the ancestor VStack in `mainPane`.
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            // The always-visible dial form: the single source of truth for the
            // dial string when idle. All three input methods feed this one
            // field — the physical keyboard types into it directly, and the
            // Dialpad turnstile's key taps append into it (astar-b74d). One
            // smart field (astar-427f): digits dial a node through the
            // registrar; a host or host:port dials that address directly.
            AstarLeadRow(spacing: Self.dialRowGap, leastLead: 110, relativeTo: .body) {
                AstarTextField(selectedNetwork.dialPlaceholder, text: $dialer.target)
                    .onSubmit(connect)
                    .disabled(needsCredentials)
                    // astar-a9c3 F20: the placeholder doubles as VO's name for
                    // this field, but it changes per network — give it a
                    // stable label so it doesn't change out from under a
                    // blind user switching networks.
                    .accessibilityLabel("Node number or address")
                    // Admit node chars (digits, * # command dials) plus
                    // hostname/IP chars (letters, dots, colons, hyphens);
                    // drop anything else as it's typed or pasted. Filter is
                    // per-network (astar-9b3e); AllStar's rule is identical
                    // to the pre-9b3e behavior verbatim.
                    .onChange(of: dialer.target) { value in
                        let filtered = value.filter {
                            selectedNetwork.admitsDialCharacter($0)
                        }
                        if filtered != value { dialer.target = filtered }
                    }
                    .help(dialFieldHelp)
                searchButton
                directoryMenu
                favoriteToggle
                Button(action: connect) {
                    if session.isConnecting {
                        ZStack {
                            // As wide as it was, or with large text the row
                            // would change shape while it connects.
                            if textSize.isAboveUsual { Text("Connect").hidden() }
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 14, height: 14)
                        }
                    } else {
                        Text("Connect")
                    }
                }
                .astarButton(.prominent, size: .besideField)
                // astar-a9c3 F10: while connecting, the label swaps to a bare
                // ProgressView — keep a stable name/state instead of an
                // unnamed spinner.
                .accessibilityLabel("Connect")
                .accessibilityValue(session.isConnecting ? "connecting" : "")
                .disabled(
                    needsCredentials || !isDialTargetValid || needsM17CallsignToConnect
                        || needsDMRRadioIDToConnect || session.isConnecting)
            }
            // DMR's target is four things and the field can only hold two
            // of them comfortably, so the network and the slot get
            // controls of their own — see `dmrTargetRow`.
            if selectedNetwork == .dmr {
                dmrTargetRow
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .onAppear {
                        refreshDMRGroups()
                        loadCurrentDMRList()
                    }
                    .onChange(of: session.brandmeisterConsent) { _ in refreshDMRGroups() }
                    .onChange(of: reflectors.feed) { _ in
                        refreshDMRGroups()
                        loadCurrentDMRList()
                    }
                    .onChange(of: session.dmrTalkgroups) { _ in dmrListArrived() }
            }
            // Connecting via AllStar requires an account (guest mode removed,
            // au-1517) — `.m17` doesn't (astar-c2e5 Task 9 fix: this used to
            // gate every network, making M17 unreachable without one). Point
            // the user at Settings to add one; `.m17`'s own missing-callsign
            // case is explained by the progressive-disclosure field's own
            // caption instead, so nothing extra shows here for it.
            if needsCredentials {
                Text("Add your AllStarLink account in Settings to connect.")
                    .font(.astar(.caption))
                    .foregroundStyle(AstarTone.secondary)
                    // Same fade/slide as the M17 callsign field above.
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            // EchoLink's login, in one line under the same dial row every
            // network uses: the callsign and password live in Settings →
            // EchoLink, and this offers only Log in / Log out with them.
            if selectedNetwork == .echolink {
                EchoLinkLoginLine(onOpenSettings: { navigation.showSettings(at: .echolink) })
                    .transition(.opacity.combined(with: .move(edge: .top)))
                if let problem = session.echolinkDialProblem(dialer.target) {
                    echolinkDialProblemLine(problem)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            // DMR's other credential. Said here, with Connect already off,
            // rather than thrown on press: the operator cannot supply a
            // radioid.net registration from this field, so the useful thing
            // to do is name where it goes.
            if needsDMRRadioIDToConnect {
                Text("Enter your DMR radio ID in Settings to connect via DMR.")
                    .font(.astar(.caption))
                    .foregroundStyle(AstarTone.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            // A bare host:port still dials (astar-server takes it), but a
            // stock AllStarLink node hangs up on a call that names no node
            // (issue #2). Say how to name one, without turning Connect off.
            if selectedNetwork == .allstar, !needsCredentials,
                let hint = DialTarget.bareAddressHint(dialer.target)
            {
                Text(hint)
                    .font(.astar(.caption))
                    .foregroundStyle(AstarTone.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            // The one place the directory is visible so far
            // (astar-refl-ship): what the typed name resolved to, and —
            // when the module is still blank — what is still missing. Not
            // styled as an error: nothing is wrong, the form is
            // unfinished. The picker and search pane are a separate item.
            if let resolvedReflectorLine {
                AstarRowOrColumn(alignment: .firstTextBaseline, spacing: 6) {
                    Text(resolvedReflectorLine)
                        .font(.astar(.caption))
                        .foregroundStyle(AstarTone.secondary)
                        .accessibilityLabel("Resolved reflector")
                        .accessibilityValue(resolvedReflectorLine)
                    // The letter, offered where the gap is. Without this
                    // the typed path dead-ends at a correct-but-unfinished
                    // line: the operator is told a module is missing and
                    // given nowhere to supply one but the keyboard.
                    if case .needsModule(let entry) = reflectorResolution {
                        modulePicker(for: entry)
                    }
                    if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, AstarMetrics.touchTarget > 0 ? 6 : 10)
        .popover(isPresented: $showFavoriteEditor, arrowEdge: .bottom) { favoriteEditor }
    }

    /// Whether an AllStarLink account is required right now (astar-c2e5
    /// Task 9 fix): ONLY the `.allstar` dial needs one —
    /// `CallSession.connect(node:network:)`'s `.m17` arm (`connectM17`)
    /// never touches `hasCredentials`, so gating M17 on it made M17
    /// unreachable for anyone without an AllStar account. Gates the dial
    /// field, the Connect button, and the "Add your account" caption.
    private var needsCredentials: Bool {
        selectedNetwork == .allstar && !session.hasCredentials
    }

    /// Whether `.m17`'s callsign requirement is unmet right now
    /// (astar-c2e5 Task 9 fix) — mirrors `ConnectError.missingCallsign`
    /// (`CallSession.connectM17`) so the Connect button is disabled for
    /// the same reason it would otherwise throw, rather than dialing and
    /// failing. Checks BOTH the committed `session.m17Callsign` and the
    /// still-uncommitted `callsignDraft` (the progressive-disclosure
    /// field only commits on submit/Connect, see `commitCallsignDraft`) —
    /// either one being non-empty satisfies the requirement.
    private var needsM17CallsignToConnect: Bool {
        CallSession.requiresCallsign(selectedNetwork)
            && session.operatorCallsign.trimmingCharacters(in: .whitespaces).isEmpty
            && callsignDraft.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Whether the M17 callsign prompt belongs in the dial card right now
    /// (astar-c2e5 Task 9): only for the M17 network, and only until a
    /// callsign is set (here or in Settings — either writes
    /// `session.m17Callsign`, so this hides either way).
    private var needsM17Callsign: Bool {
        CallSession.requiresCallsign(selectedNetwork)
            && session.operatorCallsign.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// One-line "set your callsign" prompt (astar-c2e5 Task 9), shown only
    /// while `needsM17Callsign`. M17 transmits the callsign verbatim in
    /// every frame, so this is asked once, up front, rather than failing
    /// the dial later. `callsignDraft` is a local mirror so the field
    /// doesn't vanish out from under the user mid-keystroke — it commits
    /// into `session.m17Callsign` (which persists it, see `CallSession`)
    /// on Enter or right before a `.m17` Connect (`commitCallsignDraft`).
    /// `CallSession.init` already prefilled `m17Callsign` from the
    /// AllStarLink portal user when it looks like a callsign (Task 8), so
    /// there's no separate credentials read here — reading the session's
    /// own published value is the cleaner seam from a view.
    private var m17CallsignField: some View {
        VStack(alignment: .leading, spacing: 2) {
            AstarTextField("Your callsign", text: $callsignDraft)
                .onAppear { callsignDraft = session.operatorCallsign }
                .onChange(of: callsignDraft) { value in
                    let upper = value.uppercased()
                    if upper != value { callsignDraft = upper }
                }
                .onSubmit(commitCallsignDraft)
                .accessibilityLabel("Your callsign")
            // One callsign, both reflector networks — M17 sends it in
            // every frame and D-Star puts it in every header, and it is
            // the same callsign. Naming the network the operator is
            // actually on keeps that concrete without implying there are
            // two settings.
            // DMR is the odd one: a `DMRD` frame carries a number and no
            // callsign at all, so the callsign rides in the LOGIN. Saying
            // "transmits" there would be wrong, and the difference is the
            // whole reason the radio ID is a separate field.
            Text(
                selectedNetwork == .dmr
                    ? "DMR logs in with your callsign — set it once here or in Settings."
                    : "\(selectedNetwork.displayName) transmits your callsign — "
                        + "set it once here or in Settings."
            )
            .font(.astar(.caption2))
            .foregroundStyle(AstarTone.secondary)
        }
    }

    /// DMR's target row: the network, the talkgroup and the timeslot.
    ///
    /// A DMR target is four things — the network, the master, the talkgroup
    /// and the slot — because a talkgroup number names nothing on its own:
    /// TG 91 exists on several of these networks and is a different room on
    /// each. The dial field alone would mean typing all four; these three
    /// controls fill it in instead.
    ///
    /// **They edit the dial field, they do not shadow it.** Every control
    /// here reads its third of `node` and writes back the whole string
    /// (`DmrDialText`), so the field stays the single source of truth for
    /// what will be dialled — the same rule the D-Star module picker
    /// follows, and for the same reason: two places each holding half a
    /// target is how a UI comes to show one thing and dial another.
    ///
    /// With larger text there is no room for the three on one line of a phone,
    /// so each has its own.
    private var dmrTargetRow: some View {
        let layout =
            textSize.isAboveUsual
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: stackedControlGap))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            dmrSystemMenu
            dmrTalkgroupField
            AstarSegmented(
                "Timeslot", selection: dmrTimeslotBinding,
                options: [
                    AstarOption(value: 1, title: "TS1"), AstarOption(value: 2, title: "TS2"),
                ],
                help: "Which of the master's two timeslots to join. TS2 is the hotspot convention."
            )
            .fixedSize()
        }
    }

    /// The master picker, grouped by network family — nine families over
    /// the directory's 111 system slugs, with everything they do not claim
    /// under one heading and dialled exactly the same way.
    ///
    /// BrandMeister's group is absent until the consent box in Settings is
    /// ticked (`DmrSystemCatalog.grouped(_:consented:)`). A submenu per
    /// family rather than one flat list: 185 masters in a single menu is
    /// not something anyone can scan.
    private var dmrSystemMenu: some View {
        Menu {
            ForEach(dmrGroupsCache) { group in
                Menu(group.title) {
                    ForEach(group.systems) { system in
                        Button(system.name) { selectDMRSystem(system.entryID) }
                    }
                }
            }
        } label: {
            HStack(spacing: AstarMetrics.touchTarget > 0 ? 4 : 6) {
                Text(dmrSystemLabel)
                    .lineLimit(shortLineLimit)
                    .truncationMode(.tail)
                menuArrow
            }
            // Into the button's own padding on the iPhone, for more of the name.
            .padding(.horizontal, AstarMetrics.touchTarget > 0 ? -7 : 0)
        }
        .astarMenu(size: .besideField)
        .frame(maxWidth: textSize.isAboveUsual ? .infinity : 170, alignment: .leading)
        .disabled(dmrGroupsCache.isEmpty)
        .accessibilityLabel("DMR network")
        .accessibilityValue(dmrSystemLabel)
        .help(
            dmrGroupsCache.isEmpty
                ? "No DMR masters in the directory yet — type an address as "
                    + "system:host:port/talkgroup/timeslot."
                : "Pick the network and master to log in to. Each issues its own password.")
    }

    /// Says that a button opens a menu.
    private var menuArrow: some View {
        AstarIconView(.chevronDown)
            .font(.astar(.caption2, .semibold))
            .foregroundStyle(AstarColor.pickerArrow)
            .accessibilityHidden(true)
    }

    /// Between the talkgroup field and its list icon.
    private static let talkgroupGap: CGFloat = 4
    /// nil leaves it to the icon, which on the iPhone grows with the text.
    private static let talkgroupIconWidth: CGFloat? = AstarMetrics.touchTarget > 0 ? nil : 22

    /// The talkgroup: typed, and picked from a list where one exists.
    ///
    /// Typing the number is the normal case and a complete one — it is how
    /// every DMR radio codeplug works. The button beside the field appears
    /// when the selected network publishes a list or the operator has
    /// dialed a talkgroup on it before. A short list is a menu; a long one
    /// (more than `DmrTalkgroupPicker.searchThreshold`) is a popover with
    /// a search field.
    private var dmrTalkgroupField: some View {
        HStack(spacing: Self.talkgroupGap) {
            AstarTextField("Talkgroup", text: dmrTalkgroupBinding)
                .frame(width: textSize.isAboveUsual ? nil : 84)
                .accessibilityLabel("Talkgroup")
            if let slug = dmrCurrentSlug {
                let published = session.dmrTalkgroups[slug] ?? []
                let sections = DmrTalkgroupPicker.sections(
                    published: published, used: dialer.usedDmrTalkgroups(system: slug))
                if !sections.isEmpty {
                    dmrTalkgroupButton(
                        sections: sections, published: published,
                        credit: session.dmrTalkgroupCredits[slug])
                }
            }
        }
    }

    @ViewBuilder
    private func dmrTalkgroupButton(
        sections: DmrTalkgroupPicker.Sections, published: [DmrTalkgroup], credit: String?
    ) -> some View {
        let count = sections.recent.count + sections.published.count
        let help = "Talkgroups this network publishes, and ones you've used here."
        if DmrTalkgroupPicker.usesSearch(published) {
            Button {
                dmrTalkgroupSearchOpen = true
            } label: {
                AstarIconView(.list)
            }
            .astarIconButton(gap: Self.talkgroupGap)
            .frame(width: Self.talkgroupIconWidth)
            .accessibilityLabel("Choose a talkgroup")
            .accessibilityValue("\(count) talkgroups")
            .help(help)
            .popover(isPresented: $dmrTalkgroupSearchOpen, arrowEdge: .bottom) {
                DmrTalkgroupSearchView(
                    sections: sections, total: published.count, credit: credit
                ) { tg in
                    dmrTalkgroupBinding.wrappedValue = String(tg)
                    dmrTalkgroupSearchOpen = false
                }
            }
        } else {
            Menu {
                if !sections.recent.isEmpty {
                    Section("Recently used") {
                        ForEach(sections.recent) { dmrTalkgroupMenuRow($0) }
                    }
                }
                if !sections.published.isEmpty {
                    Section("Talkgroups") {
                        ForEach(sections.published) { dmrTalkgroupMenuRow($0) }
                    }
                }
                if let credit, !credit.isEmpty {
                    Divider()
                    Text(verbatim: credit)
                }
            } label: {
                AstarIconView(.list)
            }
            .astarIconMenu(gap: Self.talkgroupGap)
            .frame(width: Self.talkgroupIconWidth)
            .accessibilityLabel("Choose a talkgroup")
            .accessibilityValue("\(count) talkgroups")
            .help(help)
        }
    }

    private func dmrTalkgroupMenuRow(_ row: DmrTalkgroupPicker.Row) -> some View {
        Button(row.name.map { "\(row.tg) · \($0)" } ?? String(row.tg)) {
            dmrTalkgroupBinding.wrappedValue = String(row.tg)
        }
        .accessibilityLabel(
            row.name.map { "Talkgroup \(row.tg), \($0)" } ?? "Talkgroup \(row.tg)")
    }

    /// The network slug of the selected master, when it names a row.
    /// Looked up in the cached groups (185 masters at most), not in the
    /// whole directory: the dial field calls this on every keystroke.
    private var dmrCurrentSlug: String? {
        let key = DmrDialText.parts(dialer.target).address
            .trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return nil }
        for group in dmrGroupsCache {
            if let match = group.systems.first(where: { $0.entryID.lowercased() == key }) {
                return match.slug
            }
        }
        return nil
    }

    /// The window opened (or the directory changed) with a DMR server
    /// already chosen: fetch its list. Fills nothing in; the field is the
    /// operator's own.
    private func loadCurrentDMRList() {
        guard let slug = dmrCurrentSlug else { return }
        let key = DmrDialText.parts(dialer.target).address
            .trimmingCharacters(in: .whitespaces).lowercased()
        let path = reflectors.entries.first {
            $0.network == .dmr && $0.id.lowercased() == key
        }?.talkgroupsPath
        Task { await dmrTalkgroups.select(system: slug, path: path) }
    }

    /// Refill `dmrGroupsCache`. Called when the feed loads or is replaced
    /// by a sync, and when the consent flag flips — the only two things
    /// that can change the answer.
    private func refreshDMRGroups() {
        dmrGroupsCache = DmrSystemCatalog.grouped(
            reflectors.entries, consented: session.brandmeisterConsent)
    }

    /// What the master picker reads: the chosen row's name, or a prompt.
    /// Looked up in the cached groups (185 masters at most) rather than in
    /// the whole 3,415-row directory.
    private var dmrSystemLabel: String {
        let address = DmrDialText.parts(dialer.target).address
        guard !address.isEmpty else { return "Network…" }
        for group in dmrGroupsCache {
            if let match = group.systems.first(where: { $0.entryID == address }) {
                return match.name
            }
        }
        return address
    }

    private var dmrTalkgroupBinding: Binding<String> {
        Binding(
            get: { DmrDialText.parts(dialer.target).talkgroup },
            set: { talkgroup in
                // An edit makes the number the operator's own.
                dmrPendingPick = nil
                let parts = DmrDialText.parts(dialer.target)
                dialer.target = DmrDialText.compose(
                    address: parts.address, talkgroup: talkgroup, timeslot: parts.timeslot)
            })
    }

    private var dmrTimeslotBinding: Binding<UInt8> {
        Binding(
            get: { DmrDialText.parts(dialer.target).timeslot },
            set: { timeslot in
                let parts = DmrDialText.parts(dialer.target)
                dialer.target = DmrDialText.compose(
                    address: parts.address, talkgroup: parts.talkgroup, timeslot: timeslot)
            })
    }

    private func selectDMRSystem(_ entryID: String) {
        let parts = DmrDialText.parts(dialer.target)
        let previous = dmrCurrentSlug
        var talkgroup = parts.talkgroup
        let entry = reflectors.entries.first {
            $0.network == .dmr && $0.id.lowercased() == entryID.lowercased()
        }
        if let slug = DmrSystemCatalog.slug(forEntryID: entryID, in: reflectors.entries) {
            let published = session.dmrTalkgroups[slug] ?? []
            if let fill = DmrTalkgroupPicker.autofill(
                previousSystem: previous, newSystem: slug, field: talkgroup,
                published: published, used: dialer.usedDmrTalkgroups(system: slug))
            {
                talkgroup = fill
            }
            // A list that is not here yet runs the same rule when it lands,
            // if the field still reads what it reads after this pick.
            dmrPendingPick =
                published.isEmpty
                ? DmrTalkgroupPicker.Pick(
                    system: slug, previousSystem: previous, fieldAtPick: talkgroup)
                : nil
            let path = entry?.talkgroupsPath
            Task {
                await dmrTalkgroups.select(system: slug, path: path)
                // The fetch is over; a list that never came is not waited for.
                if dmrPendingPick?.system == slug,
                    session.dmrTalkgroups[slug]?.isEmpty ?? true
                {
                    dmrPendingPick = nil
                }
            }
        } else {
            dmrPendingPick = nil
        }
        dialer.target = DmrDialText.compose(
            address: entryID, talkgroup: talkgroup, timeslot: parts.timeslot)
    }

    /// A talkgroup list for the selected network landed after the pick:
    /// run the pick's autofill rule, unless the field was edited since.
    private func dmrListArrived() {
        guard let pick = dmrPendingPick, let slug = dmrCurrentSlug, slug == pick.system,
            let published = session.dmrTalkgroups[slug], !published.isEmpty
        else { return }
        dmrPendingPick = nil
        if let fill = DmrTalkgroupPicker.autofillOnArrival(
            pick: pick, field: dmrTalkgroupBinding.wrappedValue, selectedSystem: slug,
            published: published, used: dialer.usedDmrTalkgroups(system: slug))
        {
            dmrTalkgroupBinding.wrappedValue = fill
        }
    }

    /// Whether DMR's radio-ID requirement is unmet right now — mirrors
    /// `ConnectError.missingDMRRadioID` so Connect is off for the same
    /// reason it would otherwise throw.
    ///
    /// The master PASSWORD is deliberately not gated the same way: reading
    /// it means a Keychain round trip, and a view body runs at 20 Hz while
    /// the meters are live. Its refusal is explained on press instead, by a
    /// message that names where the network issues one.
    private var needsDMRRadioIDToConnect: Bool {
        selectedNetwork == .dmr && RadioID.sanitized(session.dmrRadioID).isEmpty
    }

    /// Commit the local callsign draft into `session.m17Callsign` (whose
    /// `didSet` persists it) — called on Enter in `m17CallsignField` and
    /// again right before a `.m17` Connect, so a dial started without
    /// leaving the field still picks up what was typed.
    private func commitCallsignDraft() {
        let trimmed = callsignDraft.trimmingCharacters(in: .whitespaces).uppercased()
        guard !trimmed.isEmpty else { return }
        session.operatorCallsign = trimmed
    }

    /// The connected-node header text: the saved name when known (e.g.
    /// "AJ7HR (77777)"), else "node 77777". Delegates to
    /// `CallSession.connectedTargetLabel(for:)` (astar-b167) so the
    /// accessibility announcer's "Connected to …" text always matches
    /// what the status card shows — no separate formatting to drift.
    func connectedNodeLabel(for node: String) -> String {
        session.connectedTargetLabel(for: node)
    }

    /// The dial field's tooltip, for the network it is dialling on.
    private var dialFieldHelp: String {
        switch selectedNetwork {
        case .echolink:
            return
                "A callsign as the EchoLink station list shows it (KX7ABC-L, *ECHOTEST*), "
                + "or its node number. The magnifying glass browses the list."
        default:
            return
                "A node number dials through the AllStarLink registrar. "
                + "node@address (an IP or hostname, with optional :port, "
                + "default 4569) dials that node at that address directly — "
                + "for a node that isn’t reachable at its published address "
                + "(e.g. your own node on the LAN or on localhost)."
        }
    }

    /// Why the EchoLink text cannot be dialled, with the one thing that
    /// might fix it: a fresh station list, for a station that logged in
    /// after the one in hand.
    private func echolinkDialProblemLine(_ problem: String) -> some View {
        AstarRowOrColumn(alignment: .firstTextBaseline, spacing: 8) {
            Text(problem)
                .font(.astar(.caption))
                .foregroundStyle(AstarTone.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !textSize.isAccessibilitySize { Spacer(minLength: 4) }
            Button(action: session.echolinkRefreshStations) {
                switch session.echolinkRefresh {
                case .refreshing: Text("Refreshing…")
                case .refreshed: Text("Refreshed")
                case .tooSoon: Text("Try again in a moment")
                case .idle: Text("Refresh List")
                }
            }
            .astarButton(size: .small)
            .disabled(session.echolinkRefresh != .idle)
            .help("Fetch a fresh station list from the EchoLink directory")
        }
    }

    /// While EchoLink is logged in the reflector search lists its
    /// stations too, so the button says so.
    private var reflectorSearchLabel: String {
        session.echolinkLogin == .loggedIn
            ? "Search the reflector directory and EchoLink"
            : "Search the reflector directory"
    }

    /// Magnifying glass beside the dial field: opens the reflector search
    /// pane (astar-refl-ui, astar-5a41), or on EchoLink the station
    /// browser.
    ///
    /// Shown only for a network that HAS something to browse. AllStar
    /// has its node directory (the same pane, opened on the AllStar
    /// filter), so the glass shows there too; a network with nothing to
    /// search would be an empty promise, the same reasoning that keeps the
    /// network picker itself hidden until a second network exists.
    @ViewBuilder
    private var searchButton: some View {
        if selectedNetwork == .echolink {
            Button {
                navigation.pane = .echolinkStations
            } label: {
                AstarIconView(.search)
            }
            .astarIconButton(gap: Self.dialRowGap)
            .help("Browse the EchoLink station list")
            .accessibilityLabel("Browse the EchoLink station list")
        } else if selectedNetwork == .allstar {
            Button {
                navigation.pane = .reflectors
            } label: {
                AstarIconView(.search)
            }
            .astarIconButton(gap: Self.dialRowGap)
            .help("Search the AllStar node directory")
            .accessibilityLabel("Search the AllStar node directory")
        } else if selectedNetwork.reflectorNetwork != nil {
            Button {
                navigation.pane = .reflectors
            } label: {
                AstarIconView(.search)
            }
            .astarIconButton(gap: Self.dialRowGap)
            .disabled(needsCredentials)
            .help(reflectorSearchLabel)
            // Icon-only: `.help` is a hover tooltip, not the a11y label.
            .accessibilityLabel(reflectorSearchLabel)
        }
    }

    /// The module letters for a reflector the dial field has resolved but
    /// not finished — a menu rather than 26 buttons, because it sits
    /// inline under a field in a 330 pt popover.
    ///
    /// Writes back into `node` rather than holding a module of its own:
    /// two places each holding half a target is how a UI comes to show
    /// `XLX836 A` and dial `XLX836`.
    private func modulePicker(for entry: DirectoryEntry) -> some View {
        let options = ReflectorModuleOptions.options(for: entry.dial)
        let remembered = moduleMemory.module(for: entry)
        return Menu {
            ForEach(options, id: \.self) { letter in
                Button {
                    moduleMemory.remember(letter, for: entry)
                    dialer.target = ReflectorDialText.applying(
                        module: letter, to: dialer.target)
                } label: {
                    // The remembered letter is marked, not pre-applied:
                    // it is a thing the operator did, shown back to them,
                    // and still their choice to repeat.
                    if letter == remembered {
                        Label("Module \(String(letter))", icon: .recent)
                    } else {
                        Text("Module \(String(letter))")
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("Set module")
                menuArrow
            }
        }
        .astarMenu(size: .small)
        .fixedSize()
        .font(.astar(.caption))
        .disabled(options.isEmpty)
        .accessibilityLabel("Set module")
        .accessibilityHint(
            remembered.map { "Last used module \(String($0))" } ?? "No module chosen yet")
    }

    /// Compact directory picker next to the node field: Favorites then
    /// Recents, from EVERY network, on every network — a DMR favorite is
    /// one pick away while AllStar is selected, and the reverse.
    ///
    /// Selecting an entry switches the picker to the entry's network and
    /// **prefills** the dial field with its whole target (no auto-dial,
    /// per design). Each row carries its network's symbol and name, since
    /// the list mixes them. An entry whose network is not available right
    /// now (D-Star with no vocoder attached, say) is listed but disabled:
    /// filling the field with it would only strand its text on AllStar.
    private var directoryMenu: some View {
        _ = directoryRevision  // re-read the store when favorites change
        _ = session.directoryChangeCount
        let favorites = session.directoryFavorites()
        let recents = session.directoryRecents()
        return Menu {
            if favorites.isEmpty && recents.isEmpty {
                Text("No saved nodes yet")
            }
            if !favorites.isEmpty {
                Section("Favorites") {
                    ForEach(favorites) { entry in
                        directoryMenuItem(entry, title: entry.label)
                    }
                }
            }
            if !recents.isEmpty {
                Section("Recents") {
                    ForEach(recents) { entry in
                        // Resolve the target to a saved name on its own
                        // network; fall back to the target for unnamed
                        // recents.
                        directoryMenuItem(
                            entry,
                            title: session.name(forNode: entry.node, network: entry.network)
                                ?? entry.label)
                    }
                }
            }
        } label: {
            AstarIconView(.list)
        }
        .astarIconMenu(gap: Self.dialRowGap)
        .fixedSize()
        .help("Saved nodes — favorites and recents on every network")
        // astar-a9c3 F4: icon-only; `.help` is a hover tooltip, not the a11y
        // label — mirror it explicitly.
        .accessibilityLabel("Saved nodes — favorites and recents")
    }

    /// One saved-nodes row: the network's symbol, the name, the target
    /// when it says something the name does not, and the network's name.
    private func directoryMenuItem(_ entry: NodeEntry, title: String) -> some View {
        let available = dialer.isAvailable(entry)
        let target = entry.node.trimmingCharacters(in: .whitespaces)
        let name = title.trimmingCharacters(in: .whitespaces)
        var text = name.isEmpty || name == target ? target : "\(name) — \(target)"
        text += " · \(entry.network.displayName)"
        if !available { text += " (not available)" }
        return Button {
            // The network first, then the text (`Dialer.select`), not
            // through `networkSelection`, so the switch does not clear
            // the field it is about to fill.
            dialer.select(entry)
        } label: {
            Label(text, icon: entry.network.icon)
        }
        .disabled(!available)
        .accessibilityLabel(
            "\(name.isEmpty || name == target ? target : "\(name), \(target)"), \(entry.network.displayName)"
                + (available ? "" : ", not available"))
    }

    /// The target the dial row's star saves: the field's text, except on
    /// EchoLink, where it is the station list's callsign for it — so
    /// starring 9999 here and `*ECHOTEST*` in the station browser are the
    /// same favorite.
    private var favoriteTarget: String {
        selectedNetwork == .echolink
            ? session.echolinkCanonicalTarget(trimmedNode) : trimmedNode
    }

    /// Whether the field's target is a favorite on the selected network.
    private var fieldIsFavorite: Bool {
        _ = directoryRevision
        _ = session.directoryChangeCount
        guard !trimmedNode.isEmpty else { return false }
        if selectedNetwork == .echolink { return session.isEchoLinkFavorite(trimmedNode) }
        return session.isFavorite(node: trimmedNode, network: selectedNetwork)
    }

    /// Star toggle for the target currently in the field, on the selected
    /// network: on → opens an inline editor to set the label and save a
    /// favorite; off (already a favorite) → un-favorites it.
    private var favoriteToggle: some View {
        Button {
            guard !trimmedNode.isEmpty else { return }
            if fieldIsFavorite {
                session.toggleFavorite(node: trimmedNode, network: selectedNetwork)
                directoryRevision += 1
            } else {
                favoriteLabel = favoriteTarget  // default the label to the target
                showFavoriteEditor = true
            }
        } label: {
            AstarIconView(fieldIsFavorite ? .starFill : .star)
                .foregroundStyle(fieldIsFavorite ? AstarColor.favorite : AstarColor.secondary)
        }
        .astarIconButton(gap: Self.dialRowGap)
        .disabled(trimmedNode.isEmpty)
        .help(fieldIsFavorite ? "Remove from favorites" : "Add to favorites")
        // astar-a9c3 F4: icon-only (star/star.fill), state conveyed by fill +
        // color only otherwise — mirror the `.help` string as the label and
        // flag the "already a favorite" state with `.isSelected`.
        .accessibilityLabel(fieldIsFavorite ? "Remove from favorites" : "Add to favorites")
        .accessibilityAddTraits(fieldIsFavorite ? .isSelected : [])
    }

    /// Inline editor popover: name the favorite (callsign or label) and save.
    private var favoriteEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Save \(selectedNetwork.displayName) favorite for \(favoriteTarget)")
                .font(.astar(.callout, .medium))
            AstarTextField("Label (callsign or name)", text: $favoriteLabel)
                .frame(width: 220)
                .onSubmit(saveFavorite)
            HStack {
                Spacer()
                Button("Cancel") { showFavoriteEditor = false }
                    .astarButton()
                Button("Save", action: saveFavorite)
                    .astarButton(.prominent)
                    .disabled(trimmedNode.isEmpty)
            }
        }
        .padding(12)
    }

    private func saveFavorite() {
        guard !trimmedNode.isEmpty else { return }
        // The star sits in the idle dial row, so the favorite is for the
        // network the picker shows — the network the typed target is for.
        session.addFavorite(
            node: favoriteTarget, label: favoriteLabel, network: selectedNetwork)
        directoryRevision += 1
        showFavoriteEditor = false
    }

    /// "A vocoder may be plugged in": shown while nothing is trusted and a
    /// vocoder-class USB device is attached — the case an upgrade from a
    /// build that scanned every FTDI port lands in, where D-Star would
    /// otherwise simply vanish from the picker. Dismissible, because the
    /// device could just as well be a radio cable.
    var vocoderHint: some View {
        HStack(alignment: .top, spacing: 8) {
            AstarIconView(.memoryChip)
                .foregroundStyle(AstarTone.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    "Using a vocoder stick? Set it up in Hardware Settings to use D-Star, Fusion, NXDN and DMR."
                )
                .font(.astar(.caption))
                .fixedSize(horizontal: false, vertical: true)
                Button("Open Hardware Settings…") { navigation.showSettings(at: .hardware) }
                    .astarButton(size: .small)
            }
            Spacer(minLength: 4)
            Button {
                vocoderHintDismissed = true
            } label: {
                AstarIconView(.close)
                    .font(.astar(.caption2, .semibold))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .astarIconButton()
            .help("Don’t show this again")
            .accessibilityLabel("Dismiss vocoder hint")
        }
        .padding(8)
        .mainCard()
    }

    private var trimmedNode: String { dialer.trimmedTarget }

    /// Whether the dial field currently holds a COMPLETE target for the
    /// selected network — gates the Connect button and, via `connect()`,
    /// the Enter/onSubmit path too.
    ///
    /// The decision itself lives in `CallSession.canDial` (astar-refl-ship)
    /// so the button and the dial agree by construction: reflector names
    /// resolve through the directory first and addresses parse second,
    /// with each network's own grammar underneath (astar-c2e5 Task 9).
    /// A resolved reflector with no module yet answers `false` — nothing
    /// is wrong, the form is unfinished, and `resolvedReflectorLine` says
    /// so below the field.
    private var isDialTargetValid: Bool {
        session.canDial(dialer.target, network: selectedNetwork)
    }

    /// The resolved-target line under the dial field (astar-refl-ship):
    /// `XLX836 · module — · 45.56.69.219:30001`, filling itself in as the
    /// module arrives. `nil` — and so absent — whenever the text names
    /// nothing in the directory, which includes every address and every
    /// launch before the directory has loaded.
    private var resolvedReflectorLine: String? { reflectorResolution.statusLine }

    /// Offer the lost P25 target again. Puts it back in the field on P25
    /// and dials it, the same path the Connect button takes — so every
    /// check Connect makes (callsign, availability, single-flight) still
    /// applies.
    func p25ReconnectRow(_ target: String) -> some View {
        HStack(spacing: 8) {
            Button {
                // `networkRaw` directly, not `networkSelection`, so the
                // switch does not clear the field it is about to fill.
                dialer.networkRaw = Network.p25.rawValue
                dialer.target = target
                connect()
            } label: {
                Label("Reconnect to \(target)", icon: .refresh)
                    .lineLimit(shortLineLimit)
                    .truncationMode(.middle)
            }
            .astarButton(size: .small)
            .disabled(!session.p25Available || session.isConnecting)
            .help("Dial \(target) on P25 again")
            .accessibilityLabel("Reconnect")
            .accessibilityValue(target)
        }
        .padding(.horizontal, 6)
    }

    /// What the dial field's text resolves to in the directory, for the
    /// line under the field AND the module picker beside it. One read, so
    /// the sentence and the control that completes it cannot disagree
    /// about which reflector is being talked about.
    ///
    /// `.notInDirectory` for a network with no directory counterpart
    /// (AllStar), which is also what it means: nothing here names a
    /// reflector, so nothing is shown.
    private var reflectorResolution: ReflectorDialResolution {
        guard let network = selectedNetwork.reflectorNetwork else { return .notInDirectory }
        return session.resolveReflector(dialer.target, network: network)
    }

    /// Connect, through the shared `Dialer` (smart routing, the
    /// background dial and the error line all live there). The callsign
    /// prompt is committed right before a reflector dial.
    private func connect() {
        dialer.connect(beforeReflectorDial: commitCallsignDraft)
    }

    func disconnect() {
        dialer.disconnect()
    }
}
