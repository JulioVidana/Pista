# Rendimiento

Medido en un MacBook Pro M1 Pro (16 GB) con macOS 26.

## Separar pistas (2.0)

| | 4 pistas | 6 pistas |
| --- | ---: | ---: |
| Canción de 3:30, de principio a fin | 21 s | 17 s |
| Audio de 27 min, solo la separación | 1 min 47 s | sin medir |
| Memoria más alta del separador, 3:30 / 27 min | 3.5 / 3.6 GB | 3.1 GB / sin medir |
| Diferencia entre la suma de las pistas y la canción | −143 dB | |

- **Suma:** lo que el modelo no asigna a ninguna pista va a «Otros», así que juntas son la canción.
- **Memoria:** el audio se separa en bloques de 60 s con fundidos entre ellos, por eso no crece con la duración. Es de un proceso aparte y se libera al terminar.
- **La app mientras separa:** la espera más larga de la interfaz fue de 50 ms.
- **Mezclador:** con cuatro pistas sonando usa un 11 % de un núcleo, y casi nada en pausa.

## Edición (1.4 a 2.0)

Medido con `scripts/bench.sh`, compilación release, ventana de 1728×1050. Los audios: uno real de 27 min (16 canciones) y dos sintéticos de 1 h y 3 h. Para medir el dibujo se cortan en 60 canciones.

| | 1.4 | 1.5 | Meta |
| --- | ---: | ---: | --- |
| Arranque hasta ver la ventana (mediana de 6) | 0.34 s | 0.35 s | < 1 s |
| Abrir 27 min, primera vez | 2.95 s | 1.10 s | |
| Abrir 1 h, primera vez | 6.06 s | 1.70 s | |
| Abrir 3 h, primera vez | 17.69 s | 4.69 s | |
| Reabrir 27 min / 1 h / 3 h | 2.54 / 6.11 / 17.75 s | 0.20 / 0.21 / 0.20 s | casi al instante |
| Procesador en reposo | 0.02 % | 0.03 % | ~0 % |
| Procesador sonando | 25.3 % | 5 a 8 % | < 10 % de un núcleo |
| Procesador sonando, ventana oculta | 26.8 % | 1.3 % | |
| Mover la línea, p95 (27 min / 1 h / 3 h) | 8.1 / 7.1 / 7.5 ms | 3.1 / 2.2 / 2.3 ms | < 8 ms |
| Acercar, p95 | 11.7 / 13.1 / 17.2 ms | 6.4 / 7.2 / 3.3 ms | < 8 ms |
| Desplazar, p95 | 10.3 / 11.2 / 13.6 ms | 7.5 / 7.5 / 7.3 ms | < 8 ms |
| Arrastrar una orilla, p95 | 31.8 / 32.6 / 36.1 ms | 5.5 / 5.7 / 4.5 ms | < 8 ms |
| Mover la línea de la herramienta Tijeras, p95 (1.5.1, 27 min) | no existía | 1.7 ms | < 8 ms |
| Escribir un nombre, p95 | sin medir | 10.9 / 10.3 / 11.4 ms | < 8 ms, **no se cumple** |
| Preparar «Resultado» de una canción | 2.03 s | 1.44 s | |
| Exportar 16 canciones en WAV | 16.8 s | 10.6 s | |
| Espera más larga de la interfaz al exportar | 47 ms | 32 ms | |
| Tamaño de la app | 4.6 MB | 5.8 MB | |
| Memoria con el audio de 27 min abierto | 107 MB | 113 MB | |
| Memoria tras abrir y cerrar 6 veces | 52 MB | 119 a 133 MB | que no crezca |

## 1.5.1 y 2.0

Las dos versiones con el mismo audio de 27 min, una después de la otra. No cambió nada de forma apreciable.

| | 1.5.1 | 2.0 |
| --- | ---: | ---: |
| Abrir, primera vez / otra vez | 1.04 / 0.21 s | 1.11 / 0.21 s |
| Acercar, p95 | 6.4 ms | 5.9 ms |
| Desplazar, p95 | 6.6 ms | 5.7 ms |
| Arrastrar una orilla, p95 | 7.0 ms | 6.7 ms |
| Escribir un nombre, p95 (meta: 8 ms, **no se cumple**) | 10.9 ms | 11.8 ms |
| Procesador en reposo / sonando | 0.03 / 8.2 % | 0.05 / 6.7 % |
| Exportar 16 canciones en WAV | 14.4 s | 14.1 s |
| Memoria con el audio abierto | 117 MB | 121 MB |

La app pasó de 6 a 136 MB. Casi todo es `mlx.metallib`, las funciones de Metal que usa la separación.

## Notas

- **Memoria:** usa más que la 1.4 con el editor vacío, sobre todo por la pantalla de inicio con sus tarjetas de «Recientes». Sube unos 1.5 MB por trabajo sin nombre mientras la lista se llena (20 como máximo) y después se queda en unos 120 MB: comprobado con 16 ciclos más. `leaks` encuentra 14 KB, en conexiones internas de macOS.
- **Dibujo:** es el tiempo del hilo principal por cambio. No incluye lo que tarda la pantalla en mostrarlo.
- **Procesador:** es el de la app. No incluye el servidor de ventanas de macOS. «Sonando» se midió una vez con la pantalla encendida (5.2 %) y dos con la pantalla bloqueada (7.1 y 8.3 %).
- **Mismo resultado que la 1.4:** los 15 cortes del audio de 27 min son iguales y las 16 canciones exportadas son idénticas bit a bit.

## Qué lo hizo más ligero

- La onda, el reloj y los medidores se dibujan con AppKit. Antes SwiftUI volvía a acomodar toda la ventana en cada cuadro.
- Los M4A, MP4 y WAV largos se leen en varias partes a la vez.
- El análisis de cada audio se guarda (200 MB como máximo) y se reutiliza si el archivo no cambió.
- Mientras se arrastra una orilla, la tabla y los controles esperan a que el puntero se detenga.
- Con la ventana oculta casi no se actualiza nada.
