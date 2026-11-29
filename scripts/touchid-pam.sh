#!/usr/bin/env bash
# Interruttori PAM di Touch ID sul MacBookPro14,3 (installato come /usr/local/bin/touchid-pam da install-touchid.sh).
#   touchid-pam status
#   touchid-pam lockscreen on|off   impronta nella schermata di blocco. KDE: off = /etc/pam.d/kde-fingerprint con pam_deny.
#                                   Omarchy (blocco della shell di Omarchy, niente hyprlock): l'impronta c'è se esiste
#                                   /etc/pam.d/omarchy-lock-fingerprint; on = omarchy-apply-lock (lo crea se un dito è
#                                   registrato), off = lo toglie (omarchy-apply-lock, per esempio da un aggiornamento di
#                                   Omarchy, lo rimetterebbe: allora ridai off)
#   touchid-pam polkit on|off       impronta per polkit (run0, pkexec, password di amministratore nelle app, helper del
#                                   manager): /etc/pam.d/polkit-1 nostro al posto di /usr/lib/pam.d/polkit-1, stessa riga
#                                   di sudo; con il coperchio chiuso (omarchy-hw-laptop-closed) si salta all'istante alla
#                                   password. L'agente di polkit di Omarchy mostra l'impronta se trova pam_fprintd lì
#   touchid-pam sudo on|off         impronta per sudo: "auth sufficient pam_fprintd.so max-tries=1 timeout=10" prima di
#                                   system-auth; se l'impronta non c'è, sbaglia o il servizio è fermo resta la password
# Perché la schermata di blocco è spenta di default: ogni riconoscimento consuma un'attivazione del relay della keybag e
# T1Bridge si blocca dopo ~68 per avvio (issue #14, si recupera solo con uno spegnimento completo). Vedi docs/touchid-t1.md.
# Mai in system-auth: i fallimenti finirebbero in pam_faillock (issue #57).
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "Serve sudo." >&2; exit 1; }

MARK="# macbookpro14-3 touchid-pam"
SUDO_PAM=/etc/pam.d/sudo
SUDO_LINE="auth       sufficient  pam_fprintd.so max-tries=1 timeout=10"
LOCK_PAM=/etc/pam.d/kde-fingerprint

sudo_on() { grep -qF "$MARK" "$SUDO_PAM"; }
POLKIT_PAM=/etc/pam.d/polkit-1
POLKIT_SYS=/usr/lib/pam.d/polkit-1
LID_CLOSED=/usr/bin/omarchy-hw-laptop-closed
OMARCHY_LOCK_PAM=/etc/pam.d/omarchy-lock-fingerprint
OMARCHY_APPLY_LOCK=/usr/bin/omarchy-apply-lock

lock_ours() { grep -qsF "$MARK" "$LOCK_PAM" || grep -qsF "scripts/install-touchid.sh" "$LOCK_PAM"; }  # anche la prima versione
lock_on() { ! lock_ours; }   # spenta = c'è il nostro file con pam_deny

replace() {   # replace FILE CONTENUTO: scrittura atomica, stessi permessi
    local tmp; tmp="$(mktemp "$1.XXXXXX")"
    printf '%s\n' "$2" > "$tmp"
    chmod 644 "$tmp"; chown root:root "$tmp"
    mv -f "$tmp" "$1"
}

