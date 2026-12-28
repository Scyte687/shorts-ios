import AVFoundation
import SwiftUI
import UIKit

/// Superficie de video cruda: un AVPlayerLayer cuyo `videoGravity`
/// manda la vista. Es EL punto del proyecto: con `.resizeAspectFill`
/// el video LLENA la pantalla recortando (como X), sin franjas; con
/// `.resizeAspect` se ve completo sobre el fondo borroso.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer?
    let gravity: AVLayerVideoGravity

    func makeUIView(context: Context) -> PlayerUIView {
        PlayerUIView()
    }

    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        uiView.playerLayer.player = player
        uiView.playerLayer.videoGravity = gravity
    }
}

final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// Anfitrión que posee el modelo (para que sobreviva a los
/// re-render de la raíz): las pestañas lo usan y la vista de
/// Guardados inyecta el suyo en el pager directamente.
struct PagerHostView: View {
    @StateObject private var model: ShortsFeedModel

    init(source: ShortSource, mode: ShortsFeedModel.Mode) {
        _model = StateObject(wrappedValue: ShortsFeedModel(source: source, mode: mode))
    }

    var body: some View {
        ShortsPagerView(model: model)
    }
}

/// El pager vertical a pantalla completa: una página por short,
/// snap por página, autoplay al asentarse y pausa al tocar.
struct ShortsPagerView: View {
    @ObservedObject private var model: ShortsFeedModel
    private let initialID: String?
    @EnvironmentObject private var pool: ShortsPlayerPool
    @EnvironmentObject private var chrome: ChromeController
    @EnvironmentObject private var downloads: DownloadCenter
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("fillModeDefault") private var fillModeDefaultRaw = FillMode.fill.rawValue

    @State private var currentID: String?
    @State private var commentsItem: ShortItem?
    @State private var zoomLock = false

    init(model: ShortsFeedModel, initialID: String? = nil) {
        _model = ObservedObject(wrappedValue: model)
        self.initialID = initialID
    }

