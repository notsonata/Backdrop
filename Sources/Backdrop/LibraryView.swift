import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @ObservedObject var model: Model
    @State private var choosing = false

    var body: some View {
        Group {
            if model.showsSettings {
                SettingsView(model: model)
                    .toolbar {
                        Button("Back to Library", systemImage: "chevron.backward") { model.showsSettings = false }
                    }
            } else {
                library
                    .toolbar {
                        Button("Settings", systemImage: "gearshape") { model.showsSettings = true }
                    }
            }
        }
        .safeAreaInset(edge: .bottom) { if let busy = model.busy { status(busy) } }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.mpeg4Movie, .quickTimeMovie, UTType(filenameExtension: "m4v") ?? .movie],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await model.add(urls) }
            case .failure(let error): model.error = error.localizedDescription
            }
        }
        .alert("Something went wrong", isPresented: .init(
            get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") {}
        } message: { Text(model.error ?? "") }
        .frame(minWidth: 620, minHeight: 420)
    }

    private var library: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 20, alignment: .top)], spacing: 20) {
                Button { choosing = true } label: {
                    Label("Add Videos…", systemImage: "plus")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .background(.quaternary, in: .rect(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                ForEach(model.library.state.videos) { VideoCard(model: model, video: $0) }
            }
            .padding(20)
        }
        .disabled(model.busy != nil)
        .dropDestination(for: URL.self) { urls, _ in
            guard model.busy == nil else { return false }
            Task { await model.add(urls) }
            return true
        }
    }

    private func status(_ label: String) -> some View {
        HStack(spacing: 12) {
            Text(label).lineLimit(1)
            if model.progress > 0 { ProgressView(value: model.progress) } else { ProgressView().controlSize(.small) }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}

private struct VideoCard: View {
    @ObservedObject var model: Model
    let video: Video
    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: CGImage?
    @State private var confirmingRemoval = false
    @State private var renaming = false

    var body: some View {
        let onDesktop = model.library.state.desktopID == video.id
        let onLock = model.library.state.lockID == video.id
        VStack(alignment: .leading, spacing: 10) {
            Color.black
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    GeometryReader { geometry in
                        let size = min(640, Int(ceil(geometry.size.width * displayScale / 64)) * 64)
                        Color.clear.overlay {
                            if let thumbnail {
                                Image(decorative: thumbnail, scale: displayScale).resizable().scaledToFill()
                            }
                        }
                        .task(id: size) {
                            let url = model.library.thumbnail(of: video)
                            guard size > 0, let source = CGImageSourceCreateWithURL(url as CFURL, [
                                kCGImageSourceShouldCache: false,
                            ] as CFDictionary) else { return }
                            thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                                kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceThumbnailMaxPixelSize: size,
                                kCGImageSourceShouldCacheImmediately: true,
                            ] as CFDictionary)
                        }
                    }
                }
                .clipShape(.rect(cornerRadius: 10))
                .accessibilityHidden(true)
            Text(video.title).font(.headline).lineLimit(1)
            HStack {
                choice("Desktop", "desktopcomputer", active: onDesktop) { model.setDesktop(video) }
                choice("Lock Screen", "lock", active: onLock) { Task { await model.setLockScreen(video) } }
                Spacer()
                Menu("More", systemImage: "ellipsis") {
                    Button("Use for Both") {
                        model.setDesktop(video)
                        Task { await model.setLockScreen(video) }
                    }
                    Button("Rename…") { renaming = true }
                    Divider()
                    Button("Remove…", role: .destructive) { confirmingRemoval = true }
                }
                .labelStyle(.iconOnly)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
        .sheet(isPresented: $renaming) { RenameView(title: video.title) { model.rename(video, to: $0) } }
        .confirmationDialog("Remove “\(video.title)”?", isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive) { Task { await model.remove(video) } }
        } message: { Text("This deletes Backdrop’s copy. The original file isn’t touched.") }
    }

    private func choice(_ title: String, _ icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: active ? "checkmark" : icon) }
            .tint(active ? .accentColor : nil)
            .buttonStyle(.bordered)
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// A sheet rather than an alert, because an alert puts the keyboard focus on Cancel.
private struct RenameView: View {
    @State var title: String
    let rename: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename Video").font(.headline)
            TextField("Name", text: $title)
                .focused($focused)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") {
                    rename(title)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear { focused = true }
    }
}

private struct SettingsView: View {
    @ObservedObject var model: Model

    var body: some View {
        Form {
            Section("General") {
                Toggle("Keep running and open at login", isOn: $model.keepsRunning)
                Toggle("Show menu bar icon", isOn: setting(\.showsMenuBarIcon, default: true))
                Text("Open Backdrop from Applications to show this window when its menu bar icon is hidden.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Desktop Video") {
                Picker("Scaling", selection: setting(\.desktopScaling, default: .fill)) {
                    ForEach(DesktopScaling.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Optimize for this display", isOn: setting(\.optimizesDesktop, default: true))
                Text("Plays a copy sized to your screen, which uses less memory. Turn off to play the original file.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Pause Desktop Video When") {
                Toggle("On battery", isOn: $model.pauseOnBattery)
                Picker("Battery is below", selection: setting(\.pauseBelowBattery, default: 20)) {
                    Text("Off").tag(0)
                    ForEach([10, 20, 30, 50], id: \.self) { Text("\($0)%").tag($0) }
                }
                Toggle("Low Power Mode is on", isOn: setting(\.pauseInLowPowerMode, default: true))
                Toggle("Windows or a full-screen app cover the desktop", isOn: setting(\.pauseWhenCovered, default: false))
                Text("Desktop video also pauses when the Mac locks or the display sleeps. macOS plays the lock screen video separately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Button("Turn Off Desktop Video") { model.setDesktop(nil) }
                    .disabled(model.library.state.desktopID == nil)
                Button("Restore macOS Lock Screen") { Task { await model.resetLockScreen() } }
                    .disabled(model.library.state.lockID == nil)
            }
        }
        .formStyle(.grouped)
        .disabled(model.busy != nil)
    }

    private func setting<Value>(_ key: WritableKeyPath<SavedState, Value?>, default value: Value) -> Binding<Value> {
        Binding(get: { model.library.state[keyPath: key] ?? value },
                set: { model.setPreference(key, to: $0) })
    }
}
