import SwiftUI

/// a photo on its way out: the file to send, and what is known about it so far
struct DraftPhoto: Identifiable {
    let id = UUID()
    let plain: UIImage            // the photo as taken
    let caption: FrameCaption     // the frame's words, as far as the phone can tell them
    let payload: OutgoingImage
    var framed: UIImage?          // the travel log frame, as the mac drew it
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

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { onClose(nil) } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .frame(width: 36, height: 36)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .tint(.white)
                .disabled(sending)
                .accessibilityLabel("Discard")
                Spacer()
                if photos.count > 1, let index = photos.firstIndex(where: { $0.id == page }) {
                    Text("\(index + 1) of \(photos.count)").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .frame(height: CameraView.barHeight)

            TabView(selection: $page) {
                ForEach(photos) { photo in
                    preview(photo).tag(Optional(photo.id))
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            VStack(spacing: 12) {
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }

                Button {
                    Task { await share() }
                } label: {
                    Group {
                        if sending { ProgressView().tint(.black) } else { Label(failure == nil ? "Send" : "Try again", systemImage: "paperplane.fill").font(.headline) }
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(.white.opacity(sending || chosen.isEmpty ? 0.35 : 1), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(sending || chosen.isEmpty)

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
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(sending)
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 8)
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

    /// full width, in the same place the camera showed it; narrower only if the photo is too tall to fit
    private func preview(_ photo: DraftPhoto) -> some View {
        GeometryReader { space in
            Group {
                if let framed = photo.framed {
                    let width = min(space.size.width, (space.size.height * framed.size.width / framed.size.height).rounded(.down))
                    Image(uiImage: framed)
                        .resizable()
                        .frame(width: width, height: width * framed.size.height / framed.size.width)
                } else {
                    let rows = photo.caption.rows
                    TravelLogFrame(metrics: .fitting(space.size, aspect: photo.plain.size.height / photo.plain.size.width, rows: rows), rows: rows) {
                        Image(uiImage: photo.plain).resizable().scaledToFill()
                    }
                }
            }
            .frame(width: space.size.width, height: space.size.height, alignment: .top)
        }
    }

    private func loadPreviews() async {
        #if DEBUG && targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "demoLocal") { return }   // keep the phone's own drawing on screen
        #endif
        for photo in photos where photo.framed == nil {
            let result = try? await API.preview(photo.payload)
            guard let index = photos.firstIndex(where: { $0.id == photo.id }) else { continue }
            if let result {
                photos[index].framed = result.framed
                photos[index].staged = result.photo
            }
        }
    }

    private func refreshRecipients() async {
        guard let names = try? await API.recipients() else { return }
        recipients = names
        selected = choseEveryone ? Set(names) : selected.intersection(names)
    }

    /// sends every photo to each selected recipient, and to no one else. if some fail, they stay
    /// selected (and only they do), so trying again doesn't send twice to those who got it.
    private func share() async {
        let targets = chosen
        guard !targets.isEmpty else { return }
        let everyone = targets.count == recipients.count
        sending = true
        failure = nil
        var failed: [String] = []
        var reason = ""
        for (index, name) in targets.enumerated() {
            progress = targets.count == 1 ? "Sending to \(name)" : "Sending to \(name) · \(index + 1) of \(targets.count)"
            do {
                for photo in photos {
                    try await API.send(to: name, image: photo.payload, staged: photo.staged)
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
            onClose("\(what) to \(whom)")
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
