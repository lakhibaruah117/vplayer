import SwiftUI

/// A pending "Delete permanently?" confirmation.
struct DeleteRequest: Identifiable {
    let id = UUID()
    var urls: [URL]
}

extension View {
    /// Shows the permanent-delete confirmation for `request`, runs the delete and reports errors.
    func deleteConfirmation(_ request: Binding<DeleteRequest?>, onDone: (() -> Void)? = nil) -> some View {
        modifier(DeleteConfirmation(request: request, onDone: onDone))
    }
    /// List-row style swipe-left-to-delete for rows inside a ScrollView/LazyVStack (where `.swipeActions` doesn't exist).
    func swipeToDelete(enabled: Bool, action: @escaping () -> Void) -> some View {
        modifier(SwipeToDelete(enabled: enabled, action: action))
    }
}

struct DeleteConfirmation: ViewModifier {
    @Binding var request: DeleteRequest?
    var onDone: (() -> Void)?
    @State private var error: String?
    func body(content: Content) -> some View {
        content
            .alert("Delete permanently?", isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }), presenting: request) { r in
                Button("Delete", role: .destructive) {
                    let urls = r.urls
                    request = nil
                    LibraryStore.shared.deletePermanently(urls) { err in
                        error = err
                        onDone?()
                    }
                }
                .accessibilityIdentifier("confirmDelete")
                Button("Cancel", role: .cancel) { request = nil }
            } message: { r in
                Text(DeletePlan.message(for: r.urls))
            }
            .background(
                Color.clear.alert("Couldn't delete", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                    Button("OK", role: .cancel) { error = nil }
                } message: { Text(error ?? "") }
            )
    }
}

struct SwipeToDelete: ViewModifier {
    var enabled: Bool
    var action: () -> Void
    @State private var offset: CGFloat = 0
    @State private var open = false
    private let reveal: CGFloat = 88
    @ViewBuilder func body(content: Content) -> some View {
        if !enabled { content } else {
            ZStack(alignment: .trailing) {
                if offset < 0 {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { offset = 0; open = false }
                        action()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "trash.fill")
                            Text("Delete").font(.caption2.weight(.semibold))
                        }
                        .foregroundColor(.white)
                        .frame(width: max(reveal, -offset)).frame(maxHeight: .infinity)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("swipeDelete")
                }
                content
                    .offset(x: offset)
                    .allowsHitTesting(!open)
                    .overlay {
                        // tap anywhere on an open row closes it
                        if open { Color.black.opacity(0.001).offset(x: offset).onTapGesture { withAnimation { offset = 0; open = false } } }
                    }
            }
            .clipped()
            .simultaneousGesture(
                DragGesture(minimumDistance: 24, coordinateSpace: .local)
                    .onChanged { v in
                        guard abs(v.translation.width) > abs(v.translation.height) * 1.5 else { return }
                        let base: CGFloat = open ? -reveal : 0
                        offset = min(0, base + v.translation.width)
                    }
                    .onEnded { v in
                        guard abs(v.translation.width) > abs(v.translation.height) * 1.5 else {
                            withAnimation { offset = open ? -reveal : 0 }; return
                        }
                        let base: CGFloat = open ? -reveal : 0
                        let end = base + v.predictedEndTranslation.width
                        withAnimation(.easeOut(duration: 0.2)) {
                            if end < -260 { offset = 0; open = false; action() }
                            else if end < -reveal / 2 { offset = -reveal; open = true }
                            else { offset = 0; open = false }
                        }
                    }
            )
        }
    }
}
