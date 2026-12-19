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
/// v0.1.3 (frente D) — por qué NUNCA se escondía: `inPager` era
/// un solo Bool compartido por TODOS los pagers (Para ti y
/// Siguiendo viven a la vez en el TabView, y el de Guardados
/// entra y sale). Cada pager ponía true al aparecer y false al
/// desaparecer, sin orden garantizado: al cambiar de pestaña, el
/// `setInPager(false)` del pager que se iba podía aterrizar
/// DESPUÉS del `setInPager(true)` del que llegaba, y el Bool
/// quedaba en false para siempre con un video sonando — la
/// guarda de `scheduleHide()` jamás pasaba y el temporizador de
/// 3 s ni siquiera se creaba. Ahora cada pager RECLAMA el cromo
/// con un token propio al aparecer y lo suelta al desaparecer
/// (un conjunto: el orden ya no importa), y la raíz declara si
/// la pestaña activa es de pager. El fundido exige ambas cosas
/// y lo vuelve a comprobar al disparar.
@MainActor
final class ChromeController: ObservableObject {
    @Published private(set) var visible = true

    private var hideTask: Task<Void, Never>?
    private var isPlaying = false
    /// Tokens de los pagers vivos que reclaman el cromo.
    private var pagerClaims: Set<ObjectIdentifier> = []
    /// La pestaña activa es un pager (lo dice la raíz; la app
    /// arranca en «Para ti», así que nace en true).
    private var pagerTabActive = true

    private var inPager: Bool { pagerTabActive && !pagerClaims.isEmpty }

    /// Cualquier interacción: enseña el cromo y rearma el fundido.
    func poke() {
        visible = true
        scheduleHide()
    }

    /// El pager visible reporta su estado de reproducción.
    func setPlaying(_ playing: Bool) {
        isPlaying = playing
        if playing {
            scheduleHide()
        } else {
            hideTask?.cancel()
            visible = true
        }
    }

    /// Un pager aparece: reclama el cromo con su token.
    func claimPager(_ token: ObjectIdentifier) {
        pagerClaims.insert(token)
        poke()
    }

    /// Un pager desaparece: suelta SU reclamo (y solo el suyo).
    /// Sin reclamos vivos no hay nada que esconder.
    func releasePager(_ token: ObjectIdentifier) {
        pagerClaims.remove(token)
        if pagerClaims.isEmpty {
            hideTask?.cancel()
            visible = true
        }
    }

    /// La raíz declara si la pestaña activa es de pager: fuera
    /// de los pagers el cromo manda fijo.
    func setPagerTabActive(_ active: Bool) {
        pagerTabActive = active
        if active {
            poke()
        } else {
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
