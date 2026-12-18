import SwiftUI

@MainActor
final class LibraryListStore: ObservableObject {
    @Published private(set) var books: [BookProgress] = []
    @Published private var hiddenIDs = Set<String>()
    var visibleBooks: [BookProgress] {
        hiddenIDs.isEmpty ? books : books.filter { !hiddenIDs.contains($0.id) }
    }
    var belongsToCurrentAccount: Bool { !account.isEmpty && account == HardcoverConfig.accountIdentifier }

    // Keep the original row, order, pagination and cache intact throughout the undo window.
    func stageRemoval(id: String) { hiddenIDs.insert(id) }
    func cancelRemoval(id: String) { hiddenIDs.remove(id) }

    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var hasMore = true
    @Published private(set) var error: String?
    let status: Int
    let username: String?
    private var offset = 0
    private var generation = UUID()
    private var account = ""
    private var loaded = false

    init(status: Int, username: String? = nil) { self.status = status; self.username = username }

    func reset() {
        generation = UUID()
        books = []
        hiddenIDs.removeAll()
        offset = 0
        hasMore = true
        loaded = false
        isLoading = false
        isLoadingMore = false
        error = nil
    }

    func load(refresh: Bool = false) async {
        let currentAccount = HardcoverConfig.accountIdentifier
        if account != currentAccount {
            reset()
            account = currentAccount
            if username == nil, let snapshot = LibrarySnapshot.load(status: status) {
                books = snapshot.books
                offset = books.count
                hasMore = !snapshot.complete
            }
        }
        guard refresh || (!loaded && !isLoading) else { return }
        let request = UUID()
        generation = request
        isLoading = true
        isLoadingMore = false
        error = nil
        defer { if generation == request { isLoading = false } }
        do {
            let page = try await LibraryAPI.page(status: status, username: username, fresh: refresh)
            try Task.checkCancellation()
            guard generation == request, account == HardcoverConfig.accountIdentifier else { return }
            books = unique(page.books)
            offset = page.nextOffset
            hasMore = page.hasMore
            loaded = true
            persist()
        } catch is CancellationError { }
        catch {
            guard generation == request, account == HardcoverConfig.accountIdentifier else { return }
            self.error = error.localizedDescription
        }
    }

    func loadMore() async {
        guard !isLoading, !isLoadingMore, hasMore else { return }
        let request = generation
        isLoadingMore = true
        error = nil
        defer { if generation == request { isLoadingMore = false } }
        do {
            let page = try await LibraryAPI.page(status: status, offset: offset, username: username)
            try Task.checkCancellation()
            guard generation == request, account == HardcoverConfig.accountIdentifier else { return }
            var seen = Set(books.map(\.id))
            books.append(contentsOf: page.books.filter { seen.insert($0.id).inserted })
            offset = page.nextOffset
            hasMore = page.hasMore
            persist()
        } catch is CancellationError { }
        catch {
            guard generation == request, account == HardcoverConfig.accountIdentifier else { return }
            self.error = error.localizedDescription
        }
    }

    func ensureAllLoaded() async {
        if !loaded { await load() }
        let request = generation
        while !Task.isCancelled, request == generation, account == HardcoverConfig.accountIdentifier,
              hasMore, error == nil {
            if isLoading || isLoadingMore {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            } else {
                guard loaded else { return }
                let previous = offset
                await loadMore()
                guard offset > previous else { return }
            }
        }
    }

    // A widget progress notification refers to an already persisted snapshot.
    // Merge once without repeatedly decoding and rewriting the same defaults.
    func applySnapshot(_ snapshot: [BookProgress]) {
        guard username == nil, belongsToCurrentAccount else { return }
        let byID = Dictionary(snapshot.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let merged = books.map { book in
            guard var replacement = byID[book.id] else { return book }
            if replacement.coverImageData == nil, replacement.coverImageUrl == book.coverImageUrl {
                replacement.coverImageData = book.coverImageData
            }
            return replacement
        }
        if merged != books { books = merged }
    }

    func apply(book: BookProgress) {
        guard account == HardcoverConfig.accountIdentifier else { return }
        guard book.statusId == nil || book.statusId == status else { remove(id: book.id); return }
        if let index = books.firstIndex(where: { $0.id == book.id }) {
            guard books[index] != book else { return }
            books[index] = book
        }
        if username == nil { LibrarySnapshot.update(book: book) }
    }

    func remove(id: String) {
        guard account == HardcoverConfig.accountIdentifier else { return }
        hiddenIDs.remove(id)
        if let index = books.firstIndex(where: { $0.id == id }) {
            books.remove(at: index)
            offset = max(0, offset - 1)
        }
        loaded = false
        if username == nil { LibrarySnapshot.invalidate(status: status) }
    }

    private func unique(_ values: [BookProgress]) -> [BookProgress] {
        var ids = Set<String>()
        return values.filter { ids.insert($0.id).inserted }
    }

    private func persist() {
        guard username == nil, account == HardcoverConfig.accountIdentifier else { return }
        LibrarySnapshot.save(books, status: status, complete: !hasMore)
    }
}

struct InlineLoadError: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
            Text(message).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: retry) { Image(systemName: "arrow.clockwise").frame(width: 44, height: 44) }
                .accessibilityLabel("Try Again")
        }
        .foregroundStyle(.secondary)
    }
}
