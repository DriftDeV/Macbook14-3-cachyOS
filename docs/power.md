# Consumi e autonomia su MacBookPro14,3: misure

Data: 23 novembre 2026. CachyOS, kernel `7.3.5-2-cachyos`, KDE Plasma 6.8, luminosità 30 % (308/1023),
Wi-Fi a 5 GHz, desktop fermo con browser e app di Claude aperti. Batteria A1820: 72,5 Wh a piena carica
(94 % della capacità di progetto, 181 cicli). Tag come in [`README.md`](README.md).

## Come misurare

- Batteria: `current_now × voltage_now` di `BAT0`, media di 30 campioni a 1 s. Livello e autonomia: usare UPower
  (`upower -i …`), che è quello che mostra KDE: `percentage` è la carica, `capacity` è la salute.
- Radeon: `hwmon/power1_input` di `amdgpu` (sensore della GPU, più stabile della batteria).
- Le misure della batteria derivano di 1-3 W in pochi minuti: confrontare A/B/A e fidarsi delle differenze grandi.

## Risultati [F]

| Leva | Effetto misurato |
|---|---|
| Slider di KDE Bilanciato ↔ Risparmio (power-profiles-daemon) | nessuna differenza a riposo (20,5-21,3 contro 20,6-20,9 W); cambia solo l'EPP della CPU (`balance_power` ↔ `power`), che conta sotto carico. Non agisce sulla Radeon. |
| Radeon `auto` ↔ `low` (livello forzato) | nessuna: a riposo è già al clock minimo (214 MHz, mclk 300 MHz), ~7-9 W comunque |
| **Radeon `manual` + profilo `POWER_SAVING`** (+ PCIe 2,5 GT/s richiesto) | **-1,5 W** sulla Radeon (8,66 → 7,16 W), unica leva netta. Con lo script installato: 7,21 W con il PCIe rimasto a 8 GT/s (la richiesta di 2,5 GT/s non prende, nemmeno ripetuta): il risparmio viene da manual + POWER_SAVING |
| CPU senza turbo / limitata al 60 % | nessuna a riposo (taglia i picchi sotto carico) |
| Tastiera retroilluminata 102/255 → 0 | ~-0,5 W (nel rumore) |
| Bluetooth spento | non distinguibile dal rumore |
| ABM (`panel_power_savings`) | non applicabile: `Device or resource busy` (KWin tiene il controllo del colore) |

Note: per cambiare `pp_power_profile_mode` sulla Radeon serve prima `power_dpm_force_performance_level=manual`
(altrimenti EINVAL). ASPM L1 è già attivo sul collegamento della Radeon.

A riposo con la leva Radeon: ~18,3 W → con 72,5 Wh circa **4 ore**. Senza: ~20,5 W → circa 3,5 ore.

**Schermo sulla Intel [F] (25/11/2026**, OpenCore + `gpu-power-prefs=1`, vedi `gpu.md`): 5 min a riposo, 150 campioni a
2 s, luminosità 35 % (359/1023), Wi-Fi acceso, app di Claude aperta ma ferma, leva Radeon attiva (`manual`, PCIe a 8 GT/s).
Batteria **media 17,0 W, mediana 16,3 W** (min 15,4, picchi fino a 25,9); dal contatore di carica (123 mAh in 300 s) ~18 W.
Radeon invariata a **7,0 W** (resta accesa come seconda GPU di KWin). Rispetto ai ~18,3 W di prima: circa **-1,5/-2 W**,
dentro la deriva di 1-3 W della batteria ma con la mediana sotto il minimo precedente; ~4-4,5 ore con 72,5 Wh. Il risparmio
non viene dalla Radeon e **non dal Panel Self Refresh**: debugfs di i915 (25/11) dice `Sink support: PSR = no` (il pannello
non lo supporta). **FBC spenta**: `pixel format not supported` sul piano primario. Il formato è già a 8 bit:
`i915_display_info` mostra `AB24` (ABGR8888, con alfa) e modificatore `0x100000000000004` (Y-tiled con CCS, compressione
di rendering già attiva); la FBC di Kaby Lake accetta solo formati senza alfa [I: XRGB/XBGR8888]. Provato
`KWIN_DRM_PREFER_COLOR_DEPTH=24` (drop-in del servizio `plasma-kwin_wayland`, nuovo accesso): stesso formato, FBC ancora
spenta, tolto. KWin non ha un'opzione per scegliere il formato senza alfa. DMC `kbl_dmc_ver1_04` caricato, `DC3 -> DC5` 6 volte,
`DC5 -> DC6` mai. Origine dei ~1,5-2 W in meno: ignota [I: forse solo rumore della batteria, o meno lavoro della Radeon
senza scanout].
Il grosso del consumo resta la Radeon (~7 W anche al minimo); l'unico modo di toglierlo è spegnerla (vedi `gpu.md`).

