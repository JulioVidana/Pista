# Software de terceros

Qué usa Pista, con qué licencia y si viene dentro de la app o se descarga.

## Dentro de la app

| Componente | Uso | Licencia |
| --- | --- | --- |
| [demucs-mlx-swift](https://github.com/ssmall256/demucs-mlx-swift), copiado con cambios en [Separador/Sources/Demucs](Separador/Sources/Demucs) | Separar pistas | MIT |
| [Demucs](https://github.com/adefossez/demucs), de Meta, en el que se basa el anterior | Separar pistas | MIT |
| [MLX Swift](https://github.com/ml-explore/mlx-swift) 0.31.4 y [MLX](https://github.com/ml-explore/mlx) 0.31.1, de Apple | Cálculo en la GPU | MIT |
| [metal-cpp](https://developer.apple.com/metal/cpp/), dentro de MLX | Acceso a Metal | Apache 2.0 |
| [fmt](https://github.com/fmtlib/fmt), dentro de MLX | Texto | MIT, con una excepción |
| [JSON for Modern C++](https://github.com/nlohmann/json), dentro de MLX | JSON | MIT |
| [Swift Numerics](https://github.com/apple/swift-numerics) 1.1.1 | Números | Apache 2.0, con una excepción |

`scripts/build-app.sh` copia estos textos a `Pista.app/Contents/Resources/Licencias`. En este repositorio solo está el código de demucs-mlx-swift; lo demás lo baja Swift Package Manager al compilar, y `mlx.metallib` se baja de PyPI con su SHA-256 comprobado.

## Se descarga al usar la app

No viene en este repositorio ni dentro de la app. Son programas aparte, que la app baja de sus autores y ejecuta.

| Componente | Uso | Licencia |
| --- | --- | --- |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) | Descargar de los sitios | Unlicense; el ejecutable para macOS incluye partes con GPL 3 o posterior |
| [FFmpeg](https://ffmpeg.org), compilado por [ffmpeg-static](https://github.com/eugeneware/ffmpeg-static) b6.1.1 | Leer, medir y convertir audio | GPL 3 o posterior, con partes no libres |
| [Deno](https://github.com/denoland/deno) | Lo necesita yt-dlp para YouTube | MIT |
| [Modelos de Demucs](https://huggingface.co/ssmall256/demucs-mlx), convertidos a MLX | Separar pistas | Sin licencia clara: ver abajo |

**FFmpeg:** esa compilación usa `--enable-gpl --enable-version3 --enable-nonfree`, y ella misma avisa que no se puede redistribuir. No la incluyas en una copia de la app.

## Los modelos entrenados

El código de Demucs es MIT, pero sus modelos no. Su autor, Alexandre Défossez, escribió en [facebookresearch/demucs#327](https://github.com/facebookresearch/demucs/issues/327#issuecomment-1134828611) que se ofrecen solo para fines científicos y que la licencia MIT no los cubre.

Por eso Pista no los incluye: los descarga cuando alguien pide separar una canción, después de decirlo en pantalla. Antes de usar los resultados con otro fin, en especial uno comercial, revisa si puedes hacerlo.
