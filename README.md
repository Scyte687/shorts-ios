# Shorts (iOS) — v0.1.14

Cliente iOS nativo (SwiftUI) de videos cortos verticales para Enrique:
pager a pantalla completa estilo X (llenar = recortar, cero franjas),
con dos fuentes detrás de la interfaz (`ShortSource`):

- **YouTube Shorts**, compuesta de sus dos servidores (ver la
  evaluación abajo): el feed y la reproducción HLS salen de
  **TubeHaus** (CT 219) — con la escalera de sousvide como
  respaldo de reproducción por vídeo (v0.1.6) — y los
  comentarios, el «me gusta», el guardado y las suscripciones
  de **sousvide** (CT 224).
- **Instagram Reels** (v0.1.11–13), de la cuenta secundaria, a través
  de **PuenteReels** (CT 232, `igpuente`, `10.5.6.244:8787`,
  publicado como `https://igbridge.myhosts.work`): la app lee su
  `GET /feed` (caché inicial + páginas siguientes en directo con
  `?cursor=`), `GET /comments`, `POST /like` y `POST /follow` con
  Bearer token. Se pueden leer comentarios, dar/quitar me gusta y
  seguir/dejar de seguir canales; no se publican comentarios ni se
  guarda ni se busca. El puente refresca su caché inicial 2–4 veces
  al día y las páginas extra se piden al hacer scroll (5 reels por
  página, como Instagram), sin descargar vídeos al servidor.

(La fuente de Instagram antigua —CT 225, `igbridge` con instagrapi—
se eliminó en v0.1.10; las secciones históricas de este documento
la siguen mencionando porque describen aquellas versiones. La
fuente nueva de v0.1.11 no usa esa API privada desde la app.)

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

## Instagram y el puente nuevo (CT 232) — v0.1.11/12

Arquitectura: **PuenteReels** (carpeta `/root/oc-apps/igpuente`)
corre en su CT 232 (`igpuente`, `10.5.6.244`) como servicio systemd
(`puentereels.service`). Lee el feed GraphQL de Reels de la cuenta
secundaria con cookies capturadas a mano, sale por un proxy HTTP
fail-closed, respeta cadencia/topes/backoff/kill-switch y sirve una
caché local en `GET /feed` (unos 15–20 reels por lote, refresco 2–4
veces al día) y, desde v0.1.12, páginas siguientes en directo con
`GET /feed?cursor=…` (5 reels por página pedidos al hacer scroll, sin
descargar vídeos al servidor), además de `GET /comments` y
`POST /like`. La app **no** habla con Instagram ni guarda cookies: solo
llama al puente con su Bearer token (configurable en Ajustes →
«Instagram (puente)»; por defecto `https://igbridge.myhosts.work`,
Caddy del CT 208 hacia `10.5.6.244:8787`).

Contrato que consume `BridgeClient` (`Shorts/Sources/BridgeClient.swift`):

```json
{
  "schema_version": 1,
  "generated_at": "2026-12-28T00:07:47Z",
  "expires_at": "2026-12-28T06:07:47Z",
  "stale": false,
  "next_cursor": "…opaco…",
  "items": [
    {
      "id": "4061719755286293595",
      "video_url": "https://…/video.mp4",
      "cover_url": "https://…/cover.jpg",
      "author": {"username": "autor", "display_name": "Autor"},
      "caption": "texto",
      "permalink": "https://www.instagram.com/reel/…/",
      "duration_seconds": 0.0,
      "published_at": "2026-12-27T23:39:48Z",
      "like_count": 1128,
      "comment_count": 9,
      "liked": false
    }
  ]
}
```

- **Lectura + like/unlike + comentarios:** el puente expone like/unlike
  y lectura de comentarios paginada; no publica comentarios ni
  sigue/guarda ni busca. La interfaz oculta Seguir/Guardar y las
  pestañas Buscar/Guardados en Instagram; quedan Para ti, Siguiendo
  (el mismo feed paginado), Ajustes, Compartir, Descargar y encaje.
- **Sin sesión en la app:** `availability()` consulta `GET /status`
  y distingue `ok`/`degradado` con caché, `sesion_caida`,
  `detenido`/kill-switch y caché vacía. Las páginas extra del feed, los
  comentarios y los likes sí son llamadas en directo al puente,
  sujetas al mismo proxy, cadencia, tope diario y hard-stop.
- **URLs de CDN caducan:** si falla la reproducción, el piso 1 de la
  escalera vuelve a pedir `/feed` por si la URL se renovó en la
  última carga; la app tolera `stale: true`.

## Instagram y el puente antiguo (CT 225, histórico hasta v0.1.9)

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

## v0.1.1 (2026-12-18) — la ronda de sus 6 defectos + sus 11 pedidos

Diagnóstico con evidencia y arreglo, ítem por ítem (numeración de
la ronda):

1. **IG «solo 5 vídeos y siempre los mismos»**: instagrapi pasa
   `max_id` como query y Meta lo ignora → cada «página» era la
   misma cabeza de 5 duplicada hasta `amount`. El puente ahora
   pagina con `max_id` en el CUERPO del POST (verificado: páginas
   de 10 únicos, solape 0) y lleva un anillo de servidos de 48 h:
   `clip_seen` NO rota la cabeza (probado), así que al reabrir la
   app la página 1 sale de más allá de lo ya servido (verificado:
   solape 0 tras reiniciar el servicio).
2. **YT repetidos al reabrir**: el motor de TubeHaus solo excluye
   lo que va en `skip` o tiene señal `sig` en su `seen` (30 días);
   la app guardaba el skip y la semilla SOLO en memoria y las
   señales solo salían al cambiar de ítem (el último se perdía, y
   los handlers del pool se pisaban entre pestañas). Ahora: skip
   (≤300) y semilla persisten en UserDefaults, los handlers se
   fijan al aparecer el pager visible, y el visionado en curso se
   reporta al pasar la app a segundo plano.
3. **«Este short no se pudo reproducir»**: se resolvía UNA URL
   por adelantado y un fallo al reproducir condenaba el ítem. La
   escalera ahora es la de sousvide v0.2.1 POR INTENTOS, guiada
   por el fallo: documento (AirPlay → manifiesto) →
   re-resolución HLS → re-resolución SABR → progresivo (en
   «compatible», manifiesto relegado tras el progresivo). El pool
   baja peldaños ante `.failed` y `FailedToPlayToEndTime`; el
   Reintentar manual reinicia la escalera.
4. **Siguiendo vacío en ambas**: YT — el feed de suscripciones
   de sousvide consulta `types:["video"]` solamente (visto en su
   código): jamás trae shorts. Ahora se agrega por canal
   (`/api/subscriptions` + `/api/channels/:id/shorts`, mezcla por
   fecha, concurrencia 6, cursores por canal). IG —
   `friends_reels` es la pestaña «Amigos» (mutuos): vacío por
   construcción con 0 seguidores. Siguiendo-IG = feed de inicio
   filtrado a clips (verificado: ítems de cuentas seguidas).
