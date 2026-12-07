import SwiftUI

struct SourcesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    let radio: Player
    @Binding var stream: String

    var body: some View {
        NavigationStack {
            Form {
                Button("Open Local Library") {
                    openLibrary()
                }
                Section("Stream or Library URL") {
                    TextField("https://", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if let url = URL(string: address), url.scheme == "https", url.host != nil {
                        Button("Play Internet Radio") {
                            stream = address
                            dismiss()
                            RadioTab.Source.stream(url).tune(on: radio)
                        }
                        Button("Open Remote Library") {
                            openLibrary(url)
                        }
                    }
                }
            }
            .navigationTitle("Sources")
        }
    }

    private func openLibrary(_ url: URL? = nil) {
        dismiss()
        Task { await radio.load(url) }
    }
}
