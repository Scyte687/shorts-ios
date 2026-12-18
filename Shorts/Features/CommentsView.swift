import SwiftUI

/// La hoja de comentarios de un short. En YouTube es SOLO LECTURA:
/// la API de sousvide no exporta publicar comentarios (su
/// documentación lo dice tal cual), así que no hay caja muerta —
/// solo una nota al pie. En Instagram el puente sí publica
/// (`media_comment` de instagrapi) y la caja aparece porque
/// `canPostComments` lo declara la fuente según su /status.
struct CommentsView: View {
    let source: ShortSource
    let item: ShortItem

    @Environment(\.dismiss) private var dismiss
    @State private var comments: [ShortComment] = []
    @State private var cursor: String?
    @State private var totalCount: Int?
    @State private var disabled = false
    @State private var isLoading = false
    @State private var isPosting = false
    @State private var draft = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                content
                if source.canPostComments {
                    composer
                } else {
                    Text("En esta fuente los comentarios son de solo lectura.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 10)
                }
            }
            .navigationTitle(totalCount.map { "Comentarios (\($0))" } ?? "Comentarios")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cerrar") { dismiss() }
                }
            }
            .task { await load(reset: true) }
        }
    }

    @ViewBuilder
    private var content: some View {
        if disabled {
            Spacer()
            Text("Los comentarios están desactivados en este video.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
            Spacer()
        } else if comments.isEmpty && isLoading {
            Spacer()
            ProgressView()
            Spacer()
        } else if comments.isEmpty {
            Spacer()
            Text("Todavía no hay comentarios.")
                .foregroundStyle(.secondary)
            Spacer()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(comments) { comment in
                        commentRow(comment)
                            .onAppear {
                                if comment.id == comments.last?.id {
                                    Task { await load(reset: false) }
                                }
                            }
                    }
                    if isLoading {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    }
                }
                .padding(16)
            }
        }
    }

    private func commentRow(_ comment: ShortComment) -> some View {
        HStack(alignment: .top, spacing: 10) {
            AsyncImage(url: comment.authorAvatarURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Circle().fill(Color.secondary.opacity(0.25))
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(Circle())

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if comment.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(comment.authorName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let published = comment.publishedText {
                        Text(published)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(comment.text)
                    .font(.callout)
                if let likes = comment.likeCount, likes > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "hand.thumbsup")
                        Text(Format.count(likes))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack(spacing: 10) {
                TextField("Añade un comentario…", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                Button {
                    Task { await post() }
                } label: {
                    if isPosting {
                        ProgressView()
                    } else {
                        Image(systemName: "paperplane.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isPosting)
            }
        }
        .padding(12)
        .background(.bar)
    }

    // MARK: - Carga y publicación

    private func load(reset: Bool) async {
        guard !isLoading else { return }
        if !reset && cursor == nil && !comments.isEmpty { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await source.comments(item, cursor: reset ? nil : cursor)
            disabled = page.disabled
            totalCount = page.totalCount ?? totalCount
            if reset {
                comments = page.comments
            } else {
                let known = Set(comments.map(\.id))
                comments.append(contentsOf: page.comments.filter { !known.contains($0.id) })
            }
            cursor = page.nextCursor
        } catch {
            errorMessage = ShortsFeedModel.message(for: error)
        }
    }

    private func post() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isPosting = true
        errorMessage = nil
        defer { isPosting = false }
        do {
            let comment = try await source.postComment(item, text: text)
            comments.insert(comment, at: 0)
            draft = ""
            if let totalCount { self.totalCount = totalCount + 1 }
        } catch {
            errorMessage = ShortsFeedModel.message(for: error)
        }
    }
}
