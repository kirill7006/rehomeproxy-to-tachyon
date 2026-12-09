<div align="center">

# `HomeProxy` / `re:homeproxy` → **Tachyon 2.0**

**Безопасный интерактивный переключатель для роутеров на OpenWrt 25+**  
Переводит классический **`HomeProxy`** (`luci-app-homeproxy`, `sing-box` / `sing-box-tiny`, режимы `tun` и `redirect_tproxy`) и **`re:homeproxy`** (`luci-app-re-homeproxy`, `sing-box-extended` / `hiddify-core`) на **Tachyon 2.0** без удаления старых пакетов, с минимальным простоем интернета и автоматическим откатом при любом сбое.

[![OpenWrt 25+](https://img.shields.io/badge/OpenWrt-25%2B_(apk%20%2F%20fw4)-00B5E2?style=flat-square&logo=openwrt&logoColor=white)](https://openwrt.org/)
[![Tachyon 2.0](https://img.shields.io/badge/Tachyon-2.0-7C3AED?style=flat-square)](https://github.com/Dushnilin/tachyon)
[![Netis NX62](https://img.shields.io/badge/Tested_Profile-Netis_NX62_(MT7986A)-10B981?style=flat-square)](#требования-и-особенности-netis-nx62)
[![POSIX sh](https://img.shields.io/badge/Shell-POSIX_sh_(BusyBox_ash)-4B5563?style=flat-square&logo=gnubash&logoColor=white)](hp-tachyon.sh)
[![License MIT](https://img.shields.io/badge/License-MIT-F59E0B?style=flat-square)](LICENSE)

[Быстрый старт](#быстрый-старт-одна-команда-по-ssh) •
[Как это работает](#как-работает-скрипт) •
[Требования и Netis NX62](#требования-и-особенности-netis-nx62) •
[Параметры](#дополнительные-параметры-запуска) •
[Откат](#управление-и-откат-после-установки) •
[После установки](#что-делать-после-перехода-на-tachyon)

</div>

---

> [!IMPORTANT]
> **Правила, подписки и узлы нужно будет настроить самостоятельно!**
>
> Скрипт `hp-tachyon.sh` сохраняет резервную копию ваших старых настроек в `/root/homeproxy-backup/`, но **не переносит** правила маршрутизации, списки обхода, подписки и прокси-узлы в формат Tachyon автоматически.
>
> После завершения переключения откройте веб-панель Tachyon (`http://192.168.1.1:1680`) и самостоятельно задайте свои узлы, подписки и правила.

---

## Как работает скрипт

```mermaid
flowchart LR
    Pre["0. Диагностика (--dry-run)<br/>OpenWrt 25+, Flash /overlay, RAM, GitHub"] --> S1["1. Подготовка в /tmp<br/>apk-зависимости + APK + SHA-256<br/>(текущий прокси ещё работает)"]
    S1 --> S2["2. Бэкап и мягкий стоп<br/>/root/homeproxy-backup/<br/>Стоп без удаления пакетов"]
    S2 --> S3["3. Оффлайн-установка<br/>tachyon-core + tachyon из /tmp<br/>Очистка кэша LuCI + запуск"]
    S3 --> S4{"4. Проверка здоровья<br/>tachyon, table 100, fw4,<br/>tachyon doctor"}
    S4 -- "Все проверки OK" --> Done["Готово: Tachyon 2.0 активен"]
    S4 -- "Любой сбой" --> Roll["Автооткат к HomeProxy / re:homeproxy"]
```

1. **Предварительная проверка и симуляция (`--dry-run` перед стартом):** проверяет OpenWrt `25+` (`apk`, `fw4`), архитектуру, свободное место во Flash (`/overlay`) и `/tmp`, RAM, распознаёт **HomeProxy** (`luci-app-homeproxy`) или **re:homeproxy** (`luci-app-re-homeproxy`), ядро (`sing-box` / `sing-box-tiny` / `sing-box-extended` / `hiddify-core`), режим `tun` / `redirect_tproxy`, `AdGuard Home`, `Flow Offloading` и доступность релизов Tachyon `v2.x` на GitHub.
2. **Этап 1/4 — без обрыва интернета:** пока `HomeProxy` / `re:homeproxy` ещё работает, доустанавливает недостающие зависимости через `apk`, скачивает `tachyon-core` и `tachyon` в `/tmp` (напрямую, через локальный mixed-порт или через зеркала GitHub) и сверяет контрольные суммы `SHA-256`.
3. **Этап 2/4 — бэкап и мягкая остановка:** сохраняет конфиги и состояние в `/root/homeproxy-backup/`, останавливает и убирает из автозапуска `homeproxy`, `sing-box`, `sing-box-extended`, `hiddify-core`, `zapret2`, `ciadpi`, подчищает TUN-интерфейс (`singtun0` или заданный в `homeproxy.infra.tun_name`), `ip rule` маршрутизации и временные правила `dnsmasq`. **Сами пакеты и конфиги `HomeProxy` / `re:homeproxy` не удаляются.**
4. **Этап 3/4 — оффлайн-установка:** устанавливает уже скачанные `.apk`-пакеты из `/tmp`, сбрасывает кэш LuCI и запускает Tachyon 2.0.
5. **Этап 4/4 — контроль здоровья и автооткат:** ожидает готовности процессов `tachyon` и `tachyon-core`, таблицы маршрутизации `table 100`, таблицы `inet TachyonTable`, прохождения `fw4 check` и отчёта `tachyon doctor`. При любой ошибке скрипт **автоматически откатывается и поднимает ваш прежний стек**.

---

## Быстрый старт (одна команда по SSH)

Подключитесь к роутеру по SSH (`ssh root@192.168.1.1`) и выберите подходящую команду.

### 1. Проверить роутер без изменений (симуляция / Dry-Run)

```sh
curl -fsSL -o /tmp/hp-tachyon.sh https://raw.githubusercontent.com/kirill7006/rehomeproxy-to-tachyon/main/hp-tachyon.sh && sh /tmp/hp-tachyon.sh --dry-run
```

### 2. Интерактивная установка (покажет 4 этапа и спросит подтверждение «д/н»)

```sh
curl -fsSL -o /tmp/hp-tachyon.sh https://raw.githubusercontent.com/kirill7006/rehomeproxy-to-tachyon/main/hp-tachyon.sh && sh /tmp/hp-tachyon.sh
```

### 3. Фоновый режим (защита от обрыва SSH)

Если соединение по SSH нестабильно, запустите с флагом `--bg` — скрипт отвяжется от терминала с защитой от `SIGHUP`:

```sh
curl -fsSL -o /tmp/hp-tachyon.sh https://raw.githubusercontent.com/kirill7006/rehomeproxy-to-tachyon/main/hp-tachyon.sh && sh /tmp/hp-tachyon.sh --bg
```

Следить за ходом работы в реальном времени:
```sh
tail -f /tmp/hp-tachyon.log
```

> [!TIP]
> Если `raw.githubusercontent.com` не открывается с роутера напрямую, скачайте скрипт через зеркало `gh-proxy.org`:
> ```sh
> curl -fsSL -o /tmp/hp-tachyon.sh https://gh-proxy.org/https://raw.githubusercontent.com/kirill7006/rehomeproxy-to-tachyon/main/hp-tachyon.sh && sh /tmp/hp-tachyon.sh
> ```

---

## Требования и особенности Netis NX62

| Параметр | Требование / Характеристика |
| :--- | :--- |
| **Система** | Строго **OpenWrt 25+** (`apk`, `fw4`, `procd`) |
| **Flash (`/overlay`) для `full`** | От **28 МБ** свободного места (по умолчанию) |
| **Flash (`/overlay`) для `--light`** | От **16 МБ** свободного места (уменьшенный размер без лишних geo-баз) |
| **Память `/tmp` (RAM)** | Не менее **35 МБ** свободно для временного скачивания `.apk` |

### Профиль Netis NX62 (`MT7986A / Filogic 830`)

Скрипт проверялся на тестовом стенде с учётом особенностей **Netis NX62** (клон Netcore N60 Pro):

| Особенность | Что это значит при переключении |
| :--- | :--- |
| **Архитектура `aarch64_cortex-a53`** | Автоматически выбираются пакеты `aarch64` для Tachyon 2.0 |
| **Память: 512 МБ RAM / 128 МБ SPI-NAND** | Один раздел `ubi` (~80–95 МБ полезного `/overlay` со сжатием **UBIFS**) вмещает `HomeProxy` / `re:homeproxy` (даже с `sing-box-extended`) и полную версию Tachyon одновременно без удаления старых пакетов |
| **Hardware / Software Flow Offloading** | Вручную отключать ничего не нужно — Tachyon 2.0 сам добавляет исключение для `TPROXY`-трафика в `fw4` |

---

## Дополнительные параметры запуска

По умолчанию устанавливается канал **`auto`** (выбирает стабильный релиз `v2.x`, а если стабильный релиз не опубликован — актуальный релиз ветки `v2.x`, автоматически отбрасывая старую ветку `1.x`) и полная редакция **`full`**. Поведение можно изменить флагами:

| Флаг | Назначение |
| :--- | :--- |
| `--light` | Облегчённая сборка `_light` (экономит место на Flash) |
| `--channel stable` | Ставить строго стабильный релиз `v2.x` без `beta`/`rc` |
| `--channel beta` / `--prerelease` | Актуальный релиз ветки `v2.x` (включая pre-release) |
| `--tag v2.0.2-beta.8` | Указать конкретный тег Tachyon |
| `--mirror <url>` | Задать своё зеркало GitHub (например, `https://gh-proxy.org/`) |
| `--proxy <url>` | Скачивать через указанный прокси (например, `http://127.0.0.1:5330`) |
| `-y` / `--yes` | Выполнить переключение без интерактивного подтверждения |

---

## Управление и откат после установки

Команды для уже скачанного `/tmp/hp-tachyon.sh` *(после перезагрузки `/tmp` очищается — при необходимости скачайте файл заново)*:

| Задача | Команда |
| :--- | :--- |
| Показать статус служб, Flash, `table 100` и `tachyon doctor` | `sh /tmp/hp-tachyon.sh --status` |
| **Вернуть `HomeProxy` / `re:homeproxy`** (остановить Tachyon и включить старый стек) | `sh /tmp/hp-tachyon.sh --rollback` |
| **Переключиться обратно на Tachyon** (когда он уже установлен) | `sh /tmp/hp-tachyon.sh --use-tachyon` |

---

## Что делать после перехода на Tachyon

1. Откройте веб-интерфейс Tachyon: **`http://192.168.1.1:1680`** *(или адрес роутера, который скрипт автоматически выведет в конце работы, а также раздел **LuCI → Службы → Tachyon**)*.
2. **Самостоятельно добавьте подписки / прокси-узлы и настройте правила маршрутизации**, так как правила из `HomeProxy` / `re:homeproxy` автоматически не переносятся.
3. Резервная копия ваших прежних конфигов сохранена в `/root/homeproxy-backup/` (`homeproxy.uci`, `configs-backup.tar.gz`, `state.env`).

> [!NOTE]
> - Если на роутере установлен **AdGuard Home**, проверьте совместимость DNS-перенаправления в настройках Tachyon.
> - Для возврата на `HomeProxy` / `re:homeproxy` в любой момент достаточно выполнить `sh /tmp/hp-tachyon.sh --rollback`.

---

## Лицензия

Распространяется по лицензии [MIT](LICENSE).
