import Foundation

/// El cromo auto-oculto (ítem 12): la barra de pestañas, el
/// selector de fuente y las acciones de la celda se desvanecen
/// tras ~3 s de REPRODUCCIÓN sin toques, como en TikTok.
///
/// Reglas (las de Enrique):
/// - En pausa el cromo queda SIEMPRE visible.
/// - Con el cromo oculto, el primer toque solo lo muestra (la
///   celda lo consulta antes de pausar); los gestos de doble
///   toque y el sostenido 2× funcionan también con él oculto.
/// - Al cambiar de ítem, el cromo reaparece unos segundos.
/// - Fuera de un pager (Buscar, Ajustes, la rejilla de
///   Guardados) no hay reproducción que esconder: siempre visible.
///
/// v0.1.4 (P2) — mecanismo SIMPLIFICADO. El de v0.1.3 (reclamos
/// con token por pager + un Bool de pestaña escrito por DOS
/// vistas) seguía sin esconder nada en el dispositivo, y su
/// estado compartido entre pagers era indemostrable desde el
/// código. Ahora no hay estado compartido: el temporizador vive
/// aquí, lo reinician SOLO interacciones reales (toques y
/// gestos de la celda, cambio de ítem, cambio de pestaña) y el
/// contexto lo declara un único escritor por bandera — la raíz
/// dice si la pestaña activa es de pager (desde su propia
/// selección) y la vista de Guardados dice si su pager está
/// abierto.
///
/// Y una causa concreta, demostrada en el código del pool, de
/// que el cromo «resucitara» solo: al final de cada bucle el
/// reproductor pasa por `.paused` un instante (actionAtItemEnd
/// = .pause + el observador que busca el cero y re-play), y el
/// `setPlaying(false)` viejo re-enseñaba el cromo AL INSTANTE:
/// con shorts de 7-20 s, el cromo volvía solo en cada vuelta.
/// Ahora la pausa se confirma con una gracia de 0,7 s: un
/// parpadeo de transporte no re-enseña nada, y una pausa de
/// verdad enseña el cromo en menos de un segundo.
@MainActor
final class ChromeController: ObservableObject {
    @Published private(set) var visible = true

    private var hideTask: Task<Void, Never>?
    private var pauseGraceTask: Task<Void, Never>?
    private var isPlaying = false
    /// La pestaña activa es un pager (lo declara SOLO la raíz;
    /// la app arranca en «Para ti», así que nace en true).
    private var pagerTabActive = true
    /// El pager de un guardado está abierto sobre la rejilla
    /// (lo declara SOLO la vista de Guardados).
    private var savedPagerOpen = false
    /// El pager de un resultado de búsqueda está abierto sobre
    /// la cuadrícula (v0.1.9; lo declara SOLO la vista de
    /// Buscar, con el mismo papel que el de Guardados).
    private var searchPagerOpen = false

    private var inPager: Bool { pagerTabActive || savedPagerOpen || searchPagerOpen }

    /// Cualquier interacción real: enseña el cromo y rearma el
    /// fundido.
    func poke() {
        visible = true
        scheduleHide()
    }

    /// El pager visible reporta su estado de reproducción. La
    /// pausa se confirma tras una gracia corta (ver la nota de
    /// la clase): los parpadeos de transporte al final de cada
    /// bucle no cuentan como pausa.
    func setPlaying(_ playing: Bool) {
        if playing {
            pauseGraceTask?.cancel()
            isPlaying = true
            scheduleHide()
        } else {
            // Un fundido ya programado no dispara en pausa.
            hideTask?.cancel()
            guard isPlaying else {
                visible = true
                return
            }
            pauseGraceTask?.cancel()
            pauseGraceTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled, let self else { return }
                self.isPlaying = false
                self.visible = true
            }
        }
    }

    /// La raíz declara si la pestaña activa es de pager: fuera
    /// de los pagers el cromo manda fijo.
    func setPagerContext(_ active: Bool) {
        pagerTabActive = active
        if active {
            poke()
        } else {
            hideTask?.cancel()
            pauseGraceTask?.cancel()
            visible = true
        }
    }

    /// La vista de Guardados declara si su pager está abierto:
    /// mientras lo está, la pestaña cuenta como pager aunque la
    /// raíz la tenga por no-pager.
    func setSavedPagerOpen(_ open: Bool) {
        savedPagerOpen = open
        if open {
            poke()
        } else if !pagerTabActive {
            hideTask?.cancel()
            visible = true
        }
    }

    /// La vista de Buscar declara si el pager de un resultado
    /// está abierto sobre su cuadrícula (v0.1.9): mismo papel
    /// que `setSavedPagerOpen`.
    func setSearchPagerOpen(_ open: Bool) {
        searchPagerOpen = open
        if open {
            poke()
        } else if !pagerTabActive {
            hideTask?.cancel()
            visible = true
        }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard isPlaying, inPager else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            // Al disparar se vuelve a comprobar todo: un fundido
            // programado en un contexto ya viejo no esconde nada.
            guard let self, self.isPlaying, self.inPager else { return }
            self.visible = false
        }
    }
}
