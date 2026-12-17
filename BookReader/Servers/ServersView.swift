import SwiftData
import SwiftUI
import UIKit

/// Komga, Kavita and OPDS catalogues in Settings (books are downloaded from them).
struct ServersView: View {
    @Query(filter: #Predicate<HomeServer> { $0.kindRaw != "bookreader" }, sort: \HomeServer.addedAt) private var servers: [HomeServer]
    @Environment(\.modelContext) private var context
    @State private var adding = false

    var body: some View {
        List {
            Section {
                ForEach(servers) { server in
                    NavigationLink {
                        ServerBrowserView(server: server)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.name).font(.subheadline.weight(.semibold))
                            Text("\(server.kind.label) · \(server.address)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .onDelete { offsets in
                    for i in offsets {
                        Keychain.set(nil, for: "server.\(servers[i].id.uuidString)")
                        context.delete(servers[i])
                    }
                    try? context.save()
                }
                Button {
                    adding = true
                } label: {
                    Label("Add Server…", systemImage: "plus")
                }
            } footer: {
                Text("Komga, Kavita or any OPDS catalogue on your network. Books you download are added to the library.")
            }
        }
        .navigationTitle("OPDS Catalogues")
        .sheet(isPresented: $adding) {
            AddServerSheet()
                .trailingSheet()
        }
    }
}

struct AddServerSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var kind: ServerKind = .komga
    @State private var name = "Home Server"
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var testing = false
    @State private var result: String?
    @State private var error: String?
    @State private var sections: [OPDSEntry] = []
    @State private var chosen: Set<String> = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Eyebrow(text: "Add server")
                        Text(name.isEmpty ? "Home Server" : name).font(.title3.weight(.bold))
                        Text("Komga, Kavita or any OPDS catalogue").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    Picker("Server", selection: $kind) {
                        ForEach(ServerKind.allCases.filter { $0 != .bookreader }) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("Name", text: $name)
                    TextField(kind == .komga ? "Address, like https://books.home.arpa" : "OPDS address", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Username", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.username)
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                } footer: {
                    Text(kind == .kavita ? "In Kavita, copy the OPDS address from your user settings. It includes your API key." : "Your password stays in the iPhone’s keychain.")
                }
                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        HStack {
                            Text("Test Connection")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(address.isEmpty || testing)
                    if let result {
                        Label(result, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.success)
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                    }
                }
                if !sections.isEmpty {
                    Section {
                        ForEach(sections) { s in
                            Toggle(s.title, isOn: Binding(
                                get: { chosen.contains(s.title) },
                                set: { if $0 { chosen.insert(s.title) } else { chosen.remove(s.title) } }
                            ))
                        }
                    } header: {
                        Text("Libraries")
                    } footer: {
                        Text("Reflowable EPUB isn’t supported yet; manga, comics and PDFs are.")
                    }
                }
            }
            .navigationTitle("Add Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { save() } label: { Label("Add server", systemImage: "checkmark") }
                        .disabled(result == nil)
                }
            }
        }
    }

    private func test() async {
        testing = true
        error = nil
        result = nil
        defer { testing = false }
        guard let url = OPDSClient.catalogURL(for: address, kind: kind) else {
            error = "That address doesn’t look right."
            return
        }
        do {
            let feed = try await OPDSClient(username: username, password: password).feed(url)
            sections = feed.entries.filter { $0.navigationURL != nil }
            chosen = Set(sections.map(\.title))
            result = "Connected · \(feed.title.isEmpty ? kind.label : feed.title) · \(sections.count) sections"
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn’t connect"
        }
    }

    private func save() {
        guard let url = OPDSClient.catalogURL(for: address, kind: kind) else { return }
        let server = HomeServer(name: name.isEmpty ? "Home Server" : name, kind: kind, address: url.absoluteString, username: username)
        server.libraries = Array(chosen)
        context.insert(server)
        try? context.save()
        Keychain.set(password, for: "server.\(server.id.uuidString)")
        dismiss()
    }
}

/// Browses a server's catalogue: sections, then books with a download button.
struct ServerBrowserView: View {
    let server: HomeServer
    var url: URL? = nil
    var title: String? = nil

