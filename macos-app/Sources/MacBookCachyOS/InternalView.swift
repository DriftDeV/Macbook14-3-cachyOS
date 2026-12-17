import SwiftUI

struct InternalView: View {
    let repo: URL
    @EnvironmentObject var runner: Runner

    @State private var linuxGB = 120
    @State private var helperGB = 8
    @State private var noModeset = false
    @State private var noTarget = false
    @State private var understood = false

    private let script = "cachyos/macos/prepare.sh"

    private func prepareArgs(execute: Bool) -> [String] {
        var a = ["prepare", "--linux-gb", "\(linuxGB)", "--helper-gb", "\(helperGB)"]
        if noModeset { a.append("--nomodeset") }
        if noTarget { a.append("--no-target") }
        if execute { a.append("--execute") }
        return a
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Senza chiavetta (disco interno)").font(.largeTitle).bold()
                    Text("Usa cachyos/macos/prepare.sh: ridimensiona il container APFS, crea una partizione FAT32 COSLIVE con la live di CachyOS e una partizione Linux non formattata, e adatta l'avvio. macOS resta installato. Sperimentale: la procedura completa non è mai stata documentata su un Mac Intel.")
                        .foregroundStyle(.secondary)

                    GroupBox("Spazio") {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Spazio totale per Linux (GB)")
                                TextField("GB", value: $linuxGB, format: .number).frame(width: 70)
                                Stepper("", value: $linuxGB, in: 48...2000, step: 10).labelsHidden()
                            }
                            HStack {
                                Text("Di cui partizione della live (GB)")
                                TextField("GB", value: $helperGB, format: .number).frame(width: 70)
                                Stepper("", value: $helperGB, in: 6...16).labelsHidden()
                            }
                            Text("Il resto (\(max(linuxGB - helperGB, 0)) GB) diventa la partizione Linux. Servono almeno \(helperGB + 40) GB in totale.")
                                .font(.caption).foregroundStyle(.secondary)
                            Toggle("Non creare la partizione Linux (lascia lo spazio libero)", isOn: $noTarget)
                            Toggle("Avvio con nomodeset (se lo schermo resta nero)", isOn: $noModeset)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HStack {
                        Button("Mostra il piano (nessuna modifica)") {
                            runner.run(script: script, args: prepareArgs(execute: false), repo: repo)
                        }
                        .disabled(runner.running)
                        Button("Solo controlli preliminari") {
                            runner.run(script: script, args: ["backup"], repo: repo)
                        }
                        .disabled(runner.running)
                        .help("Modello, alimentatore, FileVault, SIP e container APFS. Senza --execute il backup viene soltanto descritto")
                    }

                    GroupBox("Esegui") {
                        VStack(alignment: .leading, spacing: 8) {
                            DangerNote(text: "Ridimensiona il disco di macOS. Serve un backup Time Machine verificato e l'alimentatore collegato. Nel Terminale ti chiede la password e di scrivere RIDIMENSIONA.")
                            Toggle("Ho fatto il backup e guardato il piano", isOn: $understood)
                            HStack {
                                Button("Prepara nel Terminale…") {
                                    let cmd = terminalCommand(repo: repo, script, prepareArgs(execute: true))
                                    if !Shell.openInTerminal(cmd) { Shell.copy(cmd) }
                                }
                                .buttonStyle(.borderedProminent).tint(.red).disabled(!understood)
                                Button("Solo backup di mappa partizioni ed EFI (Terminale)") {
                                    let cmd = terminalCommand(repo: repo, script, ["backup", "--execute"])
                                    if !Shell.openInTerminal(cmd) { Shell.copy(cmd) }
                                }
                            }
                            CommandBox(command: terminalCommand(repo: repo, script, prepareArgs(execute: true)))
                        }
                        .padding(6)
                    }

                    GroupBox("Tornare indietro") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Elimina la partizione COSLIVE e riespande macOS. Le partizioni create dall'installazione di Linux vanno eliminate prima, a mano, da Utility Disco (solo quelle Linux).")
                                .font(.callout)
                            Button("Rollback nel Terminale…") {
                                let cmd = terminalCommand(repo: repo, script, ["rollback", "--execute"])
                                if !Shell.openInTerminal(cmd) { Shell.copy(cmd) }
                            }
                        }
                        .padding(6)
                    }

                    Text("Nota: per Omarchy questa strada non funziona (l'installatore esclude il disco da cui parte la live): serve la chiavetta.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(24)
                .frame(maxWidth: 860, alignment: .leading)
            }
            LogPanel().frame(height: 210).padding([.horizontal, .bottom], 24)
        }
    }
}
