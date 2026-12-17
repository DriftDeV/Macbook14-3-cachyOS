#!/bin/bash
# Chiavetta USB avviabile con CachyOS per il MacBookPro14,3, preparata da macOS o da Linux.
#
# Serve soprattutto quando si vuole dedicare TUTTO il disco a Linux: l'installatore (Calamares, "cancella il disco")
# riscrive anche la partizione EFI di Apple, che contiene il firmware del chip T1 (Touch Bar, Touch ID, webcam,
# sensore di luce). Senza una copia quel firmware è perso. Questo script lo salva sulla chiavetta, con checksum e uno
# script di ripristino da lanciare dopo l'installazione.
#
# Cosa mette sulla chiavetta (FAT32, etichetta CACHYOS; su Linux la partizione è di tipo "EFI System"):
#   - la ISO di CachyOS (scaricata e verificata da qui, oppure --iso) estratta, con l'avvio che cerca la chiavetta
#     per etichetta (archisolabel=CACHYOS) invece che per UUID: la live resta modificabile;
#   - macbook14-3/efi-backup: copia di EFI/APPLE (+ EFI/OC se c'è) della EFI di QUESTO Mac, con SHA256SUMS e
#     ripristina.sh. Solo se il computer su cui giri è un MacBookPro14,3 (o con --efi-from);
#   - macbook14-3/wifi-live.sh + macbook14-3/wifi: Wi-Fi del BCM43602 nella live (senza file NVRAM il chip va male).
#     Da Linux su questo Mac con il Wi-Fi già sistemato (scripts/install-wifi.sh) copia NVRAM e firmware pronti;
#     altrimenti li genera nella live dal chip con mbp143-wifi (python3 nella live [NV]).
#     Con --embed-wifi (solo Linux) li mette dentro la live (airootfs.sfs): niente comando da lanciare;
#   - Macbook14-3-cachyOS.tar.gz: questa repo con patches/, dkms/, pkgs/ e gli script, per il post-installazione.
#
# Uso (da root: sudo):
#   cachyos/prepare-usb.sh --device diskN                          piano, non cambia niente
#   cachyos/prepare-usb.sh --download-only                         scarica e verifica solo la ISO (senza root)
#   cachyos/prepare-usb.sh --device diskN --execute                esegue (chiede conferma scritta)
#   Opzioni: --iso FILE | --iso-version AAMMGG   (default: l'ultima ISO sul mirror di CachyOS)
#            --sha256 HASH        verifica una ISO data con --iso
#            --workdir DIR        dove tenere la ISO scaricata (default ~/cachyos-mbp143)
#            --embed-wifi         (solo Linux) Wi-Fi dentro airootfs.sfs
#            --no-wifi            non mettere il Wi-Fi della live sulla chiavetta
#            --efi-from DIR       usa DIR (una EFI montata con EFI/APPLE) invece di quella di questo Mac
#            --no-efi-backup      NON copiare la EFI di Apple (sconsigliato se cancelli il disco)
#   macOS: --device diskN (vedi "diskutil list external"); Linux: --device /dev/sdX (vedi "lsblk -o NAME,TRAN,SIZE,MODEL")
#
# Compatibile con bash 3.2 (quella di macOS). Non lanciarlo con --execute senza aver controllato il dispositivo:
# la chiavetta indicata viene CANCELLATA.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
LABEL=CACHYOS
MIRROR="https://mirror.cachyos.org/ISO/desktop"
FALLBACK_VERSION="261122"   # ISO verificata sul mirror il 23/11/2026; se il mirror non risponde si usa questa
FAT_MAX=4294967295
OS="$(uname -s)"
ISO="" ISO_VERSION="" SHA="" DEV="" EXECUTE=0 DOWNLOAD_ONLY=0 EMBED_WIFI=0 EFI_BACKUP=1 EFI_FROM="" WIFI=1
WORKDIR="$HOME/cachyos-mbp143"

log()  { printf '\033[1;34m[*]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[ok]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
usage() { awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "$0"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --device) DEV="${2:-}"; shift ;;
        --iso) ISO="${2:-}"; shift ;;
        --iso-version) ISO_VERSION="${2:-}"; shift ;;
        --sha256) SHA="${2:-}"; shift ;;
        --workdir) WORKDIR="${2:-}"; shift ;;
        --execute) EXECUTE=1 ;;
        --download-only) DOWNLOAD_ONLY=1 ;;
        --embed-wifi) EMBED_WIFI=1 ;;
        --no-wifi) WIFI=0 ;;
        --efi-from) EFI_FROM="${2:-}"; shift ;;
        --no-efi-backup) EFI_BACKUP=0 ;;
        -h|--help) usage; exit 0 ;;
        *) usage; die "Opzione sconosciuta: $1" ;;
    esac
    shift
