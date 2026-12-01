import Network
import Observation
import SwiftData
import SwiftUI
import VisionKit

// MARK: - Finding servers on the Wi-Fi

/// BookReader Servers advertising `_bookreader._tcp` on this network.
@MainActor
@Observable
final class ServerFinder {
    struct Found: Identifiable, Hashable {
        var name: String
        var serverID: String?
        var endpoint: NWEndpoint
        var id: String { "\(endpoint)" }
    }

    private(set) var found: [Found] = []
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_bookreader._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let list: [Found] = results.compactMap { r in
                guard case let .service(name, _, _, _) = r.endpoint else { return nil }
                var id: String?
                if case let .bonjour(txt) = r.metadata { id = txt["id"] }
                return Found(name: name, serverID: id, endpoint: r.endpoint)
            }
            Task { @MainActor in self?.found = list.sorted { $0.name < $1.name } }
        }
        b.start(queue: .main)
        browser = b
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    /// Turns a Bonjour service into "192.168.1.20:7878".
    static func resolve(_ endpoint: NWEndpoint) async -> String? {
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let connection = NWConnection(to: endpoint, using: params)
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let once = OnceFlag()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    var out: String?
                    if case let .hostPort(host, port) = connection.currentPath?.remoteEndpoint {
                        let h = "\(host)".split(separator: "%").first.map(String.init) ?? "\(host)"
                        out = "\(h):\(port.rawValue)"
                    }
                    connection.cancel()
                    if once.take() { continuation.resume(returning: out) }
                case .failed, .cancelled:
                    if once.take() { continuation.resume(returning: nil) }
                default:
                    break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) {
                connection.cancel()
                if once.take() { continuation.resume(returning: nil) }
            }
        }
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

// MARK: - Pairing

/// "Add Home Server": scan the QR code on the PC's setup page, pick a server found on the Wi-Fi, or type its address.
struct ConnectServerView: View {
    var link: PairLink?
    @Environment(HomeServerService.self) private var home
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var finder = ServerFinder()
    @State private var scanning = false
    @State private var chosen: ServerFinder.Found?
    @State private var scanned: PairLink?
    @State private var address = ""
    @State private var code = ""
    @State private var working = false
    @State private var error: String?
    @FocusState private var codeFocused: Bool

