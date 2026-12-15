# DReader

Офлайн-читалка технического Markdown для PocketBook PB740, написанная
на D. Парсер Markdown, движок вёрстки и отрисовки и интерфейс для E Ink —
собственные. JavaScript-библиотеки диаграмм исполняет QuickJS в отдельном
фоновом процессе. Сеть не используется.

<p align="center">
  <img src="images/reading-diagram.png" width="32%" alt="Страница документа с диаграммой последовательности Mermaid">
  <img src="images/reading-table.png" width="32%" alt="Страница документа с таблицей">
  <img src="images/diagram-viewer.png" width="32%" alt="Просмотр схемы Mermaid с кнопками масштаба">
</p>

## Возможности

- Markdown (CommonMark) и расширения GitHub: таблицы, списки задач,
  сноски, предупреждения `> [!NOTE]`, `<details>`, якоря и локальные
  ссылки между `.md`-файлами.
- Локальные изображения PNG, JPEG и SVG рядом с документом.
- Fenced-блоки: диаграммы Mermaid, графики Chart.js, формулы KaTeX,
  схемы Draw.io (XML), подсветка кода Highlight.js.
- Вёрстка на FreeType и HarfBuzz; моноширинный текст — JetBrains Mono.
- Интерфейс InkView: библиотека и файлы, оглавление, поиск, закладки,
  постраничный режим и прокрутка, поворот экрана, просмотр и масштаб
  схем, таблиц и формул, снимки экрана, настройки.
- Кеш отрисованных диаграмм; его можно подготовить заранее на компьютере.

## Установка на читалку

Готовый пакет собирается в Docker; нужен только Docker с BuildKit
(плагин `docker-buildx`):

```bash
docker/build.sh
```

Скопируйте содержимое `out/docker/dreader/applications/` в
`/mnt/ext1/applications/` читалки и запустите DReader из списка
приложений. По желанию, при подключённой к компьютеру читалке:

```bash
python3 out/docker/dreader/register-desktop.py /run/media/$USER/PB740 --backup ~/pb740-desktop-backup.json
python3 out/docker/dreader/register-markdown.py /run/media/$USER/PB740 --backup ~/pb740-markdown-backup
```

Первая команда добавляет DReader с иконкой в меню, вторая открывает
`.md` и `.markdown` из штатной библиотеки. Обе меняют только свои записи
и сохраняют резервную копию на компьютере.

## Сборка из исходников

Сборка на компьютере, тесты на хосте и под ARM/QEMU:
[docs/building.md](docs/building.md).

## Структура

| Каталог | Содержимое |
|---|---|
| `src/reader/` | парсер Markdown, модель документа, навигация, кеш фоновых результатов |
| `src/ui/`, `apps/native-ui/` | интерфейс и слой InkView |
| `engine-d/` | движок: HTML/DOM, CSS, вёрстка, SVG, Canvas 2D, изображения, типографика, мост QuickJS |
| `apps/` | сессия чтения, фоновый процесс медиа, диагностические утилиты |
| `third_party/quickjs/` | закреплённые исходники QuickJS, без `quickjs-libc` |
| `tools/`, `docker/` | сборка, тесты, упаковка |
| `tests/` | тесты и тестовые документы |

## Лицензия

Код проекта распространяется по лицензии MIT, см. [LICENSE](LICENSE).
Сторонние компоненты сохраняют свои лицензии: QuickJS —
`third_party/quickjs/LICENSE`; FreeType, HarfBuzz, zlib, libjpeg-turbo —
`engine-d/vendor/licenses/`; шрифты, Mermaid, Chart.js, KaTeX и
Highlight.js — рядом с ними в `engine-d/resources/`; эталон MD4C для
тестов — `tests/reference/md4c/`. В пакет входит их общий файл
`THIRD-PARTY-NOTICES.txt`.
