# Performance Optimizer Observation Platform

[![ci](https://github.com/samooth/poop/actions/workflows/ci.yml/badge.svg)](https://github.com/samooth/poop/actions/workflows/ci.yml)

[English](README.md) · Español · [Français](README.fr.md) · [中文](README.zh.md)

Deja de tirar tu rendimiento por el desagüe.

**NOTA** Este es un fork del [poop](https://github.com/andrewrk/poop) de Andrew Kelley.

## Visión general

Esta herramienta de línea de comandos usa `perf_event_open` de Linux / la funcionalidad kperf y
kperfdata de macOS para comparar el rendimiento de varios comandos con una interfaz de terminal
colorida. En otras plataformas (p. ej. Windows) recurre al tiempo de reloj, al tiempo de CPU y a la
memoria máxima, ya que allí los contadores de hardware necesitan un controlador del kernel o ETW.

Si el kernel niega el acceso a los contadores de hardware (contenedores, un `perf_event_paranoid`
restrictivo, una CPU sin esos eventos…), poop imprime un aviso y sigue midiendo con las métricas
restantes.

```
Benchmark 1 (71 runs): /bin/sleep 0.02
  measurement        mean ± σ                       delta
  wall_time          21.4ms ± 85.2us               0%
  user_time           172us ±  412us               0%
  system_time         986us ±  415us               0%
  cpu_time           1.16ms ± 77.9us               0%
  peak_rss           2.35MB ± 3.97KB               0%
  cpu_cycles          550K  ± 77.0K                0%
  instructions        319K  ± 57.3                 0%
  cache_references   24.9K  ±  578                 0%
  cache_misses       8.57K  ±  275                 0%
  branch_misses      4.71K  ±  130                 0%
Benchmark 2 (132 runs): /bin/sleep 0.01
  measurement        mean ± σ                       delta
  wall_time          11.4ms ±  124us               ⚡- 46.7% ±  0.2%
  user_time           396us ±  544us               💩+129.7% ± 84.2%
  system_time         752us ±  538us               ⚡- 23.7% ± 14.6%
  cpu_time           1.15ms ± 95.1us                 -  0.9% ±  2.2%
  peak_rss           2.35MB ± 3.96KB                 -  0.0% ±  0.0%
  cpu_cycles          547K  ± 87.5K                  -  0.6% ±  4.4%
  instructions        319K  ± 83.0                   +  0.0% ±  0.0%
  cache_references   24.9K  ±  726                   -  0.1% ±  0.8%
  cache_misses       8.63K  ±  342                   +  0.7% ±  1.1%
  branch_misses      4.68K  ±  161                   -  0.7% ±  0.9%
```

## Instalación

Hay archivos precompilados para todas las plataformas soportadas en la
[página de releases](https://github.com/samooth/poop/releases): Linux (x86,
x86_64, aarch64, riscv64), macOS (aarch64) y Windows (x86_64). Cada archivo
contiene el binario `poop`, la página man y los READMEs traducidos.

Compilar desde el código con `zig build` instala además la man page y las
completions de shell (ver [Compilar desde el código fuente](#compilar-desde-el-código-fuente)).

## Uso

```
Usage: poop [options] <command1> ... <commandN>

Compares the performance of the provided commands.

Options:
 -d, --duration <ms>    (default: 5000) how long to repeatedly sample each command
 -r, --runs <n>         run each command exactly n times (disables duration-based sampling)
 --min-runs <n>         (default: 3) minimum samples per command
 --max-runs <n>         (default: 10000) maximum samples per command
 -w, --warmup <n>       (default: 0) unmeasured runs before sampling (e.g. to warm caches)
 -P, --parameter-scan <var> <min> <max>
                        benchmark {var} from min to max; repeat to combine parameters
 -D, --parameter-step-size <n>
                        (default: 1) step for --parameter-scan
 -L, --parameter-list <var> <a,b,c>
                        benchmark {var} for each comma-separated value
 --color <when>         (default: auto) color output mode
                            available options: 'auto', 'never', 'ansi'
 --style <type>         (default: auto) output style: 'auto', 'basic', 'full',
                        'nocolor', 'color' or 'none' (no report)
 -f, --allow-failures   (default: false) compare performance if a non-zero exit code is returned
 -i, --ignore-failure[=codes]
                        like -f, or only ignore the comma-separated exit codes
 -n, --command-name <name>
                        label for the commands (once for all, or once per command)
 --output <where>       measured command output: 'null' (default), 'inherit' or a file path
 --show-output          show the measured command output (stdout and stderr)
 --input <where>        measured command input: 'inherit' (default), 'null' or a file path
 --env <NAME=VALUE>     set an environment variable for the measured command
 --export-json <path>   write results as JSON to <path> (rewritten after each benchmark)
 --export-csv <path>    write one CSV row per command and metric
 --export-markdown <path>
                        write a Markdown table of wall-clock results
 --export-asciidoc <path>
                        write an AsciiDoc table of wall-clock results
 --export-orgmode <path>
                        write an org-mode table of wall-clock results
 --setup <cmd>          run cmd once before the runs of each command
 --prepare <cmd>        run cmd before every (warmup and measured) execution
 --conclude <cmd>       run cmd after every (warmup and measured) execution
 --cleanup <cmd>        run cmd once after the runs of each command
                            hooks run through the platform shell, e.g.
                            --prepare 'sync; echo 3 > /proc/sys/vm/drop_caches'
 --list-darwin-events   (Darwin-only) lists available CPU performance counters events
 -h, --help             print this help
 -V, --version          print the version

```

En macOS, dado que hay que recurrir a frameworks privados y hablar directamente con el kernel para
configurar los contadores de CPU, necesitas usar `sudo` y hasta donde sé no hay forma de evitarlo (o
al menos no la he encontrado). Sin embargo, para minimizar el impacto de ejecutar tus comandos con
`sudo`, `poop` hace lo posible por ajustar el uid/gid efectivos a los de tu usuario, de modo que un
comando medido como `zig build-exe hello.zig` produce artefactos como tu usuario y no como root.

Sin `sudo` (o cuando los contadores no están disponibles), poop recurre al
tiempo de reloj, tiempo de CPU y memoria.

## Medición

Las ejecuciones de los distintos comandos se intercalan, así la deriva de
carga o temperatura les afecta por igual. `--duration` mide las ejecuciones
propias de cada comando: el tiempo de los hooks y el dedicado a otros comandos
no cuentan.

## Exportaciones

`--export-json <path>` escribe los resultados de cada benchmark terminado en un documento JSON. El
fichero se reescribe tras cada benchmark, así los resultados de comandos anteriores sobreviven a un
fallo posterior.

```json
{
  "version": 1,
  "results": [
    {
      "command": "zig build-exe hello.zig",
      "argv": ["zig", "build-exe", "hello.zig"],
      "sample_count": 123,
      "measurements": {
        "wall_time": {
          "unit": "nanoseconds",
          "mean": 1234567.8, "std_dev": 34567.8,
          "min": 1200000, "q1": 1220000, "median": 1230000,
          "q3": 1240000, "max": 1300000,
          "outliers": 1, "sample_count": 123
        }
      },
      "samples": [
        {
          "wall_time": 1200000, "user_time": 900000, "system_time": 200000,
          "cpu_time": 1100000, "cpu_cycles": 100, "instructions": 50,
          "cache_references": 10, "cache_misses": 2, "branch_misses": 1,
          "peak_rss": 4096
        }
      ]
    }
  ]
}
```

El documento lleva una `version` de esquema; cada resultado incluye además su `name` (de
`--command-name`) y sus `parameters` (de `-P`/`-L`) cuando existen.

`measurements` contiene las estadísticas resumen por métrica (el ejemplo omite las otras nueve
entradas por brevedad) e indica la unidad de cada una. Las métricas que la plataforma no puede medir
se omiten. Las `samples` crudas conservan el orden de ejecución y usan unidades base: `wall_time` en
nanosegundos, `peak_rss` en bytes y el resto son recuentos de eventos.

`--export-csv <path>` escribe un CSV en formato largo (una fila por comando y métrica, unidades
base; las métricas que el entorno no puede dar mantienen su fila con `available=false` y valores
vacíos) y `--export-markdown <path>` una tabla Markdown con las estadísticas de tiempo de reloj
relativas al primer comando. `--export-asciidoc <path>` y `--export-orgmode <path>` escriben la
misma tabla en esos formatos. Todas las exportaciones se reescriben tras cada benchmark, igual que
el documento JSON.

## Estadística

Cada métrica muestra la media ± desviación típica muestral, los cuartiles y la mediana interpolados
linealmente, el mínimo/máximo y el número de valores atípicos: valores cuya puntuación z modificada
`0.6745 * |x - mediana| / MAD` supera 3,5. Los deltas respecto al primer comando incluyen un
intervalo de confianza del 95 % (t de Student) y solo se marcan (⚡/💩) cuando el intervalo completo
queda más allá de ±1 %.

## Disposición compacta

En terminales más estrechas que la tabla completa (~146 columnas) el informe omite las columnas
`min … max` y `outliers`; la salida canalizada conserva la disposición completa.

## Avisos

Tras cada benchmark, poop puede imprimir pistas en stderr: cuando la primera ejecución parece un
valor atípico de arranque en frío, cuando el comando tarda menos de 5 ms (el arranque del proceso
domina la medición), o cuando hubo ejecuciones con código distinto de cero ignoradas con `-f`/`-i`.

## Barridos de parámetros

`-P`/`--parameter-scan <var> <min> <max>` (con `-D <paso>`) y `-L`/`--parameter-list <var> <a,b,c>`
sustituyen `{var}` en los comandos y miden cada combinación. Ambas pueden repetirse para formar el
producto cartesiano:

```sh
poop -P threads 1 8 -D 1 'make -j {threads}'
poop -L opt -O0,-O1,-O2,-O3 'zig build-exe main.zig {opt}'
poop -P size 16 64 -D 16 -L align 1,2 'my-bench {size} {align}'
```

El primer comando expandido es la referencia de los deltas.

## Hooks

Cuatro opciones ejecutan comandos extra alrededor del comando medido:

- `--setup <cmd>` una vez antes de las ejecuciones de cada comando,
- `--prepare <cmd>` antes de cada ejecución (calentamiento y mediciones),
- `--conclude <cmd>` después de cada ejecución (calentamiento y mediciones),
- `--cleanup <cmd>` una vez después de las ejecuciones de cada comando, también al fallar.

Los hooks se ejecutan a través del shell de la plataforma (`sh -c` en Unix, `cmd /C` en Windows), a
diferencia del comando medido, para que puedan usar redirecciones y encadenamiento. Cada hook puede
darse una vez (se aplica a todos los comandos) o una vez por comando, y se sustituyen los marcadores
`{var}` de `-P`/`-L`. Un hook que falla aborta la ejecución. Su tiempo cuenta para `--duration` pero
nunca entra en las estadísticas. Ejemplo midiendo con cachés del sistema de ficheros en frío:

```sh
sudo poop --prepare 'sync; echo 3 > /proc/sys/vm/drop_caches' 'grep -R TODO src'
```

## Compilar desde el código fuente

Probado con [Zig](https://ziglang.org/) `0.16.0` y `0.17.0`.

```
zig build
zig build test
```

`zig build` instala además la página man de `poop` y las completions de bash,
zsh y fish bajo el prefijo elegido.

### Android

La compilación cruzada para Android necesita el NDK, que aporta bionic. Indícale a Zig dónde está
con un pequeño fichero de descripción de libc. El nivel de API de `crt_dir` debe coincidir con el
objetivo (Zig usa 29 por defecto; pasa p. ej. `-Dtarget=aarch64-linux-android.30` para cambiarlo):

```sh
NDK=/path/to/android-ndk
ARCH=aarch64 # or x86_64
API=29
# darwin-x86_64 instead of linux-x86_64 on macOS hosts
SR=$NDK/toolchains/llvm/prebuilt/linux-x86_64/sysroot
cat > android-libc.txt <<EOF
include_dir=$SR/usr/include
sys_include_dir=$SR/usr/include
crt_dir=$SR/usr/lib/$ARCH-linux-android/$API
msvc_lib_dir=
kernel32_lib_dir=
gcc_dir=$SR/usr/lib/$ARCH-linux-android/$API
cc_dir=$SR/usr/lib/$ARCH-linux-android/$API
darwin_sdk_dir=
EOF
zig build -Dtarget=$ARCH-linux-android --libc android-libc.txt
```

(`gcc_dir` lo lee Zig 0.16 y `cc_dir` Zig 0.17; cada versión ignora la clave de la otra.)

## Comparación con Hyperfine

Poop (de momento) es un proyecto nuevo, mientras que
[Hyperfine](https://github.com/sharkdp/hyperfine) es un proyecto maduro con más
opciones de configuración y generalmente más pulido.

Poop informa del tiempo de reloj y de CPU (usuario/sistema), memoria máxima y 5 contadores de
hardware por ejecución. Hyperfine 2.0 también soporta contadores de hardware, pero solo en Linux (y
solo ciclos e instrucciones en macOS), mientras que poop los lee con `perf_event_open` en Linux y
kperf/kperfdata en macOS.

Poop no soporta ejecutar los comandos en un shell. Tiene la ventaja de no incluir el ruido de
arranque del shell en los datos recogidos, y la desventaja de no soportar sintaxis de shell dentro
de los comandos. Hyperfine también ejecuta los comandos directamente por defecto, con una opción
(`-S`) para activar un shell.

Poop trata el primer comando como referencia y los siguientes relativos a él, y estima un intervalo
de confianza del 95 % para cada delta, marcando solo los cambios estadísticamente significativos.
Hyperfine también usa el primer comando como referencia, pero muestra cambios porcentuales simples
sin intervalo de confianza.

Poop funciona en Linux, macOS y Windows (los contadores de hardware solo están disponibles en Linux
y macOS). En Android el sandbox bloquea `perf_event_open`, así que allí no hay contadores de
hardware; el tiempo de reloj, el tiempo de CPU y la memoria sí se informan.

## Licencia

MIT, ver [LICENSE](LICENSE).