    private var target: PairLink? { scanned ?? link }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Image(systemName: "server.rack")
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .padding(.bottom, 4)
                        Text(target.map { "Pair with \($0.name)" } ?? "Add Home Server").font(.title2.weight(.bold))
                        Text("Stream every series on your PC. New volumes show up here within seconds, and progress stays in step on all your devices.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                }

                if target == nil {
                    Section {
                        Button {
                            scanning = true
                        } label: {
                            Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                        }
                        .disabled(!DataScannerViewController.isSupported)
                    } footer: {
                        Text("Open BookReader Server on your PC (Start › BookReader Server) and go to Devices.")
                    }

                    Section {
                        if finder.found.isEmpty {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Looking for servers…").foregroundStyle(.secondary)
                            }
                        }
                        ForEach(finder.found) { f in
                            Button {
                                chosen = f
                                codeFocused = true
                            } label: {
                                HStack {
                                    Label(f.name, systemImage: "desktopcomputer")
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if chosen == f { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                                }
                            }
                        }
                    } header: {
                        Text("On this Wi-Fi")
                    }

                    Section {
                        TextField("Address, like 192.168.1.20:7878", text: $address)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onChange(of: address) { _, new in if !new.isEmpty { chosen = nil } }
                    } header: {
                        Text("Or type its address")
                    } footer: {
                        Text("Away from home, use the PC’s Tailscale name, like gaming-pc.tail1234.ts.net.")
                    }
                }

                Section {
                    TextField("6-digit code", text: $code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.title3.monospacedDigit())
                        .focused($codeFocused)
                        .onChange(of: code) { _, new in
                            let digits = String(new.filter(\.isNumber).prefix(6))
                            if digits != new { code = digits }
                        }
                } header: {
                    Text("Pairing code")
                } footer: {
                    Text("Shown under the QR code on the PC. A code works for one device and changes every 10 minutes.")
                }

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.warning)
                            .font(.subheadline)
                    }
                }
            }
            .navigationTitle("Home Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Pair") { Task { await pair() } }
                            .disabled(!canPair)
                    }
                }
            }
            .sheet(isPresented: $scanning) {
                QRScannerSheet { value in
                    scanning = false
                    if let l = PairLink(string: value) {
                        scanned = l
                        code = l.code
                        error = nil
                        Task { await pair() }
                    } else {
                        error = "That QR code isn’t from BookReader Server."
                    }
                }
            }
            .onAppear {
                finder.start()
                if let link {
                    code = link.code
                    Task { await pair() }
                }
            }
            .onDisappear { finder.stop() }
            .interactiveDismissDisabled(working)
        }
    }

    private var canPair: Bool {
        code.count == 6 && (target != nil || chosen != nil || !address.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private func pair() async {
        guard canPair, !working else { return }
        working = true
        error = nil
        defer { working = false }
        var addresses: [String] = []
        var tailscale: String?
        if let t = target {
            addresses = t.addresses
            tailscale = t.tailscale
        } else if let c = chosen {
            if let a = await ServerFinder.resolve(c.endpoint) { addresses = [a] }
        } else {
            addresses = [address]
        }
        guard !addresses.isEmpty else {
            error = "Couldn’t reach that server. Check that this iPhone is on the same Wi-Fi as the PC."
            return
        }
        do {
            try await home.pair(addresses: addresses, code: code, tailscale: tailscale)
            dismiss()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// The camera, looking for the pairing QR code.
struct QRScannerSheet: View {
    var found: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            QRScanner(found: found)
                .ignoresSafeArea()
                .overlay(alignment: .bottom) {
                    Text("Point at the QR code on your PC’s screen")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.bottom, 40)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) { dismiss() }
                    }
                }
        }
    }
}

private struct QRScanner: UIViewControllerRepresentable {
    var found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        DispatchQueue.main.async { try? vc.startScanning() }
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        private var done = false
        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case let .barcode(code) = item, let value = code.payloadStringValue, value.hasPrefix("bookreader://") {
                    done = true
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    found(value)
                    return
                }
            }
        }
    }
}

// MARK: - Home Server settings

struct HomeServerSettingsView: View {
    @Environment(HomeServerService.self) private var home
    @Environment(AppSettings.self) private var settings
    @Environment(AppRouter.self) private var router
    @Query private var allSeries: [Series]
    @State private var confirmDisconnect = false
    @State private var offeringUpload = false

    private var localSeries: [Series] { allSeries.filter { !$0.isRemote && !$0.volumes.isEmpty } }
    private var downloaded: [Volume] {
        allSeries.filter(\.isRemote).flatMap(\.volumes).filter(\.isDownloaded).sorted(by: Volume.order)
    }

    var body: some View {
        List {
            if let s = home.server {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "server.rack")
                            .font(.title2)
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .background(Theme.accent.gradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(s.name).font(.headline)
                            HStack(spacing: 6) {
                                Circle().fill(statusColor).frame(width: 8, height: 8)
                                Text(statusText).font(.subheadline).foregroundStyle(.secondary)
                            }
                            if let last = s.lastSyncAt {
                                Text("Synced \(last.relativeShort.lowercased())").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                    if case .offline = home.connection {
                        Button("Try Again") { home.retry() }
                    } else {
                        Button {
                            Task { await home.sync() }
                        } label: {
                            HStack {
                                Text("Sync Now")
                                Spacer()
                                if home.isSyncing { ProgressView() }
                            }
                        }
                    }
                }

                if let update = home.updateAvailable {
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("BookReader Server \(update) is available").font(.subheadline.weight(.semibold))
                                Text("Install it from the status page on your PC: Start › BookReader Server.").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accent)
                        }
                    }
                }

