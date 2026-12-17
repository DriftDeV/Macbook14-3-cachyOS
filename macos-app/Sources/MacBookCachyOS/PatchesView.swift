import SwiftUI

private struct PatchFile: Identifiable, Hashable {
    let id: String          // percorso relativo, es. patches/touchbar/0001-….patch
    let group: String
    let url: URL
    var name: String { url.lastPathComponent }
}

private struct InstallStep: Identifiable, Hashable {
    let id: String
    var info: String { stepInfo[id] ?? "Passo di install.sh." }
}

private let groupInfo: [String: String] = [
    "touchbar": "Driver della Touch Bar T1 (apple-ibridge, apple-ib-tb, apple-ib-als): port a Linux 7.3, LLVM=1 automatico per i kernel compilati con clang, dkms.conf senza CLEAN. Applicate da scripts/install-touchbar.sh e dal PKGBUILD.",
    "audio": "Driver audio CS8409: LLVM=1 automatico, sorgenti del kernel esatto scaricati da kernel.org, tabella dei jack a lista collegata (kernel 7.3.6 / 6.18.65 e successivi). Applicate da scripts/install-audio.sh.",
    "tiny-dfr": "tiny-dfr sulla Touch Bar T1: nome del sensore, /dev/dri/touchbar, luminosità in software. Applicata da scripts/install-tiny-dfr.sh.",
]

private let stepInfo: [String: String] = [
    "backup": "Backup della EFI di Apple e del firmware T1 (obbligatorio: se fallisce, ci si ferma).",
    "packages": "Pacchetti di base: base-devel, dkms, header dei kernel installati, firmware, strumenti (obbligatorio).",
    "input": "Trackpad e tastiera: regole libinput (disabilita il trackpad mentre scrivi).",
    "touchbar": "Touch Bar in modalità tastiera: moduli apple-ibridge/apple-ib-tb via DKMS, con le patch.",
    "audio": "Driver audio Cirrus CS8409 via DKMS, con le patch.",
    "audio-dsp": "DSP degli altoparlanti: crossover e EQ (mbp143-audio) e bassi psicoacustici (bankstown).",
    "sleep": "Sospensione: S3 sul kernel 7.3, porte Thunderbolt, NVMe senza D3cold, hook Wi-Fi.",
    "power": "Energia: profilo della Radeon a batteria, regole CPU, limiti.",
    "bluetooth": "Bluetooth: profilo headset (audio e microfono) con comando SCO Broadcom.",
    "touchbar-display": "Touch Bar in modalità display (T1Bridge), webcam H.264 corretta, renderer fnstrip.",
    "tiny-dfr": "Renderer tiny-dfr per la Touch Bar (alternativo, installato inattivo).",
    "omabar": "OmaBar, renderer della Touch Bar per Omarchy (solo Omarchy).",
    "hyprland": "Hyprland: compone sulla GPU del pannello e nasconde il display fantasma (solo Omarchy).",
    "touchid": "Touch ID: servizi di T1Bridge e interruttori PAM (solo in modalità display).",
    "kernel": "Moduli DKMS per i kernel futuri: ricompilazione automatica all'avvio.",
    "manager": "MacBook Manager: GUI per Touch Bar, audio, GPU, CPU, batteria, NVRAM.",
    "apps": "App Chromium/Electron: AMD_DEBUG=notiling su Wayland per non far crollare il processo GPU.",
    "wifi": "Wi-Fi BCM43602: NVRAM generata dalla SROM del chip e firmware con tabella Apple (5 GHz).",
]

struct PatchesView: View {
    let repo: URL
    @State private var patches: [PatchFile] = []
    @State private var steps: [InstallStep] = []
    @State private var selection: String?
    @State private var text = ""

    var body: some View {
        HSplitView {
            List(selection: $selection) {
                Section("Patch (patches/)") {
                    ForEach(patches) { p in
                        VStack(alignment: .leading) {
                            Text(p.name).font(.callout)
                            Text(p.group).font(.caption2).foregroundStyle(.secondary)
                        }
                        .tag(p.id)
                    }
                }
                Section("Passi di install.sh (su Linux)") {
                    ForEach(steps) { s in Text(s.id).tag("step:" + s.id) }
                }
            }
            .frame(minWidth: 250, idealWidth: 290, maxWidth: 360)

            detail
                .frame(minWidth: 420)
        }
        .onAppear(perform: load)
        .onChange(of: selection) { _ in loadSelection() }
    }

    @ViewBuilder private var detail: some View {
        if let sel = selection, sel.hasPrefix("step:") {
            let id = String(sel.dropFirst(5))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Passo «\(id)»").font(.title).bold()
                    Text(stepInfo[id] ?? "Passo di install.sh.")
                    Text("Si esegue su Linux, dopo l'installazione (install.sh usa pacman: non gira su macOS). Prima senza modifiche, poi per davvero:")
                        .foregroundStyle(.secondary)
                    CommandBox(command: "sudo ./install.sh --only \(id) --dry-run")
                    CommandBox(command: "sudo ./install.sh --only \(id)")
                    Text("Tutto in una volta: sudo ./install.sh (--skip per escludere passi, --list per l'elenco).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(24).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let sel = selection, let p = patches.first(where: { $0.id == sel }) {
            VStack(alignment: .leading, spacing: 8) {
                Text(p.name).font(.title3).bold()
                Text(groupInfo[p.group] ?? "").font(.callout).foregroundStyle(.secondary)
                ScrollView([.vertical, .horizontal]) {
                    Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            }
            .padding(20)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "puzzlepiece.extension").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Scegli una patch o un passo di install.sh").foregroundStyle(.secondary)
                Text("Le patch si applicano da sole durante install.sh; qui le puoi leggere.").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func load() {
        let fm = FileManager.default
        let root = repo.appendingPathComponent("patches")
        var found: [PatchFile] = []
        if let groups = try? fm.contentsOfDirectory(atPath: root.path) {
            for g in groups.sorted() {
                let dir = root.appendingPathComponent(g)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue,
                      let files = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
                for f in files.sorted() where f.hasSuffix(".patch") {
                    found.append(PatchFile(id: "patches/\(g)/\(f)", group: g, url: dir.appendingPathComponent(f)))
                }
            }
        }
        patches = found
        // Elenco dei passi letto da install.sh, così resta aggiornato.
        if let sh = try? String(contentsOf: repo.appendingPathComponent("install.sh"), encoding: .utf8),
           let line = sh.split(separator: "\n").first(where: { $0.hasPrefix("STEPS=") }) {
            let v = line.dropFirst(6).replacingOccurrences(of: "\"", with: "")
            steps = v.split(separator: " ").map { InstallStep(id: String($0)) }
        }
    }

    private func loadSelection() {
        guard let sel = selection, let p = patches.first(where: { $0.id == sel }) else { text = ""; return }
        let s = (try? String(contentsOf: p.url, encoding: .utf8)) ?? "Impossibile leggere \(p.url.path)"
        text = s.count > 200_000 ? String(s.prefix(200_000)) + "\n… (troncato)" : s
    }
}
