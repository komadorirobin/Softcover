import SwiftUI

/// A sheet hosted above split navigation, so moving its detail column does not recreate drafts.
struct BookDetailSheetRequest: Identifiable {
    let id = UUID()
    let content: AnyView
    let onDismiss: (() -> Void)?
}

extension View {
    func detailSheet<Item: Identifiable, Sheet: View>(item: Binding<Item?>,
        presenter: ((BookDetailSheetRequest) -> Void)?, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Sheet) -> some View {
        modifier(DetailItemSheet(item: item, presenter: presenter, onDismiss: onDismiss, sheet: content))
    }

    func detailSheet<Sheet: View>(isPresented: Binding<Bool>,
        presenter: ((BookDetailSheetRequest) -> Void)?, onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Sheet) -> some View {
        modifier(DetailBooleanSheet(isPresented: isPresented, presenter: presenter, onDismiss: onDismiss, sheet: content))
    }
}

private struct DetailItemSheet<Item: Identifiable, Sheet: View>: ViewModifier {
    @Binding var item: Item?
    let presenter: ((BookDetailSheetRequest) -> Void)?
    let onDismiss: (() -> Void)?
    let sheet: (Item) -> Sheet

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { presenter == nil ? item : nil }, set: { item = $0 }),
                   onDismiss: onDismiss, content: sheet)
            .onChange(of: item?.id) { _, _ in
                guard let presenter, let selected = item else { return }
                let request = BookDetailSheetRequest(content: AnyView(sheet(selected)), onDismiss: onDismiss)
                item = nil
                presenter(request)
            }
    }
}

private struct DetailBooleanSheet<Sheet: View>: ViewModifier {
    @Binding var isPresented: Bool
    let presenter: ((BookDetailSheetRequest) -> Void)?
    let onDismiss: (() -> Void)?
    let sheet: () -> Sheet

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { presenter == nil && isPresented }, set: { isPresented = $0 }),
                   onDismiss: onDismiss, content: sheet)
            .onChange(of: isPresented) { _, shown in
                guard shown, let presenter else { return }
                let request = BookDetailSheetRequest(content: AnyView(sheet()), onDismiss: onDismiss)
                isPresented = false
                presenter(request)
            }
    }
}
