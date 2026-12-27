# Pista

App nativa para Mac que descarga el audio de un enlace, lo corta en canciones y separa cada una en voz, batería, bajo y lo demás.

![Una canción separada en cuatro pistas](docs/imagenes/separar.png)

- **Descargar:** pega uno o varios enlaces y guarda solo el audio, en M4A, MP3 o WAV.
- **Cortar:** divide una grabación larga en canciones, ponles nombre y déjalas al mismo volumen.
- **Separar:** saca la voz o la batería, mezcla las pistas y expórtalas. Todo se calcula en tu Mac.

## Requisitos

- Mac con Apple Silicon y macOS 14 o posterior. Solo se ha probado en un M1 Pro con 16 GB y macOS 26.
- Para compilar: Xcode 26 o posterior.
- Separar usa unos 3.6 GB de memoria mientras trabaja.

## Compilar

```bash
git clone https://github.com/JulioVidana/Pista.git
cd Pista
./scripts/build-app.sh
```

La app queda en `dist/Pista.app`. Con `--install` también se copia a Aplicaciones. La primera compilación tarda varios minutos porque incluye [MLX](https://github.com/ml-explore/mlx), y baja unos 39 MB de funciones de Metal ya compiladas.

La app se firma solo de forma local. Si la pasas a otra Mac, macOS va a pedir que confirmes que quieres abrirla.

Las pruebas se corren con `swift test`.

## Uso

### Descargar

Pega el enlace y elige el formato. M4A guarda el audio original sin volver a comprimirlo cuando el sitio lo ofrece. Cada descarga terminada se puede llevar a Cortar o a Separar.

![Lista de descargas](docs/imagenes/descargar.png)

### Cortar

![Una grabación dividida en tres canciones](docs/imagenes/cortar.png)

- **Dividir:** los capítulos del video se vuelven canciones. Sin capítulos, los audios de más de 7 minutos se dividen por pausas y cambios de sonido; en Ajustes se puede apagar. También puedes pegar una lista con tiempos y nombres, o dividir a mano con Tijeras (B).
- **Ajustar:** arrastra las orillas de cada canción y los puntos blancos de entrada y salida gradual.
- **Emparejar:** todas quedan al mismo volumen percibido (LUFS, norma EBU R128), sin que el pico pase de −1.2 dBFS. «Original» y «Resultado» se comparan al instante.
- **Separar en pistas:** manda a Separar solo la canción elegida.

Todo se guarda solo y vuelve al abrir la app. Con ⌘S el trabajo se vuelve un proyecto `.pista`, que apunta a los audios sin copiarlos y conserva las últimas 5 versiones.

### Separar

1. Elige una canción de Cortar, una descarga o un archivo.
2. Elige en cuántas pistas: voz e instrumental, 4 (voz, batería, bajo y otros) o 6 (con guitarra y piano). La de 6 es experimental y el piano sale peor.
3. Mezcla: volumen, silencio (M) y solo (S) en cada pista, o un clic en «Sin voz», «Sin batería», «Solo batería» o «Solo voz». Arrastra sobre los tiempos para repetir una parte.
4. Exporta la mezcla o todas las pistas, o lleva la mezcla a Cortar.

Las pistas exportadas conservan su nivel: juntas vuelven a sonar como la canción. En un M1 Pro, una canción de tres minutos y medio tarda unos 20 segundos ([mediciones](docs/rendimiento.md)).

La primera vez hay que descargar el modelo: 168 MB para 4 pistas o 110 MB para 6. Se borran desde Ajustes. **Lee antes [el aviso sobre los modelos](#los-modelos-de-separación).**

### Teclas

| Tecla | Cortar | Separar |
| --- | --- | --- |
| Espacio | Reproducir o pausar | Reproducir o pausar |
| X | Original o resultado | Mezcla u original |
| C | Repetir la canción | Repetir |
| ← → (con ⇧, 1 s) | Mover la línea 0.1 s | Mover la línea 0.1 s |
| B | Tijeras: cada clic divide | |
| S | Dividir en la línea | |
| Z | Ver la canción elegida | |
| 1 a 6 | | Solo de esa pista |
| ⌘J | Unir con la anterior | |
| ⌘Z, ⇧⌘Z | Deshacer, rehacer | |
| ⌘+, ⌘−, ⌘0 | Acercar, alejar, ver todo | Acercar, alejar, ver todo |

⌘1, ⌘2 y ⌘3 cambian de sección. La lista completa está en Ayuda › Atajos de teclado.

## Privacidad

El audio no sale de tu Mac. La app no tiene cuentas, anuncios ni estadísticas. Solo usa la red para:

- leer los enlaces que pegas y mostrar sus miniaturas;
- bajar yt-dlp, FFmpeg y Deno la primera vez, y buscar una versión nueva de yt-dlp una vez al día;
- bajar un modelo de separación cuando lo pides.

De todos los programas y modelos se comprueba el SHA-256.

## Dónde queda todo

| Qué | Dónde |
| --- | --- |
| Descargas, proyectos y exportaciones | `Documentos/Pista`, o la carpeta que elijas en Ajustes |
| Trabajo actual, versiones, herramientas, modelos y pistas separadas | `~/Library/Application Support/Pista` |
| Análisis de las ondas, que se puede borrar | `~/Library/Caches/io.github.juliovidana.pista` |

Hasta la versión 1.5 la app se llamaba «Descarga Audio». Al abrirse por primera vez, Pista copia el trabajo y las preferencias de esa versión y sigue usando su carpeta de Documentos. Lo anterior no se borra, y los proyectos `.descargaaudio` se siguen abriendo.

## Cómo está hecha

| Carpeta | Contenido |
| --- | --- |
| `Sources/Pista` | La app: SwiftUI, con las ondas y los medidores en AppKit |
| `Sources/PistaCore` | Lo que no depende de la interfaz: cortes, volumen, mezcla, proyectos |
| `Separador` | Programa aparte que separa las pistas en la GPU con MLX |
| `Tests` | Pruebas de `PistaCore` |
| `Resources` | Icono e Info.plist |
| `scripts` | Compilar la app, medir su rendimiento y dibujar el icono de los proyectos |

El separador es otro proceso para poder cancelarlo en cualquier momento, para que toda su memoria se libere al terminar y para que un error de la GPU no cierre la app.

`./scripts/bench.sh <audio>…` mide el rendimiento sin tocar tus datos. Para probar la app con otra carpeta de datos, ábrela con `-datos <carpeta>`.

## Límites

- No descarga contenido con DRM, como el de Netflix o Spotify.
- Los sitios cambian: si una descarga falla, busca una actualización en Ajustes.
- Separar no es perfecto. Pueden quedar restos de un instrumento en la pista de otro.
- Cuerpo, Brillo y Compresión no recuperan detalle que el audio ya perdió.
- La interfaz solo está en español.

## Los modelos de separación

El código de [Demucs](https://github.com/adefossez/demucs) tiene licencia MIT, pero sus modelos entrenados no: [su autor explica](https://github.com/facebookresearch/demucs/issues/327#issuecomment-1134828611) que se ofrecen solo para fines científicos. No están en este repositorio ni dentro de la app. Se descargan solo si pides separar una canción, y la app lo avisa antes.

## Uso responsable

Usa Pista con audio que tengas derecho a descargar y modificar. Respeta los derechos de autor y las condiciones de cada sitio.

## Créditos

Pista funciona gracias a [yt-dlp](https://github.com/yt-dlp/yt-dlp), [FFmpeg](https://ffmpeg.org), [Deno](https://deno.com), [Demucs](https://github.com/adefossez/demucs), [demucs-mlx-swift](https://github.com/ssmall256/demucs-mlx-swift) y [MLX](https://github.com/ml-explore/mlx). Sus licencias están en [THIRD_PARTY.md](THIRD_PARTY.md).

El sonido de las imágenes de este documento es sintético.
