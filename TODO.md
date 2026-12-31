# PhotoCat — Анализ конкурентов и план развития (TODO)

Актуально на декабрь 2026.

## 1. Анализ конкурентов (2025–2026)

| Редактор | Главные сильные стороны | Что уже есть в PhotoCat | Основные пробелы PhotoCat |
|---|---|---|---|
| **Lightroom Classic** | Эталонное AI-маскирование (Edge/Feather, Depth), Point Color + Vectorscope, AI Lens Blur, Distraction Removal (люди, блики, пыль), HDR-вывод, зрелый каталог (XMP, Smart Albums, виртуальные копии) | Недеструктивный C11-пайплайн, 23 инструмента уровня Luminar, SQLite-каталог, мультивыделение, `⌘C`/`⌘V` стилей, автоприменение эффектов на выборку, GeoCLIP, LAION Aesthetic V2, Metal GPU (15 ядер), CoreML AI, параллельный экспорт | Нет стека локальных масок, нет Point Color и Vectorscope, нет XMP sidecars / виртуальных копий / Smart Albums, нет HDR/EDR-отображения, нет генеративного удаления объектов |
| **Luminar Neo** | GenErase / GenSwap / GenExpand, Sky AI с релайтом и отражениями, Mask AI (семантические маски), Atmosphere AI 2.0, AI Assistant (Scene-Aware Editing) | Все ключевые фильтры Develop/Creative/Portrait/Landscape, пресеты с hover-предпросмотром, AI Retouch (RSFNet, SepLUT, AdaInt), локальный VLM-режиссёр, портретные аннотации, Metal filter-wash шейдер | Нет замены неба (Sky AI), нет произвольного генеративного удаления/дорисовки объектов (GenErase), нет семантических масок на любые области кадра |
| **Capture One** | Студийный эталон цвета и кожи (Skin Tone Uniformity), Combine Masks, Speed Edit (удержание клавиши + драг), сверхбыстрый беспроводной/проводной тезеринг, автоотбор (закрытые глаза/смаз) | AI-отбор (смаз, закрытые глаза, серии/дубликаты), портретные правки с сохранением родинок и OkLab-частотным сглаживанием, быстрый зум в ROI, гибкие ресайз-панели | Нет Skin Tone Uniformity и векторскопа, нет Combine Masks, нет Speed Edit, нет живого USB/Wi-Fi тезеринга с камеры |
| **Photomator** | Нативная скорость macOS (Metal + SwiftUI), Super Resolution, Smart Deband, простое AI-удаление объектов, чистый UX без подписки | Нативный SwiftUI/AppKit + Metal GPU ядро без подписки, быстрый локальный инференс на Apple Silicon (CoreML/ANE), плавный интерфейс и хаптика | Прокси-рендер мягче Retina-экрана (box-фильтр, `1400–1800px`, `half_size`), нет Super Resolution и Smart Deband, нет произвольной кисти удаления объектов |
| **DxO PhotoLab** | Лучший RAW-денойз и дебайер (DeepPRIME XD3), математические профили объективов, AI Depth Masking и Face Segmentation, U Point | Линейный 16-битный LibRaw-декод с восстановлением светов, guided-фильтры без ореолов, AI-сегментация портрета | Нет профилей объективов (`lensfun`), нет нейросетевого RAW-денойза (NAFNet/SCUNet), нет карт глубины (Depth Anything V2) |

### Что уже является преимуществом PhotoCat
- Чистое ядро C11 + 15 Metal compute-ядер (`~4–5×` ускорение над CPU) и CoreML EP.
- Полная локальность и приватность: AI Retouch, VLM-директор, GeoCLIP, LAION Aesthetic V2, генеративный инпейнтинг прыщей (MI-GAN) работают офлайн без подписок.
- Упрощённый единый 3-колоночный интерфейс с изменяемыми размерами панелей, хаптикой, мгновенным ROI-зумом и группировкой каталога по дням.

---

## 2. Приоритетный план развития (Roadmap)

### P0 — Качество картинки и базовый полиш (быстрые победы)

- [ ] **Чёткий Retina-рендер на `Fit` и при ховере**
  - Поднять `workingProxy` до `2800–3200px` (и добавить апгрейд не-RAW файлов с `1400px`).
  - Заменить box-area даунскейл в `pc_image.c` и `pc_metal.m` на **Lanczos-3** (или **Catmull-Rom**).
  - Убрать принудительный `half_size = 1` в `pc_io_raw.c` для `workingProxy` (использовать AHD/PPG-дебайер).
  - Поднять `interactiveProxy` и hover-превью с `860px` до `1400px`, переключить `minificationFilter` в `CALayerImageView` с `.trilinear` на `.linear`.
  - Добавить лёгкий опциональный базовый RAW capture-sharpen (только для `is_linear == 1`, не меняя ползунок `Sharpness`).
