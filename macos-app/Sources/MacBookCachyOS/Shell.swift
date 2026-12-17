import Foundation
import AppKit

/// Piccoli aiuti per lanciare comandi di sola lettura e per aprire il Terminale.
enum Shell {
    /// Esegue un comando e ne restituisce l'output (stderr scartato). Solo per comandi di lettura.
    static func out(_ exe: String, _ args: [String]) -> String {
        String(data: data(exe, args), encoding: .utf8) ?? ""
    }

    static func data(_ exe: String, _ args: [String]) -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return Data() }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return d
    }

    /// Quota una stringa per la shell (apici singoli).
    static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    /// Apre una nuova finestra di Terminale con il comando. È il modo scelto per tutto ciò che è distruttivo:
    /// la password di sudo e le conferme scritte (CANCELLA, RIDIMENSIONA, ROLLBACK) le scrive l'utente lì.
    @discardableResult
    static func openInTerminal(_ command: String) -> Bool {
        let esc = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let src = "tell application \"Terminal\"\nactivate\ndo script \"\(esc)\"\nend tell"
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
        return err == nil
    }
}

/// Esegue uno script della repo mostrando l'output in diretta. Mai con privilegi: serve per piani, download e controlli.
final class Runner: ObservableObject {
    @Published var output = ""
    @Published var running = false
    @Published var lastExit: Int32?
    private var process: Process?

    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
    }

    func clear() { output = ""; lastExit = nil }

    func run(script: String, args: [String], repo: URL) {
        guard !running else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [repo.appendingPathComponent(script).path] + args
        p.currentDirectoryURL = repo
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice   // niente prompt: se ne chiede uno, l'azione va fatta nel Terminale
        output = "$ \(script) \(args.joined(separator: " "))\n"
        lastExit = nil

        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return }
            DispatchQueue.main.async { self?.output += Runner.clean(s) }
        }
        p.terminationHandler = { [weak self] proc in
            let rest = (try? pipe.fileHandleForReading.readToEnd()).flatMap { String(data: $0, encoding: .utf8) } ?? ""
            DispatchQueue.main.async {
                pipe.fileHandleForReading.readabilityHandler = nil
                guard let self = self else { return }
                self.output += Runner.clean(rest)
                self.output += "\n[finito, codice \(proc.terminationStatus)]\n"
                self.lastExit = proc.terminationStatus
                self.running = false
            }
        }
        do {
            try p.run()
            process = p
            running = true
        } catch {
            output += "Impossibile avviare lo script: \(error.localizedDescription)\n"
        }
    }

    func stop() { process?.terminate() }
}
