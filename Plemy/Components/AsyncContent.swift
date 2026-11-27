import SwiftUI

/// Loads a value when it appears, showing progress, an error with Retry, or the content.
struct AsyncContent<Value, Content: View>: View {
    private let load: () async throws -> Value
    private let content: (Value) -> Content

    @State private var state: State = .loading

    private enum State {
        case loading
        case loaded(Value)
        case failed(String)
    }

    init(load: @escaping () async throws -> Value, @ViewBuilder content: @escaping (Value) -> Content) {
        self.load = load
        self.content = content
    }

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't Load", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Retry") { Task { await reload() } }
                }
            case .loaded(let value):
                content(value)
            }
        }
        .task {
            if case .loading = state { await reload() }
        }
    }

    private func reload() async {
        state = .loading
        do {
            state = .loaded(try await load())
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }
}
