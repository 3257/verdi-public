import SwiftUI

/// Asks for a model ID when a picker's "Type a model ID…" item is chosen
struct ReviewModelIDEntryAlert: ViewModifier {
    @Binding var isPresented: Bool
    let provider: PRReviewProviderType
    let onSubmit: (String) -> Void
    @State private var typedID = ""

    func body(content: Content) -> some View {
        content.alert("Type a model ID", isPresented: $isPresented) {
            TextField("Model ID", text: $typedID, prompt: Text("global.openai.gpt-6.3-astra"))
                .accessibilityIdentifier("typed-model-id-field")
            Button("Use") {
                if let id = ReviewModelIDEntry.submit(typedID, provider: provider) { onSubmit(id) }
                typedID = ""
            }
            Button("Cancel", role: .cancel) { typedID = "" }
        } message: {
            Text("Verdi sends it to \(provider.displayName) as typed. It is also added to Custom Model IDs, so the other pickers list it.")
        }
    }
}

extension View {
    func reviewModelIDEntry(isPresented: Binding<Bool>, provider: PRReviewProviderType, onSubmit: @escaping (String) -> Void) -> some View {
        modifier(ReviewModelIDEntryAlert(isPresented: isPresented, provider: provider, onSubmit: onSubmit))
    }
}
