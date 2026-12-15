# Сборка DReader

Приложение собирается под PocketBook PB740: ARMv7-A Cortex-A7, ABI
softfp, загрузчик `/lib/ld-linux.so.3`, glibc не новее 2.18. Druntime и
Phobos линкуются статически, InkView загружается из прошивки при запуске.
Тот же код собирается и для компьютера (x86-64 Linux): так быстрее
запускать тесты, интерфейс при этом рисуется в файлы PNG.

## Только Docker

Нужен Docker с BuildKit (плагин `docker-buildx`).

```bash
docker/build.sh [OUTPUT_DIR]
```

`docker/Dockerfile` скачивает LDC 1.43.0 и его исходники, публичный
PocketBook SDK B288 (`github.com/pocketbook/SDK_6.3.0`, частичная выгрузка,
около 280 МиБ) и исходники zlib, FreeType, HarfBuzz и libjpeg-turbo; все они
проверяются по закреплённому коммиту или хешу. Базовый образ и пакеты
берутся из Debian 12. Дальше без сети образ собирает Druntime/Phobos и
библиотеки под ARM, само приложение, проверяет ELF и упаковывает результат
в `OUTPUT_DIR` (по умолчанию `out/docker`):

- `dreader/applications/` — копируется в `/mnt/ext1/applications/`;
- `dreader/register-desktop.py`, `dreader/register-markdown.py` — регистрация
  в меню и для файлов `.md` (выполняются на компьютере);
- `dreader/THIRD-PARTY-NOTICES.txt`, `dreader/PAYLOAD.sha256`;
- `dreader.zip` — то же одним архивом.

Число потоков сборки задаёт `JOBS` (по умолчанию — число ядер).

## Сборка на компьютере

Нужны: LDC 1.43.0 (`ldc2`), DUB, GCC с C++, binutils, CMake, Ninja,
`pkg-config`, Python 3.11 или новее, `curl`, `flock` (util-linux),
системные FreeType и zlib с заголовками. Для ARM дополнительно: Docker с
BuildKit, `patch` и `llvm-strip` (или другой `strip`, понимающий ARM, в
`PB740_STRIP`).

Статические HarfBuzz и libjpeg-turbo для хоста собираются один раз в кеш
`${XDG_CACHE_HOME:-~/.cache}/dreader` (или в `PB740_CACHE_ROOT`, если он
задан):

```bash
tools/deps.sh fetch build/deps-src
tools/deps.sh build host build/deps-src "${PB740_CACHE_ROOT:-${XDG_CACHE_HOME:-$HOME/.cache}/dreader}/deps/host"
```

Сборка, тесты интерфейса и чтения документа:

```bash
tools/ui/build.sh host
tools/ui/test.sh host
tools/ui/test-guide.sh host tests/fixtures/reader-demo.md
```

Результаты тестов пишутся в `test-results/`. Сборка через DUB
(читалка без интерфейса и интерфейс для хоста):

```bash
dub build --compiler=ldc2
dub build --compiler=ldc2 --config=native-ui-host
dub test --compiler=ldc2
```

Модульные тесты движка запускает `engine-d/tools/test-integrated.sh`,
а не `dub test --root=engine-d`.

## Сборка под ARM

ARM-шаги выполняются в SDK-образе: компилятор SDK, библиотеки в `/deps`
и QEMU. Приложение компилирует `ldc2` на компьютере; Druntime/Phobos,
линковка и тесты собираются и запускаются в контейнере без сети. Образ
собирается один раз:

```bash
docker/build.sh --sdk
```

Затем:

```bash
tools/ui/build.sh arm
tools/ui/test.sh arm
tools/ui/package.sh
```

`tools/ui/package.sh` создаёт `out/dreader/` и `out/dreader.zip` — тот же
пакет, что и `docker/build.sh`. Оболочка в SDK-образе с репозиторием в
`/app`: `tools/develop.sh`.

## Тесты

Скрипты принимают `host` или `arm`. `test-runtime.sh` проверяет оба режима
сразу, а `test-containers.sh` и `ui-platform/test.sh` без аргумента
проверяют оба.

| Скрипт | Что проверяет |
|---|---|
| `tools/ui/test.sh` | интерфейс, хранение настроек, ссылки, просмотр объектов |
| `tools/ui/test-guide.sh MODE DOC.md` | чтение и фоновая отрисовка всего документа |
| `tools/ui/soak.sh MODE OUT DOC.md` | длительная работа, память и процессы; документ от 19 разделов и 160 КБ |
| `tools/test-native-session.sh` | сессия чтения, поиск, навигация, закладки |
| `tools/test-native-media.sh` | диаграммы, графики, формулы, подсветка, изображения |
| `tools/test-markdown-native.sh` | парсер против эталона MD4C |
| `tools/full-d/test-core.sh` | кеш, модель документа, навигация |
| `tools/full-d/test-warm-mermaid.sh MODE OUT` | повторное использование процесса Mermaid |
| `tools/full-d/test-warm-highlight.sh MODE OUT` | повторное использование процесса подсветки |
| `tools/full-d/test-reader-stress.sh MODE OUT` | большой документ, кеш, отмена задач |
| `tools/full-d/test-containers.sh` | контейнеры и GC парсера |
| `tools/full-d/test-runtime.sh` | Druntime/Phobos для хоста и ARM |
| `tools/quickjs/test.sh` | адаптер QuickJS, библиотеки JS, версия протокола |
| `tools/quickjs/test-bundled-bytecode.sh` | байткод модулей JS в пакете |
| `tools/oop/test-dom.sh`, `tools/oop/test-markdown.sh` | DOM и Markdown под GC и в потоках |
| `tools/ui-platform/test.sh` | слой InkView на заглушке и ABI SDK |
| `engine-d/tools/test-integrated.sh` | тесты движка и его модулей |
| `engine-d/tools/test-freetype-abi.sh` | привязка FreeType |

`OUT` — новый каталог для результатов.

## Готовый кеш диаграмм

Диаграммы большого документа можно отрисовать на компьютере и
скопировать на читалку, чтобы они появлялись сразу:

```bash
tools/ui/prerender.sh BOOK.md out/cache-book
tools/device/push-cache.sh out/cache-book /run/media/$USER/PB740
```

## Переменные окружения

| Переменная | Назначение | По умолчанию |
|---|---|---|
| `PB740_CACHE_ROOT` | кеш библиотек для хоста (`deps/host`) | `${XDG_CACHE_HOME:-~/.cache}/dreader` |
| `PB740_SDK_IMAGE` | SDK-образ для ARM-шагов | `dreader-sdk` |
| `PB740_LDC` | компилятор D | `ldc2` |
| `PB740_STRIP` | `strip` для ARM-бинарников в `package.sh` | `llvm-strip` |
| `PB740_RUNTIME_JOBS` | потоки сборки Druntime/Phobos | `2` |
| `PB740_DEPS_JOBS` | потоки сборки библиотек в `tools/deps.sh` | число ядер |
| `JOBS` | потоки сборки в `docker/build.sh` | число ядер |
