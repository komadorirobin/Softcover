import Foundation
import Network
import Combine
import SwiftUI

enum OfflineWriteOperation: Codable, Sendable {
    case progress(userBookID: Int, editionID: Int?, units: Int, audiobook: Bool, actionAt: Date?)
    case validatedProgress(ReadingProgressWriteRequest)
    case status(userBookID: Int, statusID: Int, userDate: String?)
    case delete(userBookID: Int)
    case add(bookID: Int, editionID: Int?, statusID: Int)
    case finish(userBookID: Int, editionID: Int?, totalPages: Int?, currentPage: Int?, actionAt: Date?)
    case complete(bookID: Int, userBookID: Int?, editionID: Int?, targetUnits: Int,
                  audiobook: Bool, totalPages: Int?, currentPage: Int?, actionAt: Date?,
                  ratingChanged: Bool, rating: Double?, review: String?, spoilers: Bool)
    case rating(userBookID: Int, value: Double?)
    case review(userBookID: Int, text: String, spoilers: Bool)
    case own(editionID: Int, book: BookProgress)
    case unown(listBookID: Int)
}

@MainActor
final class OfflineWriteQueue: ObservableObject {
    struct Item: Codable, Identifiable, Sendable {
        let id: UUID
        var account: String
        let createdAt: Date
        let operation: OfflineWriteOperation
        var attempts: Int?
        var nextAttemptAt: Date?

        var attemptCount: Int { attempts ?? 0 }
    }

