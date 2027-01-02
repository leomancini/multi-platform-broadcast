import Photos
import SwiftUI

/// a photo on its way out: the file as taken, and the framed picture made from it
struct DraftPhoto: Identifiable {
    let id = UUID()
    let plain: UIImage            // the photo as taken, for the screen
    var caption: FrameCaption     // the frame's words
    let payload: OutgoingImage    // the file as taken
    let fromCamera: Bool          // taken just now, so not in the photo library yet
    var ownDetails = true         // captioned from its own date and location, so gaps are filled from those
    var framedFile: Data?         // the framed photo that is sent: a jpeg drawn here on the phone
    var staged: String?           // the mac's id for it, once uploaded
}

/// shows the photo in its travel log frame, who it will go to, and the send button. the phone
/// draws the frame, both on screen and as the picture that is sent, so what is shown is what
/// goes out; the mac only delivers it.
/// everyone is selected to begin with; the line under the button opens the list to uncheck people.
struct ShareView: View {
    /// empty for the moment between the shutter and the photo arriving: the screen is already up,
    /// with the send button waiting
    @Binding var photos: [DraftPhoto]
    /// the photo was just taken: the camera's own frame, held still, shows through from underneath
    /// instead of a second drawing of it, so nothing changes on screen after the shutter
    var overCamera = false
    /// the label was tapped: it can be changed until the photo is sent
    var onEditLabel: () -> Void = {}
    /// called when the screen is done with: a line to show on the camera screen if photos went out, nil if not
    let onClose: (String?) -> Void

