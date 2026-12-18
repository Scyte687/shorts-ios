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

/// El pager vertical a pantalla completa: una página por short,
/// snap por página, autoplay al asentarse y pausa al tocar.
struct ShortsPagerView: View {
    @StateObject private var model: ShortsFeedModel
    @EnvironmentObject private var pool: ShortsPlayerPool
    @AppStorage("fillModeDefault") private var fillModeDefaultRaw = FillMode.fill.rawValue

    @State private var currentID: String?
    @State private var commentsItem: ShortItem?
    @State private var resumeAfterComments = false

    init(source: ShortSource, mode: ShortsFeedModel.Mode) {
        _model = StateObject(wrappedValue: ShortsFeedModel(source: source, mode: mode))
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
            pool.onDetail = { id, detail in
                model.applyDetail(id: id, detail: detail)
            }
            pool.onViewingEnded = { id, watched in
                model.reportViewing(id: id, watchedSeconds: watched)
            }
            await model.loadInitial()
        }
        .onChange(of: model.items.first?.id) { _, firstID in
            if currentID == nil { currentID = firstID }
        }
        .onChange(of: currentID) { _, newID in
            guard let newID,
                  let item = model.items.first(where: { $0.id == newID })
            else { return }
            pool.setCurrent(item: item, in: model.items, source: model.source)
            model.markSeenIfNeeded(item)
            Task { await model.loadMoreIfNeeded(current: item) }
        }
        .sheet(item: $commentsItem, onDismiss: {
            if resumeAfterComments { pool.playCurrent() }
            resumeAfterComments = false
        }) { item in
            CommentsView(source: model.source, item: item)
        }
        .alert("Algo falló", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("Aceptar", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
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
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "play.slash")
                        .font(.system(size: 32))
                    Text("No hay shorts aquí por ahora.")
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
                            onToggleFill: { model.toggleFillMode(for: item, defaultMode: defaultFillMode) },
                            onLike: { Task { await model.toggleLike(item) } },
                            onDoubleTapLike: { Task { await model.likeFromDoubleTap(item) } },
                            onFollow: { Task { await model.toggleFollowing(item) } },
                            onRetry: { pool.retry(item, source: model.source) },
                            onComments: {
                                resumeAfterComments = pool.currentIsPlaying
                                if pool.currentIsPlaying { pool.pauseCurrent() }
                                commentsItem = item
                            }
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
            .ignoresSafeArea()
            .refreshable { await model.refresh() }
        }
    }
}

/// Una página del pager: el video a pantalla completa, el riel de
/// acciones a la derecha y el pie con canal y título.
private struct ShortCell: View {
    let item: ShortItem
    let isCurrent: Bool
    let fillMode: FillMode
    let onToggleFill: () -> Void
    let onLike: () -> Void
    let onDoubleTapLike: () -> Void
    let onFollow: () -> Void
    let onRetry: () -> Void
    let onComments: () -> Void

    @EnvironmentObject private var pool: ShortsPlayerPool
    @State private var heartBurst = false
    @State private var showPausedIcon = false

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

                // Gestos sobre el video: doble toque = me gusta,
                // un toque = pausa/reanuda (solo en el actual).
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        guard isCurrent else { return }
                        onDoubleTapLike()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.55)) {
                            heartBurst = true
                        }
                        Task {
                            try? await Task.sleep(nanoseconds: 550_000_000)
                            withAnimation(.easeOut(duration: 0.2)) { heartBurst = false }
                        }
                    }
                    .onTapGesture(count: 1) {
                        guard isCurrent else { return }
                        pool.togglePlayPause()
                        if pool.currentIsPlaying == false {
                            withAnimation { showPausedIcon = true }
                            Task {
                                try? await Task.sleep(nanoseconds: 600_000_000)
                                withAnimation { showPausedIcon = false }
                            }
                        }
                    }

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

                VStack {
                    HStack {
                        Spacer()
                        Button {
                            pool.isMuted.toggle()
                        } label: {
                            Image(systemName: pool.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(10)
                                .background(.black.opacity(0.35), in: Circle())
                        }
                    }
                    .padding(.top, 54)
                    .padding(.trailing, 12)
                    Spacer()
                }

                HStack(alignment: .bottom, spacing: 10) {
                    footer
                        .frame(maxWidth: .infinity, alignment: .leading)
                    rail
                }
                .padding(.leading, 14)
                .padding(.trailing, 10)
                .padding(.bottom, 30)
                .frame(maxHeight: .infinity, alignment: .bottom)

                if isCurrent {
                    VStack {
                        Spacer()
                        GeometryReader { bar in
                            Rectangle()
                                .fill(.white)
                                .frame(width: bar.size.width * pool.currentProgress, height: 3)
                        }
                        .frame(height: 3)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .background(.black)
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
        VStack(spacing: 18) {
            railButton(
                icon: item.liked ? "heart.fill" : "heart",
                tint: item.liked ? .red : .white,
                label: Format.count(item.likeCount),
                action: onLike
            )
            railButton(
                icon: "bubble.left.fill",
                tint: .white,
                label: Format.count(item.commentCount),
                action: onComments
            )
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
            railButton(
                icon: fillMode.isFill
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right",
                tint: .white,
                label: fillMode.isFill ? "Llenar" : "Encajar",
                action: onToggleFill
            )
        }
    }

    private func railButton(icon: String, tint: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 27))
                    .foregroundStyle(tint)
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .shadow(color: .black.opacity(0.5), radius: 4)
        }
    }
}
