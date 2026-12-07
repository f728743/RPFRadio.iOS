"""Render a short Markdown report from the two machine-readable audit files."""

import csv
from datetime import date, timedelta


def cell(value):
    return value.replace("|", r"\|").replace("\n", " ").replace("\r", " ")


def available(group):
    return group["stages"].get("exported", {}).get("count", 0)


def total(group):
    return sum(stage["count"] for stage in group["stages"].values())


def group_row(name, group, kind):
    status = "Есть" if group["matching_station_in_library"] else "Отсутствует"
    return f"| {cell(name)} | {kind} | {total(group)} | {available(group)} | {status} |"


def summarize(inventory, coverage):
    groups = inventory["source_groups"]
    players = inventory["library_stations"]
    station_names = {name for name in inventory["source_station_objects"].values() if name}
    missing_stations = sorted(station_names - players.keys())
    podcasts = {name: group for name, group in groups.items() if "podcast" in group["source_categories"]}
    podcast_total = sum(total(group) for group in podcasts.values())
    podcast_exported = sum(available(group) for group in podcasts.values())
    podcast_listed = sum(group["matching_station_in_library"] for group in podcasts.values())
    other_missing = {
        name: group for name, group in groups.items()
        if name not in station_names and name not in podcasts and not group["matching_station_in_library"]
    }

    lines = [
        "# Радиобиблиотека · итоги аудита",
        "",
        f"- **Источники в плеере:** {len(players)}.",
        f"- **Именованные станции из базы:** {len(station_names)}. "
        f"В плеере есть {len(station_names) - len(missing_stations)}, отсутствует {len(missing_stations)}.",
        f"- **Подкасты:** {len(podcasts)} серий в базе, {podcast_exported} из {podcast_total} эпизодов в M4A. "
        f"В списке плеера есть {podcast_listed} из {len(podcasts)} серий.",
        "",
        "## Подкасты и отсутствующие источники",
        "",
        "| Источник | Вид | Записей в базе | Есть M4A | В списке плеера |",
        "| --- | --- | ---: | ---: | --- |",
    ]
    for name in missing_stations:
        if name in groups:
            lines.append(group_row(name, groups[name], "Станция"))
        else:
            lines.append(f"| {cell(name)} | Станция | — | — | Отсутствует |")
    for name, group in sorted(podcasts.items()):
        lines.append(group_row(name, group, "Подкаст"))
    for name, group in sorted(other_missing.items()):
        kind = "Клубный сет" if "set" in group["source_categories"] else "Другая группа"
        lines.append(group_row(name, group, kind))
    if not (missing_stations or podcasts or other_missing):
        lines.append("| Нет строк для проверки | — | — | — | — |")
    lines += [
        "",
        "Записи посчитаны по физическим файлам. Аудио одной станции может использоваться и в других источниках.",
        "Сводка охватывает именованные объекты и группы сохранённой базы. Условия разблокировки проверяются отдельно.",
        "",
        "## Категории без выходов",
        "",
    ]
    with coverage.open(encoding="utf-8", newline="") as stream:
        period = stream.readline().strip()
        quiet = [
            (row["Station"], row["Role"])
            for row in csv.DictReader(stream, delimiter="\t")
            if row["Type"] == "programme" and row["Airings"] == "0"
        ]
    lines.extend(f"- {station} — `{role}`" for station, role in quiet)
    if not quiet:
        lines.append("Все проверенные категории прозвучали хотя бы один раз.")
    first, end = map(int, period.removeprefix("UTC days ").split("..<"))
    epoch = date(1970, 1, 1)
    start_date = epoch + timedelta(days=first)
    end_date = epoch + timedelta(days=end - 1)
    lines += [
        "",
        f"Контрольный период · {start_date:%d.%m.%Y} — {end_date:%d.%m.%Y} включительно (UTC).",
        "Ноль выходов относится к этому периоду. Причину проверяют по правилам станции.",
        "",
        f"SHA-256 библиотеки · `{inventory['library_sha256']}`.",
    ]
    return "\n".join(lines) + "\n"
