# Performance Optimizer Observation Platform

[![ci](https://github.com/samooth/poop/actions/workflows/ci.yml/badge.svg)](https://github.com/samooth/poop/actions/workflows/ci.yml)

[English](README.md) · [Español](README.es.md) · Français · [中文](README.zh.md)

Arrêtez de tirer la chasse sur vos performances.

**NOTE** Ceci est un fork du [poop](https://github.com/andrewrk/poop) d'Andrew Kelley.

## Aperçu

Cet outil en ligne de commande utilise `perf_event_open` de Linux / les fonctionnalités kperf et
kperfdata de macOS pour comparer les performances de plusieurs commandes avec une interface de
terminal colorée. Sur les autres plateformes (par ex. Windows), il se rabat sur le temps d'horloge,
le temps CPU et la mémoire maximale, car les compteurs matériels y nécessitent un pilote du noyau ou
ETW.

Si le noyau refuse l'accès aux compteurs matériels (conteneurs, un `perf_event_paranoid` restrictif,
un CPU dépourvu de ces événements…), poop affiche un avertissement et continue la mesure avec les
métriques restantes.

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

## Installation

Des archives précompilées pour chaque plateforme prise en charge sont
disponibles sur la [page des releases](https://github.com/samooth/poop/releases) :
Linux (x86, x86_64, aarch64, riscv64), macOS (aarch64) et Windows (x86_64).
Chaque archive contient le binaire `poop`, la page de manuel et les readmes
traduits.

Compiler depuis les sources avec `zig build` installe aussi la page de manuel
et les complétions de shell (voir [Compiler depuis les sources](#compiler-depuis-les-sources)).

## Utilisation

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

Sur macOS, comme il faut recourir à des frameworks privés et parler directement au noyau pour
configurer les compteurs CPU, vous devez utiliser `sudo` et, pour autant que je sache, il n'y a pas
d'autre moyen (en tout cas je n'en ai pas trouvé). Cependant, pour minimiser les conséquences
d'exécuter vos commandes avec `sudo`, `poop` s'efforce de mettre l'uid/gid effectifs à ceux de votre
utilisateur, afin qu'une commande mesurée comme `zig build-exe hello.zig` produise des artefacts
sous votre compte utilisateur et non en tant que root.

Sans `sudo` (ou lorsque les compteurs ne sont pas disponibles), poop se rabat
sur le temps d'horloge, le temps CPU et la mémoire.

## Mesure

Les exécutions des différentes commandes sont entrelacées, afin que la dérive
de charge ou de température les affecte toutes également. `--duration` mesure
les exécutions propres à chaque commande : le temps des hooks et celui passé
sur les autres commandes ne comptent pas.

## Exports

`--export-json <path>` écrit les résultats de chaque benchmark terminé dans un document JSON. Le
fichier est réécrit après chaque benchmark, de sorte que les résultats des commandes précédentes
survivent à un échec ultérieur.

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

Le document porte une `version` de schéma ; chaque résultat inclut aussi son `name` (issu de
`--command-name`) et ses `parameters` (issus de `-P`/`-L`) lorsqu'ils existent.

`measurements` contient les statistiques récapitulatives par métrique (l'exemple omet les neuf
autres entrées par souci de concision) et indique l'unité de chacune. Les métriques que la
plateforme ne peut pas mesurer sont omises. Les `samples` bruts conservent l'ordre d'exécution et
utilisent les unités de base : `wall_time` en nanosecondes, `peak_rss` en octets et le reste
correspond à des comptages d'événements.

`--export-csv <path>` écrit un CSV au format long (une ligne par commande et métrique, unités de
base ; les métriques indisponibles dans l'environnement gardent leur ligne avec `available=false` et
des valeurs vides) et `--export-markdown <path>` un tableau Markdown avec les statistiques d'horloge
relatives à la première commande. `--export-asciidoc <path>` et `--export-orgmode <path>` écrivent
le même tableau dans ces formats. Tous les exports sont réécrits après chaque benchmark, comme le
document JSON.

## Statistiques

Chaque métrique affiche la moyenne ± l'écart-type de l'échantillon, les quartiles et la médiane
interpolés linéairement, le min/max et le nombre d'outliers : les valeurs dont le z-score modifié
`0.6745 * |x - median| / MAD` dépasse 3,5. Les deltas par rapport à la première commande sont
accompagnés d'un intervalle de confiance à 95 % (t de Student) et ne sont marqués (⚡/💩) que lorsque
l'intervalle entier se situe au-delà de ±1 %.

## Disposition compacte

Sur les terminaux plus étroits que le tableau complet (~146 colonnes), le rapport supprime les
colonnes `min … max` et `outliers` ; la sortie connectée à un pipe conserve la disposition complète.

## Avertissements

Après chaque benchmark, poop peut afficher des indices sur stderr : lorsque la première exécution
ressemble à un outlier de démarrage à froid, lorsque la commande dure moins de 5 ms (le démarrage du
processus domine la mesure), ou lorsque des exécutions se sont terminées avec un code non nul et ont
été ignorées avec `-f`/`-i`.

## Balayages de paramètres

`-P`/`--parameter-scan <var> <min> <max>` (avec `-D <step>`) et
`-L`/`--parameter-list <var> <a,b,c>` remplacent `{var}` dans les commandes et mesurent chaque
combinaison. Les deux peuvent être répétés pour former le produit cartésien :

```sh
poop -P threads 1 8 -D 1 'make -j {threads}'
poop -L opt -O0,-O1,-O2,-O3 'zig build-exe main.zig {opt}'
poop -P size 16 64 -D 16 -L align 1,2 'my-bench {size} {align}'
```

La première commande développée sert de référence aux deltas.

## Hooks

Quatre options exécutent des commandes supplémentaires autour de la commande mesurée :

- `--setup <cmd>` une fois avant les exécutions de chaque commande,
- `--prepare <cmd>` avant chaque exécution (warmup et mesures),
- `--conclude <cmd>` après chaque exécution (warmup et mesures),
- `--cleanup <cmd>` une fois après les exécutions de chaque commande, également en cas d'échec.

Les hooks passent par le shell de la plateforme (`sh -c` sous Unix, `cmd /C` sous Windows),
contrairement à la commande mesurée, afin qu'ils puissent utiliser des redirections et des
enchaînements. Chaque hook peut être fourni une fois (s'applique à toutes les commandes) ou une fois
par commande, et les `{var}` de `-P`/`-L` y sont substitués. Un hook en échec interrompt
l'exécution. Leur temps compte pour `--duration` mais n'entre jamais dans les statistiques. Exemple
de mesure avec des caches de système de fichiers froids :

```sh
sudo poop --prepare 'sync; echo 3 > /proc/sys/vm/drop_caches' 'grep -R TODO src'
```

## Compilation depuis les sources

Testé avec [Zig](https://ziglang.org/) `0.16.0` et `0.17.0`.

```
zig build
zig build test
```

`zig build` installe aussi la page de manuel `poop` et les complétions bash,
zsh et fish sous le préfixe choisi.

### Android

La compilation croisée pour Android nécessite le NDK, qui fournit bionic. Indiquez-le à Zig avec un
petit fichier de description de la libc. Le niveau d'API de `crt_dir` doit correspondre à la cible
(Zig utilise 29 par défaut ; passez par ex. `-Dtarget=aarch64-linux-android.30` pour le changer) :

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

(`gcc_dir` est lu par Zig 0.16, `cc_dir` par Zig 0.17 ; chacun ignore la clé de l'autre.)

## Comparaison avec Hyperfine

Poop (pour l'instant) est tout nouveau, tandis que
[Hyperfine](https://github.com/sharkdp/hyperfine) est un projet mature avec plus
d'options de configuration et généralement plus de finition.

Poop indique le temps d'horloge et le temps CPU (user/system), la mémoire maximale et 5 compteurs
matériels par exécution. Hyperfine 2.0 prend aussi en charge les compteurs matériels, mais seulement
sous Linux (et seulement les cycles et les instructions sous macOS), alors que poop les lit via
`perf_event_open` sous Linux et kperf/kperfdata sous macOS.

Poop ne permet pas d'exécuter les commandes dans un shell. L'avantage est de ne pas inclure le bruit
de démarrage du shell dans les données collectées, l'inconvénient de ne pas accepter la syntaxe
shell dans les commandes. Hyperfine exécute lui aussi les commandes directement par défaut, avec une
option (`-S`) pour activer un shell.

Poop traite la première commande comme référence et les suivantes par rapport à elle, et estime un
intervalle de confiance à 95 % pour chaque delta, en ne marquant que les changements statistiquement
significatifs. Hyperfine utilise lui aussi la première commande comme référence, mais affiche de
simples variations en pourcentage sans intervalle de confiance.

Poop fonctionne sous Linux, macOS et Windows (les compteurs matériels ne sont disponibles que sous
Linux et macOS). Sous Android, le bac à sable bloque `perf_event_open`, les compteurs matériels n'y
sont donc pas disponibles ; le temps d'horloge, le temps CPU et la mémoire sont toujours affichés.

## Licence

MIT, voir [LICENSE](LICENSE).
