// astar — Copyright (c) 2026 Rob Ludwick.
// SPDX-License-Identifier: AGPL-3.0-only
// Licensed under the GNU Affero General Public License v3.0 only. See LICENSE.

import CoreGraphics

/// Corner radii.
enum AstarRadius {
    static let field: CGFloat = 5
    static let well: CGFloat = 6
    static let card: CGFloat = 8
    static let key: CGFloat = 9
}

/// The distances that line screens up with one another. A padding used in one
/// place stays a number where it is.
enum AstarSpace {
    /// From a pane's sides to what is in it.
    static let paneH: CGFloat = 14
    /// Between columns.
    static let columnH: CGFloat = 10
    /// Between rows.
    static let rowGap: CGFloat = 8
    /// Inside a card.
    static let cardPad: CGFloat = 10
    /// The label column of a form row.
    static let labelWidth: CGFloat = 96
    /// Between the label column and its control.
    static let gutter: CGFloat = 8
}

/// The sizes of astar's controls, in points. The Mac's were measured from its
/// own controls; the iPhone's are 1.3 times those, the ratio of the two
/// platforms' callout text.
enum AstarMetrics {
    #if os(macOS)
        static let switchTrack = CGSize(width: 44, height: 20)
        static let switchKnob = CGSize(width: 26, height: 16)
        static let switchInset: CGFloat = 2

        static let sliderTrackHeight: CGFloat = 6
        static let sliderKnob = CGSize(width: 20, height: 16)
        static let sliderTickDot: CGFloat = 2

        static let fieldHeight: CGFloat = 24
        /// How far outside the field its border is drawn. Around the field, as the Mac's own: over the window its
        /// grey can be seen, and over the white field it is lost.
        static let fieldEdgeOutset: CGFloat = 1
        /// Between a field's border and its words.
        static let fieldPadding: CGFloat = 7
        /// A small button and a small segmented picker.
        static let smallControlHeight: CGFloat = 20
        static let buttonHeight: CGFloat = 24

        /// A picker row's face and a segmented picker.
        static let pickerHeight: CGFloat = 24
        /// Between the top and bottom of the face and its words, felt only when
        /// they wrap or are large.
        static let pickerEdgePadding: CGFloat = 4
        /// Between that face and the ends of its words and arrows.
        static let pickerPadding: CGFloat = 12
        /// The arrows, and the tick beside the chosen option.
        static let pickerArrow: CGFloat = 11
        static let pickerArrowColumn: CGFloat = 16
        /// The least room for an option's icon.
        static let pickerIconColumn: CGFloat = 16
        /// One option in an open list.
        static let optionHeight: CGFloat = 24
        /// Between the rows of a segmented picker too long for one.
        static let segmentRowGap: CGFloat = 4
        /// The corners of a field, a picker row and a segmented picker.
        static let controlRadius = AstarRadius.field

        /// Each half of a stepper.
        static let stepperHalf = CGSize(width: 17, height: 10)
        /// One half above the other, or side by side.
        static let stepperIsStacked = true

        /// Hold to Talk and the buttons beside it.
        static let inCallHeight: CGFloat = 28
        /// A fold-away header's triangle, before its label.
        static let disclosureColumn: CGFloat = 12
        /// Above and below a fold-away header and what it opens.
        static let disclosureEdge: CGFloat = 8
        /// The least a control answers touches in. A pointer needs no floor.
        static let touchTarget: CGFloat = 0
    #else
        static let switchTrack = CGSize(width: 57, height: 26)
        static let switchKnob = CGSize(width: 34, height: 21)
        static let switchInset: CGFloat = 2.5

        static let sliderTrackHeight: CGFloat = 8
        static let sliderKnob = CGSize(width: 26, height: 21)
        static let sliderTickDot: CGFloat = 3

        static let fieldHeight: CGFloat = 36
        /// How far outside the field its border is drawn. Inside the field, as the iPhone's own.
        static let fieldEdgeOutset: CGFloat = 0
        /// Between a field's border and its words.
        static let fieldPadding: CGFloat = 9
        /// A small button and a small segmented picker.
        static let smallControlHeight: CGFloat = 34
        static let buttonHeight: CGFloat = 40

        /// A picker row's face and a segmented picker.
        static let pickerHeight: CGFloat = 34
        /// Between the top and bottom of the face and its words, felt only when
        /// they wrap or are large.
        static let pickerEdgePadding: CGFloat = 6
        /// Between that face and the ends of its words and arrows.
        static let pickerPadding: CGFloat = 14
        /// The arrows, and the tick beside the chosen option.
        static let pickerArrow: CGFloat = 13
        static let pickerArrowColumn: CGFloat = 20
        /// The least room for an option's icon.
        static let pickerIconColumn: CGFloat = 22
        /// One option in an open list.
        static let optionHeight: CGFloat = 44
        /// Between the rows of a segmented picker too long for one, which
        /// have the room a finger needs between them already.
        static let segmentRowGap: CGFloat = 0
        /// The corners of a field, a picker row and a segmented picker.
        static let controlRadius = AstarRadius.card

        /// Each half of a stepper.
        static let stepperHalf = CGSize(width: 40, height: 34)
        /// One half above the other, or side by side.
        static let stepperIsStacked = false

        /// Hold to Talk and the buttons beside it.
        static let inCallHeight: CGFloat = 28
        /// A fold-away header's triangle, before its label.
        static let disclosureColumn: CGFloat = 16
        /// Above and below a fold-away header and what it opens. The header is
        /// as tall as a finger needs already.
        static let disclosureEdge: CGFloat = 0
        /// The least a control answers touches in, each way.
        static let touchTarget: CGFloat = 44
    #endif

    /// Under what a fold-away header opens, to make up the same room as above
    /// it on the Mac.
    static let disclosureTail = max(0, AstarSpace.rowGap - disclosureEdge)

    /// Above and below a picker's face, to make up what a finger needs.
    static let pickerTouchInset = max(0, (touchTarget - pickerHeight) / 2)
}
