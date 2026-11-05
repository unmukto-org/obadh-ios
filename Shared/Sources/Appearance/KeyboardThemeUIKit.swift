#if canImport(UIKit)
  import UIKit
  import ImageIO

  extension ThemeColor {
    var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }
  }

  extension KeyboardThemeComposition {
    /// The native keyboard material the art dissolves into, for in-app previews,
    /// which have no host-owned keyboard chrome. Using the measured colour keeps
    /// every preview's fade landing exactly where the keyboard's does.
    static var materialStandIn: UIColor {
      UIColor { traits in material(whiteInk: traits.userInterfaceStyle == .dark).uiColor }
    }
  }

  /// Artwork is content beneath the native glass layer, never a substitute material.
  @MainActor
  final class KeyboardThemeBackdropView: UIView {
    private let gradient = CAGradientLayer()
    private let artwork = CALayer()
    private let scrim = CALayer()
    private let materialBlendMask = CAGradientLayer()
    private var nativeSuggestionBandHeight: CGFloat = 0
    private var suggestionTop: CGFloat = 0
    private var keyFieldTop: CGFloat = 1
    /// The catalog preset being composed for the masked keyboard, and the
    /// geometry its current layers were composed for.
    private var composedPlan: KeyboardThemeComposition.Plan?
    private var composedGeometry: KeyboardThemeComposition.Geometry?
    /// The Illustrated scene to show, the drawing on screen, and the render in flight.
    private var sceneRequest: SceneKey.Request?
    private var sceneShown: (key: SceneKey, image: CGImage)?
    private var scenePending: SceneKey?
    private var sceneGeneration = 0
    /// Stops per ramp. A few linear stops change slope abruptly at each stop and
    /// the eye sees those corners as faint lines (Mach bands); a densely sampled
    /// eased curve keeps both the opacity and its rate of change continuous.
    static let rampSamples = 16
    private static var rampPositions: [Double] {
      (0...rampSamples).map { Double($0) / Double(rampSamples) }
    }
    /// Mask opacity at each stop: transparent where our view meets the system
    /// band (drawn by the host in native material; the extension can neither
    /// paint nor remove it, `+[UIKeyboardImpl shouldPadTopOfKeyboard]` checks
    /// only host state), easing in across our strip so the band reads as the top
    /// of one continuous fade, then easing out above the system dock. Only the
    /// locations move with layout, so these are built once. They sample
    /// `KeyboardThemeComposition.Geometry.maskAlpha`.
    static let maskAlphas: [CGFloat] = [0]
      + rampPositions.map { CGFloat(KeyboardThemeComposition.ease($0)) }
      + rampPositions.map { CGFloat(1 - KeyboardThemeComposition.ease($0)) }
    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      layer.addSublayer(gradient)
      layer.addSublayer(artwork)
      layer.addSublayer(scrim)
      gradient.startPoint = CGPoint(x: 0.5, y: 0)
      gradient.endPoint = CGPoint(x: 0.5, y: 1)
      artwork.contentsGravity = .resizeAspectFill
      artwork.masksToBounds = true
      artwork.minificationFilter = .linear
      artwork.magnificationFilter = .linear
      materialBlendMask.startPoint = CGPoint(x: 0.5, y: 0)
      materialBlendMask.endPoint = CGPoint(x: 0.5, y: 1)
      materialBlendMask.colors = Self.maskAlphas.map {
        UIColor.black.withAlphaComponent($0).cgColor
      }
    }
    required init?(coder: NSCoder) { fatalError("Unused") }
    override func layoutSubviews() {
      super.layoutSubviews()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      for item in [gradient, artwork, scrim] { item.frame = bounds }
      updateMaterialBlendMask()
      CATransaction.commit()
      renderSceneIfNeeded()
    }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      renderSceneIfNeeded()
    }
    /// Ease artwork in across our suggestion strip from the iOS-owned band
    /// above (native material we cannot paint), then return to the native
    /// material before the system-owned lower dock.
    func alignWithNativeSuggestionBand(height: CGFloat, keyFieldTop: CGFloat,
      suggestionTop: CGFloat = 0) {
      let nextHeight = max(0, height)
      let nextTop = max(0, suggestionTop)
      let nextKeyTop = max(nextTop + 1, keyFieldTop)
      guard layer.mask !== materialBlendMask
        || abs(nativeSuggestionBandHeight - nextHeight) >= 0.5
        || abs(self.suggestionTop - nextTop) >= 0.5
        || abs(self.keyFieldTop - nextKeyTop) >= 0.5 else { return }
      nativeSuggestionBandHeight = nextHeight
      self.suggestionTop = nextTop
      self.keyFieldTop = nextKeyTop
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      if layer.mask !== materialBlendMask { layer.mask = materialBlendMask }
      updateMaterialBlendMask()
      CATransaction.commit()
    }
    private var maskGeometry: KeyboardThemeComposition.Geometry {
      KeyboardThemeComposition.Geometry(height: Double(bounds.height),
        revealTop: Double(suggestionTop), revealFull: Double(keyFieldTop))
    }
    private func updateMaterialBlendMask() {
      if materialBlendMask.frame != bounds { materialBlendMask.frame = bounds }
      guard bounds.height > 0 else { return }
      let geometry = maskGeometry
      let positions = Self.rampPositions
      let reveal = geometry.revealFull - geometry.revealTop
      let fade = geometry.height - geometry.fadeStart
      let stops: [NSNumber] = ([0]
        + positions.map { geometry.revealTop + reveal * $0 }
        + positions.map { geometry.fadeStart + fade * $0 })
        .map { NSNumber(value: $0 / geometry.height) }
      if materialBlendMask.locations != stops { materialBlendMask.locations = stops }
      applyComposition()
    }
    /// Lay a catalog theme out for the masked keyboard (see
    /// `KeyboardThemeComposition`). Unmasked views, such as gallery cards, keep
    /// the catalog artwork as is.
    private func applyComposition() {
      guard let plan = composedPlan, layer.mask === materialBlendMask, bounds.height > 0 else { return }
      let geometry = maskGeometry
      guard geometry != composedGeometry else { return }
      composedGeometry = geometry
      let rows = plan.rows(in: geometry)
      if plan.columns.count == 1 {
        artwork.contents = nil
        artwork.isHidden = true
        gradient.isHidden = false
        gradient.colors = rows.map { $0[0].uiColor.cgColor }
        gradient.locations = (0..<rows.count).map { NSNumber(value: Double($0) / Double(rows.count - 1)) }
      } else {
        gradient.isHidden = true
        setGridArtwork(rows)
      }
    }
    /// Show a small colour grid stretched over the view with bilinear filtering,
    /// the outer sample centres on the view's edges.
    private func setGridArtwork(_ rows: [[ThemeColor]]) {
      let height = rows.count, width = rows.first?.count ?? 0
      guard width > 1, height > 1 else { return }
      let bytes = rows.flatMap { row in
        row.flatMap { color -> [UInt8] in
          [UInt8((color.red * 255).rounded()), UInt8((color.green * 255).rounded()),
           UInt8((color.blue * 255).rounded()), 255]
        }
      }
      guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return }
      artwork.contents = CGImage(
        width: width, height: height, bitsPerComponent: 8,
        bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
        decode: nil, shouldInterpolate: true, intent: .defaultIntent)
      artwork.contentsGravity = .resize
      let insetX = 0.5 / Double(width), insetY = 0.5 / Double(height)
      artwork.contentsRect = CGRect(x: insetX, y: insetY, width: 1 - 2 * insetX, height: 1 - 2 * insetY)
      artwork.isHidden = false
    }
    // MARK: Illustrated scenes

    /// Identifies one rendered drawing: scene, variant and pixel size.
    struct SceneKey: Hashable, Sendable {
      struct Request: Hashable, Sendable {
        let scene: IllustratedScene
        let night: Bool
      }
      let request: Request
      let width: Int
      let height: Int
      /// Pixels per point, in quarters.
      let scale: Int
      var bytes: Int { width * height * scale * scale / 16 * 4 }
    }
    private struct ImageBox: @unchecked Sendable { let image: CGImage? }
    private static let sceneQueue = DispatchQueue(label: "org.unmukto.obadh.scene-render", qos: .userInitiated)
    private static var sceneCache: [SceneKey: CGImage] = [:]
    private static var sceneOrder: [SceneKey] = []
    /// Enough for the keyboard plus a screenful of gallery cards.
    private static let sceneBudget = 20 * 1024 * 1024

    private static func store(_ image: CGImage, for key: SceneKey) {
      sceneCache[key] = image
      sceneOrder.removeAll { $0 == key }
      sceneOrder.append(key)
      while sceneOrder.count > 1, sceneOrder.reduce(0, { $0 + $1.bytes }) > sceneBudget {
        sceneCache[sceneOrder.removeFirst()] = nil
      }
    }

    /// Drop cached drawings, e.g. when the keyboard is put away.
    static func purgeSceneCache() {
      sceneCache.removeAll()
      sceneOrder.removeAll()
    }

    /// Draw the scene for the current size, off the main thread, unless the
    /// drawing on screen already fits. Height changes under 4 pt (the system
    /// nudging the keyboard) reuse the current drawing, stretched imperceptibly.
    private func renderSceneIfNeeded() {
      guard let request = sceneRequest, bounds.width > 1, bounds.height > 1 else { return }
      // Pixels on screen, including any transform (gallery cards are scaled down).
      let onScreen = window.map { convert(bounds, to: $0).width / bounds.width } ?? 1
      let scale = min(3, max(1, traitCollection.displayScale * onScreen))
      let key = SceneKey(request: request, width: Int(bounds.width.rounded()), height: Int(bounds.height.rounded()),
        scale: Int((scale * 4).rounded()))
      if let shown = sceneShown?.key, shown.request == request, shown.width == key.width,
        abs(shown.height - key.height) < 4, shown.scale >= key.scale { return }
      if let cached = Self.sceneCache[key] { showScene(cached, key: key); return }
      guard scenePending != key else { return }
      scenePending = key
      sceneGeneration += 1
      let generation = sceneGeneration
      let width = Double(bounds.width), height = Double(bounds.height), pixels = Double(key.scale) / 4
      Self.sceneQueue.async {
        let box = ImageBox(image: IllustrationRenderer.image(request.scene, night: request.night,
          width: width, height: height, scale: pixels))
        Task { @MainActor [weak self] in
          guard let image = box.image else { return }
          Self.store(image, for: key)
          guard let self, generation == self.sceneGeneration else { return }
          self.scenePending = nil
          self.showScene(image, key: key)
        }
      }
    }

    private func showScene(_ image: CGImage, key: SceneKey) {
      let first = sceneShown == nil || artwork.contents == nil
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      artwork.contents = image
      artwork.contentsGravity = .resize
      artwork.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
      artwork.opacity = 1
      artwork.isHidden = false
      CATransaction.commit()
      if first {
        // A short dissolve from the scene's own average colour.
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.22
        artwork.add(fade, forKey: "scene-in")
      }
      sceneShown = (key, image)
    }

    func display(preset: KeyboardThemePreset?, photo: CGImage?, palette: KeyboardThemePalette?,
      editingCrop: ThemePhotoCrop? = nil, editingBrightness: Double = 1) {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      defer { CATransaction.commit() }
      isHidden = palette == nil
      backgroundColor = editingCrop != nil ? .black
        : (preset.map { ThemeColor($0.palette[0]).uiColor } ?? .clear)
      gradient.isHidden = preset?.gradient.isEmpty != false || preset?.mesh.isEmpty == false
      gradient.colors = preset?.gradient.map { ThemeColor($0).uiColor.cgColor }
      gradient.locations = preset?.positions.map { NSNumber(value: $0) }
      artwork.contents = photo
      if let editingCrop, let photo {
        let rect = editingCrop.rectangle(imageWidth: Double(photo.width),
          imageHeight: Double(photo.height))
        artwork.contentsRect = CGRect(x: rect.x, y: rect.y, width: rect.width,
          height: rect.height)
        artwork.contentsGravity = .resize
        artwork.opacity = Float(min(1, max(0, editingBrightness)))
      } else {
        artwork.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        artwork.contentsGravity = .resizeAspectFill
        artwork.opacity = 1
      }
      if let mesh = preset?.mesh, !mesh.isEmpty {
        let side = Int(Double(mesh.count).squareRoot())
        if side * side == mesh.count {
          setGridArtwork((0..<side).map { row in
            mesh[(row * side)..<((row + 1) * side)].map(ThemeColor.init)
          })
        }
      }
      artwork.isHidden = artwork.contents == nil
      let composes = photo == nil && editingCrop == nil
        && (preset?.gradient.isEmpty == false || preset?.mesh.isEmpty == false)
      composedPlan = composes ? preset.flatMap { preset in
        palette.map { KeyboardThemeComposition.Plan(preset: preset, whiteInk: $0.prefersDark) }
      } : nil
      composedGeometry = nil
      applyComposition()
      if let scene = preset?.illustratedScene, photo == nil, editingCrop == nil, let palette {
        let request = SceneKey.Request(scene: scene, night: palette.prefersDark)
        sceneRequest = request
        gradient.isHidden = true
        backgroundColor = IllustratedSceneSampler.averageColor(scene, night: request.night).uiColor
        if let shown = sceneShown, shown.key.request == request {
          artwork.contents = shown.image
          artwork.contentsGravity = .resize
          artwork.isHidden = false
        } else {
          sceneShown = nil
          artwork.contents = nil
          artwork.isHidden = true
        }
        renderSceneIfNeeded()
      } else {
        sceneRequest = nil
        sceneShown = nil
        scenePending = nil
        sceneGeneration += 1
      }
      if let palette {
        scrim.backgroundColor =
          palette.surface.uiColor.withAlphaComponent(palette.backdropScrimOpacity).cgColor
      } else {
        scrim.backgroundColor = nil
      }
    }
  }

  enum KeyboardThemeImage {
    /// Bounded decode, EXIF orientation applied, with no full-resolution raster.
    static func decode(_ url: URL, maxSide: Int = 1280) -> CGImage? {
      guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
        let size = attributes[.size] as? NSNumber, size.int64Value <= 100_000_000,
        let source = CGImageSourceCreateWithURL(url as CFURL, nil),
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
        let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
        width.doubleValue > 0, height.doubleValue > 0,
        width.doubleValue * height.doubleValue <= 100_000_000
      else { return nil }
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxSide, kCGImageSourceShouldCacheImmediately: true,
      ]
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
  }
#endif
