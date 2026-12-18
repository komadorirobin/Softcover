import SwiftUI

enum BookISBN {
    /// An ISBN-10 and its 978 equivalent refer to the same edition.
    static func canonical(_ input: String) -> String? {
        let value = input.filter { !$0.isWhitespace && $0 != "-" }.uppercased()
        guard [10, 13].contains(value.count), value.utf8.allSatisfy({ (48...57).contains($0) || $0 == 88 }),
              (try? CatalogValidation.isbn(value, length: value.count)) != nil else { return nil }
        if value.count == 13 {
            return value.hasPrefix("978") || (value.hasPrefix("979") && !value.hasPrefix("9790")) ? value : nil
        }
        let base = "978" + value.dropLast()
        let sum = base.utf8.enumerated().reduce(0) { $0 + Int($1.element - 48) * ($1.offset.isMultiple(of: 2) ? 1 : 3) }
        return base + String((10 - sum % 10) % 10)
    }

    static func short(_ code: String) -> String? {
        guard code.count == 13, code.hasPrefix("978"), canonical(code) == code else { return nil }
        let base = String(code.dropFirst(3).dropLast())
        let sum = base.utf8.enumerated().reduce(0) { $0 + Int($1.element - 48) * (10 - $1.offset) }
        let check = (11 - sum % 11) % 11
        return base + (check == 10 ? "X" : String(check))
    }
}

enum BatchBooksAPI {
    static let query = """
    query ShelfBarcodes($long: [String!]!, $short: [String!]!) {
      editions(where: {_or: [{isbn_13: {_in: $long}}, {isbn_10: {_in: $short}}]},
        order_by: [{users_count: desc_nulls_last}, {id: asc}], limit: 100) {
        id title isbn_10 isbn_13 image { url } pages reading_format { format } audio_seconds
        book { id title cached_contributors image { url } }
      }
    }
    """
    static func matches(_ codes: [String]) async throws -> [String: [BookProgress]] {
        let account = HardcoverConfig.accountIdentifier
        var result = [String: [BookProgress]]()
        for start in stride(from: 0, to: codes.count, by: 20) {
            try Task.checkCancellation()
            guard account == HardcoverConfig.accountIdentifier else { throw HardcoverNetworkError.accountChanged }
            let group = Array(codes.dropFirst(start).prefix(20))
            let data = try await LibraryAPI.request(query, variables: ["long": group, "short": group.compactMap(BookISBN.short)])
            result.merge(try decode(data, requested: Set(group))) { first, _ in first }
        }
        return result
    }

    static func decode(_ data: Data, requested: Set<String>) throws -> [String: [BookProgress]] {
        struct Row: Decodable { let book: UserBookBook? }
        struct Response<T: Decodable>: Decodable {
            struct Payload: Decodable { let editions: [T] }
            let data: Payload
        }
        let decoder = JSONDecoder()
        let rows = try decoder.decode(Response<Row>.self, from: data).data.editions
        let editions = try decoder.decode(Response<Edition>.self, from: data).data.editions
        var results = [String: [BookProgress]]()
        for (row, edition) in zip(rows, editions) {
            guard edition.id > 0, let book = row.book, let bookID = book.id, bookID > 0,
                  let code = edition.isbn13.flatMap(BookISBN.canonical) ?? edition.isbn10.flatMap(BookISBN.canonical),
                  requested.contains(code) else { continue }
            let title = edition.title?.isEmpty == false ? edition.displayTitle : book.title
            let model = BookProgress(id: "edition-\(edition.id)", title: title.decodedHTMLEntities,
                author: book.contributions?.compactMap { $0.author?.name }.joined(separator: ", ") ?? "",
                coverImageUrl: edition.image?.url ?? book.image?.url, totalPages: edition.pages ?? 0,
                bookId: bookID, editionId: edition.id, originalTitle: book.title,
                isAudiobook: edition.isAudiobook, totalMinutes: edition.totalMinutes, readingFormat: edition.readingFormat?.format)
            results[code, default: []].append(model)
        }
        return results
    }
}

