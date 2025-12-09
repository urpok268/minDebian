#!/usr/bin/env bash
# make-iso-fixed.sh
# Debian XFCE Live ISO (BIOS) — исправлено «Failed to load libcom32.c32/vesamenu.c32»
# Убрана проверка свободного места. Добавлен авто-поиск и копирование всех нужных COM32-модулей.
#
# Использование:
#   chmod +x make-iso-fixed.sh
#   ./make-iso-fixed.sh
#
# Требуется (на хосте Ubuntu/Debian):
#   sudo apt update && sudo apt install -y \
#     debootstrap squashfs-tools genisoimage syslinux-utils isolinux xorriso \
#     curl ca-certificates

set -euo pipefail

# ===== Настройки =====
DIST="${DIST:-bookworm}"          # Debian release
ARCH="${ARCH:-amd64}"             # Архитектура
MIRROR="${MIRROR:-http://deb.debian.org/debian}"

WORKDIR="${WORKDIR:-${PWD}/debian-live}"
CHROOT="${CHROOT:-${WORKDIR}/chroot}"
IMAGEDIR="${IMAGEDIR:-${WORKDIR}/image}"
ISOLINUXDIR="${ISOLINUXDIR:-${IMAGEDIR}/isolinux}"
LIVEDIR="${LIVEDIR:-${IMAGEDIR}/live}"

ISOLABEL="${ISOLABEL:-DEBIAN_XFCE_VM}"
ISONAME="${ISONAME:-debian-xfce-vmware.iso}"

HOSTNAME_VAL="${HOSTNAME_VAL:-debian-live}"
LIVEUSER="${LIVEUSER:-live}"
LIVEPASS="${LIVEPASS:-live}"

RETRIES="${RETRIES:-3}"           # Повторы сетевых операций и debootstrap

# ===== Пакеты в ISO =====
PKG_BASE=(
  linux-image-amd64 systemd-sysv live-boot live-boot-initramfs-tools
  live-config live-config-systemd sudo dbus
)
PKG_XFCE=(
  xorg xfce4 lightdm lightdm-gtk-greeter xfce4-terminal
  firefox-esr network-manager network-manager-gnome
  open-vm-tools open-vm-tools-desktop xdg-user-dirs xdg-utils
  gvfs gvfs-backends ca-certificates curl nano
)

# ===== Пути для необходимых бинарников и модулей =====
DEBOOTSTRAP_BIN=""
GENISO_BIN=""
XORRISO_BIN=""
ISOHYBRID_BIN=""

ISOLINUX_BIN=""    # isolinux.bin
LDLINUX_C32=""     # ldlinux.c32
# Модули, требуемые vesamenu.c32 (иначе «Failed to load libcom32.c32/libutil.c32/libmenu.c32»)
VESAMENU_C32=""
LIBCOM32_C32=""
LIBUTIL_C32=""
LIBMENU_C32=""
MENU_C32=""

# ===== Утилиты =====
log()  { echo -e "\033[1;34m[INFO]\033[0m $*"; }
warn() { echo -e "\033[1;33m[WARN]\033[0m $*"; }
err()  { echo -e "\033[1;31m[ERR ]\033[0m $*" >&2; }
die()  { err "$*"; exit 1; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Не найдена команда '$1'. Установите её и повторите."
}

confirm_root() {
  if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
    warn "Скрипт не запущен от root — использую sudo при необходимости."
    need_cmd sudo
  fi
}

