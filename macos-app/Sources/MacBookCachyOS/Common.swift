import SwiftUI

/// Finestra con l'output dello script in corso.
struct LogPanel: View {
    @EnvironmentObject var runner: Runner

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Output").font(.headline)
                if runner.running { ProgressView().controlSize(.small) }
                if let code = runner.lastExit, !runner.running {
                    Text(code == 0 ? "terminato" : "uscito con codice \(code)")
                        .font(.caption).foregroundStyle(code == 0 ? .green : .red)
                }
                Spacer()
                Button("Ferma") { runner.stop() }.disabled(!runner.running)
                Button("Copia") { Shell.copy(runner.output) }.disabled(runner.output.isEmpty)
                Button("Pulisci") { runner.clear() }.disabled(runner.running || runner.output.isEmpty)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    Text(runner.output.isEmpty ? "Premi uno dei pulsanti sopra: qui compare l'output dello script." : runner.output)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(runner.output.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    Color.clear.frame(height: 1).id("fine")
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                .onChange(of: runner.output) { _ in proxy.scrollTo("fine", anchor: .bottom) }
            }
        }
    }
}

/// Un comando da leggere e copiare.
struct CommandBox: View {
    let command: String
    var body: some View {
        HStack(alignment: .top) {
            Text(command)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { Shell.copy(command) } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless).help("Copia il comando")
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
    }
}

struct CheckRow: View {
    let check: Check
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).frame(width: 18)
            Text(check.title).frame(width: 190, alignment: .leading)
            Text(check.value).foregroundStyle(.secondary).textSelection(.enabled)
            Spacer()
        }
        .font(.callout)
    }
    private var icon: String {
        switch check.state {
        case .ok: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .bad: return "xmark.octagon.fill"
        case .info: return "info.circle"
        }
    }
    private var color: Color {
        switch check.state {
        case .ok: return .green
        case .warn: return .orange
        case .bad: return .red
        case .info: return .secondary
        }
    }
}

/// Avviso rosso per le operazioni che cancellano dati.
struct DangerNote: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.red)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

func terminalCommand(repo: URL, _ script: String, _ args: [String]) -> String {
    "cd \(Shell.quote(repo.path)) && sudo ./\(script) " + args.joined(separator: " ")
}

func plainCommand(_ script: String, _ args: [String]) -> String {
    "./\(script) " + args.joined(separator: " ")
}