done

sha256_of() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
# SHA256SUMS di una cartella (stesso formato su macOS e Linux: "hash  ./percorso").
sums_of() {
    ( cd "$1" && find . -type f ! -name SHA256SUMS | LC_ALL=C sort | while IFS= read -r f; do
        printf '%s  %s\n' "$(sha256_of "$f")" "$f"; done )
}
# sed -i portabile (BSD e GNU).
sed_i() { local expr="$1"; shift; local f; for f in "$@"; do sed -e "$expr" "$f" > "$f.tmp" && mv "$f.tmp" "$f"; done; }
this_model() {
    if [ "$OS" = Darwin ]; then sysctl -n hw.model 2>/dev/null; else cat /sys/class/dmi/id/product_name 2>/dev/null || true; fi
}

case "$OS" in Darwin|Linux) ;; *) die "Sistema non supportato: $OS (serve macOS o Linux)." ;; esac
command -v curl >/dev/null || die "Serve curl."
TAR=bsdtar; command -v bsdtar >/dev/null || TAR=tar   # su macOS tar è bsdtar
[ "$OS" = Darwin ] || command -v bsdtar >/dev/null || die "Serve bsdtar per leggere la ISO (pacman -S libarchive)."
if [ "$EMBED_WIFI" = 1 ]; then
    [ "$OS" = Linux ] || die "--embed-wifi funziona solo da Linux (squashfs con permessi e nomi Linux)."
    command -v unsquashfs >/dev/null && command -v mksquashfs >/dev/null || die "--embed-wifi: serve squashfs-tools."
    [ "$WIFI" = 1 ] || die "--embed-wifi e --no-wifi sono in contrasto."
fi
[ -z "$EFI_FROM" ] || [ "$EFI_BACKUP" = 1 ] || die "--efi-from e --no-efi-backup sono in contrasto."

# ------------------------------------------------------------------ chiavetta (controllato PRIMA di tutto il resto)
DEV_BYTES=0 SIZE_DESC="-" MODEL="-"
if [ "$DOWNLOAD_ONLY" = 0 ]; then
    [ -n "$DEV" ] || { usage; die "Indica la chiavetta con --device (oppure --download-only)."; }
    # Deve essere un disco esterno/rimovibile, mai il disco interno.
    if [ "$OS" = Darwin ]; then
        DEV="${DEV#/dev/}"
        case "$DEV" in disk[0-9]|disk[0-9][0-9]) ;; *) die "--device vuole un disco intero, per esempio disk4." ;; esac
        INFO="$(diskutil info "$DEV" 2>/dev/null)" || die "$DEV non trovato (diskutil list external)."
        echo "$INFO" | grep -Eq 'Device Location: +External|Removable Media: +(Removable|Yes)' \
            || die "$DEV non risulta esterno o rimovibile: mi fermo (non tocco dischi interni)."
        SIZE_DESC="$(echo "$INFO" | awk -F: '/Disk Size/{print $2; exit}' | sed -e 's/^ *//' -e 's/ (.*//')"
        MODEL="$(echo "$INFO" | awk -F: '/Media Name/{print $2; exit}' | sed 's/^ *//')"
        DEV_BYTES="$(diskutil info -plist "$DEV" | plutil -extract TotalSize raw -o - - 2>/dev/null || echo 0)"
    else
        [ -b "$DEV" ] || die "$DEV non è un disco (lsblk -o NAME,TRAN,SIZE,MODEL)."
        [ "$(lsblk -dno TYPE "$DEV")" = disk ] || die "--device vuole un disco intero (/dev/sdX), non una partizione."
        TRAN="$(lsblk -dno TRAN "$DEV" | tr -d ' ')"; RM="$(lsblk -dno RM "$DEV" | tr -d ' ')"
        [ "$TRAN" = usb ] || [ "$RM" = 1 ] || die "$DEV non è USB né rimovibile ($TRAN): mi fermo (non tocco dischi interni)."
        if lsblk -nro MOUNTPOINTS "$DEV" 2>/dev/null | grep -Eqx '/|/boot|/home|\[SWAP\]'; then
            die "$DEV contiene il sistema in uso: mi fermo."
        fi
        SIZE_DESC="$(lsblk -dno SIZE "$DEV" | tr -d ' ')"; MODEL="$(lsblk -dno MODEL "$DEV" | sed 's/ *$//')"
        DEV_BYTES="$(lsblk -bdno SIZE "$DEV" | tr -d ' ')"
    fi
fi