                Section("Addresses") {
                    LabeledContent("Home Wi-Fi", value: s.lanAddress ?? "—")
                    LabeledContent("Tailscale", value: s.tailscaleAddress ?? "Not set up")
                    if let v = s.version { LabeledContent("Server Version", value: v) }
                }

                if !s.libraries.isEmpty {
                    Section {
                        ForEach(Array(zip(s.libraryIDs, s.libraries)), id: \.0) { id, name in
                            let count = allSeries.filter { $0.remoteLibraryID == id }.count
                            LabeledContent(name, value: "\(count) series")
                        }
                    } header: {
                        Text("Libraries")
                    } footer: {
                        Text("Each folder in the PC’s book folder is a library. Add or rename them on the PC.")
                    }
                }

                if !home.uploads.isEmpty {
                    Section("Uploads") { UploadList() }
                }

                Section {
                    if !localSeries.isEmpty {
                        Button("Upload This \(home.deviceKind)’s Library…") { offeringUpload = true }
                    }
                    NavigationLink {
                        DownloadsView()
                    } label: {
                        LabeledContent("Downloaded for Offline", value: downloaded.isEmpty ? "None" : "\(downloaded.count)")
                    }
                } footer: {
                    Text("Downloaded volumes open without the server, on a plane or away from home without Tailscale.")
                }

                Section {
                    Button("Disconnect", role: .destructive) { confirmDisconnect = true }
                } footer: {
                    Text("Removes the server’s series from this \(home.deviceKind). Nothing changes on the PC, and your progress stays on the server.")
                }
            } else {
                Section {
                    Button {
                        router.showConnectServer = true
                    } label: {
                        Label("Add Home Server…", systemImage: "plus")
                    }
                } footer: {
                    Text("Install BookReader Server on a Windows PC to stream your whole collection to this \(home.deviceKind).")
                }
            }

            Section {
                NavigationLink("OPDS Catalogues") { ServersView() }
            } footer: {
                Text("Download books from Komga, Kavita or another OPDS catalogue.")
            }
        }
        .navigationTitle("Home Server")
        .confirmationDialog("Disconnect from \(home.serverName)?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { home.disconnect() }
        } message: {
            Text("You can pair again any time with a new code.")
        }
        .sheet(isPresented: $offeringUpload) { UploadOfferSheet() }
    }

    private var statusText: String {
        switch home.connection {
        case .none: "Not connected"
        case .connecting: "Connecting…"
        case .online(let ts): ts ? "Connected through Tailscale" : "Connected on home Wi-Fi"
        case .offline(let why): why
        }
    }

    private var statusColor: Color {
        switch home.connection {
        case .online: .green
        case .connecting: .orange
        default: .gray
        }
    }
}

/// Volumes kept on this device for reading without the server.
struct DownloadsView: View {
    @Environment(HomeServerService.self) private var home
    @Environment(AppSettings.self) private var settings
    @Query private var allSeries: [Series]

    private var groups: [(Series, [Volume])] {
        allSeries.filter(\.isRemote)
            .map { s in (s, s.sortedVolumes.filter { $0.isDownloaded || home.downloads[$0.id] != nil }) }
            .filter { !$0.1.isEmpty }
            .sorted { $0.0.title(settings.titleLanguage) < $1.0.title(settings.titleLanguage) }
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Space Used", value: ByteCountFormatter.string(fromByteCount: PageStore.offlineSize, countStyle: .file))
            }
            ForEach(groups, id: \.0.id) { series, volumes in
                Section(series.title(settings.titleLanguage)) {
                    ForEach(volumes) { v in
                        HStack {
                            Text(v.label)
                            Spacer()
                            if let p = home.downloads[v.id] {
                                ProgressView(value: p).frame(width: 80)
                            } else {
                                Text(ByteCountFormatter.string(fromByteCount: v.fileSize, countStyle: .file)).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button("Remove", role: .destructive) { home.removeDownload(v) }
                        }
                    }
                }
            }
            if groups.isEmpty {
                Text("Long-press a series and choose Download for Offline.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Downloaded")
    }
}

// MARK: - Uploads

/// Files going to the server, with progress.
struct UploadList: View {
    @Environment(HomeServerService.self) private var home