sudo_run() {
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

retry() {
  local max=${1:-3}; shift
  local n=0 delay=3
  until "$@"; do
    n=$((n+1))
    if (( n >= max )); then return 1; fi
    warn "Команда не удалась. Повтор $n/$max через ${delay}s: $*"
    sleep "$delay"; delay=$((delay*2))
  done
}

find_first() {
  # find_first "имя_файла" "dir1" "dir2" ...
  local name="$1"; shift
  local d hit
  for d in "$@"; do
    [[ -d "$d" ]] || continue
    hit=$(find "$d" -type f -name "$name" -print -quit 2>/dev/null || true)
    [[ -n "$hit" ]] && { echo "$hit"; return 0; }
  done
  return 1
}

detect_paths() {
  log "Поиск инструментов и модулей syslinux/isolinux…"

  # debootstrap
  DEBOOTSTRAP_BIN="$(command -v debootstrap || true)"
  [[ -n "$DEBOOTSTRAP_BIN" ]] || die "debootstrap не найден. Установите пакет: debootstrap"

  # genisoimage/xorriso
  GENISO_BIN="$(command -v genisoimage || true)"
  if [[ -z "$GENISO_BIN" ]]; then
    XORRISO_BIN="$(command -v xorriso || true)"
    [[ -n "$XORRISO_BIN" ]] || die "Не найден ни genisoimage, ни xorriso."
  fi

  # isohybrid (опционально)
  ISOHYBRID_BIN="$(command -v isohybrid || true)"
  [[ -n "$ISOHYBRID_BIN" ]] || warn "isohybrid не найден — гибридизацию ISO пропущу."

  # кандидаты директорий модулей syslinux
  local candidates=(
    /usr/lib/ISOLINUX
    /usr/lib/syslinux/modules/bios
    /usr/lib/syslinux
    /usr/lib/x86_64-linux-gnu/syslinux
    /usr/share/syslinux
    /usr/lib
  )

  # isolinux.bin
  ISOLINUX_BIN=$(dpkg -L isolinux 2>/dev/null | grep -m1 '/isolinux.bin$' || true)
  [[ -n "$ISOLINUX_BIN" ]] || ISOLINUX_BIN=$(find_first "isolinux.bin" "${candidates[@]}" || true)
  [[ -n "$ISOLINUX_BIN" ]] || die "Не нашёл isolinux.bin (пакет 'isolinux')."

  # ldlinux.c32
  LDLINUX_C32=$(dpkg -L syslinux-common 2>/dev/null | grep -m1 '/ldlinux.c32$' || true)
  [[ -n "$LDLINUX_C32" ]] || LDLINUX_C32=$(find_first "ldlinux.c32" "${candidates[@]}" || true)
  [[ -n "$LDLINUX_C32" ]] || die "Не нашёл ldlinux.c32 (пакет 'syslinux-common')."

  # vesamenu.c32 и зависимости: libcom32.c32, libutil.c32, libmenu.c32 (+menu.c32 на всякий)
  VESAMENU_C32=$(dpkg -L syslinux-common 2>/dev/null | grep -m1 '/vesamenu.c32$' || true)
  [[ -n "$VESAMENU_C32" ]] || VESAMENU_C32=$(find_first "vesamenu.c32" "${candidates[@]}" || true)
  [[ -n "$VESAMENU_C32" ]] || die "Не нашёл vesamenu.c32 (пакет 'syslinux-common')."

  LIBCOM32_C32=$(dpkg -L syslinux-common 2>/dev/null | grep -m1 '/libcom32.c32$' || true)
  [[ -n "$LIBCOM32_C32" ]] || LIBCOM32_C32=$(find_first "libcom32.c32" "${candidates[@]}" || true)
  [[ -n "$LIBCOM32_C32" ]] || die "Не нашёл libcom32.c32."

  LIBUTIL_C32=$(dpkg -L syslinux-common 2>/dev/null | grep -m1 '/libutil.c32$' || true)
  [[ -n "$LIBUTIL_C32" ]] || LIBUTIL_C32=$(find_first "libutil.c32" "${candidates[@]}" || true)
  [[ -n "$LIBUTIL_C32" ]] || die "Не нашёл libutil.c32."

  LIBMENU_C32=$(dpkg -L syslinux-common 2>/dev/null | grep -m1 '/libmenu.c32$' || true)
  [[ -n "$LIBMENU_C32" ]] || LIBMENU_C32=$(find_first "libmenu.c32" "${candidates[@]}" || true)
  [[ -n "$LIBMENU_C32" ]] || die "Не нашёл libmenu.c32."

  MENU_C32=$(dpkg -L syslinux-common 2>/dev/null | grep -m1 '/menu.c32$' || true)
  [[ -z "$MENU_C32" ]] && MENU_C32=$(find_first "menu.c32" "${candidates[@]}" || true)
  [[ -n "$MENU_C32" ]] || warn "menu.c32 не найден (не критично, используется vesamenu.c32)."
}

check_network() {
  need_cmd curl
  log "Проверка доступности зеркала: ${MIRROR}"
  retry "$RETRIES" curl -fsI --retry 3 --retry-delay 2 "${MIRROR}/dists/${DIST}/Release" >/dev/null \
    || die "Зеркало недоступно или нет релиза ${DIST}: ${MIRROR}"
}

prepare_dirs() {
  log "Подготовка каталогов: ${WORKDIR}"
  rm -rf "${WORKDIR}"
  mkdir -p "${CHROOT}" "${ISOLINUXDIR}" "${LIVEDIR}"
}

mount_bind() {
  log "Монтирование /proc,/sys,/dev в chroot…"
  sudo_run mount --bind /proc     "${CHROOT}/proc"
  sudo_run mount --bind /sys      "${CHROOT}/sys"
  sudo_run mount --bind /dev      "${CHROOT}/dev"
  sudo_run mount --bind /dev/pts  "${CHROOT}/dev/pts"
}

umount_bind() {
  log "Размонтирование псевдо-ФС…"
  for d in dev/pts dev sys proc; do
    mountpoint -q "${CHROOT}/$d" && sudo_run umount -lf "${CHROOT}/$d" || true
  done
}

cleanup() { umount_bind || true; }
trap cleanup EXIT

write_sources_list() {
  cat <<EOF | sudo_run tee "${CHROOT}/etc/apt/sources.list" >/dev/null
deb ${MIRROR} ${DIST} main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security ${DIST}-security main contrib non-free non-free-firmware
deb ${MIRROR} ${DIST}-updates main contrib non-free non-free-firmware
EOF
}

write_locale_tz() {
  echo "en_US.UTF-8 UTF-8" | sudo_run tee "${CHROOT}/etc/locale.gen" >/dev/null
  echo "ru_RU.UTF-8 UTF-8" | sudo_run tee -a "${CHROOT}/etc/locale.gen" >/dev/null
  echo "Etc/UTC"           | sudo_run tee "${CHROOT}/etc/timezone"   >/dev/null
}

write_setup_sh() {
  cat <<'EOS' | sudo_run tee "${CHROOT}/setup.sh" >/dev/null
#!/usr/bin/env bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

apt-get update
apt-get install -y --no-install-recommends locales ca-certificates gnupg
locale-gen
update-locale LANG=en_US.UTF-8

apt-get install -y --no-install-recommends \
  linux-image-amd64 systemd-sysv live-boot live-boot-initramfs-tools \
  live-config live-config-systemd sudo dbus

apt-get install -y --no-install-recommends \
  xorg xfce4 lightdm lightdm-gtk-greeter \
  xfce4-terminal firefox-esr \
  network-manager network-manager-gnome \
  open-vm-tools open-vm-tools-desktop \
  xdg-user-dirs xdg-utils \
  gvfs gvfs-backends curl nano

echo "debian-live" > /etc/hostname

useradd -m -s /bin/bash live || true
echo "live:live" | chpasswd
usermod -aG sudo live
echo "%sudo ALL=(ALL) NOPASSWD: ALL" >/etc/sudoers.d/90-live-nopasswd

mkdir -p /etc/lightdm/lightdm.conf.d
cat >/etc/lightdm/lightdm.conf.d/50-autologin.conf <<'EOL'
[Seat:*]
autologin-user=live
autologin-user-timeout=0
user-session=xfce
EOL

systemctl enable NetworkManager || true
systemctl enable lightdm || true

DESKTOP_DIR="/etc/skel/Desktop"
mkdir -p "${DESKTOP_DIR}"

cat > "${DESKTOP_DIR}/Домашняя папка.desktop" <<'EOD'
[Desktop Entry]
Type=Application
Name=Домашняя папка
Exec=xdg-open ~
Icon=user-home
Terminal=false
Categories=Utility;FileManager;
EOD
chmod +x "${DESKTOP_DIR}/Домашняя папка.desktop"

cat > "${DESKTOP_DIR}/Терминал.desktop" <<'EOD'
[Desktop Entry]
Type=Application
Name=Терминал
Exec=xfce4-terminal
Icon=utilities-terminal
Terminal=false
Categories=System;TerminalEmulator;
EOD
chmod +x "${DESKTOP_DIR}/Терминал.desktop"

install -d -m 0700 /home/live/Desktop
cp -a /etc/skel/Desktop/* /home/live/Desktop/ || true
chown -R live:live /home/live/Desktop
su - live -c 'xdg-user-dirs-update' || true

cat >/etc/systemd/system/vmhgfs.mount <<'EOM'
[Unit]
Description=Mount VMware Host-Guest Filesystem
After=graphical.target vmtoolsd.service

[Mount]
What=.host:/
Where=/mnt/hgfs
Type=fuse.vmhgfs-fuse
Options=allow_other,auto_unmount,uid=1000,gid=1000

[Install]
WantedBy=multi-user.target
EOM
mkdir -p /mnt/hgfs
systemctl enable vmhgfs.mount || true

apt-get clean
rm -rf /var/lib/apt/lists/*

update-initramfs -c -k all
EOS
  sudo_run chmod +x "${CHROOT}/setup.sh"
}

run_debootstrap() {
  log "Запуск debootstrap (с повторами при сбоях tar)…"
  local attempt
  for attempt in $(seq 1 "$RETRIES"); do
    [[ -z "$(ls -A "${CHROOT}" 2>/dev/null || true)" ]] || sudo_run rm -rf "${CHROOT:?}/"* || true

    if retry "$RETRIES" sudo_run "${DEBOOTSTRAP_BIN}" \
        --arch="${ARCH}" --variant=minbase "${DIST}" "${CHROOT}" "${MIRROR}"; then
      log "debootstrap: успешно."
      return 0
    fi

    warn "debootstrap неудачен (попытка ${attempt}/${RETRIES}); очищаю частично загруженные пакеты…"
    sudo_run rm -rf "${CHROOT:?}/var/cache/apt/archives/"* || true
    sleep 2
  done
  die "debootstrap завершился с ошибкой после ${RETRIES} попыток. Проверьте сеть/зеркало."
}

chroot_configure() {
  log "Настройка системы в chroot…"
  mount_bind
  write_sources_list
  write_locale_tz
  write_setup_sh
  sudo_run chroot "${CHROOT}" /bin/bash -c "/setup.sh"
  sudo_run rm -f "${CHROOT}/setup.sh"
  umount_bind
}

make_squashfs() {
  log "Создание filesystem.squashfs…"
  sudo_run mksquashfs "${CHROOT}" "${LIVEDIR}/filesystem.squashfs" -e boot -comp xz -Xdict-size 100% -no-recovery
}

copy_kernel_initrd() {
  log "Копирование ядра и initrd…"
  local kver
  kver=$(ls -1 "${CHROOT}/boot"/vmlinuz-* 2>/dev/null | sed 's|.*/vmlinuz-||' | tail -n1 || true)
  [[ -n "$kver" ]] || die "Не найдено ядро в ${CHROOT}/boot. Проверьте этап установки пакетов."
  sudo_run cp "${CHROOT}/boot/vmlinuz-${kver}"     "${LIVEDIR}/vmlinuz"
  sudo_run cp "${CHROOT}/boot/initrd.img-${kver}"  "${LIVEDIR}/initrd.img"
}

write_isolinux_cfg_and_modules() {
  log "Подготовка isolinux + все необходимые COM32-модули…"
  sudo_run cp "${ISOLINUX_BIN}" "${ISOLINUXDIR}/isolinux.bin"
  sudo_run cp "${LDLINUX_C32}"  "${ISOLINUXDIR}/ldlinux.c32"

  # Критичные зависимости для vesamenu.c32:
  sudo_run cp "${VESAMENU_C32}" "${ISOLINUXDIR}/vesamenu.c32"
  sudo_run cp "${LIBCOM32_C32}" "${ISOLINUXDIR}/libcom32.c32"
  sudo_run cp "${LIBUTIL_C32}"  "${ISOLINUXDIR}/libutil.c32"
  sudo_run cp "${LIBMENU_C32}"  "${ISOLINUXDIR}/libmenu.c32"
  [[ -z "$MENU_C32" ]] || sudo_run cp "${MENU_C32}" "${ISOLINUXDIR}/menu.c32"

  cat <<'CFG' | sudo_run tee "${ISOLINUXDIR}/isolinux.cfg" >/dev/null
UI vesamenu.c32
PROMPT 0
MENU TITLE Debian XFCE Live (VMware)
TIMEOUT 50
DEFAULT live

LABEL live
  MENU LABEL ^Live (XFCE)
  KERNEL /live/vmlinuz
  APPEND initrd=/live/initrd.img boot=live components username=live hostname=debian-live quiet splash

LABEL live-nomodeset
  MENU LABEL Live (XFCE, nomodeset)
  KERNEL /live/vmlinuz
  APPEND initrd=/live/initrd.img boot=live components username=live hostname=debian-live nomodeset
CFG
}

build_iso() {
  log "Сборка ISO…"
  if [[ -n "${GENISO_BIN}" ]]; then
    "${GENISO_BIN}" -o "${ISONAME}" \
      -r -J -V "${ISOLABEL}" -no-emul-boot -boot-load-size 4 -boot-info-table \
      -b isolinux/isolinux.bin -c isolinux/boot.cat \
      -quiet "${IMAGEDIR}"
  else
    "${XORRISO_BIN}" -as mkisofs -o "${ISONAME}" \
      -r -J -V "${ISOLABEL}" -no-emul-boot -boot-load-size 4 -boot-info-table \
      -b isolinux/isolinux.bin -c isolinux/boot.cat \
      "${IMAGEDIR}"
  fi
}

hybridize_iso() {
  if [[ -n "${ISOHYBRID_BIN}" ]]; then
    log "isohybrid…"
    "${ISOHYBRID_BIN}" "${ISONAME}" || warn "isohybrid вернул предупреждение."
  else
    warn "isohybrid отсутствует — пропускаю гибридизацию."
  fi
}

main() {
  confirm_root
  need_cmd awk
  detect_paths
  check_network
  prepare_dirs

  run_debootstrap
  chroot_configure
  make_squashfs
  copy_kernel_initrd
  write_isolinux_cfg_and_modules
  build_iso
  hybridize_iso

  log "Готово: ${ISONAME}"
  log "Загрузите ISO в VMware (BIOS/legacy). Если меню не показывается — убедитесь, что все *.c32 лежат в каталоге isolinux."
}

main "$@"
