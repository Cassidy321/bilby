import AppKit
import BilbyCore
import SwiftUI

struct DeletedList: View {
    let meetings: MeetingsModel
    let recording: RecordingModel
    let navigation: AppNavigation
    let focusRequests: Int

    var body: some View {
        VStack(spacing: 0) {
            RecordingBand(model: recording)
            list
            HStack(spacing: Spacing.space2) {
                Button {
                    guard !NSApp.currentEvent.isSecondClick else { return }
                    meetings.putBackAll()
                } label: {
                    Text("Recover All", bundle: .module)
                }
                Spacer(minLength: 0)
                Button {
                    navigation.confirmErasing(meetings.deleted.map(\.id))
                } label: {
                    Text("Delete All", bundle: .module)
                }
            }
            .buttonStyle(.bilby(size: .small))
            .disabled(!navigation.isMainWindowFree)
            .padding(.horizontal, 10)
            .padding(.top, Spacing.space2)
            .padding(.bottom, 16)
        }
    }

    private var list: some View {
        ScrollViewReader { scroll in
            ScrollView {
                SelectionList(
                    label: localized("Recently Deleted"), ids: meetings.deleted.map(\.id),
                    selection: Binding {
                        meetings.deletedSelectionID
                    } set: {
                        meetings.deletedSelectionID = $0
                    },
                    spoken: { id in
                        meetings.deletedMeeting(id).map(meetings.spokenDeletion) ?? ""
                    },
                    focusRequests: focusRequests
                ) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(meetings.deleted) { meeting in
                            DeletedRow(meetings: meetings, meeting: meeting)
                                .id(meeting.id)
                        }
                    }
                    .padding(.horizontal, Spacing.space2)
                    .padding(.top, 2)
                    .padding(.bottom, 10)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .clipped()
            .onChange(of: meetings.deletedSelectionID) { _, id in
                if let id { scroll.scrollTo(id) }
            }
        }
    }
}

private struct DeletedRow: View {
    let meetings: MeetingsModel
    let meeting: Meeting

    var body: some View {
        let deletion = meetings.deletion(of: meeting)
        MeetingRowFrame(
            title: meeting.title, detail: deletion, spoken: meetings.spokenDeletion(of: meeting),
            isSelected: meetings.deletedSelectionID == meeting.id,
            select: { meetings.deletedSelectionID = meeting.id }, status: { EmptyView() })
    }
}

extension MeetingsModel {
    func deletion(of meeting: Meeting) -> String {
        Wording.deletionParts(meeting.deletedAt ?? today, now: today).joined(separator: " · ")
    }

    func spokenDeletion(of meeting: Meeting) -> String {
        ([meeting.title] + Wording.deletionParts(meeting.deletedAt ?? today, now: today)).joined(separator: ", ")
    }

    func keptUntil(_ meeting: Meeting) -> String {
        localized("Kept until \(Wording.day(RecentlyDeleted.lastDay(meeting.deletedAt ?? today), now: today))")
    }

    func whatIsErased(from meeting: Meeting) -> String {
        guard let audio = length(of: meeting).map(Wording.audioLength) else {
            return localized("Then Bilby will erase its audio.")
        }
        return hasTranscript(meeting)
            ? localized("Then Bilby will erase its \(audio) of audio and its transcript.")
            : localized("Then Bilby will erase its \(audio) of audio.")
    }

    func erasingTitle(_ erased: [Meeting]) -> String {
        guard erased.count == 1, let meeting = erased.first else {
            return localized("Delete all \(erased.count) meetings forever?")
        }
        return localized("Delete “\(meeting.title)” forever?")
    }

    func erasingMessage(_ erased: [Meeting]) -> String {
        let lengths = erased.compactMap(length)
        let audio = Wording.audioLength(lengths.reduce(0, +))
        let hasTranscripts = erased.contains(where: hasTranscript)
        guard lengths.count == erased.count else {
            return erased.count == 1
                ? localized("Bilby erases its audio. This can’t be undone.")
                : hasTranscripts
                    ? localized("Bilby erases all their audio and every transcript. This can’t be undone.")
                    : localized("Bilby erases all their audio. This can’t be undone.")
        }
        guard erased.count == 1 else {
            return hasTranscripts
                ? localized("Bilby erases \(audio) of audio and every transcript. This can’t be undone.")
                : localized("Bilby erases \(audio) of audio. This can’t be undone.")
        }
        return hasTranscripts
            ? localized("Bilby erases its \(audio) of audio and its transcript. This can’t be undone.")
            : localized("Bilby erases its \(audio) of audio. This can’t be undone.")
    }
}

extension Wording {
    static func deletion(_ deletedAt: Date, now: Date, calendar: Calendar = .current) -> String {
        deletionParts(deletedAt, now: now, calendar: calendar).joined(separator: " · ")
    }

    static func deletionParts(_ deletedAt: Date, now: Date, calendar: Calendar = .current) -> [String] {
        let days = RecentlyDeleted.daysSince(deletedAt, now: now, calendar: calendar)
        let left = RecentlyDeleted.daysLeft(deletedAt, now: now, calendar: calendar)
        let when =
            switch days {
            case 0: localized("Deleted today")
            case 1: localized("Deleted yesterday")
            default: localized("Deleted \(days) days ago")
            }
        let rest =
            switch left {
            case 0: localized("last day")
            case 1: localized("1 day left")
            default: localized("\(left) days left")
            }
        return [when, rest]
    }
}
