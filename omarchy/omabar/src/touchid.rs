//! Schermate di Touch ID sulla Touch Bar: registrazione, attesa del dito, impronta riconosciuta o rifiutata.
//!
//! Lo stato arriva dal broker di T1Bridge (`t1-touchid-auth`), che durante ogni operazione biometrica sostituisce in
//! modo atomico `/run/t1bridge/touch-id-state.json` con una riga JSON (docs/interfaces.md di T1Bridge, "Cosmetic
//! state file"):
//!
//! ```json
//! {"version":1,"pid":4242,"state":"authenticate"}
//! {"version":2,"pid":4242,"state":"enrollment","progress":60}
//! ```
//!
//! Stati: `enrollment` (con progresso 0-100 nella versione 2), `authenticate`, `approve`, `retry` (impronta non
//! riconosciuta, ~550 ms) e `success` (riconosciuta, ~450 ms). A fine operazione il broker cancella il file; un
//! file lasciato da un processo morto non conta. Lo stato è solo estetico: decide sempre il broker.
//!
//! Il broker non scrive "registrazione finita" né "rifiutata definitivamente": qui la fine di una registrazione
//! arrivata al 100 % diventa "Impronta registrata", la fine prima del 100 % "Registrazione interrotta".
//! Le schermate brevi (riprova, riconosciuta, registrata) restano visibili un tempo minimo, più lungo di quello del
//! broker, così si fanno in tempo a leggere.

use crate::bar::Rect;
use crate::text::{self, Font};
use crate::theme::{Rgb, Theme};
use cairo::{Context, LinearGradient};
use std::f64::consts::PI;
use std::fs;
use std::io::Read;
use std::path::Path;
use std::time::{Duration, Instant};

pub const STATE_PATH: &str = "/run/t1bridge/touch-id-state.json";
/// Ogni quanto ricontrollare che il produttore del file sia ancora vivo (un broker morto non lo cancella).
pub const LIVENESS_CHECK: Duration = Duration::from_millis(1000);
/// Passo dell'animazione (~30 fps: a barra intera la Touch Bar ne regge ~80).
pub const ANIM_FRAME: Duration = Duration::from_millis(33);

const ENTER: Duration = Duration::from_millis(220);
const EXIT: Duration = Duration::from_millis(280);
const HOLD_RETRY: Duration = Duration::from_millis(1200);
const HOLD_SUCCESS: Duration = Duration::from_millis(1300);
const HOLD_ENROLLED: Duration = Duration::from_millis(2200);
const HOLD_STOPPED: Duration = Duration::from_millis(1600);
const PROGRESS_ANIM: Duration = Duration::from_millis(450);
/// Dopo la fine di un'operazione senza esito (verifica scaduta o annullata, impronta rifiutata) la schermata resta
/// ancora un po': chi chiede l'impronta (schermata di blocco, pam_fprintd) spesso ne avvia subito un'altra, e tra
/// le due la barra normale non deve ricomparire.
const LINGER: Duration = Duration::from_millis(2500);
/// Dopo questo tempo dall'inizio di una scena le animazioni d'entrata sono finite: si può aggiornare solo la parte
/// che si muove.
const SETTLE: Duration = Duration::from_millis(600);
const MAX_RECORD: u64 = 1024;

// ---------------------------------------------------------------------------------------------------------------
// Lettura dello stato

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Enrollment,
    Authenticate,
    Approve,
    Retry,
    Success,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Record {
    pub pid: u32,
    pub phase: Phase,
    /// Solo per la registrazione (versione 2): 0-100.
    pub progress: Option<u8>,
}

/// Interpreta una riga del file di stato con le stesse regole di T1Bridge: versione 1 con esattamente
/// version/pid/state, versione 2 con in più progress (0-100) e solo per enrollment. Tutto il resto: None.
pub fn parse(text: &str) -> Option<Record> {
    let line = text.strip_suffix('\n')?;
    let v: serde_json::Value = serde_json::from_str(line).ok()?;
    let obj = v.as_object()?;
    let version = obj.get("version")?.as_u64()?;
    let pid = u32::try_from(obj.get("pid")?.as_u64()?).ok().filter(|p| *p > 0)?;
    let phase = match obj.get("state")?.as_str()? {
        "enrollment" => Phase::Enrollment,
        "authenticate" => Phase::Authenticate,
        "approve" => Phase::Approve,
        "retry" => Phase::Retry,
        "success" => Phase::Success,
        _ => return None,
    };
    let progress = match (version, obj.len()) {
        (1, 3) => None,
        (2, 4) if phase == Phase::Enrollment => {
            Some(u8::try_from(obj.get("progress")?.as_u64()?).ok().filter(|p| *p <= 100)?)
        }
        _ => return None,
    };
    Some(Record { pid, phase, progress })
}

