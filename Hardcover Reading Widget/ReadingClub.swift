import UIKit
import SwiftUI
import GroupActivities
import Combine

struct ClubActivity: GroupActivity, Identifiable {
    static let activityIdentifier = "komadori.Hardcover-Reading-Widget.book-club"
    var id: Int { bookID }
    let bookID: Int
    let title: String

    var metadata: GroupActivityMetadata {
        var info = GroupActivityMetadata()
        info.type = .generic
        info.title = String(localized: "Book club")
        info.subtitle = title
        return info
    }
}

struct ClubMessage: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let bookID: Int
    let through: Int
    let text: String
    var valid: Bool {
        bookID > 0 && (0...100).contains(through) && text.utf8.count <= 2400
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    func visible(book: Int, progress: Int) -> Bool {
        valid && book == bookID && (0...100).contains(progress) && through <= progress
    }
}

struct ClubPosition: Equatable {
    let visible: Int
    let send: Int
    init(_ book: BookProgress?) {
        guard let book else { visible = 0; send = 0; return }
        if book.statusId == 3 { visible = 100; send = 100; return }
        guard book.totalUnits > 0 else { visible = 0; send = 0; return }
        let fraction = 100 * Double(min(book.totalUnits, max(0, book.currentUnits))) / Double(book.totalUnits)
        visible = Int(floor(fraction))
        send = Int(ceil(fraction))
    }
}

/// A live discussion stays in memory. Only the book and messages explicitly sent are shared.
@MainActor final class ReadingClub: ObservableObject {
    static let shared = ReadingClub()
    struct Post: Identifiable {
        var id: UUID { message.id }
        let message: ClubMessage
        let sender: UUID
        let local: Bool
    }
    @Published private(set) var activity: ClubActivity?
    @Published private(set) var joined = false
    @Published private(set) var posts = [Post]()
    @Published private(set) var participants = 0
    @Published private(set) var sending = false
    private var session: GroupSession<ClubActivity>?
    private var messenger: GroupSessionMessenger?
    private var observers = [Task<Void, Never>]()
    private var listening = false

    func observe() async {
        guard !listening else { return }
        listening = true
        defer { listening = false }
        for await incoming in ClubActivity.sessions() {
            if Task.isCancelled { break }
            guard incoming.activity.bookID > 0, incoming.activity.bookID <= Int32.max,
                  incoming.activity.title.utf8.count <= 2048 else { incoming.leave(); continue }
            if session?.id == incoming.id { continue }
            leave()
            session = incoming
            activity = incoming.activity
            let channel = GroupSessionMessenger(session: incoming)
            messenger = channel
            observers = [
                Task { [weak self] in
                    for await state in incoming.$state.values {
                        guard !Task.isCancelled, self?.session?.id == incoming.id else { return }
                        if case .invalidated = state { self?.leave(); return }
                        self?.joined = state == .joined
                    }
                },
                Task { [weak self] in
                    for await group in incoming.$activeParticipants.values {
                        guard !Task.isCancelled, self?.session?.id == incoming.id else { return }
                        self?.participants = group.count
                    }
                },
                Task { [weak self] in
                    for await (message, context) in channel.messages(of: ClubMessage.self) {
                        guard !Task.isCancelled, self?.session?.id == incoming.id else { return }
                        if context.source != incoming.localParticipant {
                            self?.append(message, sender: context.source.id, local: false)
                        }
                    }
                }
            ]
            incoming.join()
        }
    }

    private func append(_ message: ClubMessage, sender: UUID, local: Bool) {
        guard message.valid, message.bookID == activity?.bookID, !posts.contains(where: { $0.id == message.id }) else { return }
        if posts.count >= 200 { posts.removeFirst() }
        posts.append(Post(message: message, sender: sender, local: local))
    }

    func send(_ message: ClubMessage) async throws {
        guard let session, let messenger, joined, !sending, message.valid, message.bookID == activity?.bookID else {
            throw CocoaError(.userCancelled)
        }
        sending = true
        defer { if self.session?.id == session.id { sending = false } }
        try await messenger.send(message)
        guard self.session?.id == session.id else { return }
        append(message, sender: session.localParticipant.id, local: true)
    }

    func leave() {
        observers.forEach { $0.cancel() }
        observers.removeAll()
        if let session, case .joined = session.state { session.leave() }
        session = nil
        messenger = nil
        joined = false
        participants = 0
        posts.removeAll()
        sending = false
        activity = nil
    }
}

struct ClubBanner: ViewModifier {
    @ObservedObject private var club = ReadingClub.shared
    @State private var displayed: ClubActivity?
    func body(content: Content) -> some View {
        content
            .task { await club.observe() }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let activity = club.activity {
                    Button { displayed = activity } label: {
                        HStack {
                            Image(systemName: "shareplay")
                            Text("Book club").bold()
                            Text(activity.title).lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right")
                        }.font(.subheadline).padding(.horizontal).frame(minHeight: 44).background(.bar)
                    }
                }
            }
            .sheet(item: $displayed) { item in ClubView(bookID: item.bookID, title: item.title) }
            .onChange(of: club.activity?.bookID) { _,_ in displayed = nil }
            .onReceive(NotificationCenter.default.publisher(for: .hardcoverAccountDidChange)) { _ in
                displayed = nil
                club.leave()
            }
    }
}

