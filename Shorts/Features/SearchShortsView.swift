import SwiftUI

/// Buscar shorts (v0.1.9 — presentación nueva, patrón
/// Instagram): los resultados YA NO se reproducen solos. La
/// búsqueda enseña una CUADRÍCULA de miniaturas — portada,
/// título y autor en cada celda — y Enrique toca la que quiere
/// ver: entonces se abre el pager vertical de siempre
/// empezando en ese vídeo, con el RESTO de resultados de la
/// búsqueda como cola detrás (al deslizar sigue por los demás
/// en su orden). La reproducción desde la cuadrícula es la
/// estándar (la escalera TubeHaus → sousvide del pool, con la
/// calidad máxima y el audio original) y las señales de
/// aprendizaje cuentan igual, porque es el mismo modelo y el
/// mismo pager que en el feed.
///
/// La búsqueda sigue siendo la de sousvide filtrada a shorts
/// (en la fuente) y sigue paginando: la cuadrícula enseña lo
/// cargado y pide la siguiente página al acercarse al final.
/// Estados en español: sin resultados, error de carga con
/// Recargar y — ante el límite transitorio de YouTube sobre
/// sousvide — su mensaje claro con reintento. Solo existe
/// para YouTube: el puente de Instagram no ofrece búsqueda y
/// la pestaña se oculta con esa fuente activa.
struct SearchShortsView: View {
    let source: YouTubeShortsSource

    @State private var query = ""
    @State private var submittedQuery: String?
    /// Cada envío crea la búsqueda de cero — también si se
    /// repite el mismo texto tras un error (antes, reenviar el
    /// mismo término no recargaba nada).
    @State private var submission = 0
    /// El resultado abierto en el pager (lo gestiona la vista
    /// de resultados): con un vídeo abierto, el campo de
    /// búsqueda se esconde — el pager manda a pantalla completa.
    @State private var openID: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let submittedQuery {
                SearchResultsView(source: source, query: submittedQuery, openID: $openID)
                    .id("\(submittedQuery)#\(submission)")
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 30))
                    Text("Busca un tema y elige en la cuadrícula qué short ver.")
                        .multilineTextAlignment(.center)
                }
                .foregroundStyle(.white.opacity(0.8))
                .padding(32)
            }

            if openID == nil {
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
    }

    private func submit() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        openID = nil
        submission += 1
        submittedQuery = text
    }
}

/// Los resultados de UNA búsqueda: la cuadrícula y, al tocar
/// una celda, el pager sobre el MISMO modelo (la cola son los
/// resultados en su orden, empezando por el tocado).
private struct SearchResultsView: View {
    @StateObject private var model: ShortsFeedModel
    @EnvironmentObject private var chrome: ChromeController
    @Binding private var openID: String?
    private let queryText: String

    init(source: YouTubeShortsSource, query: String, openID: Binding<String?>) {
        _model = StateObject(wrappedValue: ShortsFeedModel(source: source, mode: .search(query)))
        self.queryText = query
        self._openID = openID
    }

    private let columns = [
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
        GridItem(.flexible(), spacing: 2),
    ]

    var body: some View {
        ZStack {
            if let openID {
                ShortsPagerView(model: model, initialID: openID)
                VStack {
                    HStack {
                        Button {
                            self.openID = nil
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text("Buscar")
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
        .onChange(of: openID) { _, id in
            chrome.setSearchPagerOpen(id != nil)
        }
    }

    @ViewBuilder
    private var grid: some View {
        if model.items.isEmpty {
            if model.isLoading {
                ProgressView().tint(.white)
            } else if let loadError = model.loadErrorMessage {
                // El fallo de carga en línea, con reintento:
                // ante el límite de YouTube sobre sousvide el
                // mensaje lo dice tal cual («YouTube está
                // limitando al servidor…»).
                VStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 32))
                    Text(loadError)
                        .multilineTextAlignment(.center)
                    Button("Reintentar") { Task { await model.reload() } }
                        .buttonStyle(.bordered)
                }
                .foregroundStyle(.white)
                .padding(32)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 32))
                    Text("Sin resultados para «\(queryText)». Prueba con otras palabras.")
                        .multilineTextAlignment(.center)
                    Button("Reintentar") { Task { await model.reload() } }
                        .buttonStyle(.bordered)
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
                            cell(item)
                        }
                        .onAppear {
                            Task { await model.loadMoreIfNeeded(current: item) }
                        }
                    }
                }
                .padding(.top, 64)
            }
            .refreshable { await model.reload() }
        }
    }

    /// Una celda: portada con el título y el autor encima
    /// (abajo, sobre degradado) y la duración en la esquina.
    private func cell(_ item: ShortItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            AsyncImage(url: item.thumbnailURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Rectangle().fill(.white.opacity(0.12))
                }
            }
            .aspectRatio(3.0 / 4.0, contentMode: .fill)
            .clipped()

            LinearGradient(
                colors: [.clear, .black.opacity(0.78)],
                startPoint: .center, endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(2)
                Text(item.channelName)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(6)

            if let duration = item.duration {
                VStack {
                    HStack {
                        Spacer()
                        Text(Format.duration(duration))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(5)
                    }
                    Spacer()
                }
            }
        }
    }
}
