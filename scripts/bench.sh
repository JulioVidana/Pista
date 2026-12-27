#!/bin/bash
# Mide el rendimiento. Uso: ./scripts/bench.sh [audio…]
# Sin audios usa tres sintéticos: 5 minutos, 1 hora y 3 horas. Guarda los números en dist/medicion.json.
# Trabaja en una carpeta temporal, con el volumen en cero, y no toca tus proyectos ni tu avance.
# Abre una ventana unos dos minutos: no la tapes, o macOS dejará de dibujarla.
set -euo pipefail
cd "$(dirname "$0")/.."
tools="$HOME/Library/Application Support/Pista/tools"
[[ -x "$tools/ffmpeg" ]] || { echo "Abre la app una vez para que instale ffmpeg." >&2; exit 1; }

# En otra carpeta, para que la app normal no lleve las pruebas.
build=(swift build -c release -Xswiftc -DMEDICION --scratch-path .build/medicion)
"${build[@]}"
binary="$("${build[@]}" --show-bin-path)/Pista"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/datos" dist

files=("$@")
if [[ ${#files[@]} -eq 0 ]]; then
  "$tools/ffmpeg" -v error -f lavfi -i "aevalsrc='0.25*sin(2*PI*(220+110*floor(mod(t\,300)/60))*t)*(0.4+0.6*exp(-6*mod(t\,0.5)))':s=44100:d=300" \
    -af "afade=t=in:d=2,afade=t=out:st=296:d=3" -ac 2 -c:a aac_at -b:a 192k "$work/5min.m4a"
  "$tools/ffmpeg" -v error -stream_loop 11 -i "$work/5min.m4a" -c copy "$work/1h.m4a"
  "$tools/ffmpeg" -v error -stream_loop 35 -i "$work/5min.m4a" -c copy "$work/3h.m4a"
  files=("$work/5min.m4a" "$work/1h.m4a" "$work/3h.m4a")
fi
"$binary" --medir "$PWD/dist/medicion.json" "$tools" "$work/datos" "${files[@]}" -datos "$work/datos"