    @State private var recipients: [String] = UserDefaults.standard.stringArray(forKey: "recipients") ?? []
    @State private var selected: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "recipients") ?? []).subtracting(String.untickedRecipients)
    @State private var choseEveryone = true    // until someone is unchecked, new names join the selection
    @State private var page: UUID?
    @State private var choosing = false
    @State private var sending = false
    @State private var progress = ""
    @State private var failure: String?
    @State private var savedPhotos: Set<UUID> = []   // each photo goes into the library once, however many tries sending takes
    @State private var savedLabels: [UUID: String] = [:]   // the label each photo's framed copy was saved with
    @State private var framedAssets: [UUID: String] = [:]   // where each photo's latest framed copy is in the library
    @State private var inAlbum: Set<String> = []            // the framed copies already put in the album
    @State private var unsaved = false
    @State private var arrived = false          // the shutter's disc has grown into the send button
    @State private var preparing: Task<Void, Never>?   // drawing and uploading the framed photos ahead of the send

    var body: some View {
        // the frame stays where the camera had it: as wide as the screen and centred in the height
        // above the strip of buttons at the bottom
        GeometryReader { space in
            let room = CGSize(width: space.size.width, height: max(space.size.height - CameraView.controlsHeight, 0))
            VStack(spacing: 0) {
                Group {
                    if overCamera {
                        // the camera's frame shows through, and a tap on its label goes through to it,
                        // except while the photo is going out
                        Color.clear.contentShape(Rectangle()).allowsHitTesting(sending)
                    } else {
                        TabView(selection: $page) {
                            ForEach(photos) { photo in
                                preview(photo, in: room).tag(Optional(photo.id))
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                    }
                }
                .frame(height: room.height)
                .overlay(alignment: .bottom) {
                    Group {
                        if let failure {
                            Label(failure, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .multilineTextAlignment(.center)
                        } else if photos.count > 1, let index = photos.firstIndex(where: { $0.id == page }) {
                            Text("\(index + 1) of \(photos.count)").fontWeight(.medium).foregroundStyle(.secondary)
                        }
                    }
                    .font(.footnote)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 6)
                }

                // laid out like the camera's strip: discard where the photo library button was, and a
                // round send button where the shutter was
                HStack {
                    Button { onClose(nil) } label: {
                        Image(systemName: "xmark")
                            .font(.title3.weight(.semibold))
                            .frame(width: 54, height: 54)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(PressStyle())
                    .disabled(sending)
                    .accessibilityLabel("Discard")

                    Spacer()

                    Button {
                        Task { await share() }
                    } label: {
                        // it starts as the shutter was, a disc inside a ring, and the disc grows to fill the ring
                        ZStack {
                            Circle().strokeBorder(.white, lineWidth: 4).frame(width: 74, height: 74)
                            Circle().fill(.white).frame(width: 60, height: 60).scaleEffect(arrived ? 74.0 / 60.0 : 0.86)   // from the size the pressed shutter left it
                            // a spinner while the photo is on its way or going out; the icon springs in when it can be sent
                            ZStack {
                                if sending || photos.isEmpty {
                                    ProgressView().scaleEffect(1.3).tint(.black).transition(.opacity)
                                } else {
                                    Image(systemName: failure == nil ? "paperplane.fill" : "arrow.clockwise").font(.title.weight(.semibold))
                                        // with no one to send it to, only the icon greys out
                                        .foregroundStyle(.black.opacity(chosen.isEmpty ? 0.25 : 1))
                                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                                }
                            }
                            .animation(.spring(response: 0.3, dampingFraction: 0.65), value: sending || photos.isEmpty)
                            .opacity(arrived ? 1 : 0)
                        }
                        .contentShape(Circle())
                    }
                    .buttonStyle(PressStyle())
                    // not `.disabled`, which would dim the whole button: it just doesn't take taps
                    .allowsHitTesting(!(sending || chosen.isEmpty || photos.isEmpty))
                    .accessibilityLabel(failure == nil ? "Send" : "Try again")

                    Spacer()

                    // who it goes to: a round button matching the discard button, opening the list
                    Button {
                        failure = nil
                        choosing = true
                    } label: {
                        Image(systemName: "person.2.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(chosen.isEmpty ? .orange : .white)
                            .frame(width: 54, height: 54)
                            .background(.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(PressStyle())
                    .disabled(sending)
                    .accessibilityLabel("Recipients")
                    .accessibilityValue(summary)
                }
                .padding(.horizontal, 36)
                .frame(maxWidth: .infinity)
                .frame(height: CameraView.controlsHeight)
                .overlay(alignment: .bottom) {
                    // while sending, who it is going to now, under the send button
                    if sending {
                        Text(progress).lineLimit(1)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 24)
                            .offset(y: 10)
                    }
                }
            }
            .frame(width: space.size.width, height: space.size.height)
        }
        .sheet(isPresented: $choosing) {
            RecipientSheet(recipients: recipients, frogs: Set(UserDefaults.standard.stringArray(forKey: "imessage") ?? []),
                           kinds: (UserDefaults.standard.dictionary(forKey: "kinds") as? [String: String]) ?? [:], selected: $selected, choseEveryone: $choseEveryone)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        // the photos are got ready as soon as they are here, which for a photo just taken is a moment after the screen
        // and again if the label is changed
        .task(id: photos.map { "\($0.id) \($0.caption.title)" }) {
            if page == nil || !photos.contains(where: { $0.id == page }) { page = photos.first?.id }
            guard !photos.isEmpty else { return }
            let work = Task { await prepare() }
            preparing = work
            await work.value
        }
        // the disc starts growing in the same frame the screen appears, straight after the tap
        .onAppear {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) { arrived = true }
        }
        .task {
            await refreshRecipients()
            #if DEBUG && targetEnvironment(simulator)
            while photos.isEmpty || preparing == nil { try? await Task.sleep(for: .milliseconds(100)) }
            await preparing?.value
            #endif
            #if DEBUG && targetEnvironment(simulator)
            // simulator testing only: `-demoStep sheet` opens the list, `-demoStep share` shares, `-demoSkip a,b` unchecks names first
            if let skip = UserDefaults.standard.string(forKey: "demoSkip") {
                selected.subtract(skip.split(separator: ",").map(String.init))
                choseEveryone = false
            }
            switch UserDefaults.standard.string(forKey: "demoStep") {
            case "sheet": choosing = true
            case "share": await share()
            default: break
            }
            #endif
        }
    }

    /// the people the photo will go to, in the list's order
    private var chosen: [String] { recipients.filter(selected.contains) }

    private var summary: String {
        let names = chosen
        if recipients.isEmpty { return "No recipients saved on the Mac" }
        if names.isEmpty { return "To no one" }
        if names.count == recipients.count { return "To everyone" }
        if names.count <= 2 { return "To " + names.joined(separator: " and ") }
        return "To \(names[0]), \(names[1]) and \(names.count - 2) more"
    }

    /// how big a photo's frame is drawn: as wide as the screen, narrower only if it would be too tall
    private func frameSize(_ photo: DraftPhoto, in room: CGSize) -> CGSize {
        let metrics = FrameMetrics.fitting(room)
        return CGSize(width: metrics.width, height: metrics.height)
    }

    private func preview(_ photo: DraftPhoto, in room: CGSize) -> some View {
        TravelLogFrame(metrics: .fitting(room), caption: photo.caption, onTitleTap: { if !sending { onEditLabel() } }) {
            Image(uiImage: photo.plain).resizable().scaledToFill()
        }
    }

    /// gets each photo ready while the screen is being looked at: fills in a place or weather the
    /// camera hadn't found yet, draws the framed picture, and uploads it so sending is quick
    private func prepare() async {
        for photo in photos where photo.framedFile == nil {
            var draft = photo
            if draft.ownDetails, draft.caption.place == nil || draft.caption.weather == nil, let original = Data(base64Encoded: photo.payload.data) {
                let found = await TravelLog.caption(of: original)
                draft.caption.place = draft.caption.place ?? found.place
                draft.caption.weather = draft.caption.weather ?? found.weather
                draft.caption.when = draft.caption.when ?? found.when
            }
            draft.framedFile = drawnFrame(draft)
            // the label was changed while this was being got ready: the drawing with the new one is on its way
            guard photos.first(where: { $0.id == photo.id })?.caption.title == draft.caption.title else { continue }
            // every photo goes into the library now, whether or not it is sent, and even if the
            // screen is closed before this finishes: one just taken both as taken and framed, one
            // chosen from the library (where it is already) framed only. none of this goes in the
            // album: only the framed copy of a photo that is sent does, once it has gone.
            // if its label is changed after that, the framed copy with the new label is saved as well
            if savedLabels[draft.id] != draft.caption.title {
                let first = savedPhotos.insert(draft.id).inserted
                savedLabels[draft.id] = draft.caption.title
                let saved = await saveToLibrary(draft, asTaken: first)
                if !saved.kept { unsaved = true }
                framedAssets[draft.id] = saved.framed
            }
            guard let index = photos.firstIndex(where: { $0.id == photo.id }), photos[index].caption.title == draft.caption.title else { continue }
            photos[index].caption = draft.caption
            photos[index].framedFile = draft.framedFile
            #if DEBUG && targetEnvironment(simulator)
            if UserDefaults.standard.bool(forKey: "demoLocal") { continue }   // don't upload
            #endif
            if let file = photos[index].framedFile, let id = try? await API.stage(OutgoingImage(ext: "jpg", data: file.base64EncodedString())) {
                if let again = photos.firstIndex(where: { $0.id == photo.id }), photos[again].framedFile == file { photos[again].staged = id }
            }
        }
    }

    private func refreshRecipients() async {
        guard let names = try? await API.recipients() else { return }
        recipients = names
        // everyone means everyone real: the testing targets only go in when they are ticked
        let unticked = String.untickedRecipients
        selected = choseEveryone ? Set(names).subtracting(unticked).union(selected.intersection(unticked).intersection(names)) : selected.intersection(names)
    }

    /// puts a photo in the photo library: as taken (unless it came from the library and is there
    /// already), and in its travel log frame. neither goes into an album here. says whether the
    /// library took them, and where the framed copy is, for the album later
    private func saveToLibrary(_ photo: DraftPhoto, asTaken: Bool = true) async -> (kept: Bool, framed: String?) {
        let original = asTaken && photo.fromCamera ? Data(base64Encoded: photo.payload.data) : nil
        guard original != nil || photo.framedFile != nil else { return (true, nil) }
        // full access is asked for first, because the album needs it later; "add photos" alone is enough to save
        if await PHPhotoLibrary.requestAuthorization(for: .readWrite) != .authorized {
            let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard access == .authorized || access == .limited else { return (false, nil) }
        }
        var framed: String?
        do {
            try await PHPhotoLibrary.shared().performChanges {
                if let original { PHAssetCreationRequest.forAsset().addResource(with: .photo, data: original, options: nil) }
                if let file = photo.framedFile {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, data: file, options: nil)
                    framed = request.placeholderForCreatedAsset?.localIdentifier
                }
            }
            return (true, framed)
        } catch {
            return (false, nil)
        }
    }

    /// puts the framed copies of the photos that were sent into the album, the same one every
    /// time. it holds nothing else: no photo as taken, and no photo that wasn't sent. without full
    /// access (only "add photos" allowed) there is no album: an app that may only add can't find
    /// an album again once it has made it, nor the photos it saved
    private func addSentToAlbum() async {
        let ids = photos.compactMap { framedAssets[$0.id] }.filter { !inAlbum.contains($0) }
        guard !ids.isEmpty, PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard assets.count > 0 else { return }
        let album = Self.album()
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let into = album.flatMap { PHAssetCollectionChangeRequest(for: $0) }
                    ?? PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: Self.albumTitle)
                into.addAssets(assets)
            }
            inAlbum.formUnion(ids)
        } catch {}
    }

    static let albumTitle = "Travel Log"

    /// the album the sent photos are kept in, if it has been made already: the first of the
    /// user's own albums with that name
    private static func album() -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localizedTitle == %@", albumTitle)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
    }

    /// the framed photo as a jpeg, 2400 pixels wide: the same view the screen shows, drawn larger,
    /// around the middle of the photo at full quality
    @MainActor private func drawnFrame(_ photo: DraftPhoto) -> Data? {
        let rows = photo.caption.rows
        let metrics = FrameMetrics(width: 600)
        let scale: CGFloat = 4
        let full = photo.fromCamera ? photo.plain : (Data(base64Encoded: photo.payload.data).flatMap(UIImage.init(data:)) ?? photo.plain)
        let middle = Self.middle(of: full, pixels: CGSize(width: (metrics.photoWidth * scale).rounded(), height: (metrics.photoHeight * scale).rounded()))
        let renderer = ImageRenderer(content: TravelLogFrame(metrics: metrics, caption: photo.caption) {
            Image(uiImage: middle).resizable().scaledToFill()
        })
        renderer.scale = scale
        renderer.isOpaque = true
        return renderer.uiImage?.jpegData(compressionQuality: 0.92)
    }

    /// the middle of a photo, upright, filling a picture of that many pixels
    private static func middle(of image: UIImage, pixels: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: pixels, format: format).image { _ in
            let fit = max(pixels.width / image.size.width, pixels.height / image.size.height)
            let drawn = CGSize(width: image.size.width * fit, height: image.size.height * fit)
            image.draw(in: CGRect(x: (pixels.width - drawn.width) / 2, y: (pixels.height - drawn.height) / 2, width: drawn.width, height: drawn.height))
        }
    }

    /// sends every photo to each selected recipient, and to no one else. if some fail, they stay
    /// selected (and only they do), so trying again doesn't send twice to those who got it.
    private func share() async {
        let targets = chosen
        guard !targets.isEmpty, !photos.isEmpty else { return }
        sending = true
        failure = nil
        progress = "Getting ready"
        await preparing?.value
        if photos.contains(where: { $0.framedFile == nil }) { await prepare() }   // the label was changed a moment ago
        var failed: [String] = []
        var reason = ""
        for (index, name) in targets.enumerated() {
            // just the app it is going out over now: "Sending to WhatsApp…"
            let apps = ["imessage": "iMessage", "whatsapp": "WhatsApp", "telegram": "Telegram", "wechat": "WeChat"]
            let kinds = (UserDefaults.standard.dictionary(forKey: "kinds") as? [String: String]) ?? [:]
            progress = "Sending to \(kinds[name].flatMap { apps[$0] } ?? name.recipientLabel)…"
            do {
                for photo in photos {
                    guard let file = photo.framedFile else { throw APIError.message("Couldn't draw the frame") }
                    try await API.send(to: name, framed: OutgoingImage(ext: "jpg", data: file.base64EncodedString()), staged: photo.staged)
                }
            } catch {
                failed.append(name)
                reason = error.localizedDescription.replacingOccurrences(of: "multi-platform-broadcast: ", with: "")
                if reason.lowercased().hasPrefix("can't reach the mac") || reason.lowercased().hasPrefix("the mac rejected") {
                    // nothing else will get through either
                    failed.append(contentsOf: targets[(index + 1)...])
                    break
                }
            }
        }
        // it went to someone, so it was sent: its framed copy joins the album
        if failed.count < targets.count { await addSentToAlbum() }
        sending = false
        if failed.isEmpty {
            onClose("Sent" + (unsaved ? ", not saved to Photos" : ""))
        } else {
            choseEveryone = false
            selected = Set(failed)
            let went = targets.count - failed.count
            failure = ("Didn't reach \(failed.joined(separator: ", "))" + (went > 0 ? " (\(went) went out)" : "") + ". \(reason)").sentenceCased
        }
    }
}

