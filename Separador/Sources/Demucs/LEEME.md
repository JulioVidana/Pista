# Demucs para MLX

Motor de separación, copiado de [ssmall256/demucs-mlx-swift](https://github.com/ssmall256/demucs-mlx-swift), revisión `781a74d927401f2f7ee807343cd7300ff8938d1d`, con licencia MIT ([LICENSE](LICENSE)). Es una versión en Swift y MLX de [Demucs](https://github.com/adefossez/demucs), de Meta.

Cambios respecto al original:

- Se quitó todo lo que usa la red. Los modelos los descarga la app, que comprueba su SHA-256.
- Se quitaron la calibración por equipo, la traza de rendimiento, las variables de entorno y la caché en disco de funciones de Metal.
- Solo quedan los modelos `htdemucs` y `htdemucs_6s`.

El trabajo por bloques, los fundidos y la escritura de las pistas son de este proyecto y están en `Sources/pista-separador`.
