import SwiftUI

struct ReadingDatesView: View {
    let userBookId: Int
    let editionId: Int?
    
    @Environment(\.dismiss) private var dismiss
    @State private var readingDates: [HardcoverService.ReadingDate] = []
    @State private var isLoading = true
    @State private var showAddDatePicker = false
    @State private var editingRead: HardcoverService.ReadingDate?
    @State private var pendingDelete: HardcoverService.ReadingDate?
    @State private var errorMessage: String?
    @State private var loadGeneration = UUID()
    
    var body: some View {
        NavigationStack {
            List {
                if let error = errorMessage {
                    InlineLoadError(message: error) { Task { await loadReadingDates() } }
                }
                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                } else {
                    Section {
                        Button {
                            showAddDatePicker = true
                        } label: {
                            Label("Add New Read", systemImage: "plus.circle.fill")
                        }
                    }
                    
                    if !readingDates.isEmpty {
                        Section {
                            ForEach(readingDates) { read in
                                ReadingDateRow(
                                    read: read,
                                    onEdit: { editRead(read) },
                                    onDelete: { pendingDelete = read }
                                )
                            }
                        } header: {
                            Text("Reading History")
                        }
                    }
                }
            }
            .navigationTitle("Dates Read")
            .confirmationDialog("Delete reading date?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
                if let read = pendingDelete { Button("Delete", role: .destructive) { deleteRead(read) } }
                Button("Cancel", role: .cancel) { pendingDelete = nil }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .task {
                await loadReadingDates()
            }
            .sheet(isPresented: $showAddDatePicker) {
                EditDatePickerSheet(
                    userBookId: userBookId,
                    editionId: editionId,
                    read: nil,
                    onComplete: {
                        WidgetSync.libraryChanged(statuses: [2, 3])
                        showAddDatePicker = false
                        Task { await loadReadingDates() }
                    }
                )
            }
            .sheet(item: $editingRead) { read in
                EditDatePickerSheet(
                    userBookId: userBookId,
                    editionId: editionId,
                    read: read,
                    onComplete: {
                        WidgetSync.libraryChanged(statuses: [2, 3])
                        editingRead = nil
                        Task { await loadReadingDates() }
                    }
                )
            }
        }
    }
    
    @MainActor private func loadReadingDates() async {
        let token = UUID(), account = HardcoverConfig.accountIdentifier
        loadGeneration = token
        isLoading = readingDates.isEmpty
        errorMessage = nil
        defer { if loadGeneration == token { isLoading = false } }
        do {
            let dates = try await HardcoverReadScope.checked { await HardcoverService.fetchReadingDates(userBookId: userBookId) }
            guard token == loadGeneration, account == HardcoverConfig.accountIdentifier else { return }
            readingDates = dates
        } catch is CancellationError { }
        catch { if token == loadGeneration, account == HardcoverConfig.accountIdentifier { errorMessage = error.localizedDescription } }
    }
    
    private func editRead(_ read: HardcoverService.ReadingDate) {
        editingRead = read
    }
    
    private func deleteRead(_ read: HardcoverService.ReadingDate) {
        Task {
            let account = HardcoverConfig.accountIdentifier
            do {
                let success = try await HardcoverReadScope.checked { await HardcoverService.deleteReadingDate(readId: read.id) }
                guard account == HardcoverConfig.accountIdentifier else { return }
                guard success else { throw HardcoverNetworkError.invalidResponse }
                WidgetSync.libraryChanged(statuses: [2, 3])
                await loadReadingDates()
            } catch { if account == HardcoverConfig.accountIdentifier { errorMessage = error.localizedDescription } }
            pendingDelete = nil
        }
    }
}

struct ReadingDateRow: View {
    let read: HardcoverService.ReadingDate
    let onEdit: () -> Void
    let onDelete: () -> Void
    
