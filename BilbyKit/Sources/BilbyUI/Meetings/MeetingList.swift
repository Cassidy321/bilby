import BilbyCore
import SwiftUI

struct MeetingList: View {
    private struct Day: Identifiable {
        let date: Date
        var meetings: [Meeting]
        var id: Date { date }
    }

    private static let top = "top"

    let meetings: MeetingsModel
    let recording: RecordingModel
    let focusRequests: Int
    @State private var isFocused = false

    private var today: Date { meetings.today }

    private var dropped: FileHover? { meetings.hover.flatMap { $0.canDrop ? $0 : nil } }

    private var days: [Day] {
        let calendar = Calendar.current
        var days: [Day] = []
        for meeting in meetings.meetings {
            let date = calendar.startOfDay(for: meeting.createdAt)
            if days.last?.date == date {
                days[days.count - 1].meetings.append(meeting)
            } else {
                days.append(Day(date: date, meetings: [meeting]))
            }
        }
        let start = calendar.startOfDay(for: today)
        if dropped != nil, !days.contains(where: { $0.date == start }) {
            days.insert(Day(date: start, meetings: []), at: days.firstIndex { $0.date < start } ?? days.count)
        }
        return days
    }

    private var ids: [UUID] {
        [meetings.recordingInProgress].compactMap { $0 } + meetings.meetings.map(\.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            RecordingBand(model: recording, listIsFocused: $isFocused, isDimmed: dropped != nil)
            if !meetings.meetings.isEmpty || dropped != nil {
                list
            } else if meetings.hasNoMeetings {
                EmptyColumn(
                    title: Text("No meetings yet", bundle: .module),
                    message: Text("Drag an audio or video file into the window.", bundle: .module))
            } else {
                Color.clear
                    .accessibilityHidden(true)
            }
        }
    }

    private var list: some View {
        ScrollViewReader { scroll in
            ScrollView {
                SelectionList(
                    label: localized("Meetings"), ids: ids,
                    selection: Binding {
                        meetings.openID
                    } set: {
                        meetings.open($0)
                    },
                    spoken: { id in meetings.meeting(id).map(meetings.spoken) ?? recording.spoken },
                    focusRequests: focusRequests, reportsFocus: $isFocused
                ) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(days) { day in
                            header(day.date)
                                .opacity(dropped?.dims(day.date, today: today) == true ? ListSize.dimmed : 1)
                            if let dropped, Calendar.current.isDate(day.date, inSameDayAs: today) {
                                GhostRows(hover: dropped)
                            }
                            ForEach(day.meetings) { meeting in
                                MeetingRow(meetings: meetings, meeting: meeting, isDimmed: dropped != nil)
                                    .id(meeting.id)
                            }
                        }
                    }
                    .padding(.horizontal, Spacing.space2)
                    .padding(.bottom, 10)
                    .id(Self.top)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .clipped()
            .onChange(of: meetings.selectedID) { _, id in
                if let id { scroll.scrollTo(id) }
            }
            .onChange(of: dropped != nil) { _, isDropping in
                if isDropping { scroll.scrollTo(Self.top, anchor: .top) }
            }
        }
    }

    private func header(_ date: Date) -> some View {
        let header = Wording.dayHeader(date, now: today)
        let name = Text(header.name).font(TextStyle.smallStrong.font).foregroundStyle(Color(.text))
        let rest = Text(verbatim: header.date.map { " · \($0)" } ?? "")
        return (name + rest)
            .textStyle(.small)
            .foregroundStyle(Color(.text3))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.top, ListSize.dayTop)
            .padding(.bottom, 5)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct MeetingRow: View {
    let meetings: MeetingsModel
    let meeting: Meeting
    let isDimmed: Bool

    var body: some View {
        MeetingRowFrame(
            title: meeting.title, detail: meetings.facts(of: meeting).joined(separator: " · "),
            spoken: meetings.spoken(meeting), isSelected: meetings.openID == meeting.id && !isDimmed,
            select: { meetings.open(meeting.id) }
        ) {
            if let status = meetings.rowStatus(of: meeting) {
                RowStatusLabel(status: status)
            }
        }
        .opacity(isDimmed ? ListSize.dimmed : 1)
    }
}

struct MeetingRowFrame<Status: View>: View {
    let title: String
    let detail: String
    let spoken: String
    let isSelected: Bool
    let select: () -> Void
    @ViewBuilder var status: Status

