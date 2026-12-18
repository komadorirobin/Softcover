import SwiftUI
import Vision
import VisionKit
import PhotosUI
import AVFoundation

struct ScannedPassage: Identifiable, Sendable {
    let id = UUID()
    let lines: [String]
    let page: Int?

    init(_ raw: [String], totalPages: Int?) {
        var text = raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var detected: Int?
        if text.count > 1 {
            for index in [text.count - 1, 0] {
                if let n = Int(text[index]), n > 0, n <= 9999, (totalPages ?? 0) <= 0 || n <= (totalPages ?? 0) {
                    detected = n
                    text.remove(at: index)
                    break
                }
            }
        }
        page = detected
        lines = text
    }

    func selection(_ indices: Set<Int>) -> String {
        var result = ""
        var previous = -2
        for index in lines.indices where indices.contains(index) {
            if !result.isEmpty { result += index == previous + 1 ? " " : "\n\n" }
            result += lines[index]
            previous = index
        }
        return result
    }

    static func recognize(_ data: Data, totalPages: Int?) async throws -> Self {
        try await Task.detached(priority: .userInitiated) {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 3000]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            let languages = try request.supportedRecognitionLanguages()
            let preferred = ["sv-SE","en-US"].filter { languages.contains($0) }
            if !preferred.isEmpty { request.recognitionLanguages = preferred + languages.filter { !preferred.contains($0) } }
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return Self(lines, totalPages: totalPages)
        }.value
    }
}

struct QuoteCapture: View {
    @Binding var text: String
    @Binding var page: String
    let detectPage: Bool
    let totalPages: Int?
    @State private var camera = false
    @State private var photo: PhotosPickerItem?
    @State private var scanning = false
    @State private var error: String?
    @State private var passage: ScannedPassage?

    var body: some View {
        Section {
            Button("Scan a page", systemImage: "doc.viewfinder") {
                Task {
                    error = nil
                    guard VNDocumentCameraViewController.isSupported, await AVCaptureDevice.requestAccess(for: .video) else {
                        error = String(localized: "Camera unavailable. Choose a photo or allow camera access in Settings.")
                        return
                    }
                    camera = true
                }
            }
            PhotosPicker(selection: $photo, matching: .images) {
                Label("Choose a page photo", systemImage: "photo")
            }
            if scanning { ProgressView("Recognizing text…") }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        } footer: {
            Text("Text is recognized on your device. Only the quote you save goes to Hardcover.")
        }
        .disabled(scanning)
        .fullScreenCover(isPresented: $camera) {
            PageCamera { result in
                camera = false
                switch result {
                case .success(let data):
                    if let data { Task { await scan(data) } }
                case .failure: error = String(localized: "Scan one page at a time. Please try again.")
                }
            }.ignoresSafeArea()
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                scanning = true
                defer { photo = nil; scanning = false }
                if let data = try? await item.loadTransferable(type: Data.self) { await scan(data) }
                else { error = String(localized: "Could not open this photo.") }
            }
        }
        .sheet(item: $passage) { result in
            PassageSelection(passage: result, showPage: detectPage && page.isEmpty) { excerpt, number in
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text += "\n\n" }
                text += excerpt
                if detectPage, page.isEmpty, let number { page = String(number) }
            }
        }
    }

    @MainActor private func scan(_ data: Data) async {
        scanning = true
        error = nil
        defer { scanning = false }
        do {
            let result = try await ScannedPassage.recognize(data, totalPages: totalPages)
            if result.lines.isEmpty { error = String(localized: "No text found. Try a clearer photo.") }
            else { passage = result }
        } catch { self.error = String(localized: "Could not scan this page. Try again.") }
    }
}

struct PassageSelection: View {
    let passage: ScannedPassage
    var showPage = true
    let use: (String, Int?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<Int>()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(passage.lines.indices, id: \.self) { i in
                        Button {
                            if !selected.insert(i).inserted { selected.remove(i) }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Image(systemName: selected.contains(i) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(i) ? Color.accentColor : Color.secondary)
                                Text(passage.lines[i]).font(.system(.body, design: .serif)).foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                            }
                        }.accessibilityAddTraits(selected.contains(i) ? .isSelected : [])
                    }
                } header: {
                    Button(selected.count == passage.lines.count ? "Clear selection" : "Select all") {
                        selected = selected.count == passage.lines.count ? [] : Set(passage.lines.indices)
                    }
                } footer: {
                    if showPage, let n = passage.page { Text("Detected page \(n). You can edit it before saving.") }
                }
            }.navigationTitle("Select lines").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Insert") {
                        use(passage.selection(selected), passage.page)
                        dismiss()
                    }.disabled(selected.isEmpty)
                }
            }
        }
    }
}

private struct PageCamera: UIViewControllerRepresentable {
    let completion: (Result<Data?, Error>) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, @preconcurrency VNDocumentCameraViewControllerDelegate {
        let complete: (Result<Data?, Error>) -> Void
        init(_ complete: @escaping (Result<Data?, Error>) -> Void) { self.complete = complete }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { complete(.success(nil)) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            complete(.failure(error))
        }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            guard scan.pageCount == 1, let data = scan.imageOfPage(at: 0).jpegData(compressionQuality: 0.94) else {
                complete(.failure(CocoaError(.fileReadCorruptFile)))
                return
            }
            complete(.success(data))
        }
    }
}