## Automatismo: `scripts/install-power.sh`

- `power-source.sh` (in `/usr/local/lib/macbookpro14-3/`), chiamato da una regola udev al collegamento/scollegamento
  dell'alimentatore, dal servizio `macbookpro14-3-power-source` all'avvio e dall'hook di sleep dopo il risveglio.
- A batteria: Radeon `manual` + `POWER_SAVING` + PCIe al minimo; CPU senza turbo. Con l'alimentatore: Radeon `auto`
  con `3D_FULL_SCREEN`, turbo attivo. Scelte in `/etc/macbookpro14-3/power.conf`. Log: `journalctl -t macbookpro14-3-power`.
- Lato KDE (da fare nelle Impostazioni → Gestione energetica): profilo energetico per alimentazione e luminosità della
  tastiera a batteria.

## Da verificare [NV]

- Autonomia reale su una carica completa con l'automatismo attivo.
- Prestazioni grafiche a batteria con PCIe al minimo (video, browser) e passaggio pulito tra i due stati.

## Grafico e report della batteria [F] (25/11/2026)

MacBook Manager, scheda **Batteria** (dettagli in `manager/README.md`): cronologia di UPower e journal, registratore ogni
minuto con i fattori (Radeon, GPU dello schermo, luminosità, filtro audio, Touch Bar, app), report per ogni sessione a
batteria. Prime sessioni ricostruite dalla cronologia: 18,5-21,4 W di media nelle giornate normali (autonomia stimata
3 h 24 - 3 h 54 con la batteria piena), 27 W il pomeriggio del 25/11 (compilazioni, musica con il DSP audio, Claude).
Salute 94 % a 184 cicli (72,3/76,8 Wh secondo UPower).

## Regole per alimentatore e batteria, tetto di temperatura, limite FPS [F] (25/11/2026)

`/etc/macbookpro14-3/power.conf` ha ora una chiave per lato (`AC_*`, `BATTERY_*`) per turbo, frequenza massima
(`max_perf_pct`), profilo di power-profiles-daemon, limite di potenza RAPL PL1, tetto di temperatura e limite FPS, più
`BATTERY_RADEON_MODE` (low / save / auto; prima `BATTERY_RADEON_SAVE`, ancora letto se manca la chiave nuova).
`install-power.sh` aggiunge le chiavi mancanti senza toccare quelle presenti. Predefiniti: a batteria Radeon al minimo
(`low`, sclk 214 MHz), turbo spento, giochi a 60 FPS; con l'alimentatore piena potenza. Si cambiano da MacBook Manager
(schede CPU e GPU).

Verifiche:
- RAPL `intel-rapl:0` PL1 e PL2 scrivibili (il firmware lascia PL1 a 100 W, PL2 a 125 W; non bloccati);
  `max_perf_pct` scrivibile; `energy_uj` leggibile solo da root.