    var body: some View {
        SelectableRow(isSelected: isSelected, select: select) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .textStyle(.strong)
                    .foregroundStyle(Color(.text))
                    .lineLimit(1)
                Text(detail)
                    .textStyle(.small)
                    .monospacedDigit()
                    .foregroundStyle(Color(.text2))
                    .lineLimit(1)
                status
            }
            .padding(.vertical, RowPadding.meeting)
            .padding(.horizontal, 10)
        }
        .help(title)
        .accessibilityLabel(spoken)
    }
}

extension MeetingsModel {
    func spoken(_ meeting: Meeting) -> String {
        let status: String? =
            switch rowStatus(of: meeting) {
            case .answering: localized("Transcription in progress")
            case let status: status?.text(now: .now)
            }
        return ([meeting.title] + facts(of: meeting) + [status].compactMap { $0 }).joined(separator: ", ")
    }
}

private struct RowStatusLabel: View {
    let status: RowStatus

    var body: some View {
        HStack(spacing: 6) {
            switch status {
            case .progress(let share, _):
                ShareBar(share: share, height: BarHeight.row)
                    .frame(width: 64)
                text(.now)
            case .answering:
                Spinner()
                TimelineView(.periodic(from: .now, by: 1)) { context in text(context.date) }
            case .plain:
                text(.now)
            case .warning:
                StatusIcon(badge: .warning, side: IconSize.small)
                text(.now)
            case .failure:
                StatusIcon(badge: .failure, side: IconSize.small)
                text(.now, ink: .dangerInk)
            }
        }
    }

    private func text(_ now: Date, ink: ColorResource = .text2) -> some View {
        Text(status.text(now: now))
            .textStyle(.small)
            .monospacedDigit()
            .foregroundStyle(Color(ink))
            .lineLimit(1)
    }
}

private struct GhostRows: View {
    let hover: FileHover

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(hover.accepted.prefix(FileHover.shownFiles)) { file in
                let size = file.size.map { $0.formatted(.byteCount(style: .file)) }
                GhostRow(title: file.title, isRefused: false) {
                    text([file.kind, size].compactMap { $0 }.joined(separator: " · "))
                }
            }
            more(hover.accepted.count - FileHover.shownFiles)
            ForEach(hover.refused.prefix(FileHover.shownRefusals)) { file in
                GhostRow(title: file.name, isRefused: true) {
                    StatusIcon(badge: .warning, side: IconSize.small)
                    text(localized("\(file.kind): neither audio nor video"))
                }
            }
            more(hover.refused.count - FileHover.shownRefusals)
        }
        .padding(.bottom, 3)
    }

    private func text(_ text: String) -> some View {
        Text(text)
            .textStyle(.small)
            .monospacedDigit()
            .foregroundStyle(Color(.text2))
            .lineLimit(1)
    }

    @ViewBuilder
    private func more(_ count: Int) -> some View {
        if count > 0 {
            text(count == 1 ? localized("and 1 more") : localized("and \(count) more"))
                .padding(.horizontal, 10)
                .padding(.bottom, 5)
        }
    }
}

private struct GhostRow<Detail: View>: View {
    let title: String
    let isRefused: Bool
    @ViewBuilder let detail: Detail

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .textStyle(.strong)
                .foregroundStyle(isRefused ? Color(.text2) : Color(.text))
                .lineLimit(1)
            HStack(spacing: 6) { detail }
        }
        .padding(.vertical, RowPadding.meeting)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: Radius.row)
            if isRefused {
                shape.strokeBorder(Color(.separator))
            } else {
                shape.fill(Color(.bgSelected))
            }
        }
        .accessibilityElement(children: .combine)
    }
}
