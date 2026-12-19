import SwiftUI

/// La pestaña Guardados (ítem 13): la lista de guardados de la
/// fuente activa — en Instagram, los guardados de su cuenta vía
/// el puente; en YouTube, su «Ver más tarde» de sousvide — como
/// rejilla de miniaturas. Al tocar una, se abre en el mismo pager
/// de siempre empezando por ella; el botón de marcador del riel
/// la quita de la lista desde dentro.
struct SavedShortsView: View {
    @StateObject private var model: ShortsFeedModel
    @EnvironmentObject private var chrome: ChromeController
    @State private var openID: String?

    init(source: ShortSource) {
        _model = StateObject(wrappedValue: ShortsFeedModel(source: source, mode: .saved))
    }

    private let columns = [
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
    ]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let openID {
                ShortsPagerView(model: model, initialID: openID)
                VStack {
                    HStack {
                        Button {
                            self.openID = nil
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text("Guardados")
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.black.opacity(0.45), in: Capsule())
                        }
                        Spacer()
                    }
                    .padding(.top, 52)
                    .padding(.leading, 12)
                    Spacer()
                }
                .opacity(chrome.visible ? 1 : 0)
                .allowsHitTesting(chrome.visible)
            } else {
                grid
            }
        }
        .task {
            await model.loadInitial()
        }
        // Frente D (v0.1.3): con un guardado abierto, la vista ES
        // un pager — se declara pestaña de pager mientras dure
        // para que el cromo pueda fundirse viendo el video.
        .onChange(of: openID) { _, id in
            chrome.setPagerTabActive(id != nil)
        }
    }

    @ViewBuilder
    private var grid: some View {
        if let message = model.availability.message {
            VStack(spacing: 14) {
                Image(systemName: "antenna.radiowaves.left.and.right.slash")
                    .font(.system(size: 36))
                Text(message).multilineTextAlignment(.center)
                Button("Reintentar") { Task { await model.reload() } }
                    .buttonStyle(.borderedProminent)
            }
            .foregroundStyle(.white)
            .padding(32)
        } else if model.items.isEmpty {
            if model.isLoading {
                ProgressView().tint(.white)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "bookmark")
                        .font(.system(size: 32))
                    Text("Aún no guardaste nada en esta fuente.")
                        .multilineTextAlignment(.center)
                    Text("El botón de marcador del riel guarda el short aquí.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.white)
                .padding(32)
            }
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(model.items) { item in
                        Button {
                            openID = item.id
                        } label: {
                            thumbnail(item)
                        }
                        .onAppear {
                            Task { await model.loadMoreIfNeeded(current: item) }
                        }
                    }
                }
            }
            .refreshable { await model.reload() }
        }
    }

    private func thumbnail(_ item: ShortItem) -> some View {
        ZStack(alignment: .bottomTrailing) {
            AsyncImage(url: item.thumbnailURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Rectangle().fill(.white.opacity(0.12))
                }
            }
            .aspectRatio(3.0 / 4.0, contentMode: .fill)
            .clipped()
            if let duration = item.duration {
                Text(Format.duration(duration))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(5)
            }
        }
    }
}