struct BatchBooksView: View {
    private enum Shelf: Int { case want = 1, owned = 99 }
    @Environment(\.dismiss) private var dismiss
    @State private var shelf: Shelf = .owned
    @State private var codes: [String] = []
    @State private var manual = ""
    @State private var camera = false
    @State private var results = [String: [BookProgress]]()
    @State private var choices = [String: BookProgress]()
    @State private var selected = Set<String>()
    @State private var existing = Set<Int>()
    @State private var added = Set<String>()
    @State private var failed = Set<String>()
    @State private var busy = false
    @State private var work: Task<Void, Never>?
    @State private var reviewed = false
    @State private var error: String?
    @State private var confirm = false
    @State private var account = HardcoverConfig.accountIdentifier

    private func key(_ book: BookProgress) -> Int? { shelf == .owned ? book.editionId : book.bookId }
    private func duplicate(_ code: String) -> Bool {
        guard let book = choices[code], let id = key(book) else { return false }
        return existing.contains(id) || selected.contains { other in
            other != code && choices[other].flatMap(key) == id
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Add to", selection: $shelf) {
                        Text("Owned").tag(Shelf.owned)
                        Text("Want to Read").tag(Shelf.want)
                    }.pickerStyle(.segmented).disabled(busy || !added.isEmpty)
                    Button("Scan barcodes", systemImage: "barcode.viewfinder") { camera = true }.disabled(busy)
                    HStack {
                        TextField("ISBNs, one per line", text: $manual, axis: .vertical)
                            .autocorrectionDisabled().lineLimit(1...4).disabled(busy)
                        Button("Add") { enterCodes() }.buttonStyle(.borderless).disabled(manual.isEmpty || busy)
                    }
                } footer: {
                    Text("Scan the books one after another or paste ISBNs. Review the matches before saving.")
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                if busy {
                    HStack {
                        ProgressView("Checking books…")
                        Spacer()
                        Button("Stop") { work?.cancel() }.buttonStyle(.borderless)
                    }
                }
                if !codes.isEmpty {
                    Section {
                        ForEach(codes, id: \.self) { code in
                            row(code)
                                .swipeActions {
                                    if !added.contains(code) && !busy {
                                        Button("Remove", role: .destructive) {
                                            codes.removeAll { $0 == code }
                                            selected.remove(code)
                                        }
                                    }
                                }
                        }
                    } header: { Text("ISBNs · \(codes.count)") }
                }
            }
            .navigationTitle("Scan multiple books").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) }
            }
            .safeAreaInset(edge: .bottom) {
                if !codes.isEmpty {
                    VStack {
                        if !added.isEmpty { Text("Added \(added.count)").font(.caption.bold()) }
                        if reviewed {
                            Button("Add selected (\(selected.count))") { confirm = true }
                                .disabled(busy || selected.isEmpty)
                        } else {
                            Button("Review matches") { work = Task { await review() } }.disabled(busy)
                        }
                    }
                    .buttonStyle(.borderedProminent).frame(maxWidth: .infinity).padding().background(.bar)
                }
            }
            .confirmationDialog("Add selected books?", isPresented: $confirm, titleVisibility: .visible) {
                Button(shelf == .owned ? "Add to Owned" : "Add to Want to Read") { work = Task { await save() } }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(isPresented: $camera) {
                BatchCamera(codes: $codes) { reviewed = false; error = nil }
            }
            .onChange(of: shelf) { _,_ in reviewed = false; selected.removeAll(); error = nil }
            .onReceive(NotificationCenter.default.publisher(for: .hardcoverAccountDidChange)) { _ in
                if account != HardcoverConfig.accountIdentifier { dismiss() }
            }
            .onDisappear { work?.cancel() }
            .interactiveDismissDisabled(busy)
        }
    }

    @ViewBuilder private func row(_ code: String) -> some View {
        if reviewed, let book = choices[code] {
            HStack(alignment: .top, spacing: 12) {
                BookCover(book: book, width: 42, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title).font(.headline)
                    if !book.author.isEmpty { Text(book.author).font(.caption) }
                    Text(code).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if let matches = results[code], matches.count > 1, !added.contains(code) {
                        Menu("Choose edition") {
                            ForEach(matches) { candidate in
                                Button("\(candidate.title) · \(candidate.displayFormat) · #\(candidate.editionId ?? 0)") {
                                    selected.remove(code)
                                    choices[code] = candidate
                                    if !duplicate(code) { selected.insert(code) }
                                }
                            }
                        }.font(.caption).disabled(busy)
                    }
                    if added.contains(code) { Label("Added", systemImage: "checkmark").foregroundStyle(.green) }
                    else if duplicate(code) { Text("Already in your library or selection").font(.caption).foregroundStyle(.secondary) }
                    else if failed.contains(code) { Text("Could not save. Try again.").font(.caption).foregroundStyle(.red) }
                }
                Spacer(minLength: 0)
                if !added.contains(code) && !duplicate(code) {
                    Toggle("Include book", isOn: Binding(get: { selected.contains(code) }, set: { value in
                        if value { selected.insert(code) } else { selected.remove(code) }
                    })).labelsHidden().disabled(busy)
                }
            }
        } else {
            VStack(alignment: .leading) {
                Text(code).monospacedDigit()
                if reviewed { Text("No matching edition").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func enterCodes() {
        let lines = manual.components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: ",;")))
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let valid = lines.compactMap(BookISBN.canonical)
        let before = codes.count
        var seen = Set(codes)
        for code in valid where seen.insert(code).inserted { codes.append(code) }
        if before != codes.count { reviewed = false }
        error = codes.count - before == lines.count ? nil : String(localized: "Invalid or repeated ISBNs were skipped.")
        manual = ""
    }

    @MainActor private func review() async {
        guard !busy, account == HardcoverConfig.accountIdentifier else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            let matches = try await HardcoverWriteScope.$account.withValue(account) { try await BatchBooksAPI.matches(codes) }
            guard account == HardcoverConfig.accountIdentifier else { return }
            if shelf == .owned {
                existing = Set(try await OwnedEditionsService.fetch().map(\.editionID))
            } else {
                existing = Set(try await BookSearchAPI.statuses(for: matches.values.flatMap { $0 }).keys)
            }
            guard account == HardcoverConfig.accountIdentifier else { return }
            results = matches
            choices = matches.compactMapValues { $0.first }
            selected = []
            failed = []
            var used = existing
            for code in codes where !added.contains(code) && matches[code]?.count == 1 {
                if let id = choices[code].flatMap(key), used.insert(id).inserted { selected.insert(code) }
            }
            reviewed = true
        } catch is CancellationError { } catch { self.error = error.localizedDescription }
    }

    @MainActor private func save() async {
        guard !busy, account == HardcoverConfig.accountIdentifier else { return }
        busy = true
        defer { busy = false }
        failed.removeAll()
        error = nil
        do {
            try await HardcoverWriteScope.$account.withValue(account) {
                if shelf == .owned { existing = Set(try await OwnedEditionsService.fetch().map(\.editionID)) }
                for code in codes where selected.contains(code) {
                    try HardcoverWriteScope.check()
                    try Task.checkCancellation()
                    guard let book = choices[code], let id = key(book), let bookID = book.bookId, let edition = book.editionId else { continue }
                    do {
                        if shelf == .want, try await LibraryAPI.ownBook(bookID: bookID, fresh: true) != nil { existing.insert(id) }
                        if existing.contains(id) { selected.remove(code); continue }
                        if shelf == .owned {
                            let saved = try await OwnedEditionsService.mark(editionID: edition, fallbackBook: book)
                            guard saved.editionID == edition else { throw HardcoverNetworkError.invalidResponse }
                        } else {
                            guard await LibraryAPI.addBook(id: bookID, edition: edition, status: 1) else {
                                throw HardcoverNetworkError.invalidResponse
                            }
                        }
                        try HardcoverWriteScope.check()
                        existing.insert(id)
                        selected.remove(code)
                        added.insert(code)
                    } catch { failed.insert(code) }
                }
            }
        } catch is CancellationError { } catch { self.error = error.localizedDescription }
        guard account == HardcoverConfig.accountIdentifier else { return }
        if shelf == .owned { Task { await OwnedEditionsStore.shared.load(refresh: true) } }
        else { WidgetSync.libraryChanged(statuses: [1]) }
    }
}

private struct BatchCamera: View {
    @Binding var codes: [String]
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var feedback = ""
    var body: some View {
        NavigationStack {
            BarcodeCameraPreview(continuous: true) { raw in
                guard let isbn = BookISBN.canonical(raw) else { feedback = String(localized: "Invalid ISBN"); return }
                if codes.contains(isbn) { feedback = String(localized: "Already scanned"); return }
                codes.append(isbn)
                feedback = isbn
                changed()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
            .navigationTitle("ISBNs · \(codes.count)").navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                if !feedback.isEmpty { Text(feedback).monospacedDigit().padding().frame(maxWidth: .infinity).background(.bar) }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
