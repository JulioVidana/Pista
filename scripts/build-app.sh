#!/bin/bash
# Compila "dist/Pista.app". Con --install también la copia a /Applications.
# El icono necesita Xcode 26 o posterior, que incluye actool con soporte para documentos .icon.
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "Error: $1" >&2; exit 1; }

[[ "$(uname -m)" == arm64 ]] || fail "Pista necesita un Mac con Apple Silicon."

version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
app="dist/Pista.app"
if pgrep -qf "$PWD/$app/Contents/MacOS/"; then
  app="dist/$version/Pista.app"
  pgrep -qf "$PWD/$app/Contents/MacOS/" && fail "Pista está abierta. Ciérrala y vuelve a compilar."
  echo "La app está abierta, así que no se reemplaza."
fi

metal="$(./scripts/metal.sh)"
swift build -c release
swift build -c release --package-path Separador

# Se arma aparte y se mueve ya completa: si el Finder la ve a medias, recuerda un icono genérico.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
new="$work/Pista.app"
resources="$new/Contents/Resources"
mkdir -p "$new/Contents/MacOS" "$resources/separador" "$resources/Licencias"
cp "$(swift build -c release --show-bin-path)/Pista" "$new/Contents/MacOS/"
cp Resources/Info.plist "$new/Contents/"
cp Resources/Proyecto.icns "$resources/"
cp THIRD_PARTY.md "$resources/Licencias/"
cp Separador/Sources/Demucs/LICENSE "$resources/Licencias/Demucs.txt"
checkouts="Separador/.build/checkouts"
cp "$checkouts/mlx-swift/LICENSE" "$resources/Licencias/MLX.txt"
cp "$checkouts/mlx-swift/ACKNOWLEDGMENTS.md" "$resources/Licencias/MLX - reconocimientos.md"
cp "$checkouts/mlx-swift/Source/Cmlx/metal-cpp/LICENSE.txt" "$resources/Licencias/metal-cpp.txt"
cp "$checkouts/mlx-swift/Source/Cmlx/fmt/LICENSE" "$resources/Licencias/fmt.txt"
cp "$checkouts/mlx-swift/Source/Cmlx/json/LICENSE.MIT" "$resources/Licencias/JSON for Modern C++.txt"
cp "$checkouts/swift-numerics/LICENSE.txt" "$resources/Licencias/Swift Numerics.txt"
# MLX busca sus funciones de Metal junto al programa.
cp "$(swift build -c release --package-path Separador --show-bin-path)/pista-separador" "$metal" "$resources/separador/"

xcrun actool Resources/AppIcon.icon --compile "$resources" --app-icon AppIcon \
  --platform macosx --minimum-deployment-target 14.0 --errors --warnings \
  --output-partial-info-plist "$work/icon.plist" --output-format human-readable-text > "$work/icon.log" 2>&1 \
  || { cat "$work/icon.log" >&2; fail "no se pudo compilar el icono."; }
for file in Assets.car AppIcon.icns; do
  [[ -s "$resources/$file" ]] || { cat "$work/icon.log" >&2; fail "falta $file: el icono no se generó."; }
done

codesign --force --sign - "$resources/separador/pista-separador"
codesign --force --sign - "$new"
mkdir -p "$(dirname "$app")"
rm -rf "$app"
mv "$new" "$app"
touch "$app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app"
echo "Lista: $PWD/$app"

if [[ "${1:-}" == "--install" ]]; then
  pgrep -qf "/Applications/Pista.app/Contents/MacOS/" && fail "Pista está abierta en Aplicaciones. Ciérrala para instalarla."
  rm -rf "/Applications/Pista.app"
  cp -R "$app" /Applications/
  echo "Instalada en /Applications"
fi