# ------------------------------------------------------------------ EFI di Apple: la sorgente va decisa subito
EFI_NOTE="NESSUNA copia (--no-efi-backup)"
if [ "$EFI_BACKUP" = 1 ] && [ "$DOWNLOAD_ONLY" = 0 ]; then
    if [ -n "$EFI_FROM" ]; then
        [ -d "$EFI_FROM/EFI/APPLE" ] || die "--efi-from: $EFI_FROM/EFI/APPLE non esiste."
        EFI_NOTE="copia di EFI/APPLE (+ EFI/OC) da $EFI_FROM"
    else
        M="$(this_model)"
        [ "$M" = "MacBookPro14,3" ] \
            || die "Questo computer è '${M:-sconosciuto}', non un MacBookPro14,3: la sua EFI non servirebbe al 14,3. Usa --efi-from DIR (EFI montata del 14,3) oppure --no-efi-backup."
        EFI_NOTE="copia di EFI/APPLE (+ EFI/OC) della EFI di questo Mac"
    fi
    EFI_NOTE="$EFI_NOTE, con SHA256SUMS e ripristina.sh in macbook14-3/efi-backup"
fi

# ------------------------------------------------------------------ ISO: scelta, scaricamento, verifica
resolve_version() {
    local v list
    list="$(curl -fsSL --max-time 20 "$MIRROR/" 2>/dev/null | grep -Eo 'href="[0-9]{6}/"' | grep -Eo '[0-9]{6}' | sort -rn || true)"
    for v in $list; do
        if curl -fsI --max-time 20 "$MIRROR/$v/cachyos-desktop-linux-$v.iso" >/dev/null 2>&1; then echo "$v"; return 0; fi
    done
    warn "Impossibile leggere il mirror: uso la versione $FALLBACK_VERSION." >&2
    echo "$FALLBACK_VERSION"
}

ISO_URL="" WANT_SHA="" ISO_STATE=""
if [ -n "$ISO" ]; then
    [ -f "$ISO" ] || die "ISO non trovata: $ISO"
    ISO_STATE="file locale"
    WANT_SHA="$(echo "$SHA" | tr 'A-F' 'a-f')"
    if [ -z "$WANT_SHA" ]; then
        case "$(basename "$ISO")" in
            cachyos-desktop-linux-[0-9][0-9][0-9][0-9][0-9][0-9].iso)
                v="$(basename "$ISO" .iso)"; v="${v##*-}"
                WANT_SHA="$(curl -fsSL --max-time 20 "$MIRROR/$v/$(basename "$ISO").sha256" 2>/dev/null | awk '{print $1; exit}' || true)" ;;
        esac
    fi
else
    [ -n "$ISO_VERSION" ] || ISO_VERSION="$(resolve_version)"
    NAME="cachyos-desktop-linux-$ISO_VERSION.iso"
    ISO="$WORKDIR/$NAME"
    ISO_URL="$MIRROR/$ISO_VERSION/$NAME"
    WANT_SHA="$(curl -fsSL --max-time 20 "$ISO_URL.sha256" 2>/dev/null | awk '{print $1; exit}' || true)"
    [ -n "$WANT_SHA" ] || die "Checksum di $NAME non trovato sul mirror ($ISO_URL.sha256): non scarico una ISO che non posso verificare."
    if [ -f "$ISO" ]; then ISO_STATE="già scaricata"; else ISO_STATE="da scaricare"; fi
fi

fetch_iso() {   # scarica (se serve) e verifica
    if [ -n "$ISO_URL" ] && { [ ! -f "$ISO" ] || [ "$(sha256_of "$ISO")" != "$WANT_SHA" ]; }; then
        mkdir -p "$WORKDIR"
        log "Scarico $(basename "$ISO") (circa 3 GB, riprende se interrotto)"
        curl -fL -C - --retry 3 -o "$ISO" "$ISO_URL"
        ISO_STATE="scaricata"
    fi
    if [ -n "$WANT_SHA" ]; then
        log "Verifico lo SHA-256 della ISO"
        [ "$(sha256_of "$ISO")" = "$WANT_SHA" ] || die "SHA-256 della ISO diverso da quello atteso: cancella $ISO e riprova."
        ok "SHA-256 corretto."
    else
        warn "Nessun checksum per questa ISO: non verificata (passa --sha256)."
    fi
    warn "Lo SHA-256 viene dallo stesso mirror: garantisce l'integrità, non l'autenticità. Firma GPG (.iso.sig, chiave F3B607488DB35A47): da verificare a mano."
}

if [ "$DOWNLOAD_ONLY" = 1 ]; then
    fetch_iso
    ok "ISO pronta: $ISO"
    exit 0
fi