    private var defaultFillMode: FillMode {
        FillMode(rawValue: fillModeDefaultRaw) ?? .fill
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content
        }
        .task {
            await model.loadInitial()
            if let initialID, currentID == nil,
               model.items.contains(where: { $0.id == initialID }) {
                currentID = initialID
            }
        }
        .onAppear {
            // Los handlers del pool compartido los fija el pager
            // VISIBLE al aparecer: en v0.1.0 se fijaban en el
            // `.task` de cada pager y se pisaban entre pestañas
            // (las señales de visionado se perdían o iban al
            // modelo equivocado).
            pool.onDetail = { id, detail in
                model.applyDetail(id: id, detail: detail)
            }
            pool.onViewingEnded = { id, watched in
                model.reportViewing(id: id, watchedSeconds: watched)
            }
            // P2 (v0.1.4): el cromo ya no se «reclama» — su
            // temporizador vive en el controlador y el contexto
            // lo declara la raíz. Aquí solo se reafirma el
            // estado de reproducción al aparecer.
            chrome.setPlaying(pool.currentIsPlaying)
            // Al volver a la pestaña, el ítem en curso se reafirma
            // (otro pager pudo haber tomado el pool entretanto).
            if let currentID,
               let item = model.items.first(where: { $0.id == currentID }) {
                pool.setCurrent(item: item, in: model.items, source: model.source)
                model.ensureCommentCount(item)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // El visionado en curso se reporta al irse a segundo
            // plano: es la señal que alimenta el `seen` del
            // servidor y el skip persistido.
            if phase == .background || phase == .inactive {
                pool.flushViewing()
            }
        }
        .onChange(of: pool.currentIsPlaying) { _, playing in
            chrome.setPlaying(playing)
        }
        .onChange(of: model.items.first?.id) { _, firstID in
            if currentID == nil, initialID == nil { currentID = firstID }
        }
        .onChange(of: currentID) { _, newID in
            // Red de seguridad del bloqueo por zoom (P0-1): al
            // cambiar de ítem el pager NUNCA queda desactivado.
            zoomLock = false
            guard let newID,
                  let item = model.items.first(where: { $0.id == newID })
            else { return }
            pool.setCurrent(item: item, in: model.items, source: model.source)
            model.markSeenIfNeeded(item)
            model.ensureCommentCount(item)
            chrome.poke()
            Task { await model.loadMoreIfNeeded(current: item) }
        }
        .sheet(item: $commentsItem) { item in
            // Ítem 17: hoja a MEDIA pantalla (estirable a grande),
            // como en TikTok: el video sigue sonando y viéndose
            // arriba — no se pausa ni se desmonta nada.
            CommentsView(source: model.source, item: item)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        // Frente C (v0.1.3): SIN alerta modal. Antes, cualquier
        // errorMessage del modelo — un timeout al paginar, p.
        // ej. — salía como «Algo falló» modal encima del video.
        // Ahora: los fallos de carga viven en el estado vacío
        // en línea y los de acciones en la banda transitoria
        // de abajo.
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                Text(notice.text)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.black.opacity(0.78), in: Capsule())
                    .padding(.bottom, 118)
                    .padding(.horizontal, 24)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .task(id: notice.id) {
                        try? await Task.sleep(nanoseconds: 3_500_000_000)
                        if model.notice?.id == notice.id {
                            model.notice = nil
                        }
                    }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.notice)
    }

    @ViewBuilder
    private var content: some View {
        if let message = model.availability.message {
            VStack(spacing: 14) {
                Image(systemName: "antenna.radiowaves.left.and.right.slash")
                    .font(.system(size: 36))
                Text(message)
                    .multilineTextAlignment(.center)
                Button("Reintentar") {
                    Task { await model.reload() }
                }
                .buttonStyle(.borderedProminent)
            }
            .foregroundStyle(.white)
            .padding(32)
        } else if model.items.isEmpty {
            if model.isLoading {
                ProgressView().tint(.white)
            } else if let loadError = model.loadErrorMessage {
                // Frente C: el fallo de carga se dice AQUÍ, en
                // línea, con su Recargar — nunca como alerta
                // modal.
                VStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 32))
                    Text(loadError)
                        .multilineTextAlignment(.center)
                    Button("Recargar") { Task { await model.reload() } }
                        .buttonStyle(.bordered)
                }
                .foregroundStyle(.white)
                .padding(32)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "play.slash")
                        .font(.system(size: 32))
                    Text(model.mode == .saved
                        ? "Aún no guardaste nada en esta fuente."
                        : "No hay shorts aquí por ahora.")
                    Button("Recargar") { Task { await model.reload() } }
                        .buttonStyle(.bordered)
                }
                .foregroundStyle(.white)
            }
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(model.items) { item in
                        ShortCell(
                            item: item,
                            isCurrent: item.id == currentID,
                            fillMode: model.fillMode(for: item, defaultMode: defaultFillMode),
                            supportsLikes: model.source.supportsLikes,
                            supportsComments: model.source.supportsComments,
                            supportsFollow: model.source.supportsFollow,
                            supportsSaving: model.source.supportsSaving,
                            onToggleFill: { model.toggleFillMode(for: item, defaultMode: defaultFillMode) },
                            onLike: { Task { await model.toggleLike(item) } },
                            onDoubleTapLike: { Task { await model.likeFromDoubleTap(item) } },
                            onFollow: { Task { await model.toggleFollowing(item) } },
                            onToggleSave: { Task { await model.toggleSaved(item) } },
                            onDownload: { downloads.start(item: item, source: model.source) },
                            onRetry: { pool.retry(item, source: model.source) },
                            onComments: { commentsItem = item },
                            onZoomChange: { zoomLock = $0 }
                        )
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(item.id)
                    }
                    if model.isLoadingMore {
                        ProgressView()
                            .tint(.white)
                            .containerRelativeFrame([.horizontal, .vertical])
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $currentID)
            .scrollDisabled(zoomLock)
            .ignoresSafeArea()
            .refreshable { await model.refresh() }
        }
    }
}