    var body: some View {
        ForEach(home.uploads) { job in
            HStack(spacing: 12) {
                Image(systemName: icon(job.state))
                    .foregroundStyle(job.state == .failed ? Theme.warning : (job.state == .done ? .green : .secondary))
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.name).font(.subheadline).lineLimit(1)
                    if job.state == .uploading {
                        ProgressView(value: job.progress)
                    } else if let e = job.error {
                        Text(e).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
    }

    private func icon(_ s: UploadJob.State) -> String {
        switch s {
        case .waiting: "clock"
        case .uploading: "arrow.up.circle"
        case .done: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }
}

/// A compact "Uploading 3 of 12" card for the top of the library.
struct UploadsCard: View {
    @Environment(HomeServerService.self) private var home
    @State private var showList = false

    var body: some View {
        let jobs = home.uploads
        let done = jobs.filter { $0.state == .done }.count
        let failed = jobs.filter { $0.state == .failed }.count
        let active = jobs.contains { $0.state == .waiting || $0.state == .uploading }
        Button {
            showList = true
        } label: {
            HStack(spacing: 12) {
                if active { ProgressView() } else {
                    Image(systemName: failed > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(failed > 0 ? Theme.warning : .green)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(active ? "Uploading \(min(done + 1, jobs.count)) of \(jobs.count)" : "Uploaded \(done) of \(jobs.count)")
                        .font(.subheadline.weight(.semibold))
                    Text(active ? "To \(home.serverName). Keep BookReader open." : (failed > 0 ? "\(failed) couldn’t be uploaded" : "They’re in your library"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !active {
                    Button {
                        home.uploads.removeAll()
                    } label: {
                        Image(systemName: "xmark").font(.caption.weight(.bold))
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Dismiss")
                }
            }
            .padding(14)
            .cardBackground(cornerRadius: 18)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showList) {
            NavigationStack {
                List { UploadList() }
                    .navigationTitle("Uploads")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { showList = false } }
                    }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

/// After picking files with "+": which library and series they go to on the PC.
struct UploadDestinationSheet: View {
    let files: [URL]
    @Environment(HomeServerService.self) private var home
    @Environment(\.dismiss) private var dismiss
    @Query private var allSeries: [Series]
    @State private var library = ""
    @State private var series = ""

    private var libraries: [String] {
        let l = home.server?.libraries ?? []
        return l.isEmpty ? ["Manga"] : l
    }

    private var guessed: String {
        files.first.map { FileNameParser.parse($0.lastPathComponent).series } ?? ""
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(files.prefix(5), id: \.self) { f in
                        Label(f.lastPathComponent, systemImage: "doc").lineLimit(1)
                    }
                    if files.count > 5 { Text("and \(files.count - 5) more").foregroundStyle(.secondary) }
                }
                Section {
                    Picker("Library", selection: $library) {
                        ForEach(libraries, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Series folder", text: $series, prompt: Text(guessed.isEmpty ? "From the file names" : guessed))
                } footer: {
                    Text("Files go to \(library)\\\(series.isEmpty ? (guessed.isEmpty ? "<series>" : guessed) : series) on your PC. Leave the series empty to sort each file by its name.")
                }
                let existing = allSeries.filter(\.isRemote).map(\.fileTitle).filter { !series.isEmpty && $0.localizedCaseInsensitiveContains(series) && $0 != series }
                if !existing.isEmpty {
                    Section("Existing series") {
                        ForEach(existing.prefix(5), id: \.self) { name in
                            Button(name) { series = name }
                        }
                    }
                }
            }
            .navigationTitle("Upload \(files.count) File\(files.count == 1 ? "" : "s")")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Upload") {
                        let name = series.trimmingCharacters(in: .whitespaces)
                        home.upload(files, library: library, series: name.isEmpty ? nil : name)
                        dismiss()
                    }
                    .disabled(!home.isOnline)
                }
            }
            .onAppear { if library.isEmpty { library = libraries.first ?? "Manga" } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// "Move this iPhone's library to <server>?" — offered once after pairing.
struct UploadOfferSheet: View {
    @Environment(HomeServerService.self) private var home
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Query private var allSeries: [Series]
    @State private var library = ""

    private var local: [Series] { allSeries.filter { !$0.isRemote && !$0.volumes.isEmpty } }
    private var size: Int64 { local.flatMap(\.volumes).reduce(0) { $0 + $1.fileSize } }
    private var libraries: [String] {
        let l = home.server?.libraries ?? []
        return l.isEmpty ? ["Manga"] : l
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "arrow.up.to.line.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Theme.accent)
                Text("Move this \(home.deviceKind)’s library to \(home.serverName)?")
                    .font(.title2.weight(.bold))
                Text("\(local.count) series (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))) are uploaded to your PC. Progress, ratings and bookmarks come along, and you can read them on every device.")
                    .foregroundStyle(.secondary)
                Text("The files stay on this \(home.deviceKind) until you remove them in Settings › Storage.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if libraries.count > 1 {
                    Picker("Library", selection: $library) {
                        ForEach(libraries, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Spacer()
                ProminentButton(title: "Upload \(local.count) Series", systemImage: "arrow.up") {
                    let list = local
                    let lib = library
                    settings.uploadOfferAnswered = true
                    Task { await home.moveLocalLibrary(list, library: lib) }
                    dismiss()
                }
                .disabled(!home.isOnline || local.isEmpty)
                Button("Not Now") {
                    settings.uploadOfferAnswered = true
                    dismiss()
                }
                .frame(maxWidth: .infinity)
            }
            .padding(24)
            .onAppear { if library.isEmpty { library = libraries.first ?? "Manga" } }
        }
        .presentationDetents([.large])
    }
}

// MARK: - Library pieces

/// "Home Server | On This iPhone" above the library.
struct LibrarySourcePicker: View {
    @Environment(AppSettings.self) private var settings
    @Environment(HomeServerService.self) private var home

    var body: some View {
        @Bindable var settings = settings
        Picker("Library", selection: $settings.librarySource) {
            Text(home.serverName).tag(LibrarySource.server)
            Text("On This \(home.deviceKind)").tag(LibrarySource.device)
        }
        .pickerStyle(.segmented)
    }
}

/// Connection status above the server library: can't reach it (Retry), or new volumes that just arrived.
struct ServerStatusCard: View {
    @Environment(HomeServerService.self) private var home

    var body: some View {
        switch home.connection {
        case .offline(let why):
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "icloud.slash")
                    .font(.title3)
                    .foregroundStyle(Theme.warning)
                VStack(alignment: .leading, spacing: 4) {
                    Text(why).font(.subheadline.weight(.semibold))
                    Text("Downloaded volumes and pages you’ve read recently still open. Progress is sent when the server is back.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Try Again") { home.retry() }
                        .font(.subheadline.weight(.semibold))
                        .padding(.top, 2)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardBackground(cornerRadius: 18)
        case .connecting:
            HStack(spacing: 10) {
                ProgressView()
                Text("Connecting to \(home.serverName)…").font(.subheadline).foregroundStyle(.secondary)
            }
        default:
            if let added = home.lastAdded, Date().timeIntervalSince(added.date) < 120 {
                Label("\(added.count) new volume\(added.count == 1 ? "" : "s") from \(home.serverName)", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
    }
}