5. **Alerta CancellationError**: `message(for:)` devuelve nil
   ante cancelaciones (tarea o URLSession) y ningún camino las
   enseña ya (modelo, comentarios, ajustes del puente, pool).
6. **Selector de fuente**: cabecera fija sobre TODO el TabView,
   pegada al borde superior seguro, en todas las pestañas.
7. **Seek**: barra inferior arrastrable (con tiempo destino al
   arrastrar y salto al soltar) + doble toque en tercios
   (izquierdo −10 s, derecho +10 s, con indicación visual).
8. **Fotograma a fotograma** en pausa: botones discretos junto
   al estado de pausa (`step(byCount:)`); si un ítem no puede,
   no hace nada visible.
9. **2× al mantener tocado**: toque sostenido sonando = 2,0×;
   al soltar/pausar/cambiar vuelve a 1×, con pastilla «2×» y sin
   que la soltada dispare la pausa.
10. **Mejor calidad**: sin `preferredMaximumResolution` en
    «auto»/«mejor calidad» (explícito `.zero`). En IG, el puente
    sirve la mayor rendición de `video_versions` — evidencia: en
    los reels muestreados las 3 «versiones» eran LA MISMA URL de
    720×1280 y el manifiesto DASH venía vacío: 720p progresivo es
    hoy el techo reproducible por AVPlayer en esa superficie.
11. **Selector solo con logos**: dos burbujas con el glifo de
    cada plataforma, sin texto (con etiqueta de accesibilidad).
12. **Cromo auto-oculto**: barra de pestañas, selector, riel y
    pie se desvanecen tras ~3 s de reproducción; en pausa siempre
    visibles; con el cromo oculto el primer toque solo lo enseña;
    doble toque y 2× funcionan con él oculto; al cambiar de ítem
    reaparece. La barra de progreso queda siempre (es la posición).
13. **Guardar**: marcador en el riel + pestaña Guardados
    (rejilla → pager). IG: guardado REAL en la cuenta vía el
    puente (`media_save`, lista con `feed/saved/`). YT: la lista
    «Ver más tarde» de sousvide (su biblioteca de playlists).
14. **Descargar a Fotos**: botón en el riel con progreso y
    «Guardado en Fotos» al terminar (permiso de solo añadir).
    IG: el MP4 directo. YT: el progresivo del watch (itag 18,
    360p, en la muestra); lo que solo existe como HLS adaptable
    no se puede guardar como archivo y el botón lo dice.
15. **Preferencia de formato** (port de sousvide v0.2.1):
    Ajustes → Reproducción → Formato de video (Automático /
    Compatible (H.264) / Mejor calidad), honrada por la escalera
    y por el tope de resolución (compatible: 1080 en el lado
    corto, vertical).
16. **Zoom con los dedos** estilo Instagram: pellizco hacia el
    punto entre los dedos (1×–4×) con desplazamiento; al soltar
    vuelve suave al encuadre completo; mientras hay zoom el
    pager no cambia de ítem.
17. **Comentarios a media pantalla**: hoja con detents
    `.medium`/`.large` que abre en medio; el video sigue sonando
    y viéndose arriba — ya no se pausa al abrir comentarios.

El puente ganó además un presupuesto de 40 s por recolección:
si Meta se pone lento devuelve página parcial en vez de colgar
la petición (pasó tras una hora de sondeos: páginas de 2 s a
decenas de segundos).

## v0.1.2 (2026-12-18) — la ronda de arreglo: la v0.1.1 rompió lo básico

Enrique probó la v0.1.1 en su Dúo y el pager quedó fijo: no
pudo probar casi nada. Causa raíz y arreglo, fallo por fallo:

- **P0-1. El pager no paginaba.** En v0.1.0 la superficie solo
  tenía gestos de toque; la v0.1.1 añadió un
  `DragGesture(minimumDistance: 0)` SIMULTÁNEO sobre toda la
  pantalla (detector del 2× sostenido y del desplazamiento del
  zoom): reconoce en el mismo toque y le disputa cada
  deslizamiento vertical al ScrollView. Encima, el bloqueo del
  scroll durante el zoom colgaba de un `onEnded` que una
  cancelación del gesto podía saltarse — `.scrollDisabled`
  para siempre. Arbitraje rehecho con una regla: **el scroll
  manda**. Fuera el DragGesture: el 2× es ahora un
  `LongPressGesture` (`maximumDistance` 12: mover el dedo lo
  cancela y cede al pager; el scroll también lo cancela), y el
  bloqueo por pellizco cuelga de un `@GestureState`, que iOS
  resetea SIEMPRE al terminar o cancelarse el gesto, con redes
  extra (al cambiar de ítem y al desaparecer la celda el
  bloqueo se suelta). El desplazamiento del encuadre en el zoom
  sigue al ancla del pellizco. El pager pagina como en v0.1.0.
- **P0-2. La barra se veía pero no se podía arrastrar.** Su
  `DragGesture` era un gesto normal dentro del ScrollView: el
  pan del scroll gana ese arbitraje y el arrastre se cancelaba
  al instante. Ahora es `highPriorityGesture` (el arrastre que
  empieza sobre la barra es de la barra) con área táctil de
  30 pt aunque la línea visible mida 3.
- **P0-3. Fotograma «no hacía nada» y salía en el centro.** Dos
  causas: `step(byCount:)` en HLS prácticamente no responde, y
  los botones iban en un HStack centrado con offset — en medio
  de la pantalla y grandes. Ahora: seek preciso de ±1/fps
  (`nominalFrameRate` de la pista, tolerancias cero, 30 fps si
  no se conoce) y botones pequeños (34 pt) ABAJO junto a la
  barra, solo en pausa y con el cromo visible.
- **P1-4. El selector «seguía en medio».** El ZStack lo colocaba
  dentro del área segura, flotando bajo la hora. Ahora ignora
  el área segura superior con padding fijo de 12 pt desde el
  borde físico, en todas las pestañas.
- **P1-5. Instagram «no carga».** Dos frentes, dos causas
  probadas. PUENTE: el presupuesto de 40 s solo se chequeaba
  ENTRE páginas, y el `_send_private_request` del instagrapi
  instalado llama `requests` SIN `timeout=` (leído en su
  código): una sola página frenada colgaba /feed para siempre
  (medido: 90 s sin cuerpo con /status sano). El acotado ahora
  es de punta a punta — muro duro por página (el presupuesto
  que quede), chequeo entre páginas y muro exterior en
  `call_ig` (50 s feeds, 30 s acciones) — y la respuesta lleva
  `throttled`: frenado ≠ sin contenido; una respuesta frenada
  no se cachea. APP: un vacío con `throttled` ya NO marca
  `exhausted` ni enseña «No hay shorts»: enseña «Instagram
  está tardando mucho…» y Recargar reintenta la misma página;
  en `loadMore`, una página frenada no cuenta como remuestreo
  vacío ni agota el feed.