ISO_BYTES=0 BIGGEST=0
# La ISO deve entrare in FAT32 (file < 4 GiB) e la chiavetta deve avere spazio. In piano la ISO può non esserci ancora:
# il controllo si rifà dopo lo scaricamento.
check_iso_and_size() {
    local need
    if [ -f "$ISO" ]; then
        ISO_BYTES="$(wc -c < "$ISO" | tr -d ' ')"
        BIGGEST="$($TAR -tvf "$ISO" 2>/dev/null | awk '{ if ($5+0 > m) m = $5+0 } END { printf "%d", m }')"
        [ "$BIGGEST" -le "$FAT_MAX" ] || die "La ISO contiene un file da $BIGGEST byte: non entra in FAT32."
    fi
    need=$(( (ISO_BYTES > 0 ? ISO_BYTES : 3500000000) + 1300000000 ))
    if [ "$DEV_BYTES" -gt 0 ] && [ "$DEV_BYTES" -lt "$need" ]; then
        die "La chiavetta ($SIZE_DESC) è troppo piccola: servono almeno $((need / 1000000000)) GB (ISO + copia EFI + Wi-Fi + repo). Meglio 16 GB."
    fi
}
check_iso_and_size

# Wi-Fi: NVRAM e firmware pronti solo se siamo su Linux su un 14,3 con il Wi-Fi già sistemato.
PREBUILT=""
if [ "$OS" = Linux ] && [ "$(this_model)" = MacBookPro14,3 ]; then
    for f in /usr/lib/firmware/updates/brcm/brcmfmac43602-pcie.*MacBookPro14,3.txt; do
        [ -f "$f" ] && [ -f /usr/lib/firmware/updates/brcm/brcmfmac43602-pcie.bin ] && PREBUILT=/usr/lib/firmware/updates/brcm
    done
fi
[ "$EMBED_WIFI" = 0 ] || [ -n "$PREBUILT" ] \
    || die "--embed-wifi: servono NVRAM e firmware già generati su questo Mac (sudo scripts/install-wifi.sh)."

# ------------------------------------------------------------------ piano
if [ "$WIFI" = 1 ]; then
    if [ -n "$PREBUILT" ]; then WIFI_NOTE="NVRAM + firmware di questo Mac"; else WIFI_NOTE="generati nella live dal chip (mbp143-wifi, serve python3 nella live [NV])"; fi
    [ "$EMBED_WIFI" = 1 ] && WIFI_NOTE="$WIFI_NOTE, dentro airootfs.sfs (nessun comando nella live)"
else
    WIFI_NOTE="NESSUNO (--no-wifi)"
fi
cat <<EOF

Piano ($OS):
  ISO:        $ISO   [$ISO_STATE]$( [ "$ISO_BYTES" -gt 0 ] && echo " $ISO_BYTES byte, file più grande $BIGGEST byte" )
  Chiavetta:  $DEV  $MODEL  $SIZE_DESC   -> CANCELLATA, FAT32 "$LABEL"
  Avvio:      archisosearchuuid=... -> archisolabel=$LABEL (grub, syslinux, systemd-boot)
  EFI Apple:  $EFI_NOTE
  Wi-Fi live: $WIFI_NOTE
  Repo:       Macbook14-3-cachyOS.tar.gz (con patches/, dkms/, pkgs/, scripts/)
EOF
if [ "$EXECUTE" = 0 ]; then
    echo; log "Prova: niente è stato cambiato (nemmeno scaricato). Aggiungi --execute per preparare la chiavetta."
    exit 0
fi
[ "$(id -u)" = 0 ] || die "Serve root: sudo $0 ..."

# ------------------------------------------------------------------ preparo TUTTO prima di cancellare la chiavetta
STAGE="$(mktemp -d)"
MNT="" ESP_MOUNTED_BY_US="" ESP_TMP=""
cleanup() {
    [ -z "$ESP_TMP" ] || { umount "$ESP_TMP" 2>/dev/null || true; rmdir "$ESP_TMP" 2>/dev/null || true; }
    [ -z "$ESP_MOUNTED_BY_US" ] || diskutil unmount "$ESP_MOUNTED_BY_US" >/dev/null 2>&1 || true
    if [ -n "$MNT" ] && [ "$OS" = Linux ] && mountpoint -q "$MNT" 2>/dev/null; then umount "$MNT" || true; rmdir "$MNT" || true; fi
    rm -rf "$STAGE"
}
trap cleanup EXIT

fetch_iso
check_iso_and_size
D="$STAGE/macbook14-3"
mkdir -p "$D"

