import CoreGraphics

enum Spacing {
    static let space1: CGFloat = 4
    static let space2: CGFloat = 8
    static let space3: CGFloat = 12
    static let space4: CGFloat = 16
    static let space5: CGFloat = 24
    static let space6: CGFloat = 32
}

enum Radius {
    static let option: CGFloat = 6
    static let control: CGFloat = 7
    static let field: CGFloat = 8
    static let row: CGFloat = 9
    static let menu: CGFloat = 10
    static let card: CGFloat = 12
    static let panel: CGFloat = 14
    static let stage: CGFloat = 18
    static let window: CGFloat = 12
}

enum ListSize {
    static let header: CGFloat = 40
    static let textInset: CGFloat = 18
    static let dayTop: CGFloat = 15
    static let dimmed = 0.6
}

enum RowPadding {
    static let meeting: CGFloat = 9
}

enum BarHeight {
    static let row: CGFloat = 4
    static let card: CGFloat = 5
}

enum ReaderSize {
    static let margin: CGFloat = 44
    static let bottom: CGFloat = 32
    static let top: CGFloat = 26
    static let textGap: CGFloat = 22
    static let noteGap: CGFloat = 16
    static let titleCapitals: CGFloat = 18
    static let compactHeader: CGFloat = 470
    static let keptOnPage: CGFloat = 20
    static let startHere: CGFloat = 20
    static let startHereGap: CGFloat = 5
    static let panel: CGFloat = 292
    static let panelShift: CGFloat = 6
    static let engineTitleGap: CGFloat = 2
    static let engineTitleHeight: CGFloat = 15
    static let engineFootGap: CGFloat = 10
    static let engineTextLeading: CGFloat = 4
    static let engineTextHeight: CGFloat = 240
    static let nameRow: CGFloat = 27
    static let nameRowInset: CGFloat = 13
}

enum PlayerSize {
    static let height: CGFloat = 50
    static let minWidth: CGFloat = 388
    static let narrowMargin: CGFloat = 16
    static let bottom: CGFloat = 16
    static let room: CGFloat = 84
    static let fade = room
    static let host: CGFloat = 140
    static let aboveGap: CGFloat = 10
    static let button: CGFloat = 30
    static let playButton: CGFloat = 32
    static let outlinedButton: CGFloat = 24
    static let speedWidth: CGFloat = 44
    static let volumeBar = CGSize(width: 34, height: 132)
    static let volumeInset: CGFloat = 16
    static let scrubber: CGFloat = 18
    static let minScrubber: CGFloat = 90
    static let track: CGFloat = 4
    static let hoveredTrack: CGFloat = 6
    static let knob: CGFloat = 13
    static let dash: CGFloat = 3
    static let trackInset: CGFloat = 7
}

enum CardSize {
    static let maxWidth: CGFloat = 620
}

enum RecordingSize {
    static let setup: CGFloat = 560
    static let permissionInset: CGFloat = 13
    static let buttonDot: CGFloat = 8
    static let gap: CGFloat = 20
    static let shortWindow: CGFloat = 664
    static let stageOutset: CGFloat = 12
    static let stageTop: CGFloat = 22
    static let stageSide: CGFloat = 24
    static let stageBottom: CGFloat = 20
    static let glowReach: CGFloat = 1.6
    static let stageDot: CGFloat = 8
    static let buttonMark: CGFloat = 10
    static let waveTop: CGFloat = 14
    static let dropGap: CGFloat = 18
    static let sourcesTop: CGFloat = 10
    static let sourcesInset: CGFloat = 15
    static let sourcesGap: CGFloat = 28
    static let swatch: CGFloat = 9
    static let swatchGap: CGFloat = 9
}

enum BandSize {
    static let top: CGFloat = 4
    static let bottom: CGFloat = 6
    static let paddingTop: CGFloat = 9
    static let paddingBottom: CGFloat = 10
    static let paddingSide: CGFloat = 10
    static let gap: CGFloat = 2
    static let line: CGFloat = 1.5
    static let ring = gap + line
    static let focusOffset: CGFloat = 1.5
}

enum MiniBarsSize {
    static let bar: CGFloat = 3
    static let gap: CGFloat = 2
    static let rest: CGFloat = 3
    static let tallest: CGFloat = 14
    static let width = 5 * bar + 4 * gap
}

enum ControlHeight {
    static let small: CGFloat = 22
    static let regular: CGFloat = 26
    static let floating: CGFloat = 28
    static let row: CGFloat = 30
    static let field: CGFloat = 30
    static let large: CGFloat = 32
    static let engineButton: CGFloat = 40
    static let stop: CGFloat = 38
    static let smallStop: CGFloat = 24
}

enum IconSize {
    static let mark: CGFloat = 9
    static let small: CGFloat = 12
    static let chooser: CGFloat = 13
    static let regular: CGFloat = 14
    static let section: CGFloat = 15
    static let permission: CGFloat = 17
    static let large: CGFloat = 18
    static let slot: CGFloat = 16
    static let tile: CGFloat = 26
    static let aboveBaseline: CGFloat = 4.5
}

enum SwitchSize {
    static let width: CGFloat = 30
    static let height: CGFloat = 18
    static let captionIndent = width + Spacing.space2
}

enum FieldWidth {
    static let regular: CGFloat = 280
    static let narrow: CGFloat = 160
    static let parameterName: CGFloat = 178
    static let parameterValue: CGFloat = 116
}

enum FormLabelWidth {
    static let sheet: CGFloat = 54
    static let engine: CGFloat = 84
    static let general: CGFloat = 150
}

enum SheetSize {
    static let side: CGFloat = 24
    static let top: CGFloat = 22
    static let bottom: CGFloat = 20
    static let titleGap: CGFloat = 18
    static let actionsGap: CGFloat = 22
    static let captionGap: CGFloat = 6
}

enum SettingsSize {
    static let columnTop: CGFloat = 18
    static let generalTop: CGFloat = 26
    static let generalSide: CGFloat = 40
    static let generalGap: CGFloat = 14
    static let dividerGap: CGFloat = 18
    static let engineTop: CGFloat = 22
    static let engineSide: CGFloat = 30
    static let engineFoot: CGFloat = 16
    static let closeRoom: CGFloat = 28
}

enum PanelSize {
    static let settings = CGSize(width: 900, height: 540)
    static let settingsTabs: CGFloat = 196
    static let engineList: CGFloat = 206
    static let addSheet: CGFloat = 470
    static let smallSheet: CGFloat = 400
}