## v0.1.3 (2026-12-18) — «tienes que mejorar el puente»

Enrique probó la v0.1.2: mejor, pero Instagram tardaba ~1 min
en enseñar el primer reel, cambiar de YouTube a Instagram
obligaba a re-teclear los datos del puente, el cromo nunca se
escondía (y los botones de fotograma quedaban tapados), los
timeout del puente salían como alerta modal y el riel de
YouTube no enseñaba cuántos comentarios hay. Cinco frentes:

- **A. El puente es lento → /feed rápido + caché SWR.** Medido
  ANTES en frío: **16,3 s** para la primera respuesta de /feed,
  con 1 solo ítem nuevo (la recolección caminaba páginas
  profundas contra el anillo de servidos antes de responder).
  Ahora: (1) la primera página se recolecta en MODO RÁPIDO —
  presupuesto de 8 s y tope de 2 páginas — y se devuelve en
  cuanto una página trae algo nuevo; el relleno profundo queda
  para el loadMore (páginas con cursor, como antes); si la
  cabeza entera ya estaba servida, se sigue con la recolección
  completa de siempre. (2) Caché stale-while-revalidate por
  scope: la última primera página buena se sirve AL INSTANTE y
  se refresca por detrás en un hilo (una recolección completa;
  un solo refresco por scope a la vez; los fallos de fondo se
  tragan). La marca `throttled` y los muros de v0.1.2 se
  quedan, y el contrato de /feed NO cambia (misma forma
  `{items, nextCursor, throttled}`). Medido DESPUÉS, mismo
  /feed en frío tras reiniciar el servicio: **2,4 s** (2
  ítems: la cabeza de Meta está muy pegada esta noche); la
  segunda llamada, ya con SWR: **0,001 s**. El reemplazo de la
  caché por el refresco de fondo no se observó dentro de la
  ventana de 50 s de la medición (Meta lento esta noche; el
  refresco es best-effort y cada apertura lo vuelve a lanzar).
- **B. Los datos del puente no quedaban.** Los campos de
  Ajustes eran `@State` fotografiados al crear la vista: el
  selector de fuente cambia el conjunto de pestañas y la
  sección podía renacer con la foto vieja (el token salía
  VACÍO aunque siguiera guardado), y el guardado escribía lo
  que hubiera en el campo — con el setter tratando el vacío
  como «borrar el token»: un toque en «Guardar y comprobar»
  con el campo vacío borraba un token bueno y la fuente
  Instagram caía. Ahora el almacén (`BridgeSettings`) es la
  fuente de verdad y los campos se RELEEN en cada aparición
  (el token se ve enmascarado); guardar con el campo vacío
  conserva el token guardado, y borrarlo es un botón explícito
  («Borrar token») con su indicador «Token guardado».
- **C. Sin alertas modales por lentitud.** El pager tenía un
  `.alert` alimentado por `errorMessage` del modelo: cualquier
  fallo de fondo (paginar, refrescar, una acción revertida) —
  p. ej. «No se pudo conectar con el puente. The request timed
  out.» — salía modal encima del video. Fuera el `.alert`: los
  fallos de carga van al estado vacío EN LÍNEA
  (`loadErrorMessage`, con Recargar) o se tragan en silencio
  si ya hay ítems en pantalla; los de acciones revertidas van
  a una banda transitoria que se va sola a los 3,5 s. Y el
  timeout del cliente del puente baja de 120 s a 30 s,
  acompasado al puente nuevo.
- **D. El cromo nunca se escondía.** `inPager` era UN Bool
  compartido por todos los pagers (Para ti y Siguiendo viven
  a la vez en el TabView): el `setInPager(false)` del pager
  saliente podía aterrizar DESPUÉS del `true` del entrante y
  la guarda de `scheduleHide()` no pasaba jamás — el
  temporizador de 3 s ni se creaba. Ahora cada pager reclama
  el cromo con un TOKEN propio (un conjunto: el orden no
  importa), la raíz declara si la pestaña activa es de pager,
  y el fundido reverifica todo al disparar. Y los botones de
  fotograma suben de 44 a 118 pt del suelo: la píldora
  flotante de pestañas ya no los tapa en pausa.
- **E. YouTube sin conteo de comentarios en el riel.** El feed
  (TubeHaus) no lo trae. Si el documento de watch lo trae
  (`counts.comments`, decodificado desde esta versión), la
  resolución lo vuelca al ítem; si no, al hacerse un ítem
  actual se pide el conteo al endpoint de comentarios — que
  sí devuelve `commentCount` — SOLO de ese ítem, una vez por
  ítem, cacheado en la fuente. Instagram ya lo traía en el
  feed y no cambia.

## v0.1.4 (2026-12-18) — el feed famélico y el puente fuera de casa

Enrique probó la v0.1.3: «Para ti» de Instagram cargó UN
video y «Siguiendo» 3, Actualizar enseñaba lo mismo, la banda
seguía escupiendo «The request timed out.» y la píldora no se
escondía. Y cazó otra: fuera de casa la app moría, porque el
puente vivía en una IP de la LAN. Causas y arreglos:

- **P0. El feed famélico era el SISTEMA, no un síntoma.**
  (1) El anillo de servidos (48 h / 600 pks) tras un día de
  sondeos contenía media cabeza de Meta: casi todo lo «nuevo»
  caía filtrado como ya servido. Ahora su ventana es de **2 h
  / 200 pks** — su trabajo es no repetir dentro de una sesión
  de paginación, no vetar el feed dos días — y si la cabeza
  entera cae filtrada, el colector **cava más profundo en la
  misma respuesta**. (2) El modo rápido se rendía con ≥1 ítem:
  ahora sale pronto solo con un búfer útil (**≥6**); con menos
  y cursor vivo, **sigue recolectando en la misma respuesta**
  hasta el presupuesto entero, y un cuelgue dentro de la fase
  rápida se reintenta con el presupuesto completo en vez de
  rendir la página. (3) Los muros estaban desalineados
  (puente 40/50 s contra cliente 30 s = timeout del cliente
  con su banda): ahora presupuesto **22 s**, muro exterior
  **25 s**, cliente 30 s — /feed responde siempre en ≤ ~25 s
  (página, parcial con cursor vivo o `throttled`). (4) La app
  se conformaba: si una página trae <6 ítems y hay cursor, el
  modelo pide la siguiente **enseguida** (auto-continuación
  acotada, cortada por un vacío frenado). (5) «Actualizar»
  servía la foto vieja de la SWR: la recarga manual manda
  **`fresh=1`**, el puente lo honra recolectando de verdad y
  actualizando la caché. **Medido** tras desplegar (anillo aún
  con las entradas de la tarde): /feed frío pidiendo 10 →
  **7,8 s, 10 ítems únicos, cursor vivo** (la v0.1.3 midió
  16,3 s y 1 ítem en su frío); `fresh=1` → 12,5 s con **10 de
  10 ítems distintos** de la llamada anterior.