/// Legge il file di stato; None se manca, non è valido o il processo che l'ha scritto non esiste più.
pub fn read(path: &Path) -> Option<Record> {
    let meta = fs::symlink_metadata(path).ok()?;
    if !meta.file_type().is_file() || meta.len() > MAX_RECORD {
        return None;
    }
    let mut text = String::new();
    fs::File::open(path).ok()?.take(MAX_RECORD).read_to_string(&mut text).ok()?;
    let rec = parse(&text)?;
    Path::new(&format!("/proc/{}", rec.pid)).exists().then_some(rec)
}

// ---------------------------------------------------------------------------------------------------------------
// Scene e tempi

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Scene {
    /// Registrazione in corso (progresso a parte).
    Enroll,
    /// In attesa del dito; approve = conferma di un'azione (polkit) invece di un'autenticazione.
    Auth { approve: bool },
    /// Impronta non riconosciuta.
    Retry,
    /// Impronta riconosciuta.
    Success,
    /// Registrazione finita al 100 %.
    Enrolled,
    /// Registrazione finita prima del 100 % (annullata o fallita).
    Stopped,
}

impl Scene {
    fn hold(self) -> Option<Duration> {
        match self {
            Scene::Retry => Some(HOLD_RETRY),
            Scene::Success => Some(HOLD_SUCCESS),
            Scene::Enrolled => Some(HOLD_ENROLLED),
            Scene::Stopped => Some(HOLD_STOPPED),
            Scene::Enroll | Scene::Auth { .. } => None,
        }
    }

    /// Nome per l'anteprima (`--touchid`).
    pub fn parse(s: &str) -> Option<Scene> {
        Some(match s {
            "enroll" | "enrollment" => Scene::Enroll,
            "authenticate" | "auth" => Scene::Auth { approve: false },
            "approve" => Scene::Auth { approve: true },
            "retry" => Scene::Retry,
            "success" => Scene::Success,
            "enrolled" => Scene::Enrolled,
            "stopped" => Scene::Stopped,
            _ => return None,
        })
    }
}

#[derive(Clone, Copy, Debug)]
struct Shown {
    scene: Scene,
    since: Instant,
    hold_until: Option<Instant>,
    /// Entrata dal nulla: la scena compare sul fondo pieno (la barra normale sparisce subito).
    fade_in: bool,
}

#[derive(Clone, Copy, Debug)]
struct ProgressAnim {
    from: f64,
    to: f64,
    start: Instant,
}

impl ProgressAnim {
    fn value(&self, now: Instant) -> f64 {
        let t = (now.saturating_duration_since(self.start).as_secs_f64() / PROGRESS_ANIM.as_secs_f64()).min(1.0);
        let e = 1.0 - (1.0 - t).powi(3);
        self.from + (self.to - self.from) * e
    }
}

/// Cosa mostrare sopra la barra per Touch ID, con i tempi delle animazioni.
pub struct Overlay {
    shown: Option<Shown>,
    leaving: Option<Instant>,
    /// Operazione finita senza esito: si aspetta la prossima fino a questo istante, poi si esce.
    linger_until: Option<Instant>,
    /// Già mandato il fotogramma intero a animazioni d'entrata finite (da lì in poi solo le parti animate).
    settled: bool,
    /// Cosa mostrare alla fine del tempo minimo della scena attuale (None = niente).
    pending: Option<Scene>,
    last: Option<Record>,
    progress: ProgressAnim,
    /// Progresso più alto visto in questa registrazione.
    peak: u8,
    /// La prossima draw deve ridisegnare tutto (cambio di scena).
    full: bool,
}

/// Esito di tick(): la barra normale va ridisegnata per intero (overlay appena sparito).
pub struct Tick {
    pub finished: bool,
}

impl Overlay {
    pub fn new() -> Overlay {
        let now = Instant::now();
        Overlay {
            shown: None,
            leaving: None,
            linger_until: None,
            settled: false,
            pending: None,
            last: None,
            progress: ProgressAnim { from: 0.0, to: 0.0, start: now },
            peak: 0,
            full: true,
        }
    }

    /// Scena fissa per l'anteprima, come se fosse iniziata `at` fa.
    pub fn preview(scene: Scene, progress: u8, at: Duration, now: Instant) -> Overlay {
        let since = now.checked_sub(at).unwrap_or(now);
        let p = progress.min(100) as f64 / 100.0;
        Overlay {
            shown: Some(Shown { scene, since, hold_until: None, fade_in: false }),
            leaving: None,
            linger_until: None,
            settled: false,
            pending: None,
            last: None,
            progress: ProgressAnim { from: p, to: p, start: since },
            peak: progress,
            full: true,
        }
    }

    pub fn is_active(&self) -> bool {
        self.shown.is_some()
    }

    /// C'è un'operazione del broker in corso (serve ricontrollare che il produttore sia vivo).
    pub fn has_record(&self) -> bool {
        self.last.is_some()
    }

    pub fn scene(&self) -> Option<Scene> {
        self.shown.map(|s| s.scene)
    }

