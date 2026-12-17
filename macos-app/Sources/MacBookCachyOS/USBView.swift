import SwiftUI
import UniformTypeIdentifiers

struct USBView: View {
    let repo: URL
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var runner: Runner

    @State private var disk: String = ""
    @State private var localISO: URL?
    @State private var isoVersion = ""
    @State private var pickISO = false
    @State private var keepEFI = true
    @State private var noWifi = false
    @State private var understood = false

    private let script = "cachyos/prepare-usb.sh"

    private func args(execute: Bool) -> [String] {
        var a: [String] = []
        if !disk.isEmpty { a += ["--device", disk] }
        if let iso = localISO { a += ["--iso", Shell.quote(iso.path)] }
        else if !isoVersion.trimmingCharacters(in: .whitespaces).isEmpty {
            a += ["--iso-version", isoVersion.trimmingCharacters(in: .whitespaces)]
        }
        if !keepEFI { a.append("--no-efi-backup") }
        if noWifi { a.append("--no-wifi") }
        if execute { a.append("--execute") }
        return a
    }

    /// Argomenti per l'esecuzione in-app: senza virgolette (non passano dalla shell).
    private func rawArgs() -> [String] {
        var a = args(execute: false)
        if let iso = localISO, let i = a.firstIndex(of: Shell.quote(iso.path)) { a[i] = iso.path }
        return a
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Chiavetta USB con CachyOS").font(.largeTitle).bold()
                    Text("Usa cachyos/prepare-usb.sh: scarica e verifica l'ultima ISO, la estrae sulla chiavetta, salva la EFI di Apple (firmware del T1) con checksum e ripristina.sh, aggiunge il Wi-Fi della live e la repo con tutte le patch. Serve per dedicare tutto il disco a Linux.")
                        .foregroundStyle(.secondary)

                    GroupBox("1 · Chiavetta") {
                        HStack {
                            Picker("Chiavetta", selection: $disk) {
                                Text(model.disks.isEmpty ? "Nessuna chiavetta esterna trovata" : "Scegli…").tag("")
                                ForEach(model.disks) { Text($0.label).tag($0.id) }
                            }
                            .labelsHidden()
                            Button("Aggiorna") { model.refreshDisks() }
                        }
                        .padding(6)
                        Text("Servono almeno 8 GB (meglio 16). Sono elencati solo i dischi fisici esterni, mai quello interno.")
                            .font(.caption).foregroundStyle(.secondary).padding([.horizontal, .bottom], 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    GroupBox("2 · ISO di CachyOS") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(localISO.map { "File: \($0.lastPathComponent)" } ?? "Automatica: l'ultima sul mirror di CachyOS, verificata con SHA-256")
                                Spacer()
                                Button("Scegli un file…") { pickISO = true }
                                if localISO != nil { Button("Usa la automatica") { localISO = nil } }
                            }
                            if localISO == nil {
                                HStack {
                                    Text("Versione (opzionale, AAMMGG):")
                                    TextField("es. 261123", text: $isoVersion).frame(width: 110)
                                }
                            }
                        }
                        .padding(6)
                    }
                    .fileImporter(isPresented: $pickISO, allowedContentTypes: [.data]) { r in
                        if case .success(let u) = r { localISO = u }
                    }

                    GroupBox("3 · Cosa metterci") {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("Copia la EFI di Apple con il firmware del T1 (consigliato se cancelli il disco)", isOn: $keepEFI)
                            Toggle("Non aggiungere il Wi-Fi della live", isOn: $noWifi)
                            Text("Sempre inclusi: la ISO con l'avvio per etichetta (CACHYOS), la repo (tar con patches/, dkms/, pkgs/, script).")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack {
                        Button("Mostra il piano (nessuna modifica)") {
                            runner.run(script: script, args: rawArgs(), repo: repo)
                        }
                        .disabled(disk.isEmpty || runner.running)
                        Button("Scarica solo la ISO") {
                            var a = ["--download-only"]
                            if let v = Optional(isoVersion.trimmingCharacters(in: .whitespaces)), !v.isEmpty, localISO == nil { a += ["--iso-version", v] }
                            runner.run(script: script, args: a, repo: repo)
                        }
                        .disabled(runner.running || localISO != nil)
                    }

                    GroupBox("4 · Crea la chiavetta") {
                        VStack(alignment: .leading, spacing: 8) {
                            DangerNote(text: "La chiavetta scelta verrà CANCELLATA. Si apre il Terminale: lì ti chiede la password e di scrivere CANCELLA. Prima guarda il piano.")
                            Toggle("Ho fatto il backup, ho guardato il piano e la chiavetta indicata è quella giusta", isOn: $understood)
                            HStack {
                                Button("Apri nel Terminale…") {
                                    let cmd = terminalCommand(repo: repo, script, args(execute: true))
                                    if !Shell.openInTerminal(cmd) { Shell.copy(cmd) }
                                }
                                .buttonStyle(.borderedProminent).tint(.red)
                                .disabled(disk.isEmpty || !understood)
                                Button("Copia il comando") {
                                    Shell.copy(terminalCommand(repo: repo, script, args(execute: true)))
                                }
                                .disabled(disk.isEmpty)
                            }
                            if !disk.isEmpty { CommandBox(command: terminalCommand(repo: repo, script, args(execute: true))) }
                        }
                        .padding(6)
                    }
                }
                .padding(24)
                .frame(maxWidth: 860, alignment: .leading)
            }
            LogPanel().frame(height: 210).padding([.horizontal, .bottom], 24)
        }
        .onAppear { if model.disks.isEmpty { model.refreshDisks() } }
    }
}
