import SwiftUI

private struct Step: Identifiable {
    let id: Int
    let title: String
    let body: String
    var command: String? = nil
    var tab: Tab? = nil
    var tabLabel: String? = nil
}

private let steps: [Step] = [
    Step(id: 1, title: "Backup completo con Time Machine",
         body: "Prima di toccare partizioni o chiavette, fai un backup. Verifica che il disco di Time Machine sia collegato e l'ultimo backup riuscito: ridimensionare APFS o cancellare il disco non si annulla."),
    Step(id: 2, title: "Controlla il Mac",
         body: "Qui sotto: modello (deve essere MacBookPro14,3), alimentatore collegato e snapshot locali di Time Machine. Gli snapshot possono impedire il ridimensionamento di APFS."),
    Step(id: 3, title: "Scegli come installare",
         body: "A) Chiavetta USB: serve se vuoi dedicare TUTTO il disco a Linux (la EFI di Apple, con il firmware del chip T1, viene salvata sulla chiavetta). B) Senza chiavetta: ridimensiona APFS e mette la live su una partizione del disco interno, tenendo macOS.",
         tab: .usb, tabLabel: "Apri «Chiavetta USB»"),
    Step(id: 4, title: "Avvia dalla chiavetta o dalla partizione",
         body: "Spegni, poi accendi tenendo premuto Option (⌥) e scegli «EFI Boot». Se lo schermo resta nero, rifai la preparazione con nomodeset. Tieni a portata una tastiera USB-C: la tastiera interna nella live non è garantita."),
    Step(id: 5, title: "Wi-Fi nella live",
         body: "Senza il file NVRAM il Wi-Fi del Mac funziona male. Se non l'hai già messo dentro la live, nella live lancia:",
         command: "bash /run/archiso/bootmnt/macbook14-3/wifi-live.sh"),
    Step(id: 6, title: "Installa CachyOS",
         body: "Calamares: se cancelli tutto il disco, anche la EFI di Apple viene riscritta (per questo c'è la copia sulla chiavetta). Come bootloader quello provato su questo Mac è Limine; in alternativa rEFInd o GRUB con --removable. Con l'opzione B seleziona la partizione «Linux filesystem» già creata e monta la EFI di macOS su /boot/efi senza formattarla."),
    Step(id: 7, title: "Rimetti il firmware del T1",
         body: "Nel sistema installato, con la chiavetta collegata (si monta da sola). Poi SPEGNIMENTO COMPLETO, aspetta ~30 secondi e riaccendi: riavviare non basta, il Mac carica il firmware nel T1 solo all'accensione.",
         command: "sudo bash /run/media/$USER/CACHYOS/macbook14-3/efi-backup/ripristina.sh"),
    Step(id: 8, title: "Post-installazione (patch e driver)",
         body: "Estrai la repo dalla chiavetta, prova con --dry-run e poi installa tutto: Touch Bar, audio, sospensione, energia, Wi-Fi 5 GHz…",
         command: "tar -xzf /run/media/$USER/CACHYOS/Macbook14-3-cachyOS.tar.gz -C ~ && cd ~/Macbook14-3-cachyOS\nsudo ./install.sh --dry-run\nsudo ./install.sh --wifi-files /run/media/$USER/CACHYOS/macbook14-3/wifi/mbp143-wifi",
         tab: .patches, tabLabel: "Vedi patch e passi"),
]

struct GuideView: View {
    let repo: URL
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Da macOS a CachyOS sul MacBookPro14,3").font(.largeTitle).bold()
                    Text("L'app non fa nulla da sola sui dischi: piani e download girano qui dentro, le operazioni che cancellano dati si aprono nel Terminale, dove scrivi tu la password e la parola di conferma.")
                        .foregroundStyle(.secondary)
                }

                GroupBox("Controlli del Mac (sola lettura)") {
                    VStack(alignment: .leading, spacing: 6) {
                        if model.checks.isEmpty { ProgressView().controlSize(.small) }
                        ForEach(model.checks) { CheckRow(check: $0) }
                        Button("Ricontrolla") { model.refreshChecks() }.padding(.top, 4)
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                ForEach(steps) { s in
                    HStack(alignment: .top, spacing: 12) {
                        Text("\(s.id)").font(.headline).foregroundStyle(.white)
                            .frame(width: 28, height: 28).background(Circle().fill(Color.accentColor))
                        VStack(alignment: .leading, spacing: 8) {
                            Text(s.title).font(.headline)
                            Text(s.body).fixedSize(horizontal: false, vertical: true)
                            if let c = s.command { CommandBox(command: c) }
                            if let t = s.tab, let l = s.tabLabel {
                                Button(l) { model.tab = t }
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
        }
        .onAppear { if model.checks.isEmpty { model.refreshChecks() } }
    }
}
