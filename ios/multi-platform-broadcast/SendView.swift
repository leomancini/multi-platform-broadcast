import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct PickedPhoto: Identifiable {
    let id = UUID()
    let thumbnail: UIImage
    let payload: OutgoingImage
}

struct SendView: View {
    @State private var recipients: [String] = UserDefaults.standard.stringArray(forKey: "recipients") ?? []
    @AppStorage("lastRecipient") private var selected: String = ""
    @State private var picks: [PhotosPickerItem] = []
    @State private var photos: [PickedPhoto] = []
    @State private var loadingPhotos = false
    @State private var sending = false
    @State private var progress = ""
    @State private var status: Status?
    @State private var confirmUnpair = false

    enum Status { case ok(String), failed(String) }

    private static let allowedExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tiff"]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    section("to") {
                        if recipients.isEmpty {
                            Text("no recipients yet. pull down to refresh.").font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            FlowLayout(spacing: 8) {
                                ForEach(recipients, id: \.self) { name in
                                    Button { selected = name } label: {
                                        Text(name)
                                            .font(.body.weight(.medium))
                                            .padding(.horizontal, 16).padding(.vertical, 9)
                                            .background(selected == name ? Color.accentColor : Color(.secondarySystemBackground), in: Capsule())
                                            .foregroundStyle(selected == name ? Color.white : Color.primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    section("photos") {
                        // .current hands over the photo file as it is in the library, without re-encoding, so the
                        // date and location the mac needs for the travel log frame stay in it
                        PhotosPicker(selection: $picks, maxSelectionCount: 20, matching: .images, preferredItemEncoding: .current) {
                            Label(photos.isEmpty ? "choose photos" : "change photos", systemImage: "photo.on.rectangle.angled")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)

                        if loadingPhotos {
                            ProgressView().frame(maxWidth: .infinity)
                        } else if !photos.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(photos) { photo in
                                        Image(uiImage: photo.thumbnail)
                                            .resizable().scaledToFill()
                                            .frame(width: 96, height: 96)
                                            .clipShape(RoundedRectangle(cornerRadius: 12))
                                    }
                                }
                            }
                        }
                    }

                    Button {
                        Task { await send() }
                    } label: {
                        Group {
                            if sending {
                                HStack(spacing: 10) { ProgressView(); Text(progress) }
                            } else {
                                Text(selected.isEmpty ? "send" : "send to \(selected)").bold()
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSend)

                    switch status {
                    case .ok(let message):
                        Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.subheadline)
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.subheadline)
                    case nil:
                        EmptyView()
                    }
                }
                .padding(20)
            }
            .refreshable { await refresh() }
            .navigationTitle("multi-platform-broadcast")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("refresh recipients") { Task { await refresh() } }
                        Button("unpair this phone", role: .destructive) { confirmUnpair = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .confirmationDialog("unpair this phone?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                Button("unpair", role: .destructive) { unpair() }
            } message: {
                Text("you'll need a new code from the mac to pair again. to fully revoke access, also run `multi-platform-broadcast-remote revoke all` on the mac.")
            }
            .task { await refresh() }
            .onChange(of: picks) { _, new in
                Task { await load(new) }
            }
        }
    }

    private var canSend: Bool {
        !sending && !loadingPhotos && !selected.isEmpty && recipients.contains(selected)
            && !photos.isEmpty
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func refresh() async {
        do {
            let result = try await API.recipients()
            recipients = result.names
            UserDefaults.standard.set(result.names, forKey: "recipients")
            if !result.names.contains(selected) { selected = "" }
        } catch {
            if recipients.isEmpty { status = .failed(error.localizedDescription) }
        }
    }

    private func load(_ items: [PhotosPickerItem]) async {
        loadingPhotos = true
        status = nil
        var loaded: [PickedPhoto] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { continue }
            let thumbnail = await image.byPreparingThumbnail(ofSize: CGSize(width: 300, height: 300)) ?? image
            let ext = item.supportedContentTypes.compactMap(\.preferredFilenameExtension).first?.lowercased() ?? ""
            if Self.allowedExtensions.contains(ext) {
                // send the original file untouched
                loaded.append(PickedPhoto(thumbnail: thumbnail, payload: OutgoingImage(ext: ext, data: data.base64EncodedString())))
            } else if let jpeg = image.jpegData(compressionQuality: 0.92) {
                loaded.append(PickedPhoto(thumbnail: thumbnail, payload: OutgoingImage(ext: "jpg", data: jpeg.base64EncodedString())))
            }
        }
        photos = loaded
        loadingPhotos = false
    }

    private func send() async {
        let to = selected
        sending = true
        status = nil
        var sentPhotos = 0
        do {
            // images only: this app has no way to send text.
            // one request per photo keeps each upload small and in order
            for (index, photo) in photos.enumerated() {
                progress = "sending photo \(index + 1) of \(photos.count)"
                try await API.send(to: to, images: [photo.payload])
                sentPhotos += 1
            }
            status = .ok("sent \(sentPhotos == 1 ? "1 photo" : "\(sentPhotos) photos") to \(to)")
            photos = []
            picks = []
        } catch {
            let partial = sentPhotos > 0 ? " (\(sentPhotos) of \(photos.count) photos went out)" : ""
            status = .failed(error.localizedDescription + partial)
        }
        sending = false
    }

    private func unpair() {
        DeviceKey.delete()
        UserDefaults.standard.removeObject(forKey: "recipients")
        UserDefaults.standard.set("", forKey: "deviceID")
    }
}

/// wraps chips onto as many rows as needed
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews, width: bounds.width)
        for (subview, point) in zip(subviews, rows.points) {
            subview.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], width: CGFloat, height: CGFloat) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxWidth = max(maxWidth, x - spacing)
        }
        return (points, maxWidth, y + rowHeight)
    }
}