- **El puente fuera de casa.** Publicado como sus hermanos:
  bloque `@igbridge` en el Caddy del CT 208 (tras hermes,
  `reverse_proxy 10.5.6.239:8931`, TLS wildcard por DNS-01 de
  Cloudflare) y registro **A `igbridge.myhosts.work` →
  207.135.137.36** en Cloudflare, idéntico a sousvide/tubehaus
  (DNS público por nombre; en la LAN resuelve por el público
  y entra por hairpin, como sousvide — hermes usa además
  rewrite de AdGuard, igbridge no la necesita). El 8931 no
  sale en claro: fuera solo existe el 443 de Caddy. Y al
  salir a internet, **ningún endpoint responde sin el
  Bearer**: hasta `/health` quedó tras el token. Verificado
  desde fuera de la LAN: con token → **200 `ready`**; sin
  token → **401**. La app estrena URL por defecto
  `https://igbridge.myhosts.work` y **migra sola** la URL
  guardada si es exactamente la vieja de la LAN.
- **P1. Nada de texto crudo de error.** La banda enseñaba
  «No se pudo conectar con el puente. The request timed
  out.»: el `localizedDescription` de URLSession pegado a la
  frase. Ahora cada transporte mapea sus códigos a español de
  la casa (timeout → «Instagram está tardando mucho en
  responder…») y el defecto del modelo es una frase genérica,
  nunca el texto del sistema. Barrido completo: puente,
  sousvide, TubeHaus, login, Ajustes y descargas.
- **P2. La píldora, mecanismo nuevo.** El de v0.1.3 seguía
  sin esconder en el dispositivo. Dos cosas: el estado
  compartido entre pagers (reclamos + un Bool escrito por dos
  vistas) se elimina — el temporizador vive en el
  controlador, lo reinician solo interacciones reales y cada
  bandera tiene UN escritor (la raíz declara la pestaña; la
  vista de Guardados, su pager) — y una causa concreta del
  «resucita solo»: al final de cada bucle el reproductor
  pasa un instante por `.paused` (fin de ítem + seek a cero
  + re-play) y el `setPlaying(false)` viejo re-enseñaba el
  cromo **al instante**, en cada vuelta de un reel de
  7-20 s. La pausa ahora se confirma con **0,7 s de
  gracia**: el parpadeo no re-enseña nada y la pausa de
  verdad enseña el cromo en menos de un segundo.

## v0.1.5 (2026-12-18) — el «Siguiendo» de YouTube sale de la lista propia

Cambio único de la ronda: la lista de canales que agrega el
«Siguiendo» de YouTube ya no sale por defecto de las
suscripciones de sousvide, sino de la lista PROPIA de la casa
— el cruce cuentas de Instagram → canales de YouTube (quién
sigue Enrique de verdad en su consumo de cortos), puntuado en
el servidor y servido como JSON estático en
`shortsdata.myhosts.work` (~500 entradas con su `clase`:
«claro»/«dudoso»/«sin_canal»).

- **Cliente nuevo (`ChannelListClient`)**: descarga el JSON
  con decodificación tolerante (`canal_youtube` y su
  `channel_id` pueden venir nulos o ausentes en las entradas
  sin canal) y se queda con los `channel_id` no vacíos de las
  entradas «claro» y «dudoso», EN EL ORDEN DEL ARCHIVO
  (puntaje descendente) y sin duplicados. Timeout de ~15 s.
- **Caché persistente** en UserDefaults
  (`shortsdataChannelIDs.v1`): si la red responde 200 con
  lista útil, la guarda y la devuelve; si la red falla, se
  devuelve la caché; solo sin red útil NI caché la
  resolución devuelve nil.
- **Respaldo intacto**: con nil, `followingPage` cae al
  comportamiento de siempre — los ids de
  `client.subscriptions()` de sousvide, propagando su error
  si eso también falla. El resto de la agregación no cambia:
  tandas de 6 canales, cursores por canal, mezcla por fecha.
  Y el reparto tampoco: sousvide sigue siendo la cuenta de
  reproducción, «me gusta», guardar y comentarios; la lista
  propia solo decide QUÉ canales se agregan y no se escribe
  nada en sousvide con ella.

## v0.1.6 (2026-12-18) — la reproducción de YouTube pasa a TubeHaus HLS

Cambio único de la ronda: ver un short de YouTube ya no sale
del HLS de sousvide, sino del HLS de TubeHaus. Lo midió
Hermes en el servidor sobre 60 shorts: **sousvide solo
reproduce el 12 %** — en el resto su librería youtubei.js
devuelve «No playable direct formats (SABR or DRM)» — y
**TubeHaus sirve el 98 % de esos mismos vídeos**. La
evaluación del «Paso 0» (TubeHaus = solo MP4 progresivo o
DASH) quedó vieja: el CT 219 tiene hoy una ruta HLS nativa.

- **La URL**: `GET /api/p/hls/<videoId>.m3u8` de TubeHaus —
  lista maestra HLS para AVPlayer (H.264/AAC, 360p–1080p),
  con el audio original y los doblajes como grupos del
  manifiesto; los segmentos SABR los resuelve el propio
  servidor, transparente para la app. La autenticación es el
  MISMO `Authorization: Bearer` del emparejamiento que la app
  ya usa para el motor de descubrimiento: la cabecera viaja
  en las opciones del `AVURLAsset` (la clave
  `AVURLAssetHTTPHeaderFieldsKey` va como literal de cadena:
  no es una constante pública del SDK), así que AVPlayer la
  manda en la lista y en cada segmento, y también en la
  lectura del manifiesto con la que el pool elige el audio
  ORIGINAL (el mecanismo portado de sousvide v0.2.1 no
  cambia: `acont=original` manda).
- **La cadena de respaldo**: peldaño 0 = TubeHaus HLS;
  peldaños 1+ = la escalera de sousvide v0.2.1 DESPLAZADA
  (su intento 0 es aquí el 1: AirPlay → manifiesto →
  re-resolución HLS → re-resolución SABR → progresivo). Si
  TubeHaus no está vinculado (sin token), el peldaño 0 es
  directamente el 0 de sousvide, como siempre. Entre ambos
  caminos la cobertura medida es ~99 %.
- **El detalle no cambia de sitio**: conteos, «me gusta»,
  avatar y @ del canal siguen saliendo del documento de
  watch de sousvide, que en el peldaño 0 se pide en mejor
  esfuerzo y sin bloquear el arranque (si falla, el short
  suena igual). Sousvide sigue siendo la cuenta de «me
  gusta», «Ver más tarde» y comentarios. Instagram no se
  toca: el puente sigue apagado por decisión previa.