# ---- copia della EFI di Apple
if [ "$EFI_BACKUP" = 1 ]; then
    log "Copia della EFI di Apple (firmware del T1)"
    ESP_DIR=""
    if [ -n "$EFI_FROM" ]; then
        ESP_DIR="$EFI_FROM"
    elif [ "$OS" = Darwin ]; then
        ESP_DEV="$(diskutil list internal | awk '$2=="EFI"{print $NF; exit}')"
        [ -n "$ESP_DEV" ] || die "Partizione EFI del disco interno non trovata (diskutil list internal)."
        ESP_DIR="$(diskutil info -plist "$ESP_DEV" | plutil -extract MountPoint raw -o - - 2>/dev/null || true)"
        if [ -z "$ESP_DIR" ]; then
            diskutil mount readOnly "$ESP_DEV" >/dev/null || die "Non riesco a montare $ESP_DEV."
            ESP_MOUNTED_BY_US="$ESP_DEV"
            ESP_DIR="$(diskutil info -plist "$ESP_DEV" | plutil -extract MountPoint raw -o - -)"
        fi
    else
        # Prima le partizioni vfat già montate (su CachyOS con Limine è /boot), poi le EFI non montate, in sola lettura.
        for t in $(findmnt -rn -t vfat -o TARGET); do [ -d "$t/EFI/APPLE" ] && { ESP_DIR="$t"; break; }; done
        if [ -z "$ESP_DIR" ]; then
            for p in $(lsblk -rno PATH,PARTTYPE | awk 'tolower($2)=="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"{print $1}'); do
                ESP_TMP="$(mktemp -d)"
                if mount -o ro "$p" "$ESP_TMP" 2>/dev/null; then
                    [ -d "$ESP_TMP/EFI/APPLE" ] && { ESP_DIR="$ESP_TMP"; break; }
                    umount "$ESP_TMP"
                fi
                rmdir "$ESP_TMP"; ESP_TMP=""
            done
        fi
    fi
    [ -n "$ESP_DIR" ] && [ -d "$ESP_DIR/EFI/APPLE" ] \
        || die "EFI con EFI/APPLE non trovata: senza questa copia NON cancellare il disco. (Già cancellata? Usa --efi-from con un backup.)"
    [ -f "$ESP_DIR/EFI/APPLE/EMBEDDEDOS/combined.memboot" ] || warn "Manca EFI/APPLE/EMBEDDEDOS/combined.memboot (firmware del T1)."
    [ -f "$ESP_DIR/EFI/APPLE/EMBEDDEDOS/FDRData" ] || warn "Manca EFI/APPLE/EMBEDDEDOS/FDRData (calibrazione di Touch ID, docs/touchid-t1.md)."
    B="$D/efi-backup"
    mkdir -p "$B/EFI"
    cp -R "$ESP_DIR/EFI/APPLE" "$B/EFI/"
    [ -d "$ESP_DIR/EFI/OC" ] && cp -R "$ESP_DIR/EFI/OC" "$B/EFI/"
    {
        echo "Copia della EFI di Apple fatta il $(date '+%Y-%m-%d %H:%M:%S') da $(this_model) ($OS), sorgente: $ESP_DIR"
        if [ "$OS" = Darwin ]; then diskutil list internal 2>/dev/null; else lsblk -o NAME,SIZE,FSTYPE,PARTTYPENAME,MOUNTPOINTS 2>/dev/null; fi
    } > "$B/INFO.txt" || true
    sums_of "$B" > "$B/SHA256SUMS"
    ( cd "$B" && while IFS= read -r line; do
        h="${line%%  *}"; f="${line#*  }"
        [ "$(sha256_of "$f")" = "$h" ] || die "Copia di $f diversa dall'originale."
      done < SHA256SUMS )
    # La copia deve coincidere con la sorgente, non solo con se stessa.
    ( cd "$ESP_DIR" && for f in EFI/APPLE/EMBEDDEDOS/combined.memboot EFI/APPLE/EMBEDDEDOS/FDRData; do
        [ -f "$f" ] || continue
        [ "$(sha256_of "$f")" = "$(sha256_of "$B/$f")" ] || die "$f copiato in modo diverso dall'originale."
      done )
    ok "EFI/APPLE$( [ -d "$B/EFI/OC" ] && echo ' + EFI/OC') copiati e verificati ($(wc -l < "$B/SHA256SUMS" | tr -d ' ') file)."
    cat > "$B/ripristina.sh" <<'EOF'
