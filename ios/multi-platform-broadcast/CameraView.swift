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
    /// the frame's title, changed by tapping it and kept until it is changed again
    @AppStorage("frameTitle") private var savedTitle = ""
    @AppStorage(TravelLog.showRegionKey) private var showRegion = false
    /// lines over the viewfinder to frame by; never in the photo
    @AppStorage("showGrid") private var showGrid = false
    /// photos chosen from the library are captioned with the date, place and weather of now, not their own
    @AppStorage("currentDetails") private var currentDetails = false
    @State private var editingTitle = false
    @State private var blink = false
    /// a photo has just been taken and the send screen is over the camera
    @State private var overCamera = false
    /// the caption the camera was showing when the shutter was pressed, kept on screen from then on
    @State private var held: FrameCaption?
    @State private var typedTitle = ""

    struct Notice: Equatable { let text: String; let good: Bool }

    private static let allowedExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tiff"]
    /// the strip at the bottom of both screens that holds their buttons
    static let controlsHeight: CGFloat = 116

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            // after the shutter the camera's screen stays where it is, its picture held still, and the
            // send screen goes over it with only its buttons; chosen photos get the send screen alone
            if drafts == nil || overCamera {
                cameraScreen
            }
            if drafts != nil {
                ShareView(photos: Binding(get: { drafts ?? [] }, set: { if drafts != nil { drafts = $0 } }), overCamera: overCamera, onEditLabel: {
                    typedTitle = title
                    editingTitle = true
                }) { result in
                    drafts = nil
                    picks = []
                    if let result { show(Notice(text: result, good: true)) }
                }
            }
        }
        // the keyboard comes up over the screen; nothing moves or shrinks to make room for it
        .ignoresSafeArea(.keyboard)
        .preferredColorScheme(.dark)
        .alert("Edit label", isPresented: $editingTitle) {
            TextField(TravelLog.usualTitle, text: $typedTitle)
                .textInputAutocapitalization(.words)
            Button("Save") {
                // an empty title goes back to the usual one
                savedTitle = String(typedTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(TravelLog.titleLimit))
                // a photo already taken or chosen takes the new label too, and is framed again with it
                held?.title = title
                if let waiting = drafts {
                    drafts = waiting.map { photo in
                        guard photo.caption.title != title else { return photo }
                        var photo = photo
                        photo.caption.title = title
                        photo.framedFile = nil
                        photo.staged = nil
                        return photo
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: drafts == nil) { _, showingCamera in
            if showingCamera {
                overCamera = false
                held = nil
                camera.start()
            } else if !overCamera {
                camera.stop()
            }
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
    }

    /// the title in force: what was last typed, or the usual one
    private var title: String {
        let saved = savedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return saved.isEmpty ? TravelLog.usualTitle : String(saved.prefix(TravelLog.titleLimit))
    }

    /// the buttons sit in a strip at the bottom, and the frame, as wide as the screen, is centred
    /// in the height above them
    private var cameraScreen: some View {
        GeometryReader { space in
            // the frame is drawn here on the phone, the same way the mac will draw the photo that
            // is sent, and the minute ticks over as it would on the photo
            TimelineView(.everyMinute) { time in
                let live = FrameCaption(title: title, when: TravelLog.when(time.date), place: TravelLog.worded(camera.place, region: camera.region, shown: showRegion), weather: camera.weather)
                let caption = overCamera ? (drafts?.first?.caption ?? held ?? live) : live
                // a photo taken before the words were found has them looked for again while it is got ready
                let filling = overCamera && camera.locationAllowed && drafts?.first?.framedFile == nil
                let room = CGSize(width: space.size.width, height: max(space.size.height - Self.controlsHeight, 0))
                let metrics = FrameMetrics.fitting(room)
                let showsVideo = camera.access == .allowed || camera.access == .unknown
                VStack(spacing: 0) {
                    TravelLogFrame(metrics: metrics, caption: caption, hairline: !showsVideo,
                                   placeLoading: overCamera ? filling && caption.place == nil : camera.placeLoading,
                                   weatherLoading: overCamera ? filling && caption.weather == nil : camera.weatherLoading, onTitleTap: {
                        typedTitle = title
                        editingTitle = true
                    }) { viewfinder(metrics) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay(alignment: .bottom) {
                            // trouble gets a warning sign, under the frame; good news goes under the shutter
                            if let notice, !notice.good {
                                Label(notice.text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 20)
                                    .padding(.bottom, 6)
                                    .transition(.opacity)
                            }
                        }
                    controls
                        .opacity(drafts == nil ? 1 : 0)   // the send screen's buttons take their place
                        .allowsHitTesting(drafts == nil)
                        .padding(.horizontal, 36)
                        .frame(height: Self.controlsHeight)
                        .overlay(alignment: .bottom) {
                            // good news ("Sent") is just its words, at the bottom of the screen under the
                            // shutter: the same place and the same lettering as the send screen's "Sending to…"
                            if let notice, notice.good {
                                Text(notice.text).lineLimit(1)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 24)
                                    .offset(y: 10)
                                    .transition(.opacity)
                            }
                        }
                }
                .frame(width: space.size.width, height: space.size.height)
            }
        }
    }

    @ViewBuilder private func viewfinder(_ metrics: FrameMetrics) -> some View {
        switch camera.access {
        case .allowed, .unknown:
            CameraPreview(session: camera.session, radius: metrics.radius, hairline: metrics.hairline, frozen: overCamera, camera: camera.cameraChanges, device: camera.device, onAngle: { [camera] in camera.uprightAngle = $0 }, hidden: camera.switching)
                // gone once the photo is taken, when the picture held still stands for the photo itself
                .overlay { if showGrid, drafts == nil { ThirdsGrid().allowsHitTesting(false) } }
                // the shutter: the picture goes black at the instant of exposure and comes straight back,
                // as the system camera's does
                .overlay { Color.black.opacity(blink ? 1 : 0).allowsHitTesting(false) }
                .onChange(of: camera.shutterCount) { _, _ in
                    blink = true
                    withAnimation(.easeOut(duration: 0.18).delay(0.07)) { blink = false }
                }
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
            .buttonStyle(PressStyle())
            .disabled(loading)
            .accessibilityLabel("Choose photos")

            Spacer()

            Button {
                // the send screen comes up at once, over the picture held still, and the photo joins it
                // a moment later with the caption the camera was showing
                let caption = FrameCaption(title: title, when: TravelLog.when(Date()), place: TravelLog.worded(camera.place, region: camera.region, shown: showRegion), weather: camera.weather)
                held = caption
                overCamera = true
                drafts = []
                camera.capture { data in
                    guard overCamera, drafts != nil else { return }   // discarded before the photo arrived
                    if let data, let image = UIImage(data: data) {
                        // the label may have been changed while the photo was on its way
                        drafts = [DraftPhoto(plain: image, caption: held ?? caption, payload: OutgoingImage(ext: "jpg", data: data.base64EncodedString()), fromCamera: true)]
                    } else {
                        drafts = nil
                        show(Notice(text: "Couldn't take that photo", good: false))
                    }
                }
            } label: {
                EmptyView()
            }
            .buttonStyle(ShutterStyle())
            .disabled(camera.access != .allowed || camera.capturing)
            .opacity(camera.access == .allowed ? 1 : 0.3)
            .accessibilityLabel("Take photo")

            Spacer()

            Menu {
                Section("Camera") {
                    // switches, which a menu shows with a checkmark: a picker here hides the section's title
                    ForEach(camera.choices) { choice in
                        Toggle(choice.name, isOn: Binding(get: { choice.device == camera.device }, set: { _ in camera.select(choice.device) }))
                    }
                    .disabled(camera.access != .allowed)
                }
                Section("Frame Options") {
                    Button("Edit Label") {
                        typedTitle = title
                        editingTitle = true
                    }
                    Toggle("Show State or Country", isOn: $showRegion)
                    Toggle("Show Grid", isOn: $showGrid)
                    Picker("Library Photos Use", selection: $currentDetails) {
                        Text("Photo's Date and Place").tag(false)
                        Text("Current Date and Place").tag(true)
                    }
                    .pickerStyle(.menu)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3)
                    .frame(width: 54, height: 54)
                    .background(.white.opacity(0.14), in: Circle())
            }
            .menuStyle(.button)
            .buttonStyle(PressStyle())
            .menuOrder(.fixed)
            .accessibilityLabel("Options")
        }
    }

    private func open(_ data: Data, caption: FrameCaption) {
        guard let image = UIImage(data: data) else { return show(Notice(text: "Couldn't read that photo", good: false)) }
        notice = nil
        drafts = [DraftPhoto(plain: image, caption: caption, payload: OutgoingImage(ext: "jpg", data: data.base64EncodedString()), fromCamera: true)]
    }

    private func load(_ items: [PhotosPickerItem]) async {
        loading = true
        let current = currentDetails
        if current {
            // the place and weather of now may still be on their way: wait for them, but not for long
            for _ in 0..<80 where camera.placeLoading || camera.weatherLoading { try? await Task.sleep(for: .milliseconds(100)) }
        }
        let now = FrameCaption(title: title, when: TravelLog.when(Date()), place: TravelLog.worded(camera.place, region: camera.region, shown: showRegion), weather: camera.weather)
        var loaded: [DraftPhoto] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { continue }
            let plain = await image.byPreparingThumbnail(ofSize: CGSize(width: 1200, height: 1200)) ?? image
            let caption = current ? now : await TravelLog.caption(of: data)
            let ext = item.supportedContentTypes.compactMap(\.preferredFilenameExtension).first?.lowercased() ?? ""
            if Self.allowedExtensions.contains(ext) {
                // send the original file untouched
                loaded.append(DraftPhoto(plain: plain, caption: caption, payload: OutgoingImage(ext: ext, data: data.base64EncodedString()), fromCamera: false, ownDetails: !current))
            } else if let jpeg = image.jpegData(compressionQuality: 0.92) {
                loaded.append(DraftPhoto(plain: plain, caption: caption, payload: OutgoingImage(ext: "jpg", data: jpeg.base64EncodedString()), fromCamera: false, ownDetails: !current))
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

}

/// two lines each way, cutting the picture into thirds
private struct ThirdsGrid: View {
    var body: some View {
        GeometryReader { space in
            Path { path in
                for third in [1.0 / 3, 2.0 / 3] {
                    path.move(to: CGPoint(x: space.size.width * third, y: 0))
                    path.addLine(to: CGPoint(x: space.size.width * third, y: space.size.height))
                    path.move(to: CGPoint(x: 0, y: space.size.height * third))
                    path.addLine(to: CGPoint(x: space.size.width, y: space.size.height * third))
                }
            }
            .stroke(.white.opacity(0.4), lineWidth: 0.7)
        }
    }
}

/// the shutter: a white ring around a white disc. while it is pressed the disc shrinks inside
/// the ring, as the system camera's does, and springs back on release
/// every button in the app answers a press the same way: the whole of it, ring and all, shrinks
/// a little and greys, and springs back when let go
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Pressed(configuration: configuration) }

    private struct Pressed: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .foregroundStyle(.white)
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                // dimmed as one picture: dimmed piece by piece, the send button's ring stayed
                // bright where the disc lies over it
                .compositingGroup()
                .opacity(configuration.isPressed ? 0.6 : enabled ? 1 : 0.4)
                .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
        }
    }
}

private struct ShutterStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ZStack {
            Circle().strokeBorder(.white, lineWidth: 4).frame(width: 74, height: 74)
            Circle().fill(.white).frame(width: 60, height: 60)
                .scaleEffect(configuration.isPressed ? 0.86 : 1)
                .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
        }
        .contentShape(Circle())
    }
}