## v0.1.8 (2026-12-18) — calidad máxima forzada en el HLS de YouTube

Cambio único de la ronda: la fijación de calidad en la
reproducción de YouTube. Medido por Hermes contra TubeHaus
(5 shorts): 2/5 ofrecen 1080p H.264 (uno 1080p60), 2/5
tienen techo 720p en H.264 (YouTube reserva su 1080p a
VP9/AV1, intocable para AVPlayer) y 1/5 falló. El problema
no era el techo, sino el ABR: cuando el 1080p SÍ está en el
maestro HLS, AVPlayer elige por ancho de banda estimado y
suele quedarse por debajo — la app no le pedía el máximo
(sin `preferredPeakBitRate` en ninguna parte). Ahora:

- **Peldaño 0 (TubeHaus HLS) y respaldo HLS de sousvide**
  (AirPlay y manifiesto, también en las re-resoluciones):
  `ResolvedPlayback.forceMaximumQuality` marca esas rutas
  y el pool fija en el `AVPlayerItem`
  `preferredPeakBitRate = 0` (sin límite) y
  `preferredMaximumResolution` a la rendición MÁS ALTA que
  ofrezca el manifiesto maestro de ese video — leída de
  sus `#EXT-X-STREAM-INF` en la MISMA lectura por rango
  que ya elegía el audio original (`acont=original`), y
  aplicada al ítem en cuanto esa lectura llega.
- **Sin lectura de manifiesto** (falla, no es HLS o no
  declara variantes): la fijación vale igual con el
  sin-tope — `preferredMaximumResolution = .zero` y pico
  ilimitado — desde la instalación del ítem.
- **El resto, intacto**: el progresivo de sousvide (MP4)
  no se marca y sigue con la preferencia de formato de
  siempre; la mezcla del «Siguiendo» v0.1.7, la lista
  shortsdata, la cadena TubeHaus→sousvide, likes/
  comentarios en sousvide, el audio ORIGINAL e Instagram
  quedan exactamente como estaban.

## v0.1.14 (2026-12-28) — reels distintos por dispositivo y refresco real

- **Rotación persistida en el puente:** cada `GET /feed?fresh=1` (apertura de la app, cambio de dispositivo, pull-to-refresh) sirve el siguiente tramo de 10 reels de una rotación guardada en `state.json` (`cursor`, buffer y anillo de vistos), pidiendo páginas nuevas a Instagram solo cuando hace falta. Cambiar de iPhone a iPad ya no repite los mismos 30 reels.
- **Scroll infinito:** el `next_cursor` del feed rotado es `"next"`; al llegar al final la app pide `GET /feed?cursor=next` y recibe el siguiente tramo (10 reels), manteniendo vivo el mismo proxy/cadencia/topes/hard-stop.
- **Pull-to-refresh real en Instagram:** `ShortsFeedModel.refresh()` reemplaza la lista por el tramo nuevo en vez de prependear sobre los mismos; al deslizar para actualizar cambian los reels.
- **Compatibilidad:** las rutas antiguas (`/feed` sin parámetros y `/feed?cursor=<cursor IG>`) siguen respondiendo igual para versiones anteriores.
- **Versión 0.1.14 (build 15).**

## v0.1.13 (2026-12-28) — comentarios rápidos, seguir canales y navegación en el riel derecho

- **Comentarios más rápidos:** el puente usa un espaciado interactivo corto (~1,5 s + jitter ≤0,9 s) para gestos de la app, no re-verifica el proxy si se verificó hace <60 s y cachea cada página de comentarios 15 min; la app además cachea en memoria 2 min por reel/página. La primera apertura queda ~2 s y las siguientes son instantáneas.
- **Seguir/dejar de seguir canales en Instagram:** `POST /follow` en PuenteReels (mutaciones allowlisted `usePolarisFollowMutation` / `...UnfollowMutation`) y `InstagramShortsSource.supportsFollow = true`; vuelve el botón Seguir/Siguiendo del pie, usando el `id` del autor y `author.following` del feed; la caché del puente se actualiza al confirmar.
- **Adiós barra inferior:** `RootView` ya no usa `TabView`/barra de pestañas. Los botones **Para ti / Siguiendo / Ajustes** (y Buscar/Guardados en YouTube) pasan al riel derecho del pager, con el mismo fundido del cromo a los ~3 s. En pantallas sin pager (Ajustes/Buscar/Guardados) hay un riel lateral compacto para volver.
- **Contrato del feed:** `author` añade `id`, `avatar_url` y `following`; el cliente tolera que falten en cachés antiguas.
- **Versión 0.1.13 (build 14).**

## v0.1.12 (2026-12-28) — likes, comentarios y scroll infinito en Instagram

- **Like real en Instagram:** `BridgeClient.setLiked(id:liked:)` llama a `POST /like` de PuenteReels (mutación like/unlike autorizada en el puente). El corazón del riel vuelve a aparecer en Instagram (`supportsLikes = true`). Doble toque en **cualquier punto** de la pantalla = me gusta (ya no salta ±10 s por tercios; se mantiene el sostenido 2× para acelerar y el toque simple para pausar).
- **Comentarios legibles:** `GET /comments?id=<pk>&cursor=` en PuenteReels (GraphQL de comentarios con paginación) y `InstagramShortsSource.comments(_:cursor:)`; la hoja de comentarios ya lista autores, texto, likes y antigüedad, sin publicar (solo lectura). El número de comentarios sale de `comment_count` del feed.
- **Scroll infinito en directo (sin cachear cientos):** `/feed` devuelve los primeros ~20 reels y un `next_cursor`; al acercarse al final, la app pide `GET /feed?cursor=...` y el puente consulta en ese momento la siguiente página de Instagram (5 reels), con el mismo proxy, cadencia, tope diario y hard-stop. El servidor no descarga los vídeos: solo guarda metadatos/URLs y la app reproduce el MP4 directo del CDN.
- **Secuencia fotograma a fotograma:** al arrastrar la barra de progreso el video se pausa y hace seek continuo con el dedo (se ve cada fotograma); en pausa siguen los botones ±1 fotograma. `ShortPlayerPool.beginScrub/endScrub` pausan y reanudan si estaba sonando.
- **Contrato del feed ampliado:** cada ítem trae `like_count`, `comment_count` y `liked`; el cliente tolera que falten (caché vieja o respuesta antigua).
- **Version 0.1.12 (build 13).**

## v0.1.11 (2026-12-28) — vuelve Instagram con el puente nuevo (PuenteReels, solo lectura)