set_sudo() {
    [ -f /usr/lib/security/pam_fprintd.so ] || { echo "pam_fprintd.so non installato (fprintd)." >&2; exit 1; }
    local cur new
    cur="$(cat "$SUDO_PAM")"
    if [ "$1" = on ]; then
        sudo_on && { echo "sudo: impronta già attiva."; return; }
        [ -e "$SUDO_PAM.touchid-pam.bak" ] || cp -a "$SUDO_PAM" "$SUDO_PAM.touchid-pam.bak"
        # Prima della prima riga "auth": l'impronta basta da sola (sufficient), altrimenti si prosegue con la password.
        new="$(awk -v m="$MARK" -v l="$SUDO_LINE" '!done && /^[[:space:]]*-?auth[[:space:]]/ {print m; print l; done=1} {print}' <<< "$cur")"
    else
        sudo_on || { echo "sudo: impronta già spenta."; return; }
        new="$(awk -v m="$MARK" 'skip {skip=0; next} index($0, m) == 1 {skip=1; next} {print}' <<< "$cur")"
    fi
    grep -q 'system-auth' <<< "$new" || { echo "Controllo fallito: system-auth sparito, non scrivo." >&2; exit 1; }
    replace "$SUDO_PAM" "$new"
    echo "sudo: impronta $1."
}

is_kde_lock() { [ -e /usr/lib/pam.d/kde-fingerprint ] || [ -e "$LOCK_PAM" ]; }
is_omarchy_lock() { [ -x "$OMARCHY_APPLY_LOCK" ]; }

# Utente della sessione: chi ha chiamato sudo/pkexec; con run0 (che non lo passa) l'utente della sessione grafica attiva.
session_user() {
    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then echo "$SUDO_USER"; return; fi
    if [ -n "${PKEXEC_UID:-}" ]; then getent passwd "$PKEXEC_UID" | cut -d: -f1; return; fi
    loginctl list-sessions --no-legend 2>/dev/null | while read -r sid _ user _; do
        [ "$(loginctl show-session "$sid" -p Active --value 2>/dev/null)" = yes ] \
            && [ "$(loginctl show-session "$sid" -p Type --value 2>/dev/null)" = wayland ] && { echo "$user"; break; }
    done
}

set_lock_omarchy() {
    if [ "$1" = on ]; then
        local u; u="$(session_user)"
        [ -n "$u" ] || { echo "Utente della sessione non trovato: lancialo con sudo dal tuo utente." >&2; exit 1; }
        # omarchy-apply-lock crea il file PAM solo se fprintd-list mostra un dito registrato per quell'utente.
        SUDO_USER="$u" OMARCHY_PATH="${OMARCHY_PATH:-/usr/share/omarchy}" "$OMARCHY_APPLY_LOCK" >/dev/null
        if [ -e "$OMARCHY_LOCK_PAM" ]; then
            echo "Schermata di blocco: impronta attiva (vale dal prossimo blocco). Attenzione al limite di ~68 attivazioni per avvio."
        else
            echo "Schermata di blocco: impronta NON attivata: $u non ha dita registrate (fprintd-list $u)." >&2; exit 1
        fi
    else
        rm -f "$OMARCHY_LOCK_PAM"
        echo "Schermata di blocco: impronta spenta (password). Un aggiornamento di Omarchy può riattivarla: ridai off."
    fi
}

set_lock() {
    if ! is_kde_lock && is_omarchy_lock; then set_lock_omarchy "$1"; return; fi
    if ! is_kde_lock; then
        echo "Schermata di blocco di KDE non presente." >&2
        if command -v hyprlock >/dev/null; then
            echo "hyprlock (Hyprland/Omarchy) parla con fprintd da solo: l'impronta si accende o spegne nella sua" >&2
            echo "configurazione (auth > fingerprint > enabled = true|false, in ~/.config/hypr/hyprlock.conf)." >&2
        fi
        exit 3
    fi
    if [ "$1" = on ]; then
        if [ -e "$LOCK_PAM" ] && ! lock_ours; then
            echo "$LOCK_PAM non è nostro: non lo tocco." >&2; exit 1
        fi
        rm -f "$LOCK_PAM"   # torna /usr/lib/pam.d/kde-fingerprint del sistema
        echo "Schermata di blocco: impronta attiva (vale dal prossimo blocco). Attenzione al limite di ~68 attivazioni per avvio."
    else
        if [ -e "$LOCK_PAM" ] && ! lock_ours; then
            echo "$LOCK_PAM non è nostro: non lo tocco." >&2; exit 1
        fi
        replace "$LOCK_PAM" "#%PAM-1.0
$MARK
# Impronta disattivata nella schermata di blocco di KDE (si sblocca con la password). Riattiva: sudo touchid-pam lockscreen on
auth       required    pam_deny.so
account    required    pam_deny.so
password   required    pam_deny.so
session    required    pam_deny.so"
        echo "Schermata di blocco: impronta spenta (password)."
    fi
}

