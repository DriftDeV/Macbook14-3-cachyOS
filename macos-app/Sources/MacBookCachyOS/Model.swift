import Foundation
import AppKit

enum Tab: String, CaseIterable, Identifiable {
    case guide, usb, internalDisk, patches
    var id: String { rawValue }
    var title: String {
        switch self {
        case .guide: return "Guida passo-passo"
        case .usb: return "Chiavetta USB"
        case .internalDisk: return "Senza chiavetta"
        case .patches: return "Patch e post-install"
        }
    }
    var icon: String {
        switch self {
        case .guide: return "list.number"
        case .usb: return "externaldrive.badge.plus"
        case .internalDisk: return "internaldrive"
        case .patches: return "puzzlepiece.extension"
        }
    }
}

struct Check: Identifiable {
    enum State { case ok, warn, bad, info }
    let id = UUID()
    let title: String
    let value: String
    let state: State
}

struct ExternalDisk: Identifiable, Hashable {
    let id: String            // diskN
    let name: String
    let bytes: Int64
    var label: String {
        "\(id) — \(name) — \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal))"
    }
}

/// Stato condiviso dell'app.
final class AppModel: ObservableObject {
    @Published var repo: URL?
    @Published var tab: Tab = .guide
    @Published var checks: [Check] = []
    @Published var disks: [ExternalDisk] = []

    init() { repo = RepoLocator.find() }

    func setRepo(_ url: URL) {
        guard RepoLocator.isRepo(url) else { return }
        UserDefaults.standard.set(url.path, forKey: RepoLocator.key)
        repo = url
    }

    // MARK: controlli di sistema (sola lettura)
    func refreshChecks() {
        DispatchQueue.global().async {
            var c: [Check] = []
            let model = Shell.out("/usr/sbin/sysctl", ["-n", "hw.model"]).trimmingCharacters(in: .whitespacesAndNewlines)
            c.append(Check(title: "Modello", value: model,
                           state: model == "MacBookPro14,3" ? .ok : .bad))
            let batt = Shell.out("/usr/bin/pmset", ["-g", "batt"])
            c.append(Check(title: "Alimentatore", value: batt.contains("AC Power") ? "collegato" : "NON collegato (serve per le operazioni sul disco)",
                           state: batt.contains("AC Power") ? .ok : .warn))
            let fv = Shell.out("/usr/bin/fdesetup", ["status"]).trimmingCharacters(in: .whitespacesAndNewlines)
            c.append(Check(title: "FileVault", value: fv.isEmpty ? "sconosciuto" : fv,
                           state: fv.contains("On") ? .warn : .info))
            let sip = Shell.out("/usr/bin/csrutil", ["status"]).split(separator: "\n").first.map(String.init) ?? "sconosciuto"
            c.append(Check(title: "SIP", value: sip, state: .info))
            let snaps = Shell.out("/usr/bin/tmutil", ["listlocalsnapshots", "/"])
                .split(separator: "\n").filter { $0.contains("com.apple") }.count
            c.append(Check(title: "Snapshot locali di Time Machine",
                           value: snaps == 0 ? "nessuno" : "\(snaps) (possono bloccare il ridimensionamento di APFS, errore -69531)",
                           state: snaps == 0 ? .ok : .warn))
            let esp = Shell.out("/usr/sbin/diskutil", ["list", "internal"])
                .split(separator: "\n").first { $0.contains(" EFI ") }.map { String($0.split(separator: " ").last ?? "") } ?? ""
            c.append(Check(title: "EFI del disco interno",
                           value: esp.isEmpty ? "non trovata" : "\(esp) (contiene il firmware del chip T1)",
                           state: esp.isEmpty ? .bad : .info))
            DispatchQueue.main.async { self.checks = c }
        }
    }

    // MARK: chiavette
    func refreshDisks() {
        DispatchQueue.global().async {
            var result: [ExternalDisk] = []
            let d = Shell.data("/usr/sbin/diskutil", ["list", "-plist", "external", "physical"])
            if let plist = try? PropertyListSerialization.propertyList(from: d, options: [], format: nil) as? [String: Any],
               let ids = plist["WholeDisks"] as? [String] {
                for id in ids {
                    let info = Shell.data("/usr/sbin/diskutil", ["info", "-plist", id])
                    guard let i = try? PropertyListSerialization.propertyList(from: info, options: [], format: nil) as? [String: Any]
                    else { continue }
                    let name = (i["MediaName"] as? String) ?? "Disco esterno"
                    let size = (i["TotalSize"] as? Int64) ?? Int64((i["TotalSize"] as? Int) ?? 0)
                    result.append(ExternalDisk(id: id, name: name, bytes: size))
                }
            }
            DispatchQueue.main.async { self.disks = result }
        }
    }
}

enum RepoLocator {
    static let key = "repoPath"

    static func isRepo(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appendingPathComponent("install.sh").path)
            && fm.fileExists(atPath: url.appendingPathComponent("cachyos/prepare-usb.sh").path)
    }

    /// Prima il percorso salvato, poi le cartelle sopra l'app (l'app sta in macos-app/ dentro la repo), poi i soliti posti.
    static func find() -> URL? {
        if let p = UserDefaults.standard.string(forKey: key), isRepo(URL(fileURLWithPath: p)) {
            return URL(fileURLWithPath: p)
        }
        var dir = Bundle.main.bundleURL.deletingLastPathComponent()
        for _ in 0..<6 {
            if isRepo(dir) { return dir }
            dir = dir.deletingLastPathComponent()
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        for rel in ["git/Macbook14-3-cachyOS", "Macbook14-3-cachyOS", "Desktop/Macbook14-3-cachyOS",
                    "Downloads/Macbook14-3-cachyOS", "Documents/Macbook14-3-cachyOS"] {
            let u = home.appendingPathComponent(rel)
            if isRepo(u) { return u }
        }
        return nil
    }

    @MainActor
    static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Scegli la cartella della repo Macbook14-3-cachyOS"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}
