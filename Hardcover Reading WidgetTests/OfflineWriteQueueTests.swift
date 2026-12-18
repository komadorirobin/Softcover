import Foundation
import Testing
@testable import Softcover

@MainActor
struct OfflineWriteQueueTests {
    private let key = "OfflineWriteQueue.v1"

    private func seed(_ accounts: [String], in defaults: UserDefaults) throws {
        let items = accounts.enumerated().map { index, account in
            OfflineWriteQueue.Item(id: UUID(), account: account, createdAt: Date(),
                operation: .delete(userBookID: index + 1), attempts: nil, nextAttemptAt: nil)
        }
        defaults.set(try JSONEncoder().encode(items), forKey: key)
    }

    @Test func migrationAndDiscardDuringWrite() async throws {
        let suite = "SoftcoverQueueTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = "Bearer fake-legacy-account"
        try seed([account, account, "oauth:other"], in: defaults)
        var calls = 0
        weak var activeQueue: OfflineWriteQueue?
        let queue = OfflineWriteQueue(defaults: defaults, currentAccount: { account }, monitorNetwork: false) { _ in
            calls += 1
            activeQueue?.discardPendingForCurrentAccount()
            await Task.yield()
            return true
        }
        activeQueue = queue
        let migrated = try #require(defaults.data(forKey: key))
        #expect(!String(decoding: migrated, as: UTF8.self).contains("fake-legacy-account"))
        #expect(queue.pendingCount == 2)
        await queue.drain()
        #expect(calls == 1)
        #expect(queue.pendingCount == 0)
        let remaining = try JSONDecoder().decode([OfflineWriteQueue.Item].self, from: #require(defaults.data(forKey: key)))
        #expect(remaining.map(\.account) == [OfflineWriteQueue.storageKey(for: "oauth:other")])
    }

    @Test func switchingAccountStopsOldBatch() async throws {
        let suite = "SoftcoverQueueTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let accountA = "oauth:first"
        let accountB = "oauth:second"
        var current = accountA
        try seed([accountA, accountA, accountB], in: defaults)
        var writes = [Int]()
        let queue = OfflineWriteQueue(defaults: defaults, currentAccount: { current }, monitorNetwork: false) { operation in
            guard case .delete(let id) = operation else { return false }
            writes.append(id)
            current = accountB
            await Task.yield()
            return true
        }
        await queue.drain()
        #expect(writes == [1])
        await queue.accountChanged()
        #expect(writes == [1, 3])
        #expect(queue.pendingCount == 0)
        let remaining = try JSONDecoder().decode([OfflineWriteQueue.Item].self, from: #require(defaults.data(forKey: key)))
        #expect(remaining.map(\.account) == [OfflineWriteQueue.storageKey(for: accountA)])
    }

    @Test func noAnonymousWrites() async {
        let suite = "SoftcoverQueueTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let queue = OfflineWriteQueue(defaults: defaults, currentAccount: { "" }, monitorNetwork: false) { _ in true }
        let success = await queue.perform(.delete(userBookID: 1))
        #expect(!success)
        #expect(defaults.data(forKey: key) == nil)
    }
}
