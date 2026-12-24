import Photos
import SwiftUI

/// a photo on its way out: the file to send, and what is known about it so far
struct DraftPhoto: Identifiable {
    let id = UUID()
    let plain: UIImage            // the photo as taken
    let caption: FrameCaption     // the frame's words, as far as the phone can tell them
    let payload: OutgoingImage
    let fromCamera: Bool          // taken just now, so not in the photo library yet
    var framed: UIImage?          // the travel log frame, as the mac drew it
    var framedFile: Data?         // and the mac's jpeg of it, at full size
    var staged: String?           // the mac's id for the uploaded file
}

/// shows the photo in its travel log frame, who it will go to, and the send button. the frame
/// is drawn on the phone straight away, as the camera showed it, and gives way to the mac's own
/// drawing of it when that arrives.
/// everyone is selected to begin with; the line under the button opens the list to uncheck people.
struct ShareView: View {
    @State var photos: [DraftPhoto]
    /// called when the screen is done with: a line to show on the camera screen if photos went out, nil if not
    let onClose: (String?) -> Void

    @State private var recipients: [String] = UserDefaults.standard.stringArray(forKey: "recipients") ?? []
    @State private var selected: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "recipients") ?? [])
    @State private var choseEveryone = true    // until someone is unchecked, new names join the selection
    @State private var page: UUID?
    @State private var choosing = false
    @State private var sending = false
    @State private var progress = ""
    @State private var failure: String?
    @State private var saved = false           // the photos go into the library once, however many tries sending takes
    @State private var unsaved = false

    var body: some View {
        // the frame stays where the camera had it: as wide as the screen and centred in the height
        // above the strip of buttons at the bottom
        GeometryReader { space in
            let room = CGSize(width: space.size.width, height: max(space.size.height - CameraView.controlsHeight, 0))
            VStack(spacing: 0) {
                TabView(selection: $page) {
                    ForEach(photos) { photo in
                        preview(photo, in: room).tag(Optional(photo.id))
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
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
                    .tint(.white)
                    .disabled(sending)
                    .accessibilityLabel("Discard")

                    Spacer()

                    Button {
                        Task { await share() }
                    } label: {
                        Group {
                            if sending {
                                ProgressView().tint(.black)
                            } else {
                                Image(systemName: failure == nil ? "paperplane.fill" : "arrow.clockwise").font(.title.weight(.semibold))
                            }
                        }
                        .foregroundStyle(.black)
                        .frame(width: 74, height: 74)
                        .background(.white.opacity(sending || chosen.isEmpty ? 0.35 : 1), in: Circle())
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(sending || chosen.isEmpty)
                    .accessibilityLabel(failure == nil ? "Send" : "Try again")

                    Spacer()

                    Color.clear.frame(width: 54, height: 54)
                }
                .padding(.horizontal, 36)
                .frame(maxWidth: .infinity)
                .frame(height: CameraView.controlsHeight)
                .overlay(alignment: .bottom) {
                    // who it goes to, under the send button; tapping it opens the list
                    Button {
                        failure = nil
                        choosing = true
                    } label: {
                        HStack(spacing: 6) {
                            Text(sending ? progress : summary).lineLimit(1)
                            if !sending { Image(systemName: "chevron.up").font(.caption2.weight(.bold)) }
                        }
                        .font(.subheadline)
                        .foregroundStyle(chosen.isEmpty && !sending ? .orange : .secondary)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(sending)
                    .offset(y: 16)
                }
            }
            .frame(width: space.size.width, height: space.size.height)
        }
        .sheet(isPresented: $choosing) {
            RecipientSheet(recipients: recipients, frogs: Set(UserDefaults.standard.stringArray(forKey: "imessage") ?? []), selected: $selected, choseEveryone: $choseEveryone)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .task {
            page = photos.first?.id
            async let names: Void = refreshRecipients()
            await loadPreviews()
            await names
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
        if names.count == recipients.count { return "To everyone (\(names.count))" }
        if names.count <= 2 { return "To " + names.joined(separator: " and ") }
        return "To \(names[0]), \(names[1]) and \(names.count - 2) more"
    }

    /// the mac's drawing of the frame, when it should replace the phone's own on screen. the two
    /// match, and swapping one for the other made the photo flash, so the phone's stays up; the
    /// mac's is only shown when the phone's is missing the place or the weather, which the mac
    /// may have found
    private func macDrawing(_ photo: DraftPhoto) -> UIImage? {
        photo.caption.place == nil || photo.caption.weather == nil ? photo.framed : nil
    }

    /// how big a photo's frame is drawn: as wide as the screen, narrower only if it would be too tall
    private func frameSize(_ photo: DraftPhoto, in room: CGSize) -> CGSize {
        if let framed = macDrawing(photo) {
            let width = min(room.width, (room.height * framed.size.width / framed.size.height).rounded(.down))
            return CGSize(width: width, height: width * framed.size.height / framed.size.width)
        }
        let metrics = FrameMetrics.fitting(room, rows: photo.caption.rows)
        return CGSize(width: metrics.width, height: metrics.height)
    }

    /// the phone's own drawing of the frame until the mac's arrives, then the mac's
    @ViewBuilder private func preview(_ photo: DraftPhoto, in room: CGSize) -> some View {
        if let framed = macDrawing(photo) {
            let size = frameSize(photo, in: room)
            Image(uiImage: framed).resizable().frame(width: size.width, height: size.height)
        } else {
            let rows = photo.caption.rows
            TravelLogFrame(metrics: .fitting(room, rows: rows), rows: rows) {
                Image(uiImage: photo.plain).resizable().scaledToFill()
            }
        }
    }

    private func loadPreviews() async {
        #if DEBUG && targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "demoLocal") { return }   // keep the phone's own drawing on screen
        #endif
        for photo in photos where photo.framed == nil {
            let result = try? await API.preview(photo.payload, title: photo.caption.title)
            guard let index = photos.firstIndex(where: { $0.id == photo.id }) else { continue }
            if let result {
                photos[index].framed = result.framed
                photos[index].framedFile = result.file
                photos[index].staged = result.photo
            }
        }
    }

    private func refreshRecipients() async {
        guard let names = try? await API.recipients() else { return }
        recipients = names
        selected = choseEveryone ? Set(names) : selected.intersection(names)
    }

    /// puts each photo in the photo library twice: as taken (unless it came from the library and is
    /// there already), and in its travel log frame. false if the library wouldn't take them
    private func saveToLibrary() async -> Bool {
        var files: [Data] = []
        for photo in photos {
            if photo.fromCamera, let original = Data(base64Encoded: photo.payload.data) { files.append(original) }
            if let framed = photo.framedFile ?? drawnFrame(photo) { files.append(framed) }
        }
        guard !files.isEmpty else { return true }
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for file in files { PHAssetCreationRequest.forAsset().addResource(with: .photo, data: file, options: nil) }
            }
            return true
        } catch {
            return false
        }
    }

    /// the phone's own drawing of the frame as a jpeg, for when the mac's never arrived
    @MainActor private func drawnFrame(_ photo: DraftPhoto) -> Data? {
        let rows = photo.caption.rows
        let metrics = FrameMetrics(width: 400, rows: rows)
        let renderer = ImageRenderer(content: TravelLogFrame(metrics: metrics, rows: rows) {
            Image(uiImage: photo.plain).resizable().scaledToFill()
        })
        renderer.scale = 4
        return renderer.uiImage?.jpegData(compressionQuality: 0.9)
    }

    /// sends every photo to each selected recipient, and to no one else. if some fail, they stay
    /// selected (and only they do), so trying again doesn't send twice to those who got it.
    private func share() async {
        let targets = chosen
        guard !targets.isEmpty else { return }
        let everyone = targets.count == recipients.count
        sending = true
        failure = nil
        if !saved {
            saved = true
            progress = "Saving to Photos"
            unsaved = !(await saveToLibrary())
        }
        var failed: [String] = []
        var reason = ""
        for (index, name) in targets.enumerated() {
            progress = targets.count == 1 ? "Sending to \(name)" : "Sending to \(name) · \(index + 1) of \(targets.count)"
            do {
                for photo in photos {
                    try await API.send(to: name, image: photo.payload, staged: photo.staged, title: photo.caption.title)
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
        sending = false
        if failed.isEmpty {
            let what = photos.count == 1 ? "Sent" : "Sent \(photos.count) photos"
            let whom = everyone ? "everyone" : targets.count <= 2 ? targets.joined(separator: " and ") : "\(targets.count) people"
            onClose("\(what) to \(whom)" + (unsaved ? ", not saved to Photos" : ""))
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
    @Binding var selected: Set<String>
    @Binding var choseEveryone: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Everyone", checked: selected.count == recipients.count && !recipients.isEmpty) {
                        if selected.count == recipients.count { selected = [] } else { selected = Set(recipients) }
                        choseEveryone = selected.count == recipients.count
                    }
                }
                Section {
                    ForEach(recipients, id: \.self) { name in
                        row(frogs.contains(name) ? "\(name) \u{1F438}" : name, checked: selected.contains(name)) {
                            if selected.contains(name) { selected.remove(name) } else { selected.insert(name) }
                            choseEveryone = selected.count == recipients.count
                        }
                    }
                }
            }
            .navigationTitle("Send to")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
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
                    .foregroundStyle(checked ? Color.accentColor : Color.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}
