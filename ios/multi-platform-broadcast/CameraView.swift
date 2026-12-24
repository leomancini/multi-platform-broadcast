import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// the first screen: the camera, already inside the travel log frame the photo will go out in,
/// with a button to choose photos from the library instead. either way the photo goes on to
/// the share screen.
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
    /// both screens keep the frame in the same place, under a bar this tall
    static let barHeight: CGFloat = 44
    /// the camera's photos are 3 wide by 4 tall
    private static let aspect: CGFloat = 4.0 / 3.0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let drafts {
                ShareView(photos: drafts) { result in
                    self.drafts = nil
                    picks = []
                    if let result { show(Notice(text: result, good: true)) }
                }
            } else {
                cameraScreen
            }
        }
        .preferredColorScheme(.dark)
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
            _ = try? await API.recipients()
            #if DEBUG && targetEnvironment(simulator)
            // simulator testing only: `simctl launch <sim> gd.leo.multi-platform-broadcast -demoPhoto /path/on/the/mac.jpg`,
            // and `-demoPlace`, `-demoWeather` to fill the camera's caption
            camera.place = UserDefaults.standard.string(forKey: "demoPlace")
            camera.weather = UserDefaults.standard.string(forKey: "demoWeather")
            if let path = UserDefaults.standard.string(forKey: "demoPhoto"), let data = FileManager.default.contents(atPath: path) {
                open(data, caption: await TravelLog.caption(of: data))
            }
            #endif
        }
        .confirmationDialog("Unpair this phone?", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) { unpair() }
        } message: {
            Text("You'll need a new code from the Mac to pair again. To fully revoke access, also run `multi-platform-broadcast-remote revoke all` on the Mac.")
        }
    }

    private var cameraScreen: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Menu {
                    Button("Refresh recipients") { Task { _ = try? await API.recipients() } }
                    Button("Unpair this phone", role: .destructive) { confirmUnpair = true }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .tint(.white)
            }
            .padding(.horizontal, 16)
            .frame(height: Self.barHeight)

            // the frame is drawn here on the phone, the same way the mac will draw the photo that
            // is sent, and the minute ticks over as it would on the photo
            TimelineView(.everyMinute) { time in
                let caption = FrameCaption(when: TravelLog.when(time.date), place: camera.place, weather: camera.weather)
                GeometryReader { space in
                    let metrics = FrameMetrics.fitting(space.size, aspect: Self.aspect, rows: caption.rows)
                    let live = camera.access == .allowed || camera.access == .unknown
                    TravelLogFrame(metrics: metrics, rows: caption.rows, hairline: !live) { viewfinder(metrics) }
                        .frame(width: space.size.width, height: space.size.height, alignment: .top)
                }
            }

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
            .lineLimit(1)
            .padding(.horizontal, 20)
            .frame(height: 30)

            controls
                .padding(.horizontal, 36)
                .padding(.top, 4)
                .padding(.bottom, 16)
        }
    }

    @ViewBuilder private func viewfinder(_ metrics: FrameMetrics) -> some View {
        switch camera.access {
        case .allowed, .unknown:
            CameraPreview(session: camera.session, radius: metrics.radius, hairline: metrics.hairline)
                .overlay { if camera.capturing { Color.black.opacity(0.5) } }
        case .denied:
            placeholder("The camera is turned off for this app") {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.bordered)
            }
        case .unavailable:
            placeholder("No camera here. Choose a photo instead") { EmptyView() }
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
            .accessibilityLabel("Choose photos")

            Spacer()

            Button {
                // the share screen opens with the caption the camera was showing when the shutter was pressed
                let caption = FrameCaption(when: TravelLog.when(Date()), place: camera.place, weather: camera.weather)
                camera.capture { data in
                    if let data { open(data, caption: caption) } else { show(Notice(text: "Couldn't take that photo", good: false)) }
                }
            } label: {
                ZStack {
                    Circle().strokeBorder(.white, lineWidth: 4).frame(width: 74, height: 74)
                    Circle().fill(.white).frame(width: 60, height: 60)
                }
            }
            .buttonStyle(.plain)
            .disabled(camera.access != .allowed || camera.capturing)
            .opacity(camera.access == .allowed ? 1 : 0.3)
            .accessibilityLabel("Take photo")

            Spacer()

            Button { camera.flip() } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.title3)
                    .frame(width: 54, height: 54)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .tint(.white)
            .disabled(camera.access != .allowed)
            .accessibilityLabel("Switch camera")
        }
    }

    private func open(_ data: Data, caption: FrameCaption) {
        guard let image = UIImage(data: data) else { return show(Notice(text: "Couldn't read that photo", good: false)) }
        notice = nil
        drafts = [DraftPhoto(plain: image, caption: caption, payload: OutgoingImage(ext: "jpg", data: data.base64EncodedString()))]
    }

    private func load(_ items: [PhotosPickerItem]) async {
        loading = true
        var loaded: [DraftPhoto] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { continue }
            let plain = await image.byPreparingThumbnail(ofSize: CGSize(width: 1200, height: 1200)) ?? image
            let caption = await TravelLog.caption(of: data)
            let ext = item.supportedContentTypes.compactMap(\.preferredFilenameExtension).first?.lowercased() ?? ""
            if Self.allowedExtensions.contains(ext) {
                // send the original file untouched
                loaded.append(DraftPhoto(plain: plain, caption: caption, payload: OutgoingImage(ext: ext, data: data.base64EncodedString())))
            } else if let jpeg = image.jpegData(compressionQuality: 0.92) {
                loaded.append(DraftPhoto(plain: plain, caption: caption, payload: OutgoingImage(ext: "jpg", data: jpeg.base64EncodedString())))
            }
        }
        loading = false
        if loaded.isEmpty {
            picks = []
            show(Notice(text: "Couldn't read those photos", good: false))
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

    private func unpair() {
        DeviceKey.delete()
        UserDefaults.standard.removeObject(forKey: "recipients")
        UserDefaults.standard.set("", forKey: "deviceID")
    }
}
