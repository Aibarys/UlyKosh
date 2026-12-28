# Жаяу · Jaiau

Фитнес-путешествие для iOS: шаги из «Здоровья» превращаются в километры пешего пути по реальным дорогам Казахстана, из любого города в любой. Четыре сезонных «великих кочевья» остались как готовые маршруты.

Проект называется Jaiau, бренд приложения — «Жаяу». От прежнего названия UlyKosh намеренно остались идентификаторы, которые нельзя менять:

- bundle ID `kz.ulykosh.UlyKosh` и `kz.ulykosh.UlyKosh.Widget` — по ним приложение записано в App Store Connect;
- App Group `group.kz.ulykosh` — общий контейнер приложения и виджета;
- файл `ulykosh-state.json` — сохранённый путь и дневник пользователя;
- `kind` виджета `UlyKoshKm` — по нему iOS узнаёт уже добавленные виджеты.

## Сборка

Проект описан в `project.yml` и генерируется XcodeGen:

```bash
xcodegen generate
open Jaiau.xcodeproj
```

Требования: Xcode 16+, iOS 17+. HealthKit работает в симуляторе, но шагов там нет, поэтому во вкладке «Ещё» есть раздел «Отладка» с кнопками добавления шагов (только в Debug-сборке).

## Структура

- `Jaiau/Data/SpringRoute.swift` — контент маршрута: стоянки, фауна, персонажи, испытания.
- `Jaiau/Models/Encounter.swift`, `Jaiau/Data/EncounterTexts.swift` — встречи дня: природа открывается на первом километре дня, дорога на третьем. Подбираются по месяцу и местности, без повторов, пока есть новые.
- `Jaiau/Geo/StopNature.swift` — звери и растения на стоянках своих маршрутов, из того же каталога: по месяцу, местности и ареалу. Встреченные запоминаются в день прихода.
- `Jaiau/Geo/RoadPeople.swift`, `Jaiau/Data/RoadPeopleTexts.swift` — люди на стоянках своих маршрутов.
- `Jaiau/Data/TrailNotes.swift` — фразы о дороге для главного экрана, по местности и времени года.
- `Jaiau/Services/GameEngine.swift` — игровая логика: шаги → км, стадо, события, стоянки.
- `Jaiau/Services/HealthKitStepSource.swift` — шаги и расстояние по часам. Берутся общие итоги «Здоровья», без разделения по приложениям и устройствам: повторы убирает само «Здоровье».
- `Jaiau/Services/StateStore.swift` — сохранение, резервная копия `ulykosh-state.backup.json` и отложенные повреждённые файлы.
- `Jaiau/Views/` — экраны: онбординг, «Дорога», «Маршрут», «Аул», «Ещё».

## Выпуск в TestFlight

```bash
./scripts/test.sh            # тесты
./scripts/archive.sh upload  # +1 к номеру сборки, коммит, Release-архив, выгрузка в App Store Connect
```

Сборки для симулятора и устройства кладутся в `~/Library/Caches/Jaiau/build`, вне папки проекта, потому что она синхронизируется iCloud и его атрибуты ломают подпись.

Раздел «Отладка» в настройках виден в Debug- и TestFlight-сборках и скрыт в App Store.
Политика конфиденциальности публикуется из `docs/` через GitHub Pages.

## Данные карты

Населённые пункты, границы областей и дороги взяты из OpenStreetMap (© участники OpenStreetMap, лицензия ODbL).
Пересобрать `kz-places.json` и `kz-roads.bin`:

```bash
pip install osmium
curl -L -o kazakhstan-latest.osm.pbf https://download.geofabrik.de/asia/kazakhstan-latest.osm.pbf
python3 scripts/prepare_osm.py kazakhstan-latest.osm.pbf
```

Контур страны, реки, озёра и рельеф — Natural Earth (`scripts/prepare_map_data.py`).
