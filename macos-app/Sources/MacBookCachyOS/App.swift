import SwiftUI

@main
struct MacBookCachyOSApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var runner = Runner()

    var body: some Scene {
        WindowGroup("MacBook CachyOS") {
            ContentView()
                .environmentObject(model)
                .environmentObject(runner)
                .frame(minWidth: 1000, minHeight: 680)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let repo = model.repo {
            NavigationSplitView {
                List(Tab.allCases, selection: Binding(get: { model.tab }, set: { model.tab = $0 ?? .guide })) { t in
                    Label(t.title, systemImage: t.icon).tag(t)
                }
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
                .safeAreaInset(edge: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Repo").font(.caption2).foregroundStyle(.secondary)
                        Text(repo.path).font(.caption2).lineLimit(2).truncationMode(.middle)
                        Button("Cambia…") { if let u = RepoLocator.choose() { model.setRepo(u) } }
                            .buttonStyle(.link).font(.caption)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } detail: {
                switch model.tab {
                case .guide: GuideView(repo: repo)
                case .usb: USBView(repo: repo)
                case .internalDisk: InternalView(repo: repo)
                case .patches: PatchesView(repo: repo)
                }
            }
        } else {
            VStack(spacing: 14) {
                Image(systemName: "folder.badge.questionmark").font(.system(size: 44)).foregroundStyle(.secondary)
                Text("Non trovo la repo Macbook14-3-cachyOS").font(.title2)
                Text("L'app non contiene gli script: usa quelli della repo (così sono sempre aggiornati). Indica la cartella che contiene install.sh e cachyos/prepare-usb.sh.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 480)
                Button("Scegli la cartella…") { if let u = RepoLocator.choose() { model.setRepo(u) } }
                    .buttonStyle(.borderedProminent)
            }
            .padding(40)
        }
    }
}
