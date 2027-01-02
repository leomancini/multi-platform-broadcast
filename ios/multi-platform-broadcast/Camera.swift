import AVFoundation
import CoreLocation
import ImageIO
import SwiftUI

/// the camera behind the first screen: a live preview and a shutter. photos come out as jpeg
/// files carrying the date and, when location is allowed, where they were taken, since the
/// travel log frame reads its place and weather from the photo itself.
final class CameraModel: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, CLLocationManagerDelegate {
    enum Access { case unknown, allowed, denied, unavailable }

    /// one of the phone's cameras, named as the menu lists it
    struct Choice: Identifiable {
        let device: AVCaptureDevice
        let name: String
        var id: String { device.uniqueID }
    }

    let session = AVCaptureSession()
    /// the back cameras, widest first, then the front one
    let choices = CameraModel.allCameras()
    @Published var access: Access = .unknown
    @Published var capturing = false
    /// goes up by one at the instant each photo is exposed, for the viewfinder's shutter blink
    @Published var shutterCount = 0
    /// goes up each time the session changes camera, so the viewfinder can set itself upright again
    @Published var cameraChanges = 0
    /// between cameras: the viewfinder is dark
    @Published var switching = false
    /// the camera in use, for the viewfinder to ask which way up its picture goes
    @Published var device: AVCaptureDevice?
    /// how far the viewfinder turns the camera's picture to stand it upright; the photo is turned the same
    var uprightAngle: CGFloat = CameraModel.portrait
    /// where the phone is and the weather there, worded as the travel log frame words them
    @Published var place: String?
    /// the state (us) or country it is in, shown after it if the setting asks for it
    @Published var region: String?
    @Published var weather: String?
    /// the first look for each is still going on, so the frame shows that it is coming. over once
    /// it has been looked for, found or not, and never on when the app may not know where it is
    @Published private var placeLooked = false
    @Published private var weatherLooked = false
    @Published private(set) var locationAllowed = false
    var placeLoading: Bool { locationAllowed && place == nil && !placeLooked }
    var weatherLoading: Bool { locationAllowed && weather == nil && !weatherLooked }

    private let queue = DispatchQueue(label: "gd.leo.multi-platform-broadcast.camera")
    private let output = AVCapturePhotoOutput()
    private var input: AVCaptureDeviceInput?
    /// upright on a portrait screen, for the viewfinder and the photo alike
    static let portrait: CGFloat = 90
    private var position: AVCaptureDevice.Position = .back
    private var configured = false
    private let locations = CLLocationManager()
    private var location: CLLocation?
    private var completion: ((Data?) -> Void)?
    private var shotWithFront = false
    private var placedAt: CLLocation?
    private var weatherAt: Date?
    private var lookingUp = false

