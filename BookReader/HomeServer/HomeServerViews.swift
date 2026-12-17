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

/// "Connect to Home Server": scan the QR code on the PC's setup page, pick a server found on the Wi-Fi, or type its address.
///
/// On the Duo's open inner screen (and a landscape iPad) the form sits in the leading half and the camera fills
/// the trailing half, so the code can be scanned without opening another sheet. Everywhere else it's one form
/// with a Scan QR Code button.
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
            FoldSplit {
                form(showsScanButton: false)
            } trailing: {
                cameraPane
            } single: {
                form(showsScanButton: true)
            }
            .background(Theme.groupedBackground)
            .navigationTitle("Home Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
                }
            }
            .sheet(isPresented: $scanning) {
                QRScannerSheet { value in
                    scanning = false
                    handleScan(value)
                }
                .trailingSheet()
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

    // MARK: Form

    private func form(showsScanButton: Bool) -> some View {
        Form {
            headerSection
            if target == nil {
                if showsScanButton { scanSection }
                foundSection
                addressSection
            }
            codeSection
            connectSection
            if let error { errorSection(error) }
        }
    }

    private var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "server.rack")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .padding(.bottom, 4)
                Text(target.map { "Pair with \($0.name)" } ?? "Connect to Home Server").font(.title2.weight(.bold))
                Text("Stream every series on your PC. New volumes show up here within seconds, and progress stays in step on all your devices.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)
        }
    }

    private var scanSection: some View {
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
    }

    private var foundSection: some View {
        Section {
            if finder.found.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Looking for servers…").foregroundStyle(.secondary)
                }
            }
            ForEach(finder.found) { f in
                foundRow(f)
            }
        } header: {
            Text("On this Wi-Fi")
        }
    }

    private func foundRow(_ f: ServerFinder.Found) -> some View {
        HStack(spacing: 10) {
            Label(f.name, systemImage: "desktopcomputer")
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            if chosen == f {
                Image(systemName: "checkmark")
                    .foregroundStyle(Theme.accent)
                    .accessibilityLabel("Chosen")
            }
            Button("Connect") { connect(to: f) }
                .buttonStyle(.glassProminent)
                .tint(Theme.accent)
                .controlSize(.small)
                .disabled(working)
        }
    }

    private var addressSection: some View {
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

    private var codeSection: some View {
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
    }

    /// Connect is a button in the form, not in the bar, so the bar column on the Duo only holds Close.
    private var connectSection: some View {
        Section {
            Button {
                Task { await pair() }
            } label: {
                HStack(spacing: 8) {
                    if working { ProgressView() }
                    Text(working ? "Connecting…" : "Connect")
                }
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 46)
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.accent)
            .disabled(!canPair || working)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    private func errorSection(_ message: String) -> some View {
        Section {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
                .font(.subheadline)
        }
    }

    // MARK: Camera, in the trailing half

    private var cameraPane: some View {
        ZStack(alignment: .bottom) {
            Color.black
            cameraContent
            Text(cameraCaption)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.vertical, 12)
        .padding(.trailing, 8)
    }

    @ViewBuilder private var cameraContent: some View {
        if target == nil && DataScannerViewController.isSupported {
            QRScanner(found: handleScan)
                .accessibilityLabel("Camera")
        } else {
            Image(systemName: target == nil ? "qrcode.viewfinder" : "checkmark.circle")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.white.opacity(0.7))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var cameraCaption: String {
        if let target { return "Code scanned for \(target.name)" }
        if !DataScannerViewController.isSupported { return "This camera can’t scan codes. Pick the server or type its address." }
        return "Point at the code on your PC’s setup page"
    }

    // MARK: Pairing

    private var canPair: Bool {
        code.count == 6 && (target != nil || chosen != nil || !address.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private func connect(to server: ServerFinder.Found) {
        chosen = server
        address = ""
        if code.count == 6 {
            Task { await pair() }
        } else {
            codeFocused = true
        }
    }

    private func handleScan(_ value: String) {
        if let l = PairLink(string: value) {
            scanned = l
            code = l.code
            error = nil
            Task { await pair() }
        } else {
            // The camera keeps running and ignores this code from now on, so there's nothing to restart.
            error = "That QR code isn’t from BookReader Server."
        }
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
                        Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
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
        /// A bookreader:// code that isn't a pair link, reported once so it doesn't fire again while it stays in view.
        private var rejected: String?
        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case let .barcode(code) = item, let value = code.payloadStringValue, value.hasPrefix("bookreader://") {
                    if PairLink(string: value) != nil {
                        done = true
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        found(value)
                        return
                    }
                    // Keep scanning, so a good code can still be picked up, but only report this bad one once.
                    if value != rejected {
                        rejected = value
                        found(value)
                    }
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
                        Label("Connect to Home Server…", systemImage: "server.rack")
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
        .sheet(isPresented: $offeringUpload) {
            UploadOfferSheet()
                .trailingSheet()
        }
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
            uploadsSheet
                .presentationDetents(listDetents)
                .trailingSheet()
        }
    }

    @Environment(\.horizontalSizeClass) private var sizeClass

    /// A full-height card beside the bar column on the Duo's open inner screen; half height first on iPhone.
    private var listDetents: Set<PresentationDetent> {
        if sizeClass == .regular { return [.large] }
        return [.medium, .large]
    }

    /// Only Close, so it joins the bar column on the Duo.
    private var uploadsSheet: some View {
        NavigationStack {
            List { UploadList() }
                .navigationTitle("Uploads")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { showList = false } label: { Label("Close", systemImage: "xmark") }
                    }
                }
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
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        let name = series.trimmingCharacters(in: .whitespaces)
                        home.upload(files, library: library, series: name.isEmpty ? nil : name)
                        dismiss()
                    } label: {
                        Label("Upload", systemImage: "arrow.up")
                    }
                    .disabled(!home.isOnline)
                }
            }
            .onAppear { if library.isEmpty { library = libraries.first ?? "Manga" } }
        }
        .presentationDetents(detents)
    }

    @Environment(\.windowSize) private var windowSize

    /// A full-height card beside the bar column on the Duo's open inner screen; half height first on iPhone.
    private var detents: Set<PresentationDetent> {
        if windowSize.width > windowSize.height && windowSize.width >= 700 { return [.large] }
        return [.medium, .large]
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
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Image(systemName: "arrow.up.to.line.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(Theme.accent)
                    Text("Move this \(home.deviceKind)’s library to \(home.serverName)?")
                        .font(.title2.weight(.bold))
                    Text("Your volumes upload to your PC and stream back to every device. Everything you’ve read comes with them.")
                        .foregroundStyle(.secondary)
                    stats
                    checklist
                    if libraries.count > 1 {
                        Picker("Library", selection: $library) {
                            ForEach(libraries, id: \.self) { Text($0).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // The choices are text buttons in the sheet; only Close goes to the bar column on the Duo.
            .safeAreaInset(edge: .bottom) { actions }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        settings.uploadOfferAnswered = true
                        dismiss()
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                }
            }
            .onAppear { if library.isEmpty { library = libraries.first ?? "Manga" } }
        }
        .presentationDetents([.large])
    }

    private var volumeCount: Int { local.reduce(0) { $0 + $1.volumes.count } }

    /// "9 series · 41 volumes · 2.3 GB to upload".
    private var stats: some View {
        HStack(spacing: 10) {
            stat("\(local.count)", "series")
            stat("\(volumeCount)", volumeCount == 1 ? "volume" : "volumes")
            stat(ByteCountFormatter.string(fromByteCount: size, countStyle: .file), "to upload")
        }
    }

    private func stat(_ value: String, _ caption: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.bold)).monospacedDigit()
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 10) {
            checkRow("Volumes", detail: "Copies stay on this \(home.deviceKind) until you remove them in Settings › Storage")
            checkRow("Reading progress & bookmarks", detail: nil)
            checkRow("Ratings, statuses & collections", detail: nil)
        }
    }

    private func checkRow(_ title: String, detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var actions: some View {
        VStack(spacing: 6) {
            ProminentButton(title: "Upload Everything", systemImage: "arrow.up") {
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
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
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