- **Fuente Instagram restaurada** (`Shorts/Sources/InstagramShortsSource.swift`) contra el puente nuevo del CT 232: `GET /feed` con Bearer token, contrato `schema_version: 1` (video_url, cover_url, author, caption, permalink, duration_seconds, published_at). Sin like/comentarios/seguir/guardar: la interfaz oculta esos botones mediante `supportsLikes/supportsComments/supportsFollow/supportsSaving` del protocolo `ShortSource`; en Instagram quedan Para ti, Siguiendo, Ajustes, Compartir, Descargar y encaje. Buscar y Guardados siguen solo en YouTube.
- **`BridgeClient.swift` reescrito** para PuenteReels: `BridgeSettings` (URL por defecto `https://igbridge.myhosts.work`, token en Keychain), decodificación snake_case de `/status` y `/feed`, errores del puente (`cache_vacia`, `kill_switch`, `no_autorizado`, HTTP/transporte) en español. Sin endpoints de escritura.
- **Selector de fuente** de vuelta en `RootView` (dos burbujas solo con logo, cabecera fija que se auto-oculta con el cromo); al cambiar a Instagram se vuelve a «Para ti» si estaba en Buscar/Guardados. La sección «Instagram (puente)» vuelve a Ajustes con comprobación de estado adaptada al `/status` nuevo (caché, sesión caída, kill-switch).
- **Escalera de reproducción:** intento 0 usa el MP4 directo del feed; si falla, el intento 1 relee `/feed` por si la URL firmada del CDN se renovó. `progressiveDownloadURL` usa el MP4 directo; `published_at` se parsea a `Date`.
- **YouTube intacto** (TubeHaus→sousvide, HLS máxima calidad, audio original, mezcla del Siguiendo, aprendizaje, búsqueda, guardados, likes/comentarios). `ShortsFeedModel` recupera el agotado tras la primera página también en el «Para ti» de Instagram (feed finito) y el mapeo de `BridgeError`.
- **Infra:** Caddy del CT 208 publica `https://igbridge.myhosts.work` → `10.5.6.244:8787` (DNS A creado en Cloudflare); el puente sigue siendo de solo lectura y con token.

## v0.1.10 (2026-12-19) — fuera Instagram: la app queda solo con YouTube

La ronda de la limpieza: el puente de Instagram (CT 225) lleva
apagado desde el 2026-12-18 y su servidor se borra, así que la
app pierde TODA la fuente de Instagram y queda solo con
YouTube, por orden de Enrique. Una sola build, sin tocar el
comportamiento de YouTube.

- **Borrados enteros**: `InstagramShortsSource.swift` (la
  fuente completa, con su anillo de servidos y su caché de
  guardados) y `BridgeClient.swift` (`BridgeClient` +
  `BridgeSettings` + `BridgeError`: la URL del puente en
  UserDefaults y su Bearer en el Keychain).
- **RootView**: fuera `@State instagram`, fuera el selector de
  fuente flotante (las dos burbujas) y el `@AppStorage`
  `activeSourceID`; la raíz usa siempre la fuente de YouTube.
  Pestañas finales: Para ti / Siguiendo / Buscar / Guardados /
  Ajustes (Buscar ya es permanente). El cromo auto-ocultable y
  el toast de descargas se quedan.
- **SettingsView**: fuera la `BridgeSection` entera y la parte
  de Instagram de la nota «Acerca de» (quedan TubeHaus y
  sousvide). El ajuste «Restablecer aprendizaje» se queda
  FUNCIONAL y sus textos de la semilla NO cambian ni una letra.
- **ShortsFeedModel**: las condiciones `source.id ==
  "instagram"` se simplifican a la semántica de YouTube (en
  «Para ti» un `nextCursor` nil NO agota porque TubeHaus
  remuestrea; en Siguiendo/Buscar/Guardados sí agota), fuera el
  caso `BridgeError` del mapeo de errores y fuera el mecanismo
  `throttled`/`emptyIsThrottled`, que solo fijaba el puente
  (YouTube nunca lo activaba: su comportamiento observable es
  idéntico). El estado vacío «Instagram está tardando…» del
  pager desaparece con él.
- **ShortSource y el resto**: comentarios reescritos sin
  referencias a Instagram ni al puente; el protocolo queda
  funcionalmente igual para YouTube. `project.yml`: el permiso
  de Fotos ya no menciona reels.
- **Se queda intacto**: «Para ti» y «Siguiendo» de
  v0.1.6–v0.1.9 completos (TubeHaus→sousvide, calidad máxima,
  audio original, mezcla, aprendizaje por canal y temas,
  Buscar en cuadrícula, likes/guardar/comentarios vía
  sousvide), la lista de canales (ChannelListClient/shortsdata)
  y la SEMILLA de afinidad con su campo `puntaje` — su origen
  en el historial sigue documentado en `AffinityStore` y
  `ChannelListClient`, y es lo único que aún nombra a Instagram
  en el código, junto a los textos del restablecer en Ajustes.

## v0.1.9 (2026-12-18) — aprendizaje local de gustos (canal + temas), semilla de Instagram y Buscar en cuadrícula

La ronda del aprendizaje: la app aprende en el propio
dispositivo qué le gusta a Enrique y lo usa para mezclar el
«Siguiendo» y ordenar el «Para ti» de YouTube. Todo local
(UserDefaults); ningún servidor se entera de estas
puntuaciones, y la fuente de Instagram queda intacta (no
registra señales ni se reordena con ellas).

- **AffinityStore (nuevo, `Shorts/Core/`)**: puntuación por
  `channel_id` y por TEMA, cada una en [−10, +10] con la
  fecha de su última señal. Al leer se aplica decaimiento
  exponencial con vida media de ~14 días (lo reciente pesa
  más; lo viejo se apaga solo). Sin datos = neutro (0). API:
  `score(channelID)`, `topicScore`, `record(channelID,
  topics, delta)`, `reset()`.
- **Señales** (solo YouTube; se registran cuando la fuente
  confirma la acción): «me gusta» +2 (quitarlo −1, la
  mitad); guardar/«Ver más tarde» +1,5 (quitarlo −0,75);
  al salir de un vídeo (cambio de página o paso a segundo
  plano), ≥90 % visto +1 y bucle completo extra (≥180 %
  sumando bucles) +0,5 más; salto rápido (<2 s sonados o
  <25 % visto) −1; visionado parcial intermedio, 0. Las
  mismas señales alimentan el canal Y los temas del vídeo
  con los mismos pesos.
- **Temas**: se extraen de cada short — hashtags del título
  y palabras significativas del título (más los `tags` de
  TubeHaus cuando vienen) — normalizados (minúsculas, sin
  acentos), fuera palabras vacías ES/EN, tokens de 1–2
  letras y puramente numéricos; máximo 8 por vídeo. La
  puntuación combinada de un vídeo = afinidad de su canal +
  suma de afinidades de sus temas, con la parte de temas
  acotada a ±5 para que un título cargado no eclipse al
  canal.
