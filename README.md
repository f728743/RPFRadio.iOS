# RPF Radio для iOS

Плеер собирает суточный эфир из аудиозаписей и правил станции. При переключении станций вы попадаете на текущий момент эфира. Расписание можно посмотреть в **Schedule**. Также поддерживаются прямые HTTPS-потоки.

## Первый запуск

1. Откройте `RPFRadio.iOS.xcodeproj` в Xcode с поддержкой iOS 27.2. Выберите схему `RPFRadio.iOS`, симулятор iPhone и нажмите Run.
2. Нажмите **+** для открытия **Sources**.
3. Подключите источник и выберите станцию.

| Источник | Как открыть |
| --- | --- |
| Установленная библиотека | **Open Local Library** повторно сканирует папки приложения |
| Библиотека на сервере | Введите HTTPS-адрес папки с `rpf_radio.json` и нажмите **Open Remote Library** |
| Интернет-радио | Введите прямой HTTPS-адрес потока и нажмите **Play Internet Radio** |

Аудиобиблиотека поставляется отдельно. Для собственного экспорта сохраните относительные пути из каталога.

## Установка библиотеки в симулятор

После первого запуска приложения укажите путь к папке экспорта. Если используете GTA6RadioExtractor, подойдёт его папка `data/Exports/M4A`. Можно воспользоваться скриптом экстрактора `3 Copy to Simulator.command` или скопировать папку вручную.

```sh
export RPF_LIBRARY="/путь/к/M4A"
app=$(xcrun simctl get_app_container booted com.f728743.RPFRadioiOS data) &&
  test -f "$RPF_LIBRARY/rpf_radio.json" &&
  ditto "$RPF_LIBRARY" "$app/Library/Application Support/RPFRadio/Libraries/gta-vi"
```

Нажмите **Open Local Library**. Если станций нет, проверьте, что файл лежит непосредственно в `Libraries/gta-vi/rpf_radio.json`. Для другой коллекции используйте отдельную подпапку.

## Проверки

Из корня проекта на macOS со Swift 6.2 или новее выполните `swift test`. Пакет проверяет загрузку библиотеки и расчёт эфира. Интерфейс и аудиоплеер собираются в Xcode.

Тесты с реальным экспортом читают папку из `RPF_LIBRARY` и пропускаются, если переменная не задана. Для проверки порядка выпусков WKTT аудиофайлы не нужны.

```sh
swift test --filter ProgrammeTests.testSequentialEpisodesResumeAfterAdsAndWrapIndependently
```

## Документация

- [Формат библиотеки и правила станций](docs/library-format.md)
- [Архитектура плеера](docs/radio-architecture.md)
- [Расчёт эфира на примере Back Country Radio](docs/playlist-generation.md)
- [Происхождение правил](docs/rule-origins.md)
- [Контрольный отчёт по станциям](docs/station-report.md)