#!/bin/bash
# Rimette EFI/APPLE (firmware del T1) e, se c'era, EFI/OC nella partizione EFI del sistema installato.
#   sudo bash ripristina.sh              cerca da sola la EFI (/boot, /boot/efi, /efi)
#   sudo bash ripristina.sh /boot        oppure indicala tu
# Copia solo i file mancanti; quelli presenti ma diversi li segnala senza toccarli. Poi: spegnimento completo
# (Arresta il sistema, NON riavvia), ~30 s, riaccensione: il Mac carica il firmware nel T1 solo all'accensione.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
dev_of() { stat -c %d "$1"; }
ESP="${1:-}"
if [ -z "$ESP" ]; then
    for c in /boot /boot/efi /efi; do
        [ -d "$c/EFI" ] && [ "$(dev_of "$c")" != "$(dev_of "$HERE")" ] && { ESP="$c"; break; }
    done
fi
[ -n "$ESP" ] || { echo "EFI non trovata: indicala (per esempio: sudo bash ripristina.sh /boot)." >&2; exit 1; }
[ -d "$ESP/EFI" ] || { echo "$ESP non sembra una partizione EFI (manca EFI/)." >&2; exit 1; }
[ "$(dev_of "$ESP")" != "$(dev_of "$HERE")" ] || { echo "$ESP è la chiavetta stessa: indica la EFI del sistema installato." >&2; exit 1; }
cd "$HERE"
sha256sum -c --quiet SHA256SUMS || { echo "La copia sulla chiavetta è rovinata: mi fermo." >&2; exit 1; }
added=0 differ=0
while IFS= read -r line; do
    h="${line%%  *}"; f="${line#*  ./}"
    if [ ! -e "$ESP/$f" ]; then
        install -D -m644 "$f" "$ESP/$f"; added=$((added + 1))
    elif [ "$(sha256sum "$ESP/$f" | cut -d' ' -f1)" != "$h" ]; then
        echo "diverso (non toccato): $ESP/$f" >&2; differ=$((differ + 1))
    fi
done < SHA256SUMS
sync
[ -f "$ESP/EFI/APPLE/EMBEDDEDOS/combined.memboot" ] && echo "Firmware del T1 presente in $ESP." \
    || echo "ATTENZIONE: $ESP/EFI/APPLE/EMBEDDEDOS/combined.memboot manca ancora." >&2
echo "Aggiunti $added file, $differ diversi. Ora spegni completamente il Mac, aspetta ~30 s e riaccendi."
EOF
    chmod +x "$B/ripristina.sh" 2>/dev/null || true
    [ -z "$ESP_TMP" ] || { umount "$ESP_TMP" && rmdir "$ESP_TMP"; ESP_TMP=""; }
    [ -z "$ESP_MOUNTED_BY_US" ] || { diskutil unmount "$ESP_MOUNTED_BY_US" >/dev/null 2>&1 || true; ESP_MOUNTED_BY_US=""; }
fi

# ---- Wi-Fi della live
if [ "$WIFI" = 1 ]; then
    log "Wi-Fi per la live"
    W="$D/wifi"
    mkdir -p "$W/mbp143-wifi"
    # shellcheck source=config/sources.conf
    . "$REPO_DIR/config/sources.conf"
    echo "$WIFI_FILES" | while IFS=: read -r path sum; do
        [ -n "$path" ] || continue
        out="$W/mbp143-wifi/$(basename "$path")"
        curl -sSfL "$WIFI_RAW/$WIFI_REF/$path" -o "$out" || die "Download di $path fallito (serve la rete; oppure --no-wifi)."
        [ "$(sha256_of "$out")" = "$sum" ] || die "SHA-256 di $path diverso: mi fermo."
    done
    if [ -n "$PREBUILT" ]; then
        mkdir -p "$W/prebuilt"
        cp "$PREBUILT"/brcmfmac43602-pcie.*MacBookPro14,3.txt "$PREBUILT/brcmfmac43602-pcie.bin" "$W/prebuilt/"
        [ -f /usr/share/macbookpro14-3/wifi/brcmfmac43602-pcie.bin ] \
            && cp /usr/share/macbookpro14-3/wifi/brcmfmac43602-pcie.bin "$W/mbp143-wifi/"   # firmware originale, per rigenerare
        ok "NVRAM e firmware di questo Mac copiati (file personali del chip: non ridistribuirli)."
    fi
    cp "$REPO_DIR/omarchy/wifi-live.sh" "$D/wifi-live.sh"   # generico: vale per ogni live archiso
fi

# ---- repo
log "Preparo Macbook14-3-cachyOS.tar.gz"
( cd "$(dirname "$REPO_DIR")" && tar -czf "$STAGE/Macbook14-3-cachyOS.tar.gz" \
    --exclude='*/target' --exclude='*.iso' "$(basename "$REPO_DIR")" )

