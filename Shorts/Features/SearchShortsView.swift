import SwiftUI

/// Buscar shorts: el campo arriba y, al buscar, el mismo pager
/// vertical sobre los resultados de la búsqueda de sousvide
/// (filtrados a shorts en la fuente). Solo existe para YouTube:
/// el puente de Instagram no ofrece búsqueda y la pestaña se
/// oculta con esa fuente activa.
struct SearchShortsView: View {
    let source: YouTubeShortsSource

    @State private var query = ""
    @State private var submittedQuery: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let submittedQuery {
                ShortsPagerView(source: source, mode: .search(submittedQuery))
                    .id(submittedQuery)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 30))
                    Text("Busca un tema y mira solo sus shorts.")
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.white.opacity(0.8))
                .padding(32)
            }

            VStack {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Buscar shorts", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit { submit() }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            submittedQuery = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.horizontal, 16)
                .padding(.top, 10)
                Spacer()
            }
        }
    }

    private func submit() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        submittedQuery = text
    }
}