    /// Nuovo contenuto del file di stato. true se cambia qualcosa sulla barra.
    pub fn update(&mut self, rec: Option<Record>, now: Instant) -> bool {
        if rec == self.last {
            return false;
        }
        let prev = self.last;
        self.last = rec;
        let target = match rec {
            Some(r) => Some(match r.phase {
                Phase::Enrollment => {
                    let p = r.progress.unwrap_or(0);
                    let starting = prev.map(|p| p.phase) != Some(Phase::Enrollment);
                    if starting {
                        self.peak = 0;
                        self.progress = ProgressAnim { from: 0.0, to: 0.0, start: now };
                    }
                    self.peak = self.peak.max(p);
                    let cur = self.progress.value(now);
                    self.progress = ProgressAnim { from: cur, to: p as f64 / 100.0, start: now };
                    Scene::Enroll
                }
                Phase::Authenticate => Scene::Auth { approve: false },
                Phase::Approve => Scene::Auth { approve: true },
                Phase::Retry => Scene::Retry,
                Phase::Success => Scene::Success,
            }),
            None => match prev.map(|p| p.phase) {
                Some(Phase::Enrollment) if self.peak >= 100 => Some(Scene::Enrolled),
                Some(Phase::Enrollment) => Some(Scene::Stopped),
                _ => None,
            },
        };
        self.apply(target, now)
    }

    fn apply(&mut self, target: Option<Scene>, now: Instant) -> bool {
        let preempts = target.is_some_and(|s| s.hold().is_some());
        let held = self.shown.and_then(|s| s.hold_until).is_some_and(|t| t > now) && self.leaving.is_none();
        if held && !preempts {
            self.pending = target;
            return false;
        }
        self.show(target, now);
        true
    }

    fn show(&mut self, target: Option<Scene>, now: Instant) {
        match target {
            Some(scene) => {
                self.linger_until = None;
                let visible = self.shown.filter(|_| self.leaving.is_none());
                if visible.is_some_and(|s| s.scene == scene) {
                    return; // stessa scena (per esempio un passo della registrazione): continua l'animazione
                }
                self.shown = Some(Shown {
                    scene,
                    since: now,
                    hold_until: scene.hold().map(|d| now + d),
                    fade_in: visible.is_none(),
                });
                self.pending = None;
                self.leaving = None;
                self.settled = false;
                self.full = true;
            }
            None => {
                let Some(s) = self.shown else { return };
                if self.leaving.is_some() {
                    return;
                }
                match s.scene {
                    // Esito definitivo già mostrato: si esce.
                    Scene::Success | Scene::Enrolled | Scene::Stopped => self.leaving = Some(now),
                    // Nessun esito (o rifiutata): si resta in attesa di una nuova richiesta.
                    Scene::Auth { .. } | Scene::Retry | Scene::Enroll => {
                        if self.linger_until.is_none() {
                            self.linger_until = Some(now + LINGER);
                        }
                    }
                }
            }
        }
    }

    /// Da chiamare a ogni giro: scade il tempo minimo, finisce la dissolvenza d'uscita.
    pub fn tick(&mut self, now: Instant) -> Tick {
        if let Some(s) = self.shown {
            if self.leaving.is_none() && s.hold_until.is_some_and(|t| t <= now) {
                let next = self.pending.take();
                if let Some(sh) = &mut self.shown {
                    sh.hold_until = None;
                }
                self.show(next, now);
            }
        }
        if self.linger_until.is_some_and(|t| t <= now) && self.leaving.is_none() {
            self.linger_until = None;
            self.leaving = Some(now);
        }
        if let Some(t) = self.leaving {
            if now.saturating_duration_since(t) >= EXIT {
                self.shown = None;
                self.leaving = None;
                self.linger_until = None;
                self.full = true;
                return Tick { finished: true };
            }
        }
        Tick { finished: false }
    }

    /// Opacità del contenuto (entrata e uscita), sempre su fondo pieno: la barra normale non traspare mai.
    pub fn alpha(&self, now: Instant) -> f64 {
        let Some(s) = self.shown else { return 0.0 };
        let mut a = 1.0;
        if s.fade_in {
            a *= ease(frac(now, s.since, ENTER));
        }
        if let Some(t) = self.leaving {
            a *= 1.0 - ease(frac(now, t, EXIT));
        }
        a
    }