cat > "$D/LEGGIMI.txt" <<'EOF'
Chiavetta CachyOS per MacBookPro14,3
====================================
1. Accendi tenendo premuto Option e scegli "EFI Boot" (la chiavetta).
2. Wi-Fi nella live (se non e' gia' dentro la live):  bash /run/archiso/bootmnt/macbook14-3/wifi-live.sh
3. Installa CachyOS. Se cancelli tutto il disco, anche la EFI di Apple viene riscritta: e' per questo che la copia sta qui.
4. Nel sistema installato rimetti il firmware del T1 (la chiavetta si monta da sola o dal file manager):
       sudo bash <chiavetta>/macbook14-3/efi-backup/ripristina.sh
   poi SPEGNIMENTO COMPLETO, ~30 s, riaccensione (non basta riavviare).
5. Post-installazione:
       tar -xzf <chiavetta>/Macbook14-3-cachyOS.tar.gz -C ~ && cd ~/Macbook14-3-cachyOS
       sudo ./install.sh --dry-run
       sudo ./install.sh --wifi-files <chiavetta>/macbook14-3/wifi/mbp143-wifi
Non cancellare questa chiavetta prima di aver verificato che Touch Bar, webcam e sensore di luce funzionano.
EOF

# ------------------------------------------------------------------ conferma e formattazione
printf '\nTutto quello che c'"'"'è su %s (%s %s) verrà cancellato. Scrivi CANCELLA per continuare: ' "$DEV" "$MODEL" "$SIZE_DESC"
read -r answer
[ "$answer" = CANCELLA ] || die "Annullato."

if [ "$OS" = Darwin ]; then
    log "Formatto $DEV (GPT, FAT32 $LABEL)"
    diskutil unmountDisk "$DEV" >/dev/null 2>&1 || true
    diskutil eraseDisk FAT32 "$LABEL" GPT "$DEV"
    MNT="/Volumes/$LABEL"
    [ -d "$MNT" ] || die "Volume $MNT non montato dopo la formattazione."
else
    log "Formatto $DEV (GPT, una partizione EFI FAT32 $LABEL)"
    for p in $(lsblk -nro PATH "$DEV" | tail -n +2); do umount "$p" 2>/dev/null || true; done
    wipefs -a "$DEV" >/dev/null
    printf 'label: gpt\n,,U\n' | sfdisk --quiet "$DEV"
    partprobe "$DEV" 2>/dev/null || true; udevadm settle 2>/dev/null || sleep 2
    PART="$(lsblk -nro PATH "$DEV" | sed -n 2p)"
    [ -b "$PART" ] || die "Partizione nuova non trovata su $DEV."
    mkfs.fat -F 32 -n "$LABEL" "$PART" >/dev/null
    MNT="$(mktemp -d)"
    mount "$PART" "$MNT"
fi

# ------------------------------------------------------------------ ISO
log "Copio la ISO sulla chiavetta (qualche minuto)"
$TAR -xf "$ISO" -C "$MNT" --no-same-owner --no-same-permissions 2>/dev/null || $TAR -xf "$ISO" -C "$MNT"
chmod -R u+w "$MNT" 2>/dev/null || true
CFGS=""
for f in "$MNT"/boot/grub/*.cfg "$MNT"/boot/syslinux/*.cfg "$MNT"/loader/entries/*.conf "$MNT"/EFI/BOOT/grub.cfg; do
    [ -f "$f" ] && grep -q 'archisosearchuuid=' "$f" && CFGS="$CFGS $f"
done
if [ -n "$CFGS" ]; then
    # shellcheck disable=SC2086
    sed_i "s/archisosearchuuid=[^ ]*/archisolabel=$LABEL/g" $CFGS
    ok "Avvio per etichetta in:$(echo "$CFGS" | sed "s#$MNT/##g")"
elif grep -rqs "archisolabel=" "$MNT/boot" "$MNT/loader" 2>/dev/null; then
    warn "La ISO usa archisolabel: controlla che l'etichetta sia $LABEL (altrimenti la live non trova i suoi file)."
else
    warn "Nessun archisosearchuuid/archisolabel trovato nei file di avvio: la live potrebbe non trovare i suoi file."
fi
ls "$MNT"/EFI/BOOT/BOOT[Xx]64.EFI >/dev/null 2>&1 \
    || warn "EFI/BOOT/BOOTX64.EFI non c'è nella ISO estratta: la chiavetta potrebbe non comparire come \"EFI Boot\" (il bootloader potrebbe stare in efiboot.img)."

# ------------------------------------------------------------------ cio' che ho preparato (EFI, Wi-Fi, repo)
cp -R "$STAGE"/. "$MNT"/