- Il firmware ha limitato la CPU per il calore 2457 volte in un pomeriggio di gioco (`package_throttle_count`), a 99 °C.
- MangoHud 0.8.4 (layer Vulkan implicito con `MANGOHUD=1`, config in `MANGOHUD_CONFIGFILE`; dal 26/11 solo per i
  giochi avviati con `mangohud`, vedi sotto): vkcube 600 fotogrammi
  in 0,6 s senza limite; con `fps_limit=30`, 300 fotogrammi in 10,5 s; passando da 300 a 30 con vkcube in esecuzione il
  limite cambia subito (il file viene riletto). Le app OpenGL non sono coperte.
- Dopo l'installazione: `macbookpro14-3-cpu-limit` attivo, 20 W di package con un gioco aperto, `mangohud.conf`
  riscritto con `fps_limit=0` con l'alimentatore.
- **MangoHud fuori da KWin [F] (25/11/2026)**: `MANGOHUD=1` in `/etc/environment.d` arriva anche a `kwin_wayland`
  (anche quello della schermata di login, utente `plasmalogin`). Lì MangoHud lo ha fatto crollare due volte: SIGABRT
  al momento del login (16:35) e SIGSEGV in `free()` da un thread di `libMangoHud` un secondo dopo che
  `power-source.sh` aveva riscritto `mangohud.conf` all'avvio (18:10; schermata di login sparita, riavvio col tasto).
  Rimedio: drop-in `UnsetEnvironment=MANGOHUD MANGOHUD_CONFIGFILE` per `plasma-kwin_wayland.service` e
  `plasma-login-kwin_wayland.service` (`config/systemd/user/90-macbookpro14-3-no-mangohud.conf`, da `install-power.sh`),
  e `mangohud.conf` riscritto solo se cambia. Le app lanciate dal desktop non sono figlie di KWin: il limite resta [I].
- **MangoHud non più globale [F] (26/11/2026)**: con `MANGOHUD=1` in `/etc/environment.d` il layer entrava in ogni
  app Vulkan. `hype open` (Qt Multimedia → FFmpeg `av_hwdevice_ctx_create` → `vkCreateDevice`) crollava all'avvio
  con SIGSEGV dentro `libMangoHud.so`, 3 volte su 3 (11:28, 11:29, 11:52). Ora `90-macbookpro14-3-mangohud.conf`
  esporta solo `MANGOHUD_CONFIGFILE`, che da solo non carica nulla; i giochi si avviano con `mangohud <gioco>`
  (Steam: opzioni di avvio `mangohud %command%`) e leggono lo stesso file del limite. Il lanciatore `mangohud` 0.8.4
  precarica anche `libMangoHud_shim.so`, quindi dovrebbe coprire anche OpenGL [NV]. Serve un nuovo accesso dopo
  `install-power.sh`. Il drop-in di KWin resta come difesa.
[NV]: limite FPS reale in un gioco a batteria (serve un nuovo accesso perché le app carichino MangoHud), tetto di
temperatura sotto carico, consumo con la Radeon in `low`, giochi di Steam dentro il contenitore di Steam Runtime.


**Gioco a batteria [F] (25/11/2026)**: Horizon (Vulkan, MangoHud caricato), schermo sulla Radeon, regole a batteria
dell'utente (Radeon `low`, turbo spento, CPU max 40 %, profilo power-saver, PL1 15 W, 30 FPS). 2 minuti: batteria 24,2 W
di media (24,6 W dal contatore di carica), package CPU 6,0 W a 64 °C, Radeon 9,0 W a 214 MHz con Horizon al 46 % del suo
tempo; il resto (~9 W) è schermo, Wi-Fi, audio, memoria. Autonomia stimata: ~3 h con la batteria piena (72,3 Wh), ~2 h 15
dal 77 % (UPower 2 h 14).
Stesse regole, senza gioco, con Claude Code al lavoro (25/11/2026): batteria 19,5 W di media (20,0 W dal contatore),
CPU 5,5 W a 60 °C, Radeon 7,2 W a 214 MHz, luminosità 30 %, un flusso audio aperto (filtro DSP attivo), MacBook Manager
aperto. Autonomia stimata ~3 h 40 con la batteria piena, ~2 h 45 dal 75 % (UPower 3 h 05).