- **Semilla desde Instagram (arranque NO frío)**: el
  `canales.json` publicado SÍ trae el `puntaje` por entrada
  (likes×3 + guardados×2 + seguido×1 del historial real de
  Instagram; rango 12–475 en el archivo, 12–283 entre los
  canales con `channel_id`). `ChannelListClient` lo
  decodifica de forma aditiva (la resolución de ids no
  cambia) y la semilla se normaliza lineal a [0,5, 9] con
  `0,5 + 8,5 × (puntaje − 12) / (475 − 12)`: el canal más
  querido arranca en afinidad alta (+9) y el menor en
  neutro positivo (+0,5). La semilla se guarda APARTE de
  las puntuaciones vivas y se aplica UNA sola vez (lo que
  el uso ya movió no se re-siembra al arrancar). Los temas
  NO se siembran: la exportación de Instagram no trae
  textos de posts, solo autor y enlace.
- **Efecto en «Siguiendo»** (sobre la mezcla v0.1.7, sin
  romper la regla de nunca dos seguidos del mismo creador
  ni el sin-repetidos de sesión): cada canal se clasifica
  por su afinidad efectiva — alta (≥ +3), neutra (−1…+3 o
  sin datos), baja (−4…−1), muy baja (< −4) — y eso modula
  frecuencia y rebanada: alta entra en cada vuelta con
  rebanada de 4; neutra, como en v0.1.7 (cada vuelta,
  rebanada 4); baja, una de cada 3 vueltas y rebanada de
  2; muy baja, una de cada 6 vueltas y rebanada de 1 (las
  vueltas de baja/muy baja van desfasadas por la posición
  del canal en la lista). Si la modulación dejara una
  página vacía (p. ej. queda un solo canal en vuelta de
  silencio), se sirve sin modular antes que enseñar nada.
  Dentro de la cola de cada canal, los vídeos se sirven
  antes si sus TEMAS gustan (reorden intra-cola estable por
  afinidad de temas al descargar el estante), sin tocar la
  rotación entre canales. **Exploración**: ~20 % de los
  huecos de cada página (uno de cada cinco) se sirve
  prefiriendo un canal neutro o sin datos, para que los
  nuevos puedan ganarse su sitio. Arranque en frío sin
  semilla ni señales: todo neutro y el comportamiento es
  el de v0.1.7.
- **Efecto en «Para ti»**: cada página de candidatos (de
  TubeHaus y del respaldo de sousvide) se reordena de
  forma estable por la puntuación combinada — suben los de
  afinidad positiva, bajan los de negativa — SIN descartar
  ningún vídeo.
- **Ajustes → Aprendizaje**: «Restablecer aprendizaje
  (vuelve a tus gustos de Instagram)» con confirmación:
  borra lo aprendido en la app y vuelve a la SEMILLA (sin
  semilla disponible, a cero/neutro); los temas vuelven a
  cero siempre.
- **Buscar, presentación nueva (patrón Instagram)**: los
  resultados ya no se reproducen solos al buscar. La
  búsqueda enseña una CUADRÍCULA de miniaturas (portada,
  título y autor por celda, con su duración); al tocar una
  se abre el pager vertical de siempre empezando en ese
  vídeo y con el resto de resultados como cola en su
  orden, por la escalera estándar TubeHaus → sousvide con
  calidad máxima y audio original, y con las señales de
  aprendizaje contando como en cualquier reproducción. La
  cuadrícula pagina como antes (pide más al acercarse al
  final, pull-to-refresh recarga) y reenviar el mismo
  término tras un error sí recarga. Estados en español:
  «Sin resultados para…» y error de carga con Reintentar;
  ante el límite transitorio de YouTube sobre sousvide, la
  búsqueda NO reintenta sin filtro contra el servidor
  limitado (antes lo hacía ante cualquier error): el error
  sube tal cual y se enseña su mensaje («YouTube está
  limitando al servidor en este momento…») con su botón de
  reintentar.

## v0.1.7 (2026-12-18) — mezcla real en el «Siguiendo» de YouTube

Cambio único de la ronda: la agregación del «Siguiendo» de
YouTube. Enrique lo cazó en el iPad: la pestaña enseñaba UN
creador al azar y solo vídeos suyos durante decenas de
shorts. Causa: la agregación de v0.1.1–v0.1.6 pedía el
estante entero (30-48 shorts) de una tanda de 6 canales, lo
volcaba a un búfer común y «mezclaba por fecha» — en la
práctica el búfer se drenaba canal a canal y la mezcla no
se percibía. La lista de canales (v0.1.5), la reproducción
(v0.1.6), sousvide e Instagram quedan EXACTAMENTE como
estaban; solo cambia cómo se sirve lo descargado:

- **Colas por canal**: cada estante descargado vive en la
  cola de su canal (con su cursor para pedir el siguiente
  estante cuando la cola se vacía: así se profundiza en un
  canal sin bloquear a los demás).
- **Rebanadas cortas**: por visita se sirven como máximo
  **4 shorts por canal**; el resto del estante espera en su
  cola.
- **Rotación por la lista entera**: un índice de barrido
  persistente recorre los canales en el orden de la lista y
  CONTINÚA donde quedó al pasar de página (no vuelve a los
  primeros 6 canales en cada página); al dar la vuelta sirve
  la siguiente rebanada de cada canal.
- **Intercalado 1 a 1 y regla dura**: dentro de la página los
  shorts salen rotando canal a canal (A, B, C, A, B…) y
  nunca hay dos seguidos del mismo creador — también entre
  páginas, porque el último canal servido se recuerda —
  salvo cuando no queda ningún otro canal con algo que
  servir en toda la lista.
- **Sin repetidos en la sesión**: todo lo descargado pasa
  por el conjunto de vistos de la fuente al entrar en cola.
- **Arranque igual de acotado**: la primera pantalla (24
  shorts = 6 canales × su rebanada de 4) se llena con UNA
  tanda paralela de 6 descargas, como hasta ahora; un canal
  solo se descarga cuando su cola está vacía y le toca
  visita — nada de precargar los ~500 canales.

Verificado por simulación del algoritmo antes de compilar
(estantes falsos de varios tamaños, de 1 a 500 canales):
cero duplicados y cero pares consecutivos del mismo canal
mientras quedara otro canal con vídeos por servir.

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
- **Pestañas**: Para ti, Siguiendo, Buscar y Guardados (estas dos
  solo YouTube) y Ajustes. Selector de fuente (YouTube/Instagram)
  flotando arriba en las pestañas de pager. En Instagram quedan
  Para ti, Siguiendo (mismo feed de PuenteReels) y Ajustes; el riel
  oculta like/comentarios/guardar porque el puente es de solo
  lectura, y mantiene Compartir, Descargar y el modo de encaje.
- **Dúo**: layout adaptativo por geometría real; el video sigue
  llenando desplegado y el riel se mantiene usable.