/// Una página del pager: el video a pantalla completa, el riel de
/// acciones a la derecha y el pie con canal y título.
///
/// Gestos (ítems 7, 8, 9, 12 y 16; arbitraje rehecho en
/// v0.1.2, P0-1):
/// - **El scroll del pager manda**: ningún gesto personalizado
///   reclama la secuencia de arrastre. Sin DragGesture sobre la
///   superficie; el único bloqueo del scroll es un pellizco
///   realmente en curso, y cuelga de un @GestureState que iOS
///   resetea siempre (fin o cancelación del gesto).
/// - Un toque: pausa/reanuda — o solo enseña el cromo si estaba
///   oculto (ítem 12).
/// - Doble toque en cualquier punto: «me gusta» (v0.1.12).
/// - Barra inferior: arrastrar recorre la secuencia fotograma a
///   fotograma (pausa y hace seek continuo); en pausa, los botones
///   de fotograma ±1 avanzan/retroceden un fotograma exacto.
/// - Toque sostenido: 2× mientras dura (solo sonando), por
///   LongPressGesture con maximumDistance 12: mover el dedo lo
///   cancela y cede al pager al instante.
/// - Pellizco: zoom hacia el punto entre los dedos (1×–4×) con
///   desplazamiento del encuadre; al soltar vuelve suave al
///   encuadre completo.
/// - La barra inferior es arrastrable (scrub con tiempo destino).
private struct ShortCell: View {
    let item: ShortItem
    let isCurrent: Bool
    let fillMode: FillMode
    let supportsLikes: Bool
    let supportsComments: Bool
    let supportsFollow: Bool
    let supportsSaving: Bool
    let onToggleFill: () -> Void
    let onLike: () -> Void
    let onDoubleTapLike: () -> Void
    let onFollow: () -> Void
    let onToggleSave: () -> Void
    let onDownload: () -> Void
    let onRetry: () -> Void
    let onComments: () -> Void
    let onZoomChange: (Bool) -> Void

    @EnvironmentObject private var pool: ShortsPlayerPool
    @EnvironmentObject private var chrome: ChromeController
    @EnvironmentObject private var downloads: DownloadCenter
    @EnvironmentObject private var navigation: AppNavigation
    @State private var heartBurst = false
    @State private var showPausedIcon = false
    @State private var seekFlash: SeekFlash?
    @State private var scrubbing = false
    @State private var scrubFraction: Double = 0
    // Zoom (ítem 16). El «pellizco en curso» vive en un
    // @GestureState: iOS lo devuelve a false SIEMPRE al terminar
    // el gesto, también cuando el sistema lo cancela — en v0.1.1
    // el bloqueo del pager colgaba de un onEnded que una
    // cancelación podía saltarse, y el pager quedaba desactivado
    // para siempre (P0-1 de la v0.1.2).
    @GestureState private var pinchTracking = false
    @State private var zoomScale: CGFloat = 1
    @State private var zoomOffset: CGSize = .zero
    @State private var zoomAnchor: UnitPoint = .center
    @State private var zoomStartScale: CGFloat?

    private struct SeekFlash: Identifiable {
        let id = UUID()
        let forward: Bool
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black

                if !fillMode.isFill, let thumbnail = item.thumbnailURL {
                    AsyncImage(url: thumbnail) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .blur(radius: 42)
                    .brightness(-0.25)
                }

                videoSurface(geo: geo)
                    .scaleEffect(zoomScale, anchor: zoomAnchor)
                    .offset(zoomOffset)

                gestureOverlay(geo: geo)

