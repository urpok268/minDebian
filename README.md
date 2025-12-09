# minDebian

`minDebian` — это скрипт для сборки собственного **Debian XFCE Live ISO** (ориентирован на запуск в VMware / BIOS/Legacy), с корректной работой загрузочного меню `isolinux`/`vesamenu.c32` и автоматическим поиском всех необходимых `COM32`-модулей.

Скрипт автоматически копирует нужные файлы (`vesamenu.c32`, `libcom32.c32`, `libutil.c32`, `libmenu.c32`, `ldlinux.c32` и др.) в каталог `isolinux`.

Готовые ISO-образы можно скачать на странице [Releases](https://github.com/urpok268/minDebian/releases).

---

## Основные возможности

- Сборка минимального **Debian bookworm amd64 Live** на базе `debootstrap`.
- Графическая среда **XFCE** с дисплей-менеджером **LightDM**.
- Автовход пользователя **`live`** в XFCE.
- Предустановленные:
  - `firefox-esr`
  - `xfce4-terminal`
  - `NetworkManager` + `network-manager-gnome`
  - `open-vm-tools` и `open-vm-tools-desktop`
  - Базовые утилиты (`curl`, `nano`, `ca-certificates`, `gvfs`, `xdg-user-dirs`, `xdg-utils` и др.).
- Автоматический поиск и копирование всех критичных модулей Syslinux/Isolinux:
  - `isolinux.bin`, `ldlinux.c32`
  - `vesamenu.c32`, `libcom32.c32`, `libutil.c32`, `libmenu.c32`, `menu.c32` (если найден)
- Авто-проверка зеркала Debian и повторные попытки при сетевых ошибках.
- Сборка **hybrid ISO** (если установлен `isohybrid`), подходящего и для записи на флешку.
- Автоматическая конфигурация:
  - локалей `en_US.UTF-8` и `ru_RU.UTF-8`
  - часового пояса `Etc/UTC`
  - пользователя `live` с sudo без пароля
  - автологина `live` в LightDM/XFCE
- Поддержка **VMware shared folders** через юнит `vmhgfs.mount` (`/mnt/hgfs`).

---

## Требования

Хост-система: **Ubuntu/Debian** (рекомендуется современная версия).

Необходимые пакеты на хосте:

```bash
sudo apt update && sudo apt install -y \
  debootstrap squashfs-tools genisoimage syslinux-utils isolinux xorriso \
  curl ca-certificates
  ```