    override init() {
        super.init()
        locations.delegate = self
        locations.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func start() {
        #if targetEnvironment(simulator)
        access = .unavailable   // the simulator has no camera
        #else
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: run()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async { if granted { self.run() } else { self.access = .denied } }
            }
        default: access = .denied
        }
        #endif
    }

    func stop() {
        locations.stopUpdatingLocation()
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    private func run() {
        if locations.authorizationStatus == .notDetermined { locations.requestWhenInUseAuthorization() }
        locations.startUpdatingLocation()
        queue.async {
            if !self.configured { self.configure() }
            let usable = self.input != nil
            if usable && !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async { self.access = usable ? .allowed : .unavailable }
        }
    }

    private func configure() {
        configured = true
        session.beginConfiguration()
        session.sessionPreset = .photo
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.maxPhotoQualityPrioritization = .quality
            // the photo is the frame from the moment the shutter was pressed, not one a beat later
            if output.isZeroShutterLagSupported { output.isZeroShutterLagEnabled = true }
        }
        use(Self.wide(position))
        session.commitConfiguration()
        let device = input?.device
        DispatchQueue.main.async { self.device = device }
    }

    private static func wide(_ position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
    }

    private static func allCameras() -> [Choice] {
        let kinds: [(AVCaptureDevice.DeviceType, AVCaptureDevice.Position, String)] = [
            (.builtInUltraWideCamera, .back, "Ultra Wide"),
            (.builtInWideAngleCamera, .back, "Main"),
            (.builtInTelephotoCamera, .back, "Telephoto"),
            (.builtInWideAngleCamera, .front, "Front"),
        ]
        return kinds.compactMap { type, position, name in
            AVCaptureDevice.default(type, for: .video, position: position).map { Choice(device: $0, name: name) }
        }
    }

    /// swaps the session's input to that camera; keeps the old one if that fails
    private func use(_ device: AVCaptureDevice?) {
        guard let device, let next = try? AVCaptureDeviceInput(device: device) else { return }
        let previous = input
        if let previous { session.removeInput(previous) }
        if session.canAddInput(next) {
            session.addInput(next)
            input = next
            position = device.position
        } else if let previous {
            session.addInput(previous)
        }
    }

    func select(_ next: AVCaptureDevice) {
        guard next != device else { return }
        // the picture fades out first and comes back once the other camera's is the right way up,
        // so the moment in between, when it arrives turned and jumps, isn't seen
        guard !switching else { return }
        switching = true
        queue.asyncAfter(deadline: .now() + 0.08) {
            self.session.beginConfiguration()
            self.use(next)
            self.session.commitConfiguration()
            // a new camera means new connections, which start out with their own idea of which way is up
            if let connection = self.output.connection(with: .video), connection.isVideoRotationAngleSupported(Self.portrait) {
                connection.videoRotationAngle = Self.portrait
            }
            let device = self.input?.device
            DispatchQueue.main.async {
                self.device = device
                self.cameraChanges += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.switching = false }
            }
        }
    }

    /// takes a photo and hands back the jpeg file, or nil if it couldn't
    func capture(_ done: @escaping (Data?) -> Void) {
        guard access == .allowed, !capturing else { return }
        capturing = true
        completion = done
        queue.async {
            guard self.session.isRunning, let connection = self.output.connection(with: .video) else {
                DispatchQueue.main.async { self.finish(nil) }
                return
            }
            // the photo is taken the way the viewfinder shows it: upright on the app's portrait screen,
            // however the phone is turned, so what is sent is what was framed. the sensor's own picture
            // is landscape, and portrait is a quarter turn from it
            // the photo's connection is set exactly as the viewfinder's is: turned by the same angle, and
            // mirrored for the front camera as the viewfinder is, so the two pictures can't disagree
            let angle = self.uprightAngle
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = self.position == .front
            }
            self.shotWithFront = self.position == .front
            let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            settings.photoQualityPrioritization = .balanced
            self.output.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        DispatchQueue.main.async { self.shutterCount += 1 }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        var data = error == nil ? photo.fileDataRepresentation(with: LocationStamp(location: location)) : nil
        // a mirrored photo records its mirroring as a note in the file, which not everything that
        // shows a photo obeys, so it is redrawn the way it should look
        if shotWithFront, let taken = data { data = Self.redrawn(taken) ?? taken }
        DispatchQueue.main.async { self.finish(data) }
    }

    /// the same photo with its orientation and mirroring drawn into the picture, keeping its date and location
    private static func redrawn(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = UIImage(data: data) else { return nil }
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let flipped = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))   // drawn as the file says it should be seen
        }
        guard let pixels = flipped.cgImage else { return nil }
        var properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        properties[kCGImagePropertyOrientation] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        properties[kCGImagePropertyPixelWidth] = nil
        properties[kCGImagePropertyPixelHeight] = nil
        properties[kCGImageDestinationLossyCompressionQuality] = 0.95
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, pixels, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? out as Data : nil
    }

    private func finish(_ data: Data?) {
        capturing = false
        let done = completion
        completion = nil
        done?(data)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations found: [CLLocation]) {
        if let latest = found.last { location = latest }
        refreshCaption()
    }

    /// looks the place up again after moving a block or so, and the weather every quarter of an hour
    func refreshCaption() {
        guard let here = location, !lookingUp else { return }
        let moved = placedAt.map { $0.distance(from: here) > 150 } ?? true
        let stale = weatherAt.map { Date().timeIntervalSince($0) > 900 } ?? true
        guard moved || stale else { return }
        lookingUp = true
        Task { @MainActor in
            if moved {
                if let found = await TravelLog.place(at: here.coordinate) {
                    self.place = found.name
                    self.region = found.region
                }
                self.placedAt = here
                self.placeLooked = true
            }
            if let now = await TravelLog.weather(at: here.coordinate, on: Date()) { self.weather = now }
            self.weatherAt = Date()
            self.weatherLooked = true
            self.lookingUp = false
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        locationAllowed = status == .authorizedWhenInUse || status == .authorizedAlways
        guard locationAllowed else { return }
        manager.startUpdatingLocation()
        // where the phone can't tell where it is, the frame stops saying the words are coming
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            guard self.location == nil else { return }
            self.placeLooked = true
            self.weatherLooked = true
        }
    }
}

/// writes where the phone is into the photo's metadata, the way the system camera does
private final class LocationStamp: NSObject, AVCapturePhotoFileDataRepresentationCustomizer {
    let location: CLLocation?
    init(location: CLLocation?) { self.location = location }