    static let shared = OfflineWriteQueue()
    @Published private(set) var isOffline = false
    @Published private(set) var pendingCount = 0
    @Published private(set) var failedCount = 0
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "Softcover.NetworkMonitor")
    private var items: [Item] = []
    private var draining = false
    private var retryTask: Task<Void, Never>?
    private let storageKey = "OfflineWriteQueue.v1"
    private let maximumAttempts = 3

    private let defaults: UserDefaults
    private let currentAccount: () -> String
    private let execute: ((OfflineWriteOperation) async -> Bool)?
    private var drainRequested = false

    // Legacy accounts used their full Authorization header as the account ID.
    // Never persist that value outside the Keychain.
    static func storageKey(for account: String) -> String {
        guard !account.isEmpty else { return "" }
        return "sha256:" + HardcoverRequestScheduler.accountKey(account)
    }

    init(defaults: UserDefaults = AppGroup.defaults, currentAccount: @escaping () -> String = { HardcoverConfig.accountIdentifier },
         monitorNetwork: Bool = true, execute: ((OfflineWriteOperation) async -> Bool)? = nil) {
        self.defaults = defaults
        self.currentAccount = currentAccount
        self.execute = execute
        items = defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
        var migrated = false
        for index in items.indices where !items[index].account.hasPrefix("sha256:") {
            items[index].account = Self.storageKey(for: items[index].account)
            migrated = true
        }
        if migrated { persist() } else { updateCounts() }
        guard monitorNetwork else { return }
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                self.isOffline = path.status != .satisfied
                if !self.isOffline { await self.drain() }
            }
        }
        monitor.start(queue: queue)
    }

    func perform(_ operation: OfflineWriteOperation) async -> Bool {
        let account = currentAccount()
        guard !account.isEmpty else { return false }
        if isOffline { return enqueue(operation, account: account) }
        let success = await run(operation, account: account)
        guard account == currentAccount() else { return false }
        if success { return true }
        if isOffline { return enqueue(operation, account: account) }
        if case .complete = operation { return enqueue(operation, account: account) }
        return false
    }

    func performProgress(_ request: ReadingProgressWriteRequest, fallback: BookProgress) async throws -> BookProgress {
        let account = currentAccount()
        guard !account.isEmpty else { throw HardcoverNetworkError.signIn }
        if !isOffline {
            do {
                let updated = try await HardcoverWriteScope.$account.withValue(account) {
                    try await ReadingProgressWriter.write(request)
                }
                guard currentAccount() == account else { throw HardcoverNetworkError.accountChanged }
                return updated
            } catch {
                guard currentAccount() == account else { throw HardcoverNetworkError.accountChanged }
                if !isOffline { throw error }
            }
        }
        try ReadingProgressWriter.validate(request, against: fallback)
        guard enqueue(.validatedProgress(request), account: account) else { throw ReadingProgressWriter.Failure.saveFailed }
        return fallback.withProgress(request.units)
    }

    private func run(_ operation: OfflineWriteOperation, account: String) async -> Bool {
        await HardcoverWriteScope.$account.withValue(account) {
            if let execute { return await execute(operation) }
            return await performDirect(operation)
        }
    }

    func drain() async {
        guard !isOffline else { return }
        guard !draining else { drainRequested = true; return }
        retryTask?.cancel()
        retryTask = nil
        updateCounts()
        draining = true
        defer {
            draining = false
            if drainRequested {
                drainRequested = false
                Task { await self.drain() }
            }
        }
        let account = currentAccount()
        guard !account.isEmpty else { return }
        let key = Self.storageKey(for: account)
        let ids = items.filter { $0.account == key }.map(\.id)
        for id in ids {
            if isOffline || currentAccount() != account || Task.isCancelled { break }
            guard let index = items.firstIndex(where: { $0.id == id }) else { continue }
            if items[index].attemptCount >= maximumAttempts { continue }
            if let next = items[index].nextAttemptAt, next > Date() {
                scheduleRetry(at: next)
                break
            }
            let operation = items[index].operation
            let succeeded = await run(operation, account: account)
            // While the write was suspended the queue may have been cleared or switched accounts.
            guard let currentIndex = items.firstIndex(where: { $0.id == id }) else { continue }
            if succeeded {
                items.remove(at: currentIndex)
                persist()
                if currentAccount() == account, execute == nil {
                    switch operation {
                    case .own, .unown: await OwnedEditionsStore.shared.load(refresh: true)
                    case .progress, .validatedProgress: WidgetSync.libraryChanged(statuses: [2])
                    case .rating, .review: break
                    default: WidgetSync.libraryChanged(statuses: [1, 2, 3, 4, 5])
                    }
                }
                continue
            }
            guard account == currentAccount(), !Task.isCancelled else { break }
            let attempts = items[currentIndex].attemptCount + 1
            items[currentIndex].attempts = attempts
            items[currentIndex].nextAttemptAt = attempts < maximumAttempts
                ? Date().addingTimeInterval(pow(3, Double(attempts - 1))) : nil
            persist()
            if attempts < maximumAttempts {
                scheduleRetry(at: items[currentIndex].nextAttemptAt ?? Date())
                break
            }
        }
    }

    func accountChanged() async {
        retryTask?.cancel(); retryTask = nil
        updateCounts()
        if !isOffline { await drain() }
    }

    func retryFailed() async {
        let key = Self.storageKey(for: currentAccount())
        for index in items.indices where items[index].account == key {
            items[index].attempts = nil
            items[index].nextAttemptAt = nil
        }
        persist()
        if !isOffline { await drain() }
    }

    func discardPendingForCurrentAccount() {
        let key = Self.storageKey(for: currentAccount())
        items.removeAll { $0.account == key }
        persist()
    }

    private func enqueue(_ operation: OfflineWriteOperation, account: String) -> Bool {
        guard !account.isEmpty, account == currentAccount() else { return false }
        items.append(Item(id: UUID(), account: Self.storageKey(for: account), createdAt: Date(),
                          operation: operation, attempts: nil, nextAttemptAt: nil))
        guard persist() else { items.removeLast(); return false }
        if !isOffline { scheduleRetry(at: Date().addingTimeInterval(1)) }
        return true
    }
    @discardableResult
    private func persist() -> Bool {
        guard let data = try? JSONEncoder().encode(items) else { return false }
        defaults.set(data, forKey: storageKey)
        updateCounts()
        return true
    }
    private func updateCounts() {
        let key = Self.storageKey(for: currentAccount())
        let current = items.filter { $0.account == key }
        pendingCount = current.filter { $0.attemptCount < maximumAttempts }.count
        failedCount = current.count - pendingCount
    }
    private func scheduleRetry(at date: Date) {
        retryTask?.cancel()
        let delay = max(0.1, date.timeIntervalSinceNow)
        retryTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.retryTask = nil
            await self?.drain()
        }
    }

    private func performDirect(_ operation: OfflineWriteOperation) async -> Bool {
        switch operation {
        case let .progress(id, edition, units, audiobook, actionAt):
            return await HardcoverService.updateProgress(userBookId: id, editionId: edition, page: units, isAudiobook: audiobook, actionAt: actionAt)
        case let .validatedProgress(request):
            do { _ = try await ReadingProgressWriter.write(request); return true }
            catch { return false }
        case let .status(id, status, userDate):
            return await HardcoverService.updateUserBookStatus(userBookId: id, statusId: status, userDate: userDate)
        case let .delete(id):
            return await HardcoverService.deleteUserBook(userBookId: id)
        case let .add(bookID, editionID, statusID):
            guard (1...5).contains(statusID) else { return false }
            return await LibraryAPI.addBook(id: bookID, edition: editionID, status: statusID)
        case let .finish(id, edition, pages, current, actionAt):
            return await HardcoverService.finishBook(userBookId: id, editionId: edition, totalPages: pages, currentPage: current, rating: nil, actionAt: actionAt)
        case let .complete(bookID, knownUserBookID, editionID, targetUnits, audiobook, pages, current, actionAt,
                           ratingChanged, rating, review, spoilers):
            var own: BookProgress?
            do { own = try await LibraryAPI.ownBook(bookID: bookID, fresh: true) }
            catch { return false }
            if own == nil {
                guard knownUserBookID == nil, await HardcoverService.addBookToWantToRead(bookId: bookID, editionId: editionID) else { return false }
                own = try? await LibraryAPI.ownBook(bookID: bookID, fresh: true)
            }
            guard let own, let id = own.userBookId,
                  knownUserBookID == nil || knownUserBookID == id else { return false }
            // A previous attempt may have completed the read and then failed while
            // saving the rating or review. Do not finish it again on a later day.
            if own.statusId != 3 {
                guard editionID == nil || own.editionId == nil || editionID == own.editionId,
                      own.editionId == nil || own.isAudiobook == audiobook else { return false }
                // Write final progress and finish date together. A retried status change
                // must never open another reading session.
                let units = targetUnits > own.currentUnits ? targetUnits : nil
                guard await HardcoverService.finishBook(userBookId: id, editionId: own.editionId ?? editionID,
                    totalPages: pages, currentPage: current, rating: nil, actionAt: actionAt,
                    finalUnits: units, audio: audiobook) else { return false }
            }
            if ratingChanged, !(await HardcoverService.updateUserBookRating(userBookId: id, rating: rating)) { return false }
            if let review, !review.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !(await HardcoverService.publishReview(userBookId: id, text: review, hasSpoilers: spoilers)) { return false }
            return true
        case let .rating(id, value):
            return await HardcoverService.updateUserBookRating(userBookId: id, rating: value)
        case let .review(id, text, spoilers):
            return await HardcoverService.publishReview(userBookId: id, text: text, hasSpoilers: spoilers)
        case let .own(editionID, book):
            return (try? await OwnedEditionsService.mark(editionID: editionID, fallbackBook: book)) != nil
        case let .unown(listBookID):
            do {
                var resolvedID = listBookID
                // Offline additions use a negative edition ID until the server supplies a list ID.
                if listBookID < 0 {
                    guard listBookID != Int.min else { return false }
                    let entries = try await OwnedEditionsService.fetch()
                    guard let entry = entries.first(where: { $0.editionID == -listBookID }) else { return true }
                    resolvedID = entry.id
                }
                try await OwnedEditionsService.remove(listBookID: resolvedID)
                return true
            }
            catch { return false }
        }
    }
}