    @Environment(ImportManager.self) private var importer
    @State private var feed: OPDSFeed?
    @State private var error: String?
    @State private var downloading: Set<String> = []
    @State private var downloaded: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "opds.downloaded") ?? [])
    @State private var onlyDownloaded = false

    private var client: OPDSClient {
        OPDSClient(username: server.username, password: Keychain.get("server.\(server.id.uuidString)") ?? "")
    }

    private var sections: [OPDSEntry] {
        let nav = feed?.entries.filter { !$0.isBook && $0.navigationURL != nil } ?? []
        if url == nil && !server.libraries.isEmpty {
            let chosen = nav.filter { server.libraries.contains($0.title) }
            return chosen.isEmpty ? nav : chosen
        }
        return nav
    }

    private var books: [OPDSEntry] {
        let b = feed?.entries.filter(\.isBook) ?? []
        return onlyDownloaded ? b.filter { downloaded.contains($0.id) } : b
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let error {
                    ContentUnavailableView("Can’t Load", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if feed == nil {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                }
                if !sections.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(sections.enumerated()), id: \.element.id) { i, s in
                            if i > 0 { Divider().padding(.leading, 16) }
                            NavigationLink {
                                ServerBrowserView(server: server, url: s.navigationURL, title: s.title)
                            } label: {
                                HStack {
                                    Text(s.title).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 16).padding(.vertical, 13)
                            }
                        }
                    }
                    .cardBackground()
                }
                if !(feed?.entries.filter(\.isBook).isEmpty ?? true) {
                    HStack(spacing: 8) {
                        Chip(title: "All", isOn: !onlyDownloaded) { onlyDownloaded = false }
                        Chip(title: "Downloaded", isOn: onlyDownloaded) { onlyDownloaded = true }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 150), spacing: 14, alignment: .top)], spacing: 18) {
                        ForEach(books) { book in
                            bookTile(book)
                        }
                    }
                }
                if let next = feed?.nextURL {
                    Button("Load More") { Task { await load(next, append: true) } }
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
        .background(Theme.groupedBackground)
        .navigationTitle(title ?? server.name)
        .navigationBarTitleDisplayMode(url == nil ? .large : .inline)
        .task {
            if feed == nil, let target = url ?? URL(string: server.address) { await load(target, append: false) }
        }
    }

    private func bookTile(_ book: OPDSEntry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AuthorizedCover(url: book.thumbnailURL, client: client, title: book.title)
                .overlay(alignment: .bottomTrailing) {
                    Button {
                        Task { await download(book) }
                    } label: {
                        Group {
                            if downloading.contains(book.id) {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: downloaded.contains(book.id) ? "checkmark" : "arrow.down")
                                    .font(.system(size: 13, weight: .bold))
                            }
                        }
                        .frame(width: 32, height: 32)
                        .glassEffect(.regular.interactive(), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(downloaded.contains(book.id) || downloading.contains(book.id))
                    .accessibilityLabel(downloaded.contains(book.id) ? "Downloaded" : "Download")
                    .padding(6)
                }
            Text(book.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
            if let a = book.author {
                Text(a).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func load(_ target: URL, append: Bool) async {
        do {
            let f = try await client.feed(target)
            if append, var existing = feed {
                existing.entries += f.entries
                existing.nextURL = f.nextURL
                feed = existing
            } else {
                feed = f
            }
            error = nil
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn’t load the catalogue"
        }
    }

    private func download(_ book: OPDSEntry) async {
        downloading.insert(book.id)
        defer { downloading.remove(book.id) }
        do {
            let file = try await client.download(book)
            importer.importDownloaded(file, source: server.name)
            downloaded.insert(book.id)
            UserDefaults.standard.set(Array(downloaded), forKey: "opds.downloaded")
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription
        }
    }
}

/// Covers from a server that needs the same login as the catalogue.
private struct AuthorizedCover: View {
    var url: URL?
    var client: OPDSClient
    var title: String
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        Theme.placeholderColor(for: title)
                        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.white).multilineTextAlignment(.center).padding(6)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 5, y: 3)
            .task(id: url) {
                guard let url, let data = try? await client.data(url) else { return }
                image = ImageDecoding.image(data: data, maxPixel: 450)
            }
    }
}
