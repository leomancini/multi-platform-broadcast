import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// the first screen: a camera, with a button to choose photos from the library instead.
/// either way the photo goes on to the share screen.
struct CameraView: View {
    @StateObject private var camera = CameraModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var picks: [PhotosPickerItem] = []
    @State private var loading = false
    @State private var drafts: [DraftPhoto]?
    @State private var notice: Notice?
    @State private var confirmUnpair = false

    struct Notice: Equatable { let text: String; let good: Bool }

    private static let allowedExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tiff"]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let drafts {
                ShareView(photos: drafts) { result in
                    self.drafts = nil
                    picks = []
                    if let result { show(Notice(text: result, good: true)) }
                }
                .transition(.opacity)
            } else {
                cameraScreen
            }
        }
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.2), value: drafts == nil)
        .onChange(of: drafts == nil) { _, showingCamera in
            if showingCamera { camera.start() } else { camera.stop() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { if drafts == nil { camera.start() } } else { camera.stop() }
        }
        .onChange(of: picks) { _, new in
            if !new.isEmpty { Task { await load(new) } }
        }
        .task {
            camera.start()
            await refreshRecipients()
            #if DEBUG && targetEnvironment(simulator)
            // simulator testing only: `simctl launch <sim> gd.leo.multi-platform-broadcast -demoPhoto /path/on/the/mac.jpg`
            if let path = UserDefaults.standard.string(forKey: "demoPhoto"), let data = FileManager.default.contents(atPath: path) {
                open(data, ext: "jpg")
            }
            #endif
        }
        .confirmationDialog("unpair this phone?", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("unpair", role: .destructive) { unpair() }
        } message: {
            Text("you'll need a new code from the mac to pair again. to fully revoke access, also run `multi-platform-broadcast-remote revoke all` on the mac.")
        }
    }

    private var cameraScreen: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Menu {
                    Button("refresh recipients") { Task { await refreshRecipients() } }
                    Button("unpair this phone", role: .destructive) { confirmUnpair = true }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .tint(.white)
            }
            .padding(.horizontal, 16)
            .frame(height: 52)

            viewfinder
                .aspectRatio(3 / 4, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.horizontal, 8)
                .layoutPriority(1)

            Group {
                if let notice {
                    Label(notice.text, systemImage: notice.good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(notice.good ? .green : .orange)
                        .transition(.opacity)
                } else {
                    Text(" ")
                }
            }
            .font(.subheadline.weight(.medium))
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .frame(maxHeight: .infinity)

            controls
                .padding(.horizontal, 36)
                .padding(.bottom, 20)
        }
    }

    @ViewBuilder private var viewfinder: some View {
        switch camera.access {
        case .allowed, .unknown:
            CameraPreview(session: camera.session)
                .overlay { if camera.capturing { Color.black.opacity(0.5) } }
        case .denied:
            placeholder("the camera is turned off for this app") {
                Button("open settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.bordered)
            }
        case .unavailable:
            placeholder("no camera here. choose a photo instead") { EmptyView() }
        }
    }

    private func placeholder<Action: View>(_ text: String, @ViewBuilder action: () -> Action) -> some View {
        ZStack {
            Color(white: 0.1)
            VStack(spacing: 14) {
                Image(systemName: "camera").font(.largeTitle).foregroundStyle(.secondary)
                Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                action()
            }
            .padding(24)
        }
    }

    private var controls: some View {
        HStack {
            // .current hands over the photo file as it is in the library, without re-encoding, so the
            // date and location the mac needs for the travel log frame stay in it
            PhotosPicker(selection: $picks, maxSelectionCount: 10, matching: .images, preferredItemEncoding: .current) {
                Group {
                    if loading { ProgressView() } else { Image(systemName: "photo.on.rectangle").font(.title3) }
                }
                .frame(width: 54, height: 54)
                .background(.white.opacity(0.14), in: Circle())
            }
            .tint(.white)
            .disabled(loading)
            .accessibilityLabel("choose photos")

            Spacer()

            Button {
                camera.capture { data in
                    if let data { open(data, ext: "jpg") } else { show(Notice(text: "couldn't take that photo", good: false)) }
                }
            } label: {
                ZStack {
                    Circle().strokeBorder(.white, lineWidth: 4).frame(width: 78, height: 78)
                    Circle().fill(.white).frame(width: 64, height: 64)
                }
            }
            .buttonStyle(.plain)
            .disabled(camera.access != .allowed || camera.capturing)
            .opacity(camera.access == .allowed ? 1 : 0.3)
            .accessibilityLabel("take photo")

            Spacer()

            Button { camera.flip() } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.title3)
                    .frame(width: 54, height: 54)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .tint(.white)
            .disabled(camera.access != .allowed)
            .accessibilityLabel("switch camera")
        }
    }

    private func open(_ data: Data, ext: String) {
        guard let image = UIImage(data: data) else { return show(Notice(text: "couldn't read that photo", good: false)) }
        notice = nil
        drafts = [DraftPhoto(plain: image, payload: OutgoingImage(ext: ext, data: data.base64EncodedString()))]
    }

    private func load(_ items: [PhotosPickerItem]) async {
        loading = true
        var loaded: [DraftPhoto] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { continue }
            let plain = await image.byPreparingThumbnail(ofSize: CGSize(width: 1200, height: 1200)) ?? image
            let ext = item.supportedContentTypes.compactMap(\.preferredFilenameExtension).first?.lowercased() ?? ""
            if Self.allowedExtensions.contains(ext) {
                // send the original file untouched
                loaded.append(DraftPhoto(plain: plain, payload: OutgoingImage(ext: ext, data: data.base64EncodedString())))
            } else if let jpeg = image.jpegData(compressionQuality: 0.92) {
                loaded.append(DraftPhoto(plain: plain, payload: OutgoingImage(ext: "jpg", data: jpeg.base64EncodedString())))
            }
        }
        loading = false
        if loaded.isEmpty {
            picks = []
            show(Notice(text: "couldn't read those photos", good: false))
        } else {
            notice = nil
            drafts = loaded
        }
    }

    private func show(_ new: Notice) {
        withAnimation { notice = new }
        Task {
            try? await Task.sleep(for: .seconds(4))
            if notice == new { withAnimation { notice = nil } }
        }
    }

    private func refreshRecipients() async {
        if let result = try? await API.recipients() {
            UserDefaults.standard.set(result.names, forKey: "recipients")
        }
    }

    private func unpair() {
        DeviceKey.delete()
        UserDefaults.standard.removeObject(forKey: "recipients")
        UserDefaults.standard.set("", forKey: "deviceID")
    }
}