struct OfflineQueueBanner: View {
    @ObservedObject private var queue = OfflineWriteQueue.shared
    var body: some View {
        if queue.isOffline || queue.pendingCount > 0 || queue.failedCount > 0 {
            HStack(spacing: 8) {
                Image(systemName: queue.isOffline ? "wifi.slash" : queue.failedCount > 0 ? "exclamationmark.triangle" : "arrow.triangle.2.circlepath")
                Group {
                    if queue.isOffline { Text("Offline — changes will sync later") }
                    else if queue.failedCount == 1 { Text("1 change needs attention") }
                    else if queue.failedCount > 1 { Text("\(queue.failedCount) changes need attention") }
                    else if queue.pendingCount == 1 { Text("Syncing 1 change…") }
                    else { Text("Syncing \(queue.pendingCount) changes…") }
                }
                    .font(.caption.weight(.medium))
                Spacer()
                if !queue.isOffline && queue.failedCount > 0 {
                    Button("Retry") { Task { await queue.retryFailed() } }.font(.caption.weight(.semibold))
                } else if !queue.isOffline && queue.pendingCount > 0 {
                    Button("Sync") { Task { await queue.drain() } }.font(.caption.weight(.semibold))
                }
            }.padding(.horizontal, 12).padding(.vertical, 8).background(.regularMaterial)
        }
    }
}