    func replacementMetadata(for photo: AVCapturePhoto) -> [String: Any]? {
        var metadata = photo.metadata
        // a fix older than ten minutes says where the phone was, not where the photo is
        guard let location, abs(location.timestamp.timeIntervalSinceNow) < 600 else { return metadata }
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.timeZone = TimeZone(identifier: "UTC")
        var gps: [String: Any] = [
            kCGImagePropertyGPSLatitude as String: abs(location.coordinate.latitude),
            kCGImagePropertyGPSLatitudeRef as String: location.coordinate.latitude >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude as String: abs(location.coordinate.longitude),
            kCGImagePropertyGPSLongitudeRef as String: location.coordinate.longitude >= 0 ? "E" : "W",
        ]
        utc.dateFormat = "yyyy:MM:dd"
        gps[kCGImagePropertyGPSDateStamp as String] = utc.string(from: location.timestamp)
        utc.dateFormat = "HH:mm:ss"
        gps[kCGImagePropertyGPSTimeStamp as String] = utc.string(from: location.timestamp)
        if location.verticalAccuracy >= 0 {
            gps[kCGImagePropertyGPSAltitude as String] = abs(location.altitude)
            gps[kCGImagePropertyGPSAltitudeRef as String] = location.altitude >= 0 ? 0 : 1
        }
        metadata[kCGImagePropertyGPSDictionary as String] = gps
        return metadata
    }
}

/// the live picture from the camera
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    /// the frame's corner radius and the width of its hairline, so the hairline can be drawn here
    var radius: CGFloat = 0
    var hairline: CGFloat = 0
    /// holds the picture still on the frame it was showing, as when the shutter has just been pressed
    var frozen = false
    /// changes when the session switches camera
    var camera = 0
    var device: AVCaptureDevice?
    var onAngle: (CGFloat) -> Void = { _ in }
    var hidden = false

    /// the video, and over it the frame's hairline of white just inside the edge. the hairline is
    /// overlay-blended with the picture, which swiftui's blend mode can't do over live video, so
    /// it is a layer of its own with a compositing filter.
    final class Surface: UIView {
        let video = AVCaptureVideoPreviewLayer()
        let edge = CALayer()
        var radius: CGFloat = 0 { didSet { setNeedsLayout() } }
        var hairline: CGFloat = 0 { didSet { setNeedsLayout() } }
        /// fades the picture out and back in
        var covered = false {
            didSet {
                guard covered != oldValue else { return }
                CATransaction.begin()
                CATransaction.setAnimationDuration(covered ? 0.07 : 0.12)
                video.opacity = covered ? 0 : 1
                CATransaction.commit()
                // over black the blended hairline disappears, so while the picture is away it is
                // drawn plainly, as a dim white ring that keeps the photo's outline on screen
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                edge.compositingFilter = covered ? nil : "overlayBlendMode"
                edge.borderColor = UIColor.white.withAlphaComponent(covered ? 0.22 : FrameMetrics.hairlineStrength).cgColor
                CATransaction.commit()
            }
        }
        var frozen = false { didSet { if frozen != oldValue { video.connection?.isEnabled = !frozen } } }
        /// the camera whose picture is showing. the system says how far each camera's picture has to
        /// be turned to sit upright on this screen, and the two cameras don't agree, so it is asked
        /// again for each
        var device: AVCaptureDevice? {
            didSet {
                guard device != oldValue else { return }
                watching = nil
                coordinator = device.map { AVCaptureDevice.RotationCoordinator(device: $0, previewLayer: video) }
                watching = coordinator?.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] _, _ in
                    DispatchQueue.main.async { self?.turnUpright() }
                }
                // the new camera's connection can turn up a moment after the switch
                for delay in [0.1, 0.3, 0.6, 1.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.turnUpright() }
                }
            }
        }
        private var coordinator: AVCaptureDevice.RotationCoordinator?
        private var watching: NSKeyValueObservation?
        var onAngle: (CGFloat) -> Void = { _ in }

        func turnUpright() {
            let angle = coordinator?.videoRotationAngleForHorizonLevelPreview ?? CameraModel.portrait
            onAngle(angle)
            if let connection = video.connection, connection.isVideoRotationAngleSupported(angle), connection.videoRotationAngle != angle {
                connection.videoRotationAngle = angle
            }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = UIColor(white: 0.11, alpha: 1)   // seen while the picture is away, between cameras
            video.videoGravity = .resizeAspectFill
            layer.addSublayer(video)
            // a border on a layer with the same smooth corners the photo is clipped to, so the line
            // runs exactly along the edge and its inside curve is concentric with it
            edge.cornerCurve = .continuous
            edge.borderColor = UIColor.white.withAlphaComponent(FrameMetrics.hairlineStrength).cgColor
            edge.compositingFilter = "overlayBlendMode"
            layer.addSublayer(edge)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video.frame = bounds
            turnUpright()
            edge.frame = bounds
            edge.borderWidth = hairline
            edge.cornerRadius = radius
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.video.session = session
        view.radius = radius
        view.hairline = hairline
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.radius = radius
        view.hairline = hairline
        view.frozen = frozen
        view.onAngle = onAngle
        view.covered = hidden
        view.device = device
        if context.coordinator.camera != camera {
            // the other camera's picture arrives on a new connection: turn that one upright too
            context.coordinator.camera = camera
            view.setNeedsLayout()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { view.setNeedsLayout() }
        }
    }

    final class Coordinator { var camera = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }
}