polkit_on() { grep -qsF "$MARK" "$POLKIT_PAM"; }

set_polkit() {
    [ -f /usr/lib/security/pam_fprintd.so ] || { echo "pam_fprintd.so non installato (fprintd)." >&2; exit 1; }
    if [ -e "$POLKIT_PAM" ] && ! polkit_on; then
        echo "$POLKIT_PAM esiste e non è nostro: non lo tocco." >&2; exit 1
    fi
    if [ "$1" = on ]; then
        [ -f "$POLKIT_SYS" ] || { echo "$POLKIT_SYS non trovato: non so cosa includere." >&2; exit 1; }
        local gate=""
        # Coperchio chiuso (schermo esterno): il sensore è irraggiungibile, si salta pam_fprintd e si va alla password.
        [ -x "$LID_CLOSED" ] && gate="auth       [success=1 default=ignore]  pam_exec.so quiet $LID_CLOSED"
        # Stesso contenuto di $POLKIT_SYS con l'impronta (sufficient) prima del primo "auth".
        local new
        new="$(awk -v m="$MARK" -v g="$gate" -v l="$SUDO_LINE" '
            NR == 1 && /^#%PAM/ {print; print m; print "# Impronta per polkit (run0, pkexec). Torna come prima: sudo touchid-pam polkit off"; next}
            !done && /^[[:space:]]*-?auth[[:space:]]/ {if (g != "") print g; print l; done=1}
            {print}' "$POLKIT_SYS")"
        grep -q "$MARK" <<< "$new" && grep -q 'system-auth' <<< "$new" \
            || { echo "Controllo fallito: file inatteso, non scrivo." >&2; exit 1; }
        replace "$POLKIT_PAM" "$new"
        echo "polkit (run0, pkexec): impronta on."
    else
        polkit_on || { echo "polkit: impronta già spenta."; return; }
        rm -f "$POLKIT_PAM"   # torna $POLKIT_SYS del sistema
        echo "polkit (run0, pkexec): impronta off."
    fi
}

status() {
    if ! is_kde_lock && is_omarchy_lock; then
        echo "schermata di blocco (Omarchy): $([ -e "$OMARCHY_LOCK_PAM" ] && echo attiva || echo spenta)"
    else
        echo "schermata di blocco: $(lock_on && echo attiva || echo spenta)"
    fi
    echo "sudo: $(sudo_on && echo attiva || echo spenta)"
    echo "polkit (run0, pkexec): $(polkit_on && echo attiva || echo spenta)"
    echo "attivazioni del relay in questo avvio: $(journalctl -b --no-pager -q -u t1bridge-keybag.service 2>/dev/null | grep -c 'Started T1Bridge existing-keybag') (blocco osservato a ~68, issue #14)"
}

case "${1:-status}" in
    status) status ;;
    lockscreen) case "${2:-}" in on|off) set_lock "$2" ;; *) echo "Uso: touchid-pam lockscreen on|off" >&2; exit 2 ;; esac ;;
    sudo) case "${2:-}" in on|off) set_sudo "$2" ;; *) echo "Uso: touchid-pam sudo on|off" >&2; exit 2 ;; esac ;;
    polkit) case "${2:-}" in on|off) set_polkit "$2" ;; *) echo "Uso: touchid-pam polkit on|off" >&2; exit 2 ;; esac ;;
    *) echo "Uso: touchid-pam status | lockscreen on|off | sudo on|off | polkit on|off" >&2; exit 2 ;;
esac