- Progreso/historial: en YouTube se manda `played: true` al
  asentarse un short (historial de sousvide, como la hermana) y
  NADA de posiciones (un short en bucle no tiene «donde ibas»). En
  Instagram v0.1.11 no hay endpoint de «visto» en PuenteReels: no
  se manda nada.

## Solo su dispositivo puede verificar

- Que el «Para ti» con TubeHaus vinculado enseñe shorts sin
  parar y que el de sousvide (sin vínculo) sea el flojo esperado.
- Un short multidoblaje arrancando en audio original.
- El «me gusta» de un short reflejado en sousvide (lista LL) y el
  Seguir en sus suscripciones de sousvide.
- Instagram v0.1.11: en Ajustes → Instagram (puente), pegar URL y
  token de PuenteReels (CT 232); al cambiar la burbuja a Instagram
  deben cargar los reels de `/feed`, reproducirse desde el MP4
  directo, compartirse y descargarse, sin like/comentarios/guardar
  (botones ocultos). Buscar y Guardados no aparecen en Instagram.
- El llenado estilo X en un short horizontal (recorte) y el modo
  Encajar con su fondo borroso.
- v0.1.1 (interacción, todo lo que un CI no puede tocar): el
  scrub de la barra y su burbuja de tiempo; el doble toque por
  tercios (que el central siga siendo «me gusta» y los laterales
  no disparen pausa); el sostenido 2× (que no deje la velocidad
  puesta al soltar ni al cambiar de short); los botones de
  fotograma en pausa (en HLS sin búfer pueden no moverse: es lo
  pedido, sin error); el pellizco de zoom (que el pager no cambie
  de ítem mientras dura y que vuelva suave a 1×); el fundido del
  cromo a los ~3 s y su regla del primer toque; la hoja de
  comentarios a media pantalla con el video sonando; guardar y
  descargar (permiso de Fotos la primera vez) en ambas fuentes;
  la pestaña Guardados abriendo el pager en el ítem tocado.
- v0.1.2 (lo que esta ronda corrige — verificar PRIMERO):
  **el pager vuelve a paginar** deslizando (es EL arreglo);
  deslizar empezando justo tras un pellizco o un sostenido 2×
  también pagina (ningún bloqueo queda enganchado); la barra
  de progreso **sí se arrastra** ahora (área grande, con su
  burbuja de tiempo destino); los botones de fotograma están
  **abajo y pequeños**, solo en pausa, y el fotograma se mueve
  de verdad (seek ±1/fps); el selector YouTube/Instagram va
  **pegado arriba del todo**; con Instagram frenado por Meta,
  el vacío dice «Instagram está tardando…» y Recargar trae los
  reels cuando el freno afloja (no «No hay shorts»).
- v0.1.3 (lo que esta ronda corrige): **Instagram enseña el
  primer reel en segundos**, no en ~1 min (primera apertura
  tras instalar puede tardar un poco más: la caché del puente
  nace vacía); cambiar YouTube→Instagram **ya no pide los
  datos del puente** (en Ajustes se ve «Token guardado» y el
  campo se rellena solo, enmascarado); viendo un video sin
  tocar, **todo el cromo se desvanece a los ~3 s** (píldora,
  selector, riel) y en pausa los botones de fotograma quedan
  **sobre la píldora**, alcanzables; **ninguna alerta modal**
  por lentitud del puente — a lo sumo el estado «Instagram
  está tardando…» en línea o una banda que se va sola; el riel
  de **YouTube enseña el número de comentarios** sin abrir la
  hoja (puede tardar un instante tras asentarse el short: se
  pide solo de ese ítem).
- v0.1.4 (lo que esta ronda corrige): el «Para ti» de
  Instagram **llena la lista** (ya no 1-3 reels) y deslizar
  sigue trayendo nuevos sin repetir la cabeza; **Actualizar
  trae reels distintos** de verdad; la banda de error sale
  **solo en español** (nada de «The request timed out.»);
  **fuera de casa** (datos o otra Wi-Fi) Instagram funciona
  igual que en casa, sin tocar Ajustes (la URL se migró
  sola a igbridge.myhosts.work); y la píldora **se esconde
  a los ~3 s** viendo un reel — también en bucles cortos,
  sin resucitar en cada vuelta — y en pausa vuelve en menos
  de un segundo.
- v0.1.5 (lo que esta ronda cambia): el «Siguiendo» de
  YouTube agrega los canales de la **lista propia** (los de
  sus cuentas de Instagram cruzadas a YouTube), no solo los
  de sus suscripciones — deben aparecer shorts de canales a
  los que NO está suscrito en YouTube pero sí sigue en
  Instagram; sin conexión (o con el servidor de la lista
  caído) el «Siguiendo» sigue cargando igual que antes,
  primero de la caché de la lista y, si nunca se descargó,
  de las suscripciones de sousvide.
- v0.1.6 (lo que esta ronda cambia): los shorts de YouTube
  **suenan casi todos** — la prueba es deslizar el «Para ti»
  y el «Siguiendo» y contar cuántos quedan en error: con la
  medición del servidor deberían ser ~1 de cada 100, no la
  mayoría; un short multidoblaje sigue arrancando en audio
  original; y el «me gusta», el guardado y los comentarios
  se siguen reflejando en sousvide igual que antes.
- v0.1.7 (lo que esta ronda cambia): el «Siguiendo» de
  YouTube **mezcla de verdad** — deslizando deben ir
  saliendo creadores distintos uno tras otro (nunca dos
  shorts seguidos del mismo canal mientras queden otros) y
  al seguir deslizando deben aparecer canales nuevos de la
  lista, no otra vez los mismos seis del principio; ningún
  short se repite en la sesión.
- v0.1.8 (lo que esta ronda cambia): los shorts de
  YouTube se ven **a la máxima calidad que el maestro HLS
  ofrece** en Wi-Fi — un short con 1080p H.264 disponible
  debe arrancar y mantenerse en 1080p, no quedarse en
  720p o menos por el ABR; los de techo 720p en H.264 se
  siguen viendo a 720p (su 1080p es VP9/AV1 y AVPlayer no
  puede con él: no es un fallo de la app).
- v0.1.9 (lo que esta ronda cambia): el «Siguiendo» de
  YouTube **sale ya mezclado con tus gustos de Instagram**
  (los canales que más te gustaban allí salen más y con
  más shorts por visita) y sigue aprendiendo en el
  teléfono: da «me gusta», guarda y deja terminar los
  shorts de un canal y debe salir aún más; salta rápido
  varios de otro y debe espaciarse hasta casi desaparecer
  (sin llegar a cero: reaparece de vez en cuando). En
  Ajustes → Aprendizaje, «Restablecer aprendizaje» vuelve
  a la semilla de Instagram. Y **Buscar ya no reproduce
  solo**: enseña la cuadrícula de resultados y el vídeo
  que tocas abre el pager con los demás detrás.