                if heartBurst {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 92))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 12)
                        .scaleEffect(heartBurst ? 1.0 : 0.4)
                }

                if isCurrent, showPausedIcon, !pool.currentIsPlaying {
                    Image(systemName: "play.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(.white.opacity(0.9))
                        .shadow(color: .black.opacity(0.5), radius: 10)
                }

                // Ítem 8: fotograma a fotograma, solo en pausa y
                // con el cromo visible — botones PEQUEÑOS abajo,
                // junto a la barra. En Instagram el MP4 directo
                // responde igual que el HLS de YouTube. En v0.1.1 iban en un HStack
                // centrado con offset: salían grandes en el CENTRO
                // de la pantalla (P0-3 de v0.1.2). Y en v0.1.2
                // quedaron a 44 pt del suelo: la píldora flotante
                // de pestañas los tapaba (frente D de v0.1.3) —
                // ahora van SOBRE la píldora, con margen.
                if isCurrent, !pool.currentIsPlaying, pool.player(for: item.id) != nil {
                    VStack {
                        Spacer()
                        HStack(spacing: 16) {
                            frameStepButton(icon: "backward.frame.fill") { pool.stepFrame(by: -1) }
                            frameStepButton(icon: "forward.frame.fill") { pool.stepFrame(by: 1) }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 118)
                    }
                    .opacity(chrome.visible ? 1 : 0)
                    .allowsHitTesting(chrome.visible)
                }

                if let seekFlash {
                    seekIndicator(flash: seekFlash, geo: geo)
                }

                if isCurrent, pool.hasFailed(item.id), pool.player(for: item.id) == nil {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 30))
                        Text("Este short no se pudo reproducir.")
                            .font(.callout)
                        Button("Reintentar", action: onRetry)
                        .buttonStyle(.borderedProminent)
                    }
                    .foregroundStyle(.white)
                }

                // Degradado inferior para que el pie se lea.
                VStack {
                    Spacer()
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.72)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 210)
                }
                .allowsHitTesting(false)

                topBar

                HStack(alignment: .bottom, spacing: 10) {
                    footer
                        .frame(maxWidth: .infinity, alignment: .leading)
                    rail
                }
                .padding(.leading, 14)
                .padding(.trailing, 10)
                .padding(.bottom, 34)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .opacity(chrome.visible ? 1 : 0)
                .allowsHitTesting(chrome.visible)

                if isCurrent {
                    scrubber
                }
            }
        }
        .background(.black)
        .onDisappear {
            // Si la celda se va a mitad de pellizco, el bloqueo
            // del pager se suelta con ella (P0-1).
            onZoomChange(false)
        }
    }

    // MARK: - Superficie y gestos

    @ViewBuilder
    private func videoSurface(geo: GeometryProxy) -> some View {
        if let player = pool.player(for: item.id) {
            PlayerLayerView(
                player: player,
                gravity: fillMode.isFill ? .resizeAspectFill : .resizeAspect
            )
        } else if let thumbnail = item.thumbnailURL {
            AsyncImage(url: thumbnail) { phase in
                if let image = phase.image {
                    image.resizable()
                        .aspectRatio(contentMode: fillMode.isFill ? .fill : .fit)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    private func gestureOverlay(geo: GeometryProxy) -> some View {
        let doubleTap = SpatialTapGesture(count: 2)
            .onEnded { _ in
                guard isCurrent else { return }
                chrome.poke()
                // Doble toque en cualquier punto = me gusta (como
                // Instagram), ya no salta ±10 s por tercios. Si la
                // fuente no soporta likes, no hace nada.
                guard supportsLikes else { return }
                onDoubleTapLike()
                withAnimation(.spring(response: 0.32, dampingFraction: 0.55)) {
                    heartBurst = true
                }
                Task {
                    try? await Task.sleep(nanoseconds: 550_000_000)
                    withAnimation(.easeOut(duration: 0.2)) { heartBurst = false }
                }
            }
        // Pellizco (ítem 16): el estado «en curso» va por
        // @GestureState (ver la nota en las propiedades) y el
        // encuadre sigue al punto entre los dedos vía el ancla.
        let magnify = MagnifyGesture()
            .updating($pinchTracking) { _, state, _ in
                state = true
            }
            .onChanged { value in
                guard isCurrent else { return }
                if zoomStartScale == nil {
                    zoomStartScale = zoomScale
                    zoomAnchor = value.startAnchor
                    chrome.poke()
                }
                let start = zoomStartScale ?? 1
                zoomScale = min(max(start * value.magnification, 1), 4)
                // MagnifyGesture no expone el ancla viva (solo
                // startAnchor): el zoom va hacia el punto del
                // pellizco vía zoomAnchor, sin desplazamiento.
                zoomOffset = .zero
            }
            .onEnded { _ in
                resetZoom()
            }
        return Color.clear
            .contentShape(Rectangle())
            .gesture(doubleTap)
            .onTapGesture(count: 1) {
                guard isCurrent else { return }
                // La soltada de un sostenido 2× no es un toque.
                if pool.consumeTapSuppression() {
                    chrome.poke()
                    return
                }
                // Ítem 12: con el cromo oculto, el primer toque
                // solo lo enseña; no pausa.
                if !chrome.visible {
                    chrome.poke()
                    return
                }
                pool.togglePlayPause()
                chrome.poke()
                if pool.currentIsPlaying == false {
                    withAnimation { showPausedIcon = true }
                    Task {
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        withAnimation { showPausedIcon = false }
                    }
                }
            }
            // Ítem 9 (2× sostenido) SIN tocar el scroll: un
            // LongPressGesture no reclama la secuencia de arrastre
            // — si el dedo se mueve más de 12 pt el gesto fracasa
            // y si el pager empieza a moverse el sistema lo
            // cancela (pressing(false) suelta la velocidad). En
            // v0.1.1 esto era un DragGesture(minimumDistance: 0)
            // simultáneo sobre toda la pantalla: reconocía en el
            // mismo toque y le disputaba cada deslizamiento al
            // ScrollView — el pager quedó fijo (P0-1 de v0.1.2).
            // Aquí manda el scroll; ningún gesto personalizado
            // puede bloquearlo salvo un pellizco realmente en
            // curso.
            .onLongPressGesture(minimumDuration: 0.35, maximumDistance: 12, pressing: { pressing in
                guard isCurrent else { return }
                if pressing {
                    pool.setHoldSpeed(true)
                    chrome.poke()
                } else if pool.holdSpeedActive {
                    pool.setHoldSpeed(false)
                }
            }, perform: {})
            .simultaneousGesture(magnify)
            .onChange(of: pinchTracking) { _, active in
                // El bloqueo del pager sigue al @GestureState:
                // se libera en onEnded Y ante cualquier
                // cancelación del gesto, garantizado por iOS.
                onZoomChange(active)
                if !active { resetZoom() }
            }
            // La franja inferior es de la barra de progreso.
            .padding(.bottom, 34)
    }

    /// Vuelta suave al encuadre completo (al soltar el pellizco
    /// o si el sistema lo cancela a mitad).
    private func resetZoom() {
        zoomStartScale = nil
        guard zoomScale != 1 || zoomOffset != .zero else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            zoomScale = 1
            zoomOffset = .zero
        }
    }

    private func flashSeek(forward: Bool) {
        let flash = SeekFlash(forward: forward)
        seekFlash = flash
        Task {
            try? await Task.sleep(nanoseconds: 550_000_000)
            if seekFlash?.id == flash.id { seekFlash = nil }
        }
    }

    private func seekIndicator(flash: SeekFlash, geo: GeometryProxy) -> some View {
        HStack {
            if flash.forward { Spacer() }
            VStack(spacing: 4) {
                Image(systemName: flash.forward ? "goforward.10" : "gobackward.10")
                    .font(.system(size: 34, weight: .semibold))
                Text(flash.forward ? "+10 s" : "−10 s")
                    .font(.caption.weight(.bold))
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 6)
            .frame(width: geo.size.width / 3)
            if !flash.forward { Spacer() }
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    private func frameStepButton(icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.black.opacity(0.4), in: Circle())
        }
    }

    // MARK: - Barra superior, pie y riel

    private var topBar: some View {
        VStack {
            ZStack {
                if isCurrent, pool.holdSpeedActive {
                    Text("2×")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.white, in: Capsule())
                }
                HStack {
                    Spacer()
                    Button {
                        pool.isMuted.toggle()
                        chrome.poke()
                    } label: {
                        Image(systemName: pool.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(10)
                            .background(.black.opacity(0.35), in: Circle())
                    }
                }
            }
            .padding(.top, 54)
            .padding(.trailing, 12)
            Spacer()
        }
        .opacity(chrome.visible ? 1 : 0)
        .allowsHitTesting(chrome.visible)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                AsyncImage(url: item.channelAvatarURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Circle().fill(.white.opacity(0.25))
                    }
                }
                .frame(width: 34, height: 34)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.channelName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let handle = item.channelHandle {
                        Text(handle.hasPrefix("@") ? handle : "@\(handle)")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                }

                if supportsFollow {
                    Button(action: onFollow) {
                        Text(item.following == true ? "Siguiendo" : "Seguir")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                item.following == true ? Color.white.opacity(0.22) : Color.red,
                                in: Capsule()
                            )
                    }
                }
            }

            if !item.title.isEmpty {
                Text(item.title)
                    .font(.callout)
                    .lineLimit(3)
                    .shadow(color: .black.opacity(0.6), radius: 4)
            }
        }
        .foregroundStyle(.white)
    }

    private var rail: some View {
        VStack(spacing: 12) {
            if supportsLikes {
                railButton(
                    icon: item.liked ? "heart.fill" : "heart",
                    tint: item.liked ? .red : .white,
                    label: Format.count(item.likeCount),
                    action: onLike
                )
            }
            if supportsComments {
                railButton(
                    icon: "bubble.left.fill",
                    tint: .white,
                    label: Format.count(item.commentCount),
                    action: onComments
                )
            }
            if let shareURL = item.shareURL {
                ShareLink(item: shareURL) {
                    VStack(spacing: 3) {
                        Image(systemName: "arrowshape.turn.up.forward.fill")
                            .font(.system(size: 24))
                        Text("Compartir")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 4)
                }
            }
            if supportsSaving {
                railButton(
                    icon: item.isSaved ? "bookmark.fill" : "bookmark",
                    tint: .white,
                    label: item.isSaved ? "Guardado" : "Guardar",
                    action: onToggleSave
                )
            }
            downloadButton
            railButton(
                icon: fillMode.isFill
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right",
                tint: .white,
                label: fillMode.isFill ? "Llenar" : "Encajar",
                action: onToggleFill
            )
            Divider()
                .overlay(.white.opacity(0.35))
                .frame(width: 28)
            VStack(spacing: 7) {
                ForEach(navigation.tabs) { tab in
                    let active = navigation.selectedTab == tab.rawValue
                    Button {
                        navigation.select(tab)
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 17, weight: .semibold))
                            Text(tab.title)
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(active ? Color.white : Color.white.opacity(0.78))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            active ? Color.white.opacity(0.22) : Color.clear,
                            in: Capsule()
                        )
                        .shadow(color: .black.opacity(0.5), radius: 4)
                    }
                    .accessibilityLabel(tab.title)
                }
            }
        }
    }

    @ViewBuilder
    private var downloadButton: some View {
        switch downloads.state(for: item.id) {
        case .downloading(let fraction):
            VStack(spacing: 3) {
                ZStack {
                    Circle()
                        .stroke(.white.opacity(0.3), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 26, height: 26)
                Text("\(Int(fraction * 100))%")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .shadow(color: .black.opacity(0.5), radius: 4)
        case .done:
            railButton(icon: "checkmark.circle.fill", tint: .green, label: "En Fotos", action: {})
        case .failed:
            railButton(icon: "arrow.down.to.line", tint: .white, label: "Descargar", action: onDownload)
        case .idle:
            railButton(icon: "arrow.down.to.line", tint: .white, label: "Descargar", action: onDownload)
        }
    }

    private func railButton(icon: String, tint: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 26))
                    .foregroundStyle(tint)
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .shadow(color: .black.opacity(0.5), radius: 4)
        }
    }

    // MARK: - Barra de progreso arrastrable (ítem 7)

    private var displayFraction: Double {
        scrubbing ? scrubFraction : pool.currentProgress
    }

    private var scrubber: some View {
        VStack(spacing: 6) {
            Spacer()
            if scrubbing {
                Text("\(Format.duration(scrubFraction * pool.currentDuration)) / \(Format.duration(pool.currentDuration))")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
                    .allowsHitTesting(false)
            }
            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.3))
                    Capsule()
                        .fill(.white)
                        .frame(width: bar.size.width * displayFraction)
                }
                .frame(height: scrubbing ? 6 : 3)
                .frame(maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                // P0-2 (v0.1.2): con un `.gesture` normal el pan
                // del ScrollView ganaba el arbitraje y el
                // arrastre se cancelaba antes de mover un punto
                // — la barra se veía pero no se podía arrastrar.
                // Con alta prioridad, el arrastre que EMPIEZA
                // sobre la barra es de la barra (el pager no se
                // mueve), y el área táctil es de 30 pt aunque la
                // línea visible mida 3.
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !scrubbing {
                                scrubbing = true
                                // Pausa y recorre la secuencia con el
                                // dedo: el video enseña cada fotograma
                                // mientras se arrastra (estilo
                                // Instagram). Al soltar reanuda si
                                // estaba sonando.
                                pool.beginScrub()
                            }
                            scrubFraction = min(max(value.location.x / max(bar.size.width, 1), 0), 1)
                            pool.seek(toFraction: scrubFraction)
                            chrome.poke()
                        }
                        .onEnded { _ in
                            pool.seek(toFraction: scrubFraction)
                            scrubbing = false
                            pool.endScrub()
                        }
                )
            }
            .frame(height: 30)
        }
    }
}