    var body: some View {
        Button {
            onEdit()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    if let startDate = read.startDate {
                        HStack(spacing: 6) {
                            Image(systemName: "book.fill")
                                .font(.caption)
                                .foregroundColor(.blue)
                            Text("Started: \(SoftcoverDateFormatting.string(from: startDate))")
                                .font(.subheadline)
                        }
                    }
                    
                    if let endDate = read.endDate {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundColor(.green)
                            Text("Finished: \(SoftcoverDateFormatting.string(from: endDate))")
                                .font(.subheadline)
                        }
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "ellipsis.circle.fill")
                                .font(.caption)
                                .foregroundColor(.orange)
                            Text("In progress")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                
                Spacer()
                
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }
}

struct EditDatePickerSheet: View {
    let userBookId: Int
    let editionId: Int?
    let read: HardcoverService.ReadingDate?
    let onComplete: () -> Void
    
    @Environment(\.dismiss) private var dismiss
    @State private var startDate: Date
    @State private var endDate: Date?
    @State private var isSaving = false
    @State private var showDeleteConfirmation = false
    
    init(userBookId: Int, editionId: Int?, read: HardcoverService.ReadingDate?, onComplete: @escaping () -> Void) {
        self.userBookId = userBookId
        self.editionId = editionId
        self.read = read
        self.onComplete = onComplete
        
        // Initialize state with current values
        _startDate = State(initialValue: read?.startDate ?? read?.endDate ?? Date())
        _endDate = State(initialValue: read?.endDate)
    }
    
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker(
                        "Start Date",
                        selection: $startDate,
                        in: ...(endDate ?? Date()),
                        displayedComponents: .date
                    )
                    .datePickerStyle(.graphical)
                }
                
                Section {
                    Toggle("Has finished reading", isOn: Binding(
                        get: { endDate != nil },
                        set: { isOn in
                            if isOn && endDate == nil {
                                endDate = max(startDate, Date())
                            } else if !isOn {
                                endDate = nil
                            }
                        }
                    ))
                    
                    if endDate != nil {
                        DatePicker(
                            "End Date",
                            selection: Binding(
                                get: { endDate ?? Date() },
                                set: { endDate = $0 }
                            ),
                            in: Calendar.current.startOfDay(for: startDate)...,
                            displayedComponents: .date
                        )
                        .datePickerStyle(.graphical)
                    }
                }
                
                if read != nil {
                    Button(role: .destructive) {
                        showDeleteConfirmation = true
                    } label: {
                        Label("Delete This Read", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
            .navigationTitle(read == nil ? LocalizedStringKey("Add New Read") : LocalizedStringKey("Edit Read"))
            .alert("Action failed", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(failure ?? "") }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") {
                        dismiss()
                    }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        Task {
                            await commit(delete: false)
                        }
                    }
                    .disabled(isSaving)
                }
            }
            .alert("Delete Read", isPresented: $showDeleteConfirmation) {
                Button("Cancel", role: .cancel) { }
                Button("Delete", role: .destructive) {
                    Task {
                        await commit(delete: true)
                    }
                }
            } message: {
                Text("Are you sure you want to delete this reading record?")
            }
            .overlay {
                if isSaving {
                    ZStack {
                        Color.black.opacity(0.2)
                        ProgressView()
                            .padding()
                            .background(Color(.systemBackground))
                            .cornerRadius(10)
                    }
                }
            }
        }
    }
    
    @MainActor private func commit(delete: Bool) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            if delete {
                guard let read, await HardcoverService.deleteReadingDate(readId: read.id) else {
                    throw HardcoverNetworkError.invalidResponse
                }
            } else {
                try await ReadingRecordAPI.saveDates(id: userBookId, readID: read?.id, edition: editionId,
                    start: ReleaseDate.localDay(startDate), end: endDate.map { ReleaseDate.localDay($0) })
            }
            dismiss()
            onComplete()
        } catch { failure = error.localizedDescription }
    }
}