/// the list of who to share with. everyone starts checked; tap a name to leave it out.
struct RecipientSheet: View {
    let recipients: [String]
    let frogs: Set<String>        // the ones that go out over imessage
    let kinds: [String: String]   // the app each name goes out over, as the mac names it

    /// the list in groups, one for each app, in a fixed order; a mac that doesn't say which app
    /// each name uses still marks the imessage ones, and the rest go under "Other"
    private let testing = String.testingRecipients
    /// everyone real: all but the testing targets
    private var regular: [String] { recipients.filter { !testing.contains($0) } }
    private var everyone: Bool { regular.allSatisfy(selected.contains) }

    /// the testing targets come last, in a group of their own
    private var groups: [(title: String, names: [String])] {
        let tests = recipients.filter(testing.contains)
        return platforms + (tests.isEmpty ? [] : [("Testing", tests)])
    }

    private var platforms: [(title: String, names: [String])] {
        let titles = [("imessage", "iMessage"), ("whatsapp", "WhatsApp"), ("telegram", "Telegram"), ("wechat", "WeChat"), ("other", "Other")]
        func kind(_ name: String) -> String {
            let said = kinds[name] ?? (frogs.contains(name) ? "imessage" : "other")
            return titles.contains { $0.0 == said } ? said : "other"
        }
        return titles.compactMap { key, title in
            let names = regular.filter { kind($0) == key }
            return names.isEmpty ? nil : (title, names)
        }
    }
    @Binding var selected: Set<String>
    @Binding var choseEveryone: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(groups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.names, id: \.self) { name in
                            row(frogs.contains(name) && !testing.contains(name) ? "\(name.recipientLabel) \u{1F438}" : name.recipientLabel, checked: selected.contains(name)) {
                                if selected.contains(name) {
                                    selected.remove(name)
                                } else {
                                    selected.insert(name)
                                    // ticking a testing target means a test: it goes to the testing targets alone
                                    if testing.contains(name) { selected.subtract(regular) }
                                }
                                choseEveryone = everyone && !regular.isEmpty && selected.isDisjoint(with: testing)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Recipients")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Image(systemName: "checkmark") }
                        .tint(.white)
                        .accessibilityLabel("Done")
                }
            }
        }
    }

    private func row(_ name: String, checked: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack {
                Text(name).foregroundStyle(.primary)
                Spacer()
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(checked ? Color.white : Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}