- [x] **Иконка приложения и логотип**
  - `AppIcon.icns` собирается из актуального `docs/images/logo.png` в `scripts/build_app.sh`.
  - _Позже:_ компактное окно About с версиями ядра, GPU и установленных моделей (`MODELS.md`).
- [x] **Открытая модель инпейнтинга LaMa ONNX (Apache-2.0)**
  - Подключена [LaMa](https://huggingface.co/Carve/LaMa-ONNX) (`lama.onnx` в `pc_ai.c` / `pc_masks.c`) для GenErase с fallback на MI-GAN.
- [x] **HDR / EDR отображение и экспорт**
  - Включён `wantsExtendedDynamicRangeContent` на XDR-экранах Mac (`extendedLinearDisplayP3` float16 `CGImage`, тулбар-переключатель `HDR`).
  - Поддержан экспорт `PC_EXPORT_HEIC_HDR` (16-bit float HEIC в `extendedLinearDisplayP3`). AVIF / Gain Map — позже.

### P1 — Главные фичи редактирования (паритет с Lightroom / Luminar / Capture One)

- [x] **Движок локального маскирования (Masking Engine) + Auto Multi-Layer + Smart HDR**
  - Стек до `10` масок на фото: Кисть, Линейный градиент, Радиальный градиент, Диапазон яркости (с `Edge-Aware Base`), Диапазон цвета.
  - Двухфазное применение: **Linear Stage 1.5** (`Exposure`, `Highlights`, `Shadows`, `Temp`/`Tint` до filmic rolloff) + **Display Stage 2** на Metal (`Contrast`, `Whites`, `Blacks`, `Dehaze`, `Structure`, `Sharpness`, `Denoise`, `Saturation`, `Vibrance`), guided-края.
  - **Auto Multi-Layer** (зональный решатель `Sky` / `Subject` / `Background` / `Shadows` / `Highlights` / `Light Sculpt`), **Smart HDR Fusion** (Mertens Laplacian Pyramid из 1 RAW) и **VLM Multi-Layer Director** (`Qwen3.5-4B` генерирует `layers[]` по `zones`-телеметрии).
- [x] **Локальные AI-маски (Apple Vision + CoreML)**
  - `Select Subject` через `VNGenerateForegroundInstanceMaskRequest`.
  - `Select Sky` и **AI Depth Mask** на базе `Depth Anything V2 Small` ONNX (выделение переднего, среднего и заднего плана).
  - _Позже:_ семантические маски частей лица/человека (кожа, волосы, глаза, губы, одежда).
- [x] **Генеративное удаление объектов (GenErase)**
  - Кисть для удаления произвольных объектов через `LaMa ONNX` (с fallback на MI-GAN и растушёвкой границ).
  - _Позже:_ быстрые режимы в один клик (пыль с матрицы с переносом на серию, провода, блики через стекло, лишние люди на фоне).
- [x] **AI Lens Blur / Bokeh AI**
  - Размытие фона по карте глубины `Depth Anything V2 Small` с золотым углом боке и защитой переднего плана от протекания.
  - Выбор точки фокуса кликом на фото, глубина резкости (`Focus Range`) и интенсивность боке (`Bokeh Boost`).
- [x] **Нейросетевой RAW-шумодав (`SCUNet-PSNR ONNX`)**
  - Локальная ONNX-модель `SCUNet-PSNR` с тайлингом 256×256, кэшированием результата и ползунком силы в карточке `Denoise`.
- [x] **Camera Calibration**
  - `Shadow Tint` и `RGB Primaries` (`Hue`/`Saturation`) в линейном RGB.
- [ ] **Point Color, Vectorscope и Skin Tone Uniformity**
  - [x] Точечный инструмент **Point Color** (4 слота) с пипеткой, диапазоном и сдвигом Hue/Sat/Lum.
  - [x] **Vectorscope** в виджете гистограммы (переключатель `Hist | Scope`, BT.709 с эталонной линией скинтона 123° I-line).
  - [ ] Выравнивание оттенка кожи (**Skin Tone Uniformity**, вдохновлено Capture One) с защитой естественной текстуры.

### P2 — Профессиональный каталог, камеры и экспорт

- [x] **Профили объективов (`lensfun`)**
  - Встроенная таблица профилей (Sony/Canon/Nikon/Fuji/Tamron/Sigma/Apple) + чистый C11-сканер `lensfun` XML; автокоррекция PTLens/TCA/виньетирования по EXIF (`Develop → Optics → Auto Lens Profile`).
- [x] **XMP Sidecars**
  - Чистое C11 чтение и запись `.xmp` рядом с RAW/JPEG (рейтинги, флаги, избранное, GPS, кроп и базовые правки) для совместимости с Lightroom и Capture One.
- [ ] **Smart Albums, ключевые слова, цветовые метки (`6`–`9`) и виртуальные копии**
  - [x] Виртуальные копии (несколько независимых вариантов обработки одного файла без дублирования на диске, миграция `UNIQUE(path, copy_name)`).
  - [ ] Умные альбомы с динамическими правилами (камера, объектив, ISO, дата, AI-категория, рейтинг, флаг, цвет).
  - [ ] Иерархические ключевые слова и быстрое назначение цветовых меток.
- [ ] **Импорт с камеры и тезеринг (Sony Wi-Fi / USB / Watch Folder)**
  - Нативный импорт через `ImageCaptureCore` (USB/PTP/SD-карты) с выбором новых кадров.
  - Автоприём с камер Sony по Wi-Fi/FTP, Watch Folder и плагинная синхронизация с UGREEN NAS / облаками — см. подробную архитектуру в **разделе 4**.
- [ ] **Профессиональный экспорт и Soft Proofing**
  - Шаблоны переименования файлов при экспорте (`{date}_{seq}_{camera}_{orig}`).
  - Текстовый/графический водяной знак и адаптивный output sharpening (экран / матовая / глянцевая бумага).
  - **Soft Proofing** по ICC-профилям бумаги/принтера через уже подключённый LittleCMS2 с подсветкой внегамутных цветов.
  - Команда «Open in External Editor» (TIFF/PSD в Affinity Photo / Photoshop / Pixelmator Pro) с обратным возвратом в каталог.
- [ ] **Мультикадровая вычислительная фотография**
  - **HDR Merge** (склейка брекетинга экспозиции в линейный 32-bit float DNG/TIFF).
  - **Panorama Stitch** и **Focus Stacking** (объединение стеков резкости).

### P3 — Креативный AI и скорость работы

- [ ] **Sky Replacement AI**
  - Замена неба по маске неба с автоматическим релайтом сцены (цветовая температура/экспозиция) и зеркальным отражением в воде.
- [x] **AI Super Resolution (`2×` / `4×`)**
  - Локальный апскейл `Real-ESRGAN x4v3` ONNX (тайлинг 192×192 с паддингом) для экспорта и команды `Photo → Super Resolution 2×`.
- [ ] **Match Look / Color Transfer**
  - Перенос цветовой атмосферы и тональной кривой с выбранного референсного снимка с ползунком силы.
- [x] **Speed Edit (как в Capture One)**
  - Удержание горячей клавиши + горизонтальный драг прямо на фото (`E` — Exposure, `W` — WB Temp, `T` — Tint, `K` — Contrast, `S` — Saturation, `V` — Vibrance, `H` — Highlights, `D` — Shadows; `C` остаётся Crop) без поиска ползунка.
- [ ] **Survey / Multi-Compare Mode (`2–4` фото рядом)**
  - Режим сравнения серии из 2–4 кадров с синхронным зумом/паном и мгновенным отсеиванием (`P` / `X`).
- [ ] **Регрессионные бенчмарки 61MP RAW**
  - Добавить замеры времени декода, Retina-рендера и Metal-экспорта на 61MP RAW в `swift test`.

---

## 3. Рекомендуемый порядок ближайших 3 спринтов

1. **Спринт 1 (P0 — качество и база):** Retina-рендер (`workingProxy 2800–3200px`, Lanczos-3, AHD, `interactiveProxy 1400px`) + `AppIcon.icns` + интеграция **LaMa ONNX**.
2. **Спринт 2 (P1 — локальное редактирование):** Masking Engine (кисть, градиенты, диапазоны + Edge/Feather) + `Select Subject` / `Depth Anything V2` + Vectorscope & Point Color.
3. **Спринт 3 (автоматизация и про-каталог):** конвейер **Sony Wi-Fi → PhotoCat → UGREEN NAS / UGREEN Photos → Google Drive → Google Photos** (см. раздел 4) + профили объективов `lensfun` + XMP sidecars и виртуальные копии.

---

## 4. Автоматизация и плагинная интеграция (Sony Wi-Fi → PhotoCat → UGREEN NAS → Облака)

### 4.1. Целевой сценарий и правила файлов

- Включил камеру Sony (например, A7CR) в домашнем Wi-Fi → новые кадры автоматически прилетают в локальный `Inbox` PhotoCat.
- Фоновый AI-анализ сразу помечает смаз, закрытые глаза, серии/дубликаты, лица и геолокацию.
- Пользователь быстро отбирает и редактирует съёмку.
- После нажатия **«Опубликовать и архивировать съёмку»** (или автотриггера по статусу съёмки `Done`) запускается конвейер выгрузки по включённым плагинам.
- **Политика файлов по умолчанию:**
  - Публикуются **только отобранные финальные JPEG** (быстрый Metal GPU рендер с ICC и EXIF).
  - **RAW** отправляются только для кадров, явно помеченных флагом `Keep RAW` (или по чекбоксу на кадре/съёмке/правилу рейтинга).
  - Отклонённые кадры (`Reject`) никогда не удаляются автоматически без явного подтверждения пользователя.

### 4.2. Плагинная архитектура (`SyncDestinationPlugin`)

- [ ] **Единый протокол `SyncDestinationPlugin`:**
  - Поля: `id`, `displayName`, `capabilities` (`browse`, `upload`, `albums`, `verify`, `delete`), состояние enabled/disabled.
  - Методы: `testConnection()`, `upload(job:)`, `verify(job:)`, прогресс и поддержка отмены (`Task` cancellation).
  - Настройки плагина хранятся в каталоге/конфиге, секреты и OAuth-токены — строго в **macOS Keychain**.
- [ ] **Реестр плагинов (`Settings → Integrations`):**
  - Независимое включение/выключение каждого назначения (UGREEN NAS / UGREEN Photos, Google Drive, Google Photos).
  - Задел под внешние плагины через манифест + CLI/script bridge (в будущем легко подключить Apple Photos, S3, Backblaze B2, WebDAV).
- [ ] **Персистентная очередь `sync_jobs` в SQLite:**
  - Идемпотентность по `sha256` файла и `plugin_id` (повторный запуск не создаёт дубликаты).
  - Ретраи с exponential backoff, переживание перезапуска приложения, пауза/возобновление.
  - Автоматический перезапуск ожидающих задач при возвращении домашнего Wi-Fi или появлении NAS.

### 4.3. Приём с камеры: Sony Wi-Fi Auto-Ingest (`Inbox`)

- [ ] **Встроенный локальный пассивный FTP-приёмник на `Network.framework`:**
  - Непривилегированный порт (по умолчанию `2121`, без `sudo`), прослушка только локальной сети (LAN), логин и пароль.
  - Корректная обработка пассивных соединений (`PASV`) и потоковой записи во временный файл с атомарным переименованием по завершении передачи.
- [ ] **Мастер подключения в UI:**
  - Показывает текущий локальный IP Mac, порт, логин/пароль и статус приёмника.
  - Встроенная памятка для Sony A7CR: вводить сервер вручную в меню камеры (`Network → FTP Transfer → Auto FTP Transfer`), **не** через мобильное приложение Sony (оно принудительно ограничивает автопередачу только JPEG вместо RAW).
- [ ] **Watch Folder (`FSEvents`):**
  - Слежение за выбранной входящей папкой с проверкой стабильности размера файла (защита от импорта недописанного RAW).
  - Автоматический импорт в раздел `Inbox` + запуск фонового AI-триажа + системное уведомление macOS о новых кадрах.

### 4.4. Единая работа с архивом на UGREEN NAS (Offline-First / Smart Proxy)

- [ ] **Расширение схемы SQLite:**
  - В таблицу `photos` добавить поля: `storage_location`, `nas_relative_path`, `sha256`, `keep_raw_archive`.
  - Новая таблица `photo_sync_states(photo_id, plugin_id, status, remote_id, synced_at, last_error)`.
- [ ] **Индексация существующих папок на NAS без копирования RAW:**
  - Подключение существующего фотоархива UGREEN NAS прямо в каталог PhotoCat.
  - Локальный кэш прокси (`2400–2800px`) на Mac SSD для мгновенного просмотра и редактирования даже вне дома.
  - Если оригинал временно недоступен, правки и метаданные копятся в SQLite и автоматически применяются при следующем подключении к NAS.

### 4.5. Плагин 1 — UGREEN NAS & UGREEN Photos

- [ ] **Транспорт:**
  - Основной: **SMB3** с автомонтированием `/Volumes/<Share>` через `NetFS` в домашней сети.
  - Резервный: **WebDAV HTTPS (порт `5006`)** для удалённого доступа вне дома.
- [ ] **Структура папок и индексация:**
  - Атомарная выгрузка с проверкой `SHA-256` в структуру `/Photos/YYYY/YYYY-MM-DD_<Location>/`.
  - Финальные JPEG складываются в каталог, который автоматически индексирует **UGREEN Photos**.
  - Выбранные RAW (`Keep RAW`) сохраняются в подпапку `RAW/` (или рядом с JPEG — настраивается).
- [ ] **Безопасное освобождение места (`Free Local Space`):**
  - Удаление локального RAW с Mac SSD допускается только после подтверждённой записи и совпадения `SHA-256` на NAS; локальный прокси и запись в каталоге сохраняются.

### 4.6. Плагин 2 — Google Drive

- [ ] **Структура и состав выгрузки:**
  - Загрузка финальных JPEG (и выбранных RAW при включённой опции) с сохранением дерева папок `YYYY/YYYY-MM-DD_<Location>`.
- [ ] **Два режима работы:**
  - **Прямой режим (из PhotoCat):** resumable upload через Google Drive API со scope `drive.file` (OAuth-токен в Keychain).
  - **Режим делегирования (через NAS):** PhotoCat кладёт готовые файлы в выделенную папку на UGREEN NAS, а сам NAS зеркалирует её в Google Drive через встроенный **UGOS Pro Cloud Drives** (PhotoCat отслеживает состояние папки).

### 4.7. Плагин 3 — Google Photos

- [ ] **Загрузка финальных JPEG в альбомы:**
  - Автоматическое создание/пополнение альбомов формата `YYYY-MM-DD · <Location>`.
  - Используется Google Photos Library API с актуальными после **31.03.2025** scopes:
    - `https://www.googleapis.com/auth/photoslibrary.appendonly`
    - `https://www.googleapis.com/auth/photoslibrary.readonly.appcreateddata`
  - Пользовательский OAuth Client ID / Secret вводится один раз и хранится в macOS Keychain.
- [ ] **Зафиксированное ограничение Google Photos API (2025–2026):**
  - Сторонние приложения могут загружать новые фото и видеть/дополнять только **созданные ими самими** элементы и альбомы. Читать и синхронизировать старую библиотеку, загруженную не через PhotoCat, Google API не позволяет.

### 4.8. UI и контроль процесса

- [ ] Компактный индикатор очереди синхронизации в тулбаре (активный прогресс, счётчик ошибок, кнопки `Retry`, `Pause` / `Resume`).
- [ ] Кнопка **«Опубликовать и архивировать съёмку»** и переключатель автозапуска при отметке съёмки `Done`.
- [ ] Переключатель `Keep RAW` на кадре, на мультивыделении и в правилах съёмки.
- [ ] Спокойные статусные бейджи на карточках/в инспекторе (`Local` / `NAS` / `Drive` / `Photos`).

### 4.9. Поэтапный план внедрения (Фазы 1–4)

- [ ] **Фаза 1 — Ядро плагинов и очередь:** протокол `SyncDestinationPlugin`, таблицы `sync_jobs` и `photo_sync_states`, настройки `Settings → Integrations`, Keychain-обёртка и индикатор очереди в тулбаре.
- [ ] **Фаза 2 — Плагин UGREEN NAS & UGREEN Photos:** SMB3 (`NetFS`) + WebDAV HTTPS (`:5006`), индексация существующих папок NAS, Smart Proxy offline-режим, проверка `SHA-256` и `Free Local Space`.
- [ ] **Фаза 3 — Sony Wi-Fi Auto-Ingest:** встроенный пассивный FTP-приёмник (`Network.framework`, порт `2121`), Watch Folder (`FSEvents`), авто-импорт в `Inbox`, фоновый AI-триаж и мастер настройки Sony A7CR.
- [ ] **Фаза 4 — Плагины Google Drive и Google Photos + тесты:** OAuth/Keychain, resumable upload в Google Drive (плюс режим делегирования UGOS Pro), загрузка JPEG-альбомов в Google Photos (`appendonly`), пакетный рендер финальных JPEG + выбранных RAW, интеграционные тесты (loopback FTP, mock-плагины NAS/облака, верификация `SHA-256`, восстановление очереди после перезапуска).