struct ClubView: View {
    let bookID: Int
    let title: String
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var club = ReadingClub.shared
    @StateObject private var eligibility = GroupStateObserver()
    @State private var invitation: ClubActivity?
    @State private var position = ClubPosition(nil)
    @State private var override: Int?
    @State private var draft = ""
    @State private var error: String?
    @State private var starting = false
    @State private var refresh = 0
    @State private var fetched = false
    private var through: Int { override ?? position.send }
    private var visible: Int { override ?? position.visible }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(title, systemImage: "book.closed.fill").font(.headline)
                    HStack {
                        Text("Read through")
                        Spacer()
                        Text(visible.formatted(.percent.scale(1))).monospacedDigit()
                    }
                    Slider(value: Binding(get: { Double(visible) }, set: { override = Int($0) }),
                           in: 0...100, step: 1).accessibilityLabel("Read through")
                    Button("Use library progress", systemImage: "arrow.clockwise") {
                        override = nil
                        refresh += 1
                    }
                } footer: {
                    Text("This slider only affects the discussion. Messages beyond your progress stay hidden. Your messages include the spoiler limit shown below.")
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                if let activity = club.activity {
                    if activity.bookID == bookID {
                        conversation
                    } else {
                        Text("Another book club is active. Open it from the banner to leave first.")
                    }
                } else {
                    Section {
                        Button("Start SharePlay", systemImage: "shareplay") { Task { await start() } }.disabled(starting)
                    } footer: {
                        Text("Invite friends to a live book discussion. Everyone needs Softcover. The book title is shared. Messages disappear when you leave.")
                    }
                }
            }
            .navigationTitle("Book club").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .sheet(item: $invitation) { activity in ClubInvite(activity: activity) }
            .onChange(of: club.activity?.bookID) { _,_ in invitation = nil; draft = "" }
            .onReceive(NotificationCenter.default.publisher(for: .libraryDidChange)) { _ in refresh += 1 }
            .onReceive(NotificationCenter.default.publisher(for: .hardcoverAccountDidChange)) { _ in dismiss() }
            .task(id: refresh) {
                fetched = false
                do {
                    let book = try await LibraryAPI.ownBook(bookID: bookID, fresh: true)
                    try Task.checkCancellation()
                    position = ClubPosition(book)
                    fetched = true
                    error = nil
                } catch {
                    if !Task.isCancelled {
                        position = ClubPosition(nil)
                        self.error = String(localized: "Could not load progress. Set the slider yourself.")
                    }
                }
            }
        }
    }

    @ViewBuilder private var conversation: some View {
        Section {
            if !club.joined { ProgressView() }
            else {
                TextField("Message", text: $draft, axis: .vertical).lineLimit(1...5).disabled(club.sending)
                Button("Send · \(through)%", systemImage: "paperplane.fill") {
                    Task { await send() }
                }.disabled(club.sending || (!fetched && override == nil) || draft.utf8.count > 2400 ||
                           draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if draft.utf8.count > 2400 { Text("Shorten your message to send it.").font(.caption) }
            }
            Button("Leave book club", role: .destructive) { club.leave(); dismiss() }
        } header: { Text("Participants · \(club.participants)") }
        Section("Discussion") {
            ForEach(club.posts.reversed()) { post in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        if post.local { Text("You") }
                        else { Text("Reader \(String(post.sender.uuidString.prefix(4)))") }
                        Spacer()
                        Text(post.message.through.formatted(.percent.scale(1)))
                    }.font(.caption.bold()).foregroundStyle(.secondary)
                    if post.local || post.message.visible(book: bookID, progress: visible) {
                        Text(verbatim: post.message.text)
                    } else {
                        Label("Hidden to avoid spoilers", systemImage: "eye.slash.fill").foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func start() async {
        guard !starting, club.activity == nil else { return }
        starting = true
        defer { starting = false }
        let activity = ClubActivity(bookID: bookID, title: String(title.prefix(250)))
        if eligibility.isEligibleForGroupSession {
            do { _ = try await activity.activate() }
            catch { self.error = String(localized: "SharePlay could not start. Try again.") }
        } else { invitation = activity }
    }
    private func send() async {
        do {
            try await club.send(.init(id: UUID(), bookID: bookID, through: through,
                                      text: draft.trimmingCharacters(in: .whitespacesAndNewlines)))
            draft = ""
            error = nil
        } catch { self.error = String(localized: "Message could not be sent.") }
    }
}

private struct ClubInvite: UIViewControllerRepresentable {
    let activity: ClubActivity
    func makeUIViewController(context: Context) -> GroupActivitySharingController {
        GroupActivitySharingController(preparationHandler: { activity })
    }
    func updateUIViewController(_ controller: GroupActivitySharingController, context: Context) {}
}
