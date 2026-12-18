# Shorts (iOS) — v0.1.0

Cliente iOS nativo (SwiftUI) de videos cortos verticales para Enrique:
pager a pantalla completa estilo X (llenar = recortar, cero franjas),
con dos fuentes intercambiables detrás de una sola interfaz
(`ShortSource`):

- **YouTube Shorts**, compuesta de sus dos servidores (ver la
  evaluación abajo): el feed sale de **TubeHaus** (CT 219) y la
  reproducción, los comentarios, el «me gusta» y las suscripciones
  de **sousvide** (CT 224).
- **Instagram Reels**, de su cuenta secundaria de consumo
  (`urbano.mensulas0k`) a través de un puente propio en su propio
  CT (CT 225, `ig-bridge`, ver `../ig-bridge/`).

Se firma en FlareStore con su certificado, como las hermanas
(sousvide-ios, tubehaus-music). Molde idéntico: XcodeGen
(`project.yml`), workflow «Build unsigned IPA» con el runner
xcode-27 (SDK iOS 27.1, el que el iPhone Dúo necesita).

## Paso 0 — la superficie real de cada servidor (2026-12-18)

### sousvide (CT 224, v0.1.2) — verificado

Fuentes: la referencia oficial de su API
(`sousvide.crutchcrew.org/docs/reference/api/`), el cliente
sousvide-ios en producción contra esta misma instancia, y sondeo
en vivo (todas las rutas de contenido responden 401 sin sesión:
la instancia es privada; `/api/instance` es público).

- **No tiene feed de shorts.** Lo más cercano: `GET /api/feed`
  (inicio, sin paginación) mezcla tarjetas con `type == "short"`
  (prueba en el código de la hermana: su modo calma las filtra
  fuera), `GET /api/feed/subscriptions` (paginado, filtrable igual)
  y `GET /api/search` con filtro `type` documentado y resultados
  de clase `shorts`.
- **Reproducción: la mejor de las dos.** El documento
  `GET /api/watch/:id` trae HLS adaptable (`playback.airplay.url` /
  manifiesto HLS) con la escalera de re-resolución `hls`/`sabr` y
  el selector de audio original de la hermana, todo portado aquí.
- **«Me gusta» real y persistente**: `PATCH /api/watch/:id` con
  `rating` (1/0/−1) — el servidor lo guarda (un like mete el video
  en la lista LL) y el watch devuelve `viewer.rating` +
  `counts.likes`.
- **Suscripciones reales**: `PUT`/`DELETE /api/subscriptions/:id`.
- **Comentarios: SOLO LECTURA.** La ruta
  `GET /api/watch/:id/comments` no exporta POST y la documentación
  oficial lo dice tal cual: «Comments are for reading: you can't
  post, reply or like». Sin caja de comentarios en esta fuente.

### TubeHaus (CT 219, v2.10.0) — verificado en su código

Fuentes: el código del propio servidor (repo público
`biolend83/tubehaus`, copia de estudio de la casa) y el cliente
TubeHaus Music en producción contra esta instancia.

- **Feed de Shorts dedicado y completo**:
  `GET /api/p/yt/shorts/next?n=&region=US&seq=1&seed=&skip=` — un
  motor de recomendación que aprende EN el servidor: pools de
  candidatos (shorts de las suscripciones por RSS, la secuencia
  `reel_watch_sequence` de YouTube tras los shorts terminados o
  con like, canales y palabras con afinidad, populares), puntaje
  por canal/palabra, un short visto no vuelve en 30 días. Ítems =
  metadatos {id, title, author, authorId, views, published, len}.
- **Señal de visionado**: `POST /api/p/yt/shorts/sig`
  {id, authorId, author, title, keywords, watched, len, liked,
  disliked} — alimenta ese perfil. OJO: **no es un «me gusta» de
  YouTube** (TubeHaus no tiene cuenta de Google); es su sistema de
  recomendación local y la app lo trata como tal.
- **Reproducción débil para AVPlayer**: su capa Invidious
  (`/api/v1/videos/:id`) ofrece `dashUrl` (DASH: AVPlayer no lo
  reproduce) o `formatStreams` progresivos (itag 22/18: ≤720p, sin
  pistas de audio a elegir). Por eso la reproducción NO sale de
  TubeHaus.
- Comentarios también de solo lectura (`/api/v1/comments/:id`) —
  pero los de sousvide ya están probados en la hermana.
- **Autenticación: emparejamiento de apps** — `POST
  /api/p/auth/app/start`, Enrique aprueba en su navegador y
  `GET /api/p/auth/app/poll` devuelve un Bearer de 30 días (el
  flujo de TubeHaus Music). La app lo implementa en Ajustes →
  «TubeHaus (el feed de Shorts)». Sin vínculo, el «Para ti» cae
  al filtro de sousvide y todo lo demás sigue igual.

### La elección

| | Feed «Para ti» | Reproducción | Me gusta | Comentarios | Suscribirse |
|---|---|---|---|---|---|
| sousvide | filtro sobre el inicio (flojo) | **HLS adaptable + audio original** | **rating persistido** | lectura | **real** |
| TubeHaus | **motor dedicado** | DASH / progresivo ≤720p | solo señal local | lectura | local (su `lib`) |