    /// Disegna la scena su tutta la barra, fondo compreso. Restituisce le zone cambiate: tutta la barra al cambio di
    /// scena, durante entrata e uscita e con `full`; a scena ferma da un po', solo le parti animate.
    pub fn draw(&mut self, c: &Context, o: &Look, now: Instant, full: bool) -> Vec<Rect> {
        let Some(shown) = self.shown else { return Vec::new() };
        let full = full || std::mem::take(&mut self.full);
        let alpha = self.alpha(now);
        let lay = Layout::new(o.w, o.h, o.shift);
        let t = now.saturating_duration_since(shown.since).as_secs_f64();
        let progress = self.progress.value(now);

        o.theme.bar.set(c);
        c.paint().ok();
        c.push_group();
        draw_scene(c, o, &lay, shown.scene, t, progress, self.peak);
        c.pop_group_to_source().ok();
        c.paint_with_alpha(alpha).ok();

        let whole = Rect { x: 0.0, y: 0.0, w: o.w, h: o.h };
        // Il pannello tiene i pixel dell'ultimo aggiornamento: finché qualcosa sfuma (entrata, scritte, uscita) si manda
        // tutta la barra, e ancora una volta quando tutto è fermo, poi solo le parti animate.
        let settling = alpha < 1.0 || t < SETTLE.as_secs_f64() || !self.settled;
        if full || settling {
            if alpha >= 1.0 && t >= SETTLE.as_secs_f64() {
                self.settled = true;
            }
            return vec![whole];
        }
        match shown.scene {
            // Ferma a lungo (schermata di blocco): solo impronta e frecce, così la barra non lavora a vuoto.
            Scene::Auth { .. } => vec![lay.glyph_damage(), lay.chevrons_damage()],
            _ => vec![whole],
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------
// Disegno

/// Aspetto e dimensioni da usare.
pub struct Look<'a> {
    pub theme: &'a Theme,
    pub font: &'a str,
    pub font_size: f64,
    pub w: f64,
    pub h: f64,
    pub shift: (f64, f64),
    /// Sessione bloccata: "Sblocca con Touch ID".
    pub locked: bool,
}

#[derive(Clone, Copy)]
struct Layout {
    h: f64,
    /// Centro dell'impronta.
    gx: f64,
    gy: f64,
    /// Raggio dell'anello attorno all'impronta.
    ring: f64,
    /// Primo chevron (le frecce verso il sensore, che sta a destra della barra).
    chev_x: f64,
    /// Bordo destro del testo.
    text_right: f64,
/// Barra di avanzamento della registrazione.
    bar_x0: f64,
}

const CHEV_STEP: f64 = 24.0;
const CHEV_COUNT: usize = 3;

impl Layout {
    fn new(w: f64, h: f64, shift: (f64, f64)) -> Layout {
        let chev_x = w - 30.0 - CHEV_STEP * CHEV_COUNT as f64 + shift.0;
        let ring = (h / 2.0 - 3.5).max(8.0);
        let gx = chev_x - 26.0 - ring;
        Layout {
            h,
            gx,
            gy: h / 2.0 + shift.1,
            ring,
            chev_x,
            text_right: gx - ring - 34.0,
            bar_x0: 40.0 + shift.0,
        }
    }
    fn glyph_damage(&self) -> Rect {
        Rect { x: self.gx - self.ring - 16.0, y: 0.0, w: 2.0 * self.ring + 32.0, h: self.h }
    }
    fn chevrons_damage(&self) -> Rect {
        Rect { x: self.chev_x - 8.0, y: 0.0, w: CHEV_STEP * CHEV_COUNT as f64 + 16.0, h: self.h }
    }
}

fn frac(now: Instant, since: Instant, d: Duration) -> f64 {
    (now.saturating_duration_since(since).as_secs_f64() / d.as_secs_f64()).clamp(0.0, 1.0)
}

fn ease(t: f64) -> f64 {
    t * t * (3.0 - 2.0 * t)
}

fn ease_out(t: f64) -> f64 {
    1.0 - (1.0 - t.clamp(0.0, 1.0)).powi(3)
}

fn set_a(c: &Context, col: Rgb, a: f64) {
    c.set_source_rgba(col.r, col.g, col.b, a);
}

/// Creste dell'impronta: (raggio relativo 0-1, inizio, fine) in gradi, 0 = destra, senso orario (y in giù).
/// Archi concentrici interrotti, aperti in basso come un polpastrello visto di fronte.
const RIDGES: &[(f64, f64, f64)] = &[
    (0.18, 160.0, 380.0),
    (0.38, 150.0, 300.0),
    (0.38, 320.0, 400.0),
    (0.38, 35.0, 110.0),
    (0.58, 145.0, 245.0),
    (0.58, 263.0, 396.0),
    (0.58, 50.0, 100.0),
    (0.78, 150.0, 330.0),
    (0.78, 348.0, 392.0),
    (0.98, 165.0, 285.0),
    (0.98, 302.0, 375.0),
];

/// Lunghezza totale delle creste (in unità di raggio), per illuminarle in ordine durante la registrazione.
fn ridges_length() -> f64 {
    RIDGES.iter().map(|(r, a0, a1)| r * (a1 - a0).to_radians()).sum()
}

/// Percorso di una cresta (o di una sua parte, da `a0` ad `a1` in gradi) su un'ellisse un po' stretta.
fn ridge_path(c: &Context, gx: f64, gy: f64, size: f64, r: f64, a0: f64, a1: f64) {
    c.save().ok();
    c.translate(gx, gy);
    c.scale(0.84, 1.0);
    c.new_sub_path();
    c.arc(0.0, 0.0, r * size, a0.to_radians(), a1.to_radians());
    c.restore().ok();
}

/// Disegna l'impronta: `lit` (0-1) è la parte delle creste, dall'interno verso l'esterno, nel colore `on`.
fn fingerprint(c: &Context, gx: f64, gy: f64, size: f64, off: (Rgb, f64), on: (Rgb, f64), lit: f64, width: f64) {
    c.set_line_width(width);
    c.set_line_cap(cairo::LineCap::Round);
    let total = ridges_length();
    let mut left = lit.clamp(0.0, 1.0) * total;
    for &(r, a0, a1) in RIDGES {
        let len = r * (a1 - a0).to_radians();
        let lit_len = left.clamp(0.0, len);
        left -= lit_len;
        let split = a0 + (a1 - a0) * if len > 0.0 { lit_len / len } else { 0.0 };
        if split > a0 + 0.01 {
            ridge_path(c, gx, gy, size, r, a0, split);
            set_a(c, on.0, on.1);
            c.stroke().ok();
        }
        if split < a1 - 0.01 {
            ridge_path(c, gx, gy, size, r, split, a1);
            set_a(c, off.0, off.1);
            c.stroke().ok();
        }
    }
}

/// Anello attorno all'impronta: traccia intera + arco pieno da `from` per `sweep` (0-1), partendo dall'alto.
fn ring(c: &Context, l: &Layout, track: (Rgb, f64), fill: (Rgb, f64), from: f64, sweep: f64, width: f64) {
    c.set_line_width(width);
    c.set_line_cap(cairo::LineCap::Round);
    c.new_sub_path();
    c.arc(l.gx, l.gy, l.ring, 0.0, 2.0 * PI);
    set_a(c, track.0, track.1);
    c.stroke().ok();
    if sweep > 0.002 {
        let a0 = -PI / 2.0 + from * 2.0 * PI;
        c.new_sub_path();
        c.arc(l.gx, l.gy, l.ring, a0, a0 + sweep.min(1.0) * 2.0 * PI);
        set_a(c, fill.0, fill.1);
        c.stroke().ok();
    }
}

/// Segno di spunta disegnato a mano fino a `t` (0-1).
fn check_mark(c: &Context, cx: f64, cy: f64, s: f64, col: Rgb, a: f64, t: f64) {
    let pts: [(f64, f64); 3] = [(-0.42, 0.02), (-0.12, 0.32), (0.44, -0.30)];
    let seg = |i: usize| {
        let (x0, y0) = pts[i];
        let (x1, y1) = pts[i + 1];
        ((x1 - x0).powi(2) + (y1 - y0).powi(2)).sqrt()
    };
    let total = seg(0) + seg(1);
    let mut left = t.clamp(0.0, 1.0) * total;
    c.set_line_width(4.0);
    c.set_line_cap(cairo::LineCap::Round);
    c.set_line_join(cairo::LineJoin::Round);
    c.move_to(cx + pts[0].0 * s, cy + pts[0].1 * s);
    for i in 0..2 {
        let l = seg(i);
        let k = (left / l).min(1.0);
        let (x0, y0) = pts[i];
        let (x1, y1) = pts[i + 1];
        c.line_to(cx + (x0 + (x1 - x0) * k) * s, cy + (y0 + (y1 - y0) * k) * s);
        left -= l;
        if left <= 0.0 {
            break;
        }
    }
    set_a(c, col, a);
    c.stroke().ok();
}

/// Frecce ">" verso il sensore, con un'onda di luce che scorre verso destra.
fn chevrons(c: &Context, l: &Layout, col: Rgb, t: f64, strength: f64) {
    c.set_line_width(3.0);
    c.set_line_cap(cairo::LineCap::Round);
    c.set_line_join(cairo::LineJoin::Round);
    let half = (l.h * 0.17).max(4.0);
    for i in 0..CHEV_COUNT {
        let phase = t * 2.4 * PI - i as f64 * 1.1;
        let wave = (phase.cos() * 0.5 + 0.5).powi(3);
        let x = l.chev_x + i as f64 * CHEV_STEP + 2.5 * wave;
        c.move_to(x, l.gy - half);
        c.line_to(x + half * 0.9, l.gy);
        c.line_to(x, l.gy + half);
        set_a(c, col, strength * (0.18 + 0.82 * wave));
        c.stroke().ok();
    }
}

/// Titolo in grassetto + frase più tenue sulla stessa riga, allineati a destra contro `right`.
/// Restituisce il bordo sinistro del testo.
fn caption(c: &Context, o: &Look, right: f64, gy: f64, title: &str, sub: &str, title_col: Rgb, a: f64) -> f64 {
    let size = (o.font_size * 0.85).max(12.0);
    let font = Font { family: o.font, size, bold: true };
    let tl = text::layout(c, title, font);
    let sl = (!sub.is_empty()).then(|| text::layout(c, &format!("   {sub}"), font.regular()));
    let tw = text::width(&tl);
    let sw = sl.as_ref().map(text::width).unwrap_or(0.0);
    let x = (right - tw - sw).round();
    let base = (gy + size * 0.36).round();
    set_a(c, title_col, a);
    text::show_at_baseline(c, &tl, x, base);
    if let Some(sl) = &sl {
        set_a(c, o.theme.text.mix(o.theme.bar, 0.42), a);
        text::show_at_baseline(c, sl, x + tw, base);
    }
    x
}

#[allow(clippy::too_many_arguments)]
fn draw_scene(c: &Context, o: &Look, l: &Layout, scene: Scene, t: f64, progress: f64, peak: u8) {
    let th = o.theme;
    let fg = th.text;
    let dim = fg.mix(th.bar, 0.62);
    let track = (fg, 0.10);
    let size = l.ring - 4.0;
    let line = 2.2;
    let intro = ease_out(t / 0.35);

    match scene {
        Scene::Auth { approve } => {
            // Respiro dell'anello e banda di luce che scorre sull'impronta, come una lettura.
            let breath = (t * 2.0 * PI / 2.2).sin() * 0.5 + 0.5;
            ring(c, l, (th.accent, 0.10 + 0.18 * breath), (th.accent, 0.0), 0.0, 0.0, 2.0);
            fingerprint(c, l.gx, l.gy, size, (dim, 1.0), (fg, 1.0), 0.0, line);
            // Banda di scansione: su e giù ogni 1,8 s.
            let band = l.gy + size * ((t * 2.0 * PI / 1.8).sin() * 0.95);
            c.push_group();
            fingerprint(c, l.gx, l.gy, size, (th.accent, 1.0), (th.accent, 1.0), 0.0, line + 0.6);
            c.pop_group_to_source().ok();
            let g = LinearGradient::new(0.0, band - 11.0, 0.0, band + 11.0);
            g.add_color_stop_rgba(0.0, 0.0, 0.0, 0.0, 0.0);
            g.add_color_stop_rgba(0.5, 0.0, 0.0, 0.0, 1.0);
            g.add_color_stop_rgba(1.0, 0.0, 0.0, 0.0, 0.0);
            c.mask(&g).ok();
            chevrons(c, l, th.accent, t, intro);
            let (title, sub) = if approve {
                ("Conferma con Touch ID", "appoggia il dito sul sensore per approvare")
            } else if o.locked {
                ("Sblocca con Touch ID", "appoggia il dito sul sensore")
            } else {
                ("Touch ID", "appoggia il dito sul sensore per autenticarti")
            };
            caption(c, o, l.text_right, l.gy, title, sub, fg, intro);
        }
        Scene::Enroll => {
            // Le creste si accendono dall'interno verso l'esterno man mano che il sensore raccoglie l'impronta.
            let pulse = (t * 2.0 * PI / 1.6).sin() * 0.5 + 0.5;
            ring(c, l, track, (th.accent, 1.0), 0.0, progress, 3.0);
            fingerprint(c, l.gx, l.gy, size, (dim, 0.8 + 0.2 * pulse), (th.accent, 1.0), progress, line);
            chevrons(c, l, th.accent, t, intro * (1.0 - progress).max(0.35));
            let sub = ENROLL_HINTS[match peak {
                0 => 0,
                1..=59 => 1,
                60..=99 => 2,
                _ => 3,
            }];
            caption(c, o, l.text_right, l.gy, "Registrazione impronta", sub, fg, intro);
            enroll_bar(c, o, l, enroll_bar_right(c, o, l), progress, t, th.accent, intro);
        }
        Scene::Retry => {
            // Scossa smorzata, come un "no" con la testa.
            let shake = 9.0 * (t * 42.0).sin() * (-t * 5.5).exp();
            let shifted = Layout { gx: l.gx + shake, ..*l };
            let red = th.warn;
            let flash = (-t * 3.0).exp();
            ring(c, &shifted, (red, 0.25 + 0.5 * flash), (red, 0.0), 0.0, 0.0, 2.5);
            fingerprint(c, shifted.gx, l.gy, size, (red, 0.55 + 0.45 * flash), (red, 1.0), 0.0, line);
            chevrons(c, l, red, t * 0.6, 0.6);
            caption(c, o, l.text_right, l.gy, "Impronta non riconosciuta", "riprova", red.mix(fg, 0.25), 1.0);
        }
        Scene::Success | Scene::Enrolled => {
            let good = th.good;
            // Anello che si chiude, impronta che lascia il posto alla spunta, onda che si allarga.
            let close = ease_out(t / 0.32);
            ring(c, l, track, (good, 1.0), 0.0, close, 3.0);
            let fade = 1.0 - ease_out((t - 0.12) / 0.25);
            if fade > 0.0 {
                fingerprint(c, l.gx, l.gy, size, (good, fade), (good, fade), 0.0, line);
            }
            check_mark(c, l.gx, l.gy, size * 1.25, good, 1.0, ease_out((t - 0.22) / 0.3));
            let rip = ((t - 0.28) / 0.7).clamp(0.0, 1.0);
            if rip > 0.0 && rip < 1.0 {
                c.set_line_width(2.0);
                c.new_sub_path();
                c.arc(l.gx, l.gy, l.ring + 2.0 + 22.0 * ease_out(rip), 0.0, 2.0 * PI);
                set_a(c, good, 0.55 * (1.0 - rip));
                c.stroke().ok();
            }
            let (title, sub) = if scene == Scene::Enrolled {
                ("Impronta registrata", "ora puoi usarla per sudo e per sbloccare")
            } else if o.locked {
                ("Impronta riconosciuta", "sblocco…")
            } else {
                ("Impronta riconosciuta", "")
            };
            caption(c, o, l.text_right, l.gy, title, sub, good.mix(fg, 0.2), intro);
            if scene == Scene::Enrolled {
                enroll_bar(c, o, l, enroll_bar_right(c, o, l), 1.0, t, good, 1.0);
            }
        }
        Scene::Stopped => {
            let warn = th.warn;
            ring(c, l, (warn, 0.35), (warn, 0.0), 0.0, 0.0, 2.5);
            let fade = 1.0 - 0.45 * ease_out(t / 0.4);
            fingerprint(c, l.gx, l.gy, size, (dim, fade), (dim, fade), 0.0, line);
            // Croce che compare sopra l'impronta.
            let k = ease_out((t - 0.1) / 0.3) * size * 0.42;
            c.set_line_width(3.5);
            c.set_line_cap(cairo::LineCap::Round);
            c.move_to(l.gx - k, l.gy - k);
            c.line_to(l.gx + k, l.gy + k);
            c.move_to(l.gx + k, l.gy - k);
            c.line_to(l.gx - k, l.gy + k);
            set_a(c, warn, 1.0);
            c.stroke().ok();
            caption(c, o, l.text_right, l.gy, "Registrazione interrotta", "nessuna impronta salvata", warn.mix(fg, 0.25), 1.0);
        }
    }
}

const ENROLL_HINTS: [&str; 4] =
    ["appoggia il dito sul sensore", "solleva e appoggia il dito, più volte", "ora appoggia i bordi del dito", "quasi fatto…"];

/// Fine della barra di avanzamento: fissa, prima della scritta più lunga, così non cambia lunghezza con i consigli.
fn enroll_bar_right(c: &Context, o: &Look, l: &Layout) -> f64 {
    let size = (o.font_size * 0.85).max(12.0);
    let font = Font { family: o.font, size, bold: true };
    let title = text::width(&text::layout(c, "Registrazione impronta", font));
    let sub = ENROLL_HINTS
        .iter()
        .chain(std::iter::once(&"ora puoi usarla per sudo e per sbloccare"))
        .map(|h| text::width(&text::layout(c, &format!("   {h}"), font.regular())))
        .fold(0.0, f64::max);
    (l.text_right - title - sub - 40.0).round()
}

/// Barra di avanzamento della registrazione, da bar_x0 a `right`, con percentuale e un riflesso che scorre.
#[allow(clippy::too_many_arguments)]
fn enroll_bar(c: &Context, o: &Look, l: &Layout, right: f64, progress: f64, t: f64, col: Rgb, a: f64) {
    let size = (o.font_size * 0.8).max(12.0);
    let font = Font { family: o.font, size, bold: true };
    let pct = text::layout(c, &format!("{} %", (progress * 100.0).round() as u32), font);
    let pw = text::width(&text::layout(c, "100 %", font));
    let x0 = l.bar_x0 + pw + 18.0;
    let x1 = right;
    if x1 - x0 < 60.0 {
        return;
    }
    set_a(c, o.theme.text, a);
    // percentuale allineata a destra contro la barra
    text::show_at_baseline(c, &pct, l.bar_x0 + pw - text::width(&pct), (l.gy + size * 0.36).round());
    let hgt = 8.0;
    let y = l.gy - hgt / 2.0;
    pill(c, x0, y, x1 - x0, hgt);
    set_a(c, o.theme.text, 0.10 * a);
    c.fill().ok();
    let fw = (x1 - x0) * progress.clamp(0.0, 1.0);
    if fw >= 1.0 {
        pill(c, x0, y, fw.max(hgt), hgt);
        set_a(c, col, a);
        c.fill_preserve().ok();
        // Riflesso chiaro che scorre lungo la parte piena.
        let span = 140.0;
        let pos = x0 - span + ((t * 260.0) % (fw + 2.0 * span));
        let g = LinearGradient::new(pos, 0.0, pos + span, 0.0);
        g.add_color_stop_rgba(0.0, 1.0, 1.0, 1.0, 0.0);
        g.add_color_stop_rgba(0.5, 1.0, 1.0, 1.0, 0.35 * a);
        g.add_color_stop_rgba(1.0, 1.0, 1.0, 1.0, 0.0);
        c.set_source(&g).ok();
        c.fill().ok();
    }
}

fn pill(c: &Context, x: f64, y: f64, w: f64, h: f64) {
    let r = h / 2.0;
    c.new_sub_path();
    c.arc(x + w - r, y + r, r, -PI / 2.0, PI / 2.0);
    c.arc(x + r, y + r, r, PI / 2.0, 1.5 * PI);
    c.close_path();
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rec(phase: Phase, progress: Option<u8>) -> Option<Record> {
        Some(Record { pid: 1, phase, progress })
    }

    #[test]
    fn parses_like_t1bridge() {
        assert_eq!(
            parse("{\"version\":1,\"pid\":42,\"state\":\"authenticate\"}\n"),
            Some(Record { pid: 42, phase: Phase::Authenticate, progress: None })
        );
        assert_eq!(
            parse("{\"version\":2,\"pid\":42,\"state\":\"enrollment\",\"progress\":60}\n"),
            Some(Record { pid: 42, phase: Phase::Enrollment, progress: Some(60) })
        );
        // senza a capo finale, campi in più, progresso fuori scala o con lo stato sbagliato, pid 0: niente
        assert_eq!(parse("{\"version\":1,\"pid\":42,\"state\":\"retry\"}"), None);
        assert_eq!(parse("{\"version\":1,\"pid\":42,\"state\":\"retry\",\"x\":1}\n"), None);
        assert_eq!(parse("{\"version\":2,\"pid\":42,\"state\":\"enrollment\",\"progress\":101}\n"), None);
        assert_eq!(parse("{\"version\":2,\"pid\":42,\"state\":\"success\",\"progress\":10}\n"), None);
        assert_eq!(parse("{\"version\":1,\"pid\":0,\"state\":\"success\"}\n"), None);
        assert_eq!(parse("{\"version\":3,\"pid\":4,\"state\":\"success\"}\n"), None);
    }

    #[test]
    fn retry_stays_visible_then_auth_resumes() {
        let t0 = Instant::now();
        let mut o = Overlay::new();
        o.update(rec(Phase::Authenticate, None), t0);
        assert_eq!(o.scene(), Some(Scene::Auth { approve: false }));
        o.update(rec(Phase::Retry, None), t0 + Duration::from_millis(500));
        assert_eq!(o.scene(), Some(Scene::Retry));
        // il broker toglie il file dopo 550 ms e fprintd riparte: la scritta resta fino al tempo minimo
        o.update(None, t0 + Duration::from_millis(1050));
        o.update(rec(Phase::Authenticate, None), t0 + Duration::from_millis(1150));
        o.tick(t0 + Duration::from_millis(1200));
        assert_eq!(o.scene(), Some(Scene::Retry));
        o.tick(t0 + Duration::from_millis(1800));
        assert_eq!(o.scene(), Some(Scene::Auth { approve: false }));
    }

    #[test]
    fn success_preempts_and_then_fades_out() {
        let t0 = Instant::now();
        let mut o = Overlay::new();
        o.update(rec(Phase::Authenticate, None), t0);
        o.update(rec(Phase::Retry, None), t0 + Duration::from_millis(100));
        o.update(rec(Phase::Success, None), t0 + Duration::from_millis(200));
        assert_eq!(o.scene(), Some(Scene::Success));
        o.update(None, t0 + Duration::from_millis(650));
        assert!(!o.tick(t0 + Duration::from_millis(1400)).finished);
        assert!(o.is_active());
        // tempo minimo finito: inizia la dissolvenza d'uscita, che dura EXIT
        assert!(!o.tick(t0 + Duration::from_millis(1600)).finished);
        assert!(o.tick(t0 + Duration::from_millis(1600) + EXIT).finished);
        assert!(!o.is_active());
    }

    #[test]
    fn enrollment_end_depends_on_progress() {
        let t0 = Instant::now();
        let mut o = Overlay::new();
        o.update(rec(Phase::Enrollment, Some(0)), t0);
        o.update(rec(Phase::Enrollment, Some(100)), t0 + Duration::from_millis(10));
        o.update(None, t0 + Duration::from_millis(20));
        assert_eq!(o.scene(), Some(Scene::Enrolled));

        let mut o = Overlay::new();
        o.update(rec(Phase::Enrollment, Some(0)), t0);
        o.update(rec(Phase::Enrollment, Some(40)), t0 + Duration::from_millis(10));
        o.update(None, t0 + Duration::from_millis(20));
        assert_eq!(o.scene(), Some(Scene::Stopped));
    }

    #[test]
    fn cancelled_auth_just_leaves() {
        let t0 = Instant::now();
        let mut o = Overlay::new();
        o.update(rec(Phase::Approve, None), t0);
        o.update(None, t0 + Duration::from_millis(100));
        // resta in attesa di una nuova richiesta, poi esce
        assert!(!o.tick(t0 + Duration::from_millis(100) + EXIT).finished);
        assert!(o.is_active());
        let end = t0 + Duration::from_millis(100) + LINGER;
        assert!(!o.tick(end).finished);
        assert!(o.tick(end + EXIT).finished);
    }

    #[test]
    fn restarted_verify_keeps_the_screen() {
        let t0 = Instant::now();
        let mut o = Overlay::new();
        o.update(rec(Phase::Authenticate, None), t0);
        // la schermata di blocco riavvia la verifica: il file sparisce e torna
        o.update(None, t0 + Duration::from_secs(10));
        o.tick(t0 + Duration::from_millis(10_300));
        o.update(rec(Phase::Authenticate, None), t0 + Duration::from_millis(10_400));
        assert!(!o.tick(t0 + Duration::from_secs(20)).finished);
        assert_eq!(o.scene(), Some(Scene::Auth { approve: false }));
    }
}