if [ "$EMBED_WIFI" = 1 ]; then
    SFS="$MNT/arch/x86_64/airootfs.sfs"
    [ -f "$SFS" ] || die "--embed-wifi: $SFS non trovato."
    WORK="$(mktemp -d /var/tmp/cachyos-sfs.XXXXXX)"
    log "Ricostruisco airootfs.sfs con NVRAM e firmware (in $WORK, diversi GB e qualche minuto)"
    COMP="$(unsquashfs -s "$SFS" | awk '/^Compression/{print $2}')"; COMP="${COMP:-xz}"
    BLOCK="$(unsquashfs -s "$SFS" | awk '/^Block size/{print $3}')"; BLOCK="${BLOCK:-1048576}"
    unsquashfs -q -d "$WORK/root" "$SFS"
    install -d "$WORK/root/usr/lib/firmware/updates/brcm"
    cp "$MNT"/macbook14-3/wifi/prebuilt/* "$WORK/root/usr/lib/firmware/updates/brcm/"
    # niente MAC casuale durante la scansione (brcmfmac perde le reti a 5 GHz, docs/wifi.md), per iwd e NetworkManager.
    install -d "$WORK/root/etc/iwd" "$WORK/root/etc/NetworkManager/conf.d"
    if ! grep -qs DisableMacAddressRandomization "$WORK/root/etc/iwd/main.conf"; then
        printf '\n[Scan]\nDisableMacAddressRandomization=true\n' >> "$WORK/root/etc/iwd/main.conf"
    fi
    printf '[device]\nwifi.scan-rand-mac-address=no\n' > "$WORK/root/etc/NetworkManager/conf.d/90-macbookpro14-3-scan.conf"
    extra=""
    [ "$COMP" = zstd ] && extra="-Xcompression-level 19"
    [ "$COMP" = xz ] && extra="-Xbcj x86"
    # shellcheck disable=SC2086
    mksquashfs "$WORK/root" "$WORK/airootfs.sfs" -comp "$COMP" $extra -b "$BLOCK" -noappend -quiet
    [ "$(wc -c < "$WORK/airootfs.sfs")" -le "$FAT_MAX" ] || die "airootfs.sfs ricostruito supera i 4 GiB."
    mv "$WORK/airootfs.sfs" "$SFS"
    if [ -f "$MNT/arch/x86_64/airootfs.sha512" ]; then
        ( cd "$MNT/arch/x86_64" && sha512sum airootfs.sfs > airootfs.sha512 )
    fi
    [ -f "$SFS.sig" ] && { rm -f "$SFS.sig"; warn "Firma airootfs.sfs.sig tolta (non vale più per l'immagine modificata)."; }
    rm -rf "$WORK"
    ok "Wi-Fi già dentro la live."
fi

# ------------------------------------------------------------------ verifica finale della copia di EFI sulla chiavetta
if [ "$EFI_BACKUP" = 1 ]; then
    ( cd "$MNT/macbook14-3/efi-backup" && while IFS= read -r line; do
        h="${line%%  *}"; f="${line#*  }"
        [ "$(sha256_of "$f")" = "$h" ] || die "Dopo la scrittura, $f sulla chiavetta è diverso: chiavetta difettosa?"
      done < SHA256SUMS )
    ok "Copia della EFI di Apple riletta dalla chiavetta e verificata."
fi

sync
if [ "$OS" = Darwin ]; then diskutil eject "$DEV" >/dev/null && ok "Chiavetta espulsa."
else umount "$MNT" && rmdir "$MNT" && MNT="" && ok "Chiavetta smontata."; fi

cat <<EOF

Pronta. Sul MacBook (alimentatore collegato, tastiera USB-C a portata di mano se puoi):
  1. Accendi tenendo premuto Option (⌥) e scegli "EFI Boot".
  2. Wi-Fi nella live$( [ "$EMBED_WIFI" = 1 ] && echo ' (già sistemato: salta)'):  bash /run/archiso/bootmnt/macbook14-3/wifi-live.sh
  3. Installa CachyOS (tutto il disco va bene: la EFI di Apple è salvata sulla chiavetta). Bootloader provato su
     questo Mac: Limine; in alternativa rEFInd o GRUB con --removable.
  4. Nel sistema installato: rimetti il firmware del T1 (la chiavetta si monta da sola o con il file manager)
       sudo bash <chiavetta>/macbook14-3/efi-backup/ripristina.sh
     poi spegnimento completo, ~30 s, riaccensione.
  5. Post-installazione: tar -xzf <chiavetta>/Macbook14-3-cachyOS.tar.gz -C ~ && cd ~/Macbook14-3-cachyOS
       sudo ./install.sh --wifi-files <chiavetta>/macbook14-3/wifi/mbp143-wifi
Tieni la chiavetta finché Touch Bar, webcam e sensore di luce non funzionano.
EOF