La fuente de YouTube usa **TubeHaus para descubrir y sousvide
para todo lo demás** (mismos IDs de YouTube), y manda a TubeHaus
la señal de cada visionado al cambiar de short, como su
reproductor web. «Siguiendo» = suscripciones de sousvide filtradas
a shorts; «Buscar» = búsqueda de sousvide filtrada a shorts.

## Instagram y el puente (CT 225)

Arquitectura: la app habla con un servicio pequeño (`ig-bridge`,
Python + instagrapi 3.2.26) que corre en su propio CT (225,
`igbridge`, 10.5.6.239) con la sesión de la cuenta secundaria
persistida en el CT. La app solo conoce la API limpia del puente
(/status, /feed, /media, /like, /comments, /follow, /seen) con un
token Bearer propio.

Lo que la API privada sostiene de verdad — verificado el
2026-12-18 por **introspección del paquete instagrapi 3.2.26
instalado en el CT**, no de memoria:

- Feed de reels: `Client.reels(amount, last_media_pk)`;
  «Siguiendo»: `Client.friends_reels(...)`.
- Me gusta persistente: `media_like` / `media_unlike`.
- Comentarios: lectura (`media_comments_chunk`) **y publicación**
  (`media_comment`) — aquí sí, al contrario que en sousvide.
- Seguir: `user_follow` / `user_unfollow` + confirmación con
  `user_friendship_v1`. «Visto»: `clip_seen`.

### Riesgos aceptados por Enrique (2026-12-18)

- La ruta de Instagram **no es oficial**: no existe API de consumo
  del feed de Reels. Es la API privada con la sesión de su cuenta
  **secundaria** (`urbano.mensulas0k`, de solo consumo); él aceptó
  explícitamente el riesgo sobre ESTA cuenta. Su cuenta principal
  queda fuera por completo.
- La ruta puede romperse cuando Meta cambie su API; el
  mantenimiento es re-login con el formulario de un solo uso y/o
  actualizar instagrapi en el CT.
- Disciplina del puente: salida por la IP residencial de la casa
  (PROHIBIDO el túnel de torrents/VPN: dispararía verificaciones),
  llamadas serializadas, caché de feed de 45 s, volúmenes de una
  persona haciendo scroll. Si Meta pide checkpoint, el puente lo
  EXPONE en /status y no reintenta en bucle.
- Credenciales: la contraseña de la secundaria NO pasa por la
  bóveda (su único login de instagram.com es el de la principal y
  no se toca). Entra por el formulario web de un solo uso del
  propio CT (`clave-ig.py`, patrón clave-agh.py): valida el login
  contra Instagram ANTES de guardar, persiste SOLO la sesión
  (600), vida máxima 30 min, se autodestruye.

### Estado del puente al entregar v0.1.0

CT 225 creado y servicio corriendo; `/health` y `/status`
responden (estado `no_session`). **El login queda pendiente a
propósito**: se dispara cuando Enrique teclee la contraseña en el
formulario de un solo uso. Hasta entonces la pestaña de Instagram
enseña ese estado, sin fingir contenido.

## La app

- **Pager vertical** (una página por short, snap, autoplay al
  asentarse, precarga de vecinos ±1, bucle al terminar, pausa al
  tocar, barra de progreso fina, botón de silencio).
- **Llenar estilo X por defecto** (`resizeAspectFill`: recorta,
  cero franjas); botón en el riel para alternar a «Encajar» (video
  entero sobre su propio fondo borroso) por video, y el modo por
  defecto en Ajustes.
- **Riel de acciones**: me gusta con conteo (doble toque también),
  comentarios, compartir (hoja del sistema) y el alternador de
  encaje. Pie: avatar, canal, botón Seguir/Siguiendo y título.
- **Pestañas**: Para ti, Siguiendo, Buscar (solo YouTube) y
  Ajustes. Selector de fuente (YouTube/Instagram) flotando arriba
  en las pestañas de pager.
- **Dúo**: layout adaptativo por geometría real; el video sigue
  llenando desplegado y el riel se mantiene usable.
- Progreso/historial: en YouTube se manda `played: true` al
  asentarse un short (historial de sousvide, como la hermana) y
  NADA de posiciones (un short en bucle no tiene «donde ibas»);
  en Instagram, `clip_seen`. Sin historial inventado.

## Solo su dispositivo puede verificar

- Que el «Para ti» con TubeHaus vinculado enseñe shorts sin
  parar y que el de sousvide (sin vínculo) sea el flojo esperado.
- Un short multidoblaje arrancando en audio original.
- El «me gusta» de un short reflejado en sousvide (lista LL) y el
  Seguir en sus suscripciones de sousvide.
- Instagram: tras el login del puente, que el feed de reels
  cargue, el like persista y un comentario publicado aparezca.
- El llenado estilo X en un short horizontal (recorte) y el modo
  Encajar con su fondo borroso.
