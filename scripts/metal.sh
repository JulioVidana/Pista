#!/bin/bash
# Consigue mlx.metallib, las funciones de Metal que usa MLX, y escribe su ruta.
# Compilarlas pide el Metal Toolchain de Xcode, que se instala aparte. Aquí se usan las que publica el propio MLX en PyPI,
# de la misma versión que mlx-swift 0.31.4 (MLX 0.31.1), y se comprueba su SHA-256.
set -euo pipefail
cd "$(dirname "$0")/.."

wheel="mlx_metal-0.31.1-py3-none-macosx_14_0_arm64.whl"
url="https://files.pythonhosted.org/packages/39/66/2313497fdbc7fbadf8e026c09366e3f049f9114e65ca4edc23cdb8699186/$wheel"
sha="70741174131dbf7fdd479cb730e06e08c358eac3bf7905d9e884e7960cfdd5b8"
folder=".build/metal/0.31.1"
file="$PWD/$folder/mlx.metallib"

if [[ ! -s "$file" ]]; then
  mkdir -p "$folder"
  echo "Descargando las funciones de Metal de MLX (39 MB)…" >&2
  curl --fail --silent --show-error --location --output "$folder/$wheel" "$url"
  echo "$sha  $folder/$wheel" | shasum -a 256 --check --quiet >&2 || { rm -f "$folder/$wheel"; echo "Error: la descarga no coincide con su SHA-256." >&2; exit 1; }
  unzip -oqj "$folder/$wheel" mlx/lib/mlx.metallib -d "$folder/nuevo"
  mv "$folder/nuevo/mlx.metallib" "$file"
  rm -rf "$folder/nuevo" "$folder/$wheel"
fi
echo "$file"
