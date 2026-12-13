import SwiftUI

/// The search field of a window view. Esc empties it first and leaves the view after that.
struct PageSearchField: View {
    let prompt: String
    @Binding var query: String
    let label: String
    let identifier: String
    /// In a list's own column rather than a header row beside other controls.
    var fillsWidth = false
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).opacity(0.66)
            TextField(prompt, text: $query, prompt: Text(prompt).foregroundStyle(.secondary))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($isFocused)
                .onKeyPress(.escape) {
                    guard !query.isEmpty else { return .ignored }
                    query = ""
                    return .handled
                }
                .accessibilityLabel(label)
                .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 100, maxWidth: fillsWidth ? .infinity : 220, minHeight: 28, maxHeight: 28)
        .background(RoundedRectangle(cornerRadius: 7).opacity(0.08))
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
    }

    /// Whether each word of the query is in one of the texts.
    static func matches(_ query: String, in texts: [String]) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { word in texts.contains { $0.localizedCaseInsensitiveContains(word) } }
    }
}
