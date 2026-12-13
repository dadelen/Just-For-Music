import AppKit
import CoreImage
import QuartzCore
import ScreenCaptureKit
import Vision
import XCTest
@testable import AppleMusicLyrics

@MainActor
final class FloatingLyricsWindowTests: XCTestCase {
    func testUnchangedAccessibilityOptionsReuseTheExistingMaterial() throws {
        _ = NSApplication.shared
        let surface = GlassSurface(clearGlass: true, adjustableOpacity: true)
        let before = Mirror(reflecting: surface).children.first { $0.label == "material" }?.value as? NSView
        guard let before else { throw XCTSkip("Reduced transparency uses an opaque backdrop") }
        let contentHost = surface.content.superview
        _ = surface.perform(NSSelectorFromString("rebuildMaterial"))
        _ = surface.perform(NSSelectorFromString("rebuildMaterial"))
        let after = Mirror(reflecting: surface).children.first { $0.label == "material" }?.value as? NSView
        XCTAssertTrue(after === before)
        XCTAssertTrue(surface.content.superview === contentHost)
        surface.backgroundOpacity = 0.5
        surface.backgroundOpacity = 0.5
        XCTAssertEqual(before.alphaValue, 0.5)
    }

    func testDefaultTransparencyIsFullyClearAndSavedValuesAreRespected() {
        let defaults = UserDefaults.standard
        let key = "floatingLyrics.glassTransparency"
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }
        defaults.removeObject(forKey: key)
        XCTAssertEqual(AppPreferences.floatingLyricsGlassTransparency, 1)
        for value in [0.0, 0.25, 0.5, 0.75, 1.0] {
            AppPreferences.floatingLyricsGlassTransparency = value
            XCTAssertEqual(AppPreferences.floatingLyricsGlassTransparency, value)
        }
    }

    func testOldVinylModesKeepTheirSizeAfterMigration() {
        let defaults = UserDefaults.standard
        let modeKey = AppPreferences.floatingLyricsModeKey
        let sizeKey = "floatingLyrics.vinylSize"
        let originalMode = defaults.object(forKey: modeKey)
        let originalSize = defaults.object(forKey: sizeKey)
        defer {
            defaults.set(originalMode, forKey: modeKey)
            defaults.set(originalSize, forKey: sizeKey)
        }

        for (legacy, size) in [("small", FloatingLyricsMode.defaultVinylSize),
                               ("large", FloatingLyricsMode.maximumVinylSize)] {
            defaults.set(legacy, forKey: modeKey)
            defaults.removeObject(forKey: sizeKey)
            XCTAssertEqual(AppPreferences.floatingLyricsVinylSize, size)
            AppPreferences.migrate()
            XCTAssertEqual(defaults.string(forKey: modeKey), "vinyl")
            XCTAssertEqual(AppPreferences.floatingLyricsVinylSize, size)
        }
    }

    func testResizeUsesNativeLimitsAndRemembersEachModeSeparately() throws {
        _ = NSApplication.shared
        let originalMode = AppPreferences.floatingLyricsMode
        let originalSize = AppPreferences.floatingLyricsVinylSize
        let originalMinimalSize = AppPreferences.floatingLyricsSize(for: .minimal)
        let originalLock = AppPreferences.floatingPositionLocked
        let originalFrames = AppPreferences.floatingLyricsFramesByDisplay
        let originalRelativePositions = AppPreferences.floatingLyricsRelativePositionsByDisplay
        let originalDisplay = AppPreferences.floatingLyricsLastDisplay
        defer {
            AppPreferences.floatingLyricsMode = originalMode
            AppPreferences.floatingLyricsVinylSize = originalSize
            AppPreferences.setFloatingLyricsSize(originalMinimalSize, for: .minimal)
            AppPreferences.floatingPositionLocked = originalLock
            AppPreferences.floatingLyricsFramesByDisplay = originalFrames
            AppPreferences.floatingLyricsRelativePositionsByDisplay = originalRelativePositions
            AppPreferences.floatingLyricsLastDisplay = originalDisplay
        }
        AppPreferences.floatingLyricsMode = .vinyl
        AppPreferences.floatingLyricsVinylSize = FloatingLyricsMode.minimumVinylSize
        AppPreferences.setFloatingLyricsSize(FloatingLyricsMode.minimalSize, for: .minimal)
        AppPreferences.floatingPositionLocked = false
        AppPreferences.floatingLyricsFramesByDisplay = [:]
        AppPreferences.floatingLyricsRelativePositionsByDisplay = [:]

        let controller = FloatingLyricsController()
        let fields = Mirror(reflecting: controller).children
        let panel = try XCTUnwrap(fields.first { $0.label == "panel" }?.value as? NSPanel)
        let canvas = try XCTUnwrap(fields.first { $0.label == "canvas" }?.value as? NSView)
        let lockButton = try XCTUnwrap(fields.first { $0.label == "lockButton" }?.value as? NSButton)
        let trackDetails = try XCTUnwrap(fields.first { $0.label == "trackDetails" }?.value as? NSView)
        XCTAssertTrue(trackDetails.isHidden)
        XCTAssertTrue(panel.styleMask.contains(.resizable))
        XCTAssertEqual(panel.frame.size, FloatingLyricsMode.minimumVinylSize)

        panel.setContentSize(NSSize(width: 1200, height: 600))
        let available = try XCTUnwrap(panel.screen ?? NSScreen.main).visibleFrame
        XCTAssertEqual(panel.frame.size, NSSize(width: min(1200, available.width), height: min(600, available.height)))
        panel.setContentSize(NSSize(width: 100, height: 100))
        XCTAssertEqual(panel.frame.size, FloatingLyricsMode.minimumVinylSize)

        let vinyl = try XCTUnwrap(fields.first { $0.label == "vinyl" }?.value as? NSView)
        for size in [FloatingLyricsMode.minimumVinylSize, NSSize(width: 1200, height: 260), NSSize(width: 640, height: 1000)] {
            panel.setContentSize(size)
            vinyl.layoutSubtreeIfNeeded()
            let record = try XCTUnwrap(vinyl.layer?.sublayers?.first { $0.animation(forKey: "rotation") != nil })
            XCTAssertEqual(record.bounds.width, record.bounds.height)
            XCTAssertGreaterThan(canvas.bounds.width, 0)
            XCTAssertGreaterThan(canvas.bounds.height, 0)
            XCTAssertFalse(canvas.frame.intersects(vinyl.frame))
            XCTAssertLessThanOrEqual(vinyl.frame.maxY, lockButton.frame.minY)
        }

        let custom = NSSize(width: 770, height: 340)
        panel.setContentSize(custom)
        XCTAssertEqual(canvas.frame.maxX, custom.width - 16, accuracy: 0.5)
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: panel))
        XCTAssertEqual(AppPreferences.floatingLyricsVinylSize, custom)

        AppPreferences.floatingLyricsMode = .minimal
        controller.applyPreferences()
        XCTAssertFalse(trackDetails.isHidden)
        XCTAssertTrue(panel.styleMask.contains(.resizable))
        XCTAssertEqual(panel.frame.size, FloatingLyricsMode.minimalSize)
        XCTAssertTrue(panel.isMovable)
        XCTAssertEqual(controller.sizeOptions(for: .minimal).minimum, FloatingLyricsMode.minimal.minimumSize)

        let compactSize = NSSize(width: 487.5, height: 321.5)
        lockButton.performClick(nil)
        controller.setSize(NSSize(width: compactSize.width, height: panel.frame.height), for: .minimal)
        XCTAssertEqual(panel.frame.height, FloatingLyricsMode.minimalSize.height)
        controller.setSize(compactSize, for: .minimal)
        XCTAssertEqual(panel.frame.width, compactSize.width, accuracy: 1)
        XCTAssertEqual(panel.frame.height, compactSize.height, accuracy: 1)
        XCTAssertEqual(controller.sizeOptions(for: .minimal).size, panel.frame.size)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.styleMask.contains(.resizable))
        XCTAssertEqual(AppPreferences.floatingLyricsSize(for: .minimal), compactSize)
        XCTAssertEqual(AppPreferences.floatingLyricsVinylSize, custom)
        lockButton.performClick(nil)

        AppPreferences.floatingLyricsMode = .vinyl
        controller.applyPreferences()
        XCTAssertTrue(trackDetails.isHidden)
        lockButton.performClick(nil)
        XCTAssertTrue(AppPreferences.floatingPositionLocked)
        XCTAssertEqual(panel.frame.size, custom)
        XCTAssertFalse(panel.styleMask.contains(.resizable))
        XCTAssertFalse(panel.isMovable)
        XCTAssertTrue(panel.ignoresMouseEvents)

        AppPreferences.floatingPositionLocked = false
        controller.applyPositionLock()
        XCTAssertTrue(panel.styleMask.contains(.resizable))
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertEqual(panel.frame.size, custom)
        XCTAssertEqual(panel.contentMaxSize, try XCTUnwrap(panel.screen ?? NSScreen.main).visibleFrame.size)

        AppPreferences.floatingLyricsMode = .minimal
        controller.applyPreferences()
        XCTAssertEqual(panel.frame.width, compactSize.width, accuracy: 1)
        XCTAssertEqual(panel.frame.height, compactSize.height, accuracy: 1)
        controller.savePendingPosition()
        let restored = FloatingLyricsController()
        let restoredSize = restored.sizeOptions(for: .minimal).size
        XCTAssertEqual(restoredSize.width, compactSize.width, accuracy: 1)
        XCTAssertEqual(restoredSize.height, compactSize.height, accuracy: 1)
    }

    func testGlassTransparencyFadesOnlyTheFloatingBackdrop() throws {
        _ = NSApplication.shared
        let originalTransparency = AppPreferences.floatingLyricsGlassTransparency
        let shadowKey = AppPreferences.floatingLyricsShadowKey
        let originalShadow = UserDefaults.standard.object(forKey: shadowKey)
        defer {
            AppPreferences.floatingLyricsGlassTransparency = originalTransparency
            UserDefaults.standard.set(originalShadow, forKey: shadowKey)
        }
        UserDefaults.standard.set(true, forKey: shadowKey)
        AppPreferences.floatingLyricsGlassTransparency = 0.6

        let controller = FloatingLyricsController()
        let panel = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "panel" }?.value as? NSPanel)
        let surface = try XCTUnwrap(panel.contentView as? GlassSurface)
        XCTAssertEqual(surface.content.alphaValue, 1)
        XCTAssertEqual(panel.alphaValue, 1)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            XCTAssertEqual(surface.subviews, [surface.content])
            XCTAssertEqual(surface.layer?.backgroundColor?.alpha, 1)
            controller.setGlassTransparency(1)
            XCTAssertTrue(panel.hasShadow)
            return
        }

        let material = try XCTUnwrap(surface.subviews.first { $0 !== surface.content })
        XCTAssertEqual(material.alphaValue, 0.4, accuracy: 0.001)
        XCTAssertFalse(material.isHidden)
        let track = TrackInfo(title: "Test", artist: "", album: "", duration: 30, position: 0, state: .paused)
        let lines = [
            LyricLine(time: 0, text: "Current"),
            LyricLine(time: 5, text: "Next", translation: "下一句"),
            LyricLine(time: 10, text: "Later")
        ]
        let lyrics = LyricsDocument(lines: lines, plainText: nil, source: "test", isSynced: true, wordTiming: .none)
        controller.apply(status: .showing(track: track, lyrics: lyrics, currentLine: "Current"))
        let fields = Mirror(reflecting: controller).children
        let canvas = try XCTUnwrap(fields.first { $0.label == "canvas" }?.value as? NSView)
        let hiddenLayers = try XCTUnwrap(Mirror(reflecting: canvas).children.first { $0.label == "karaokeLayers" }?.value as? [CALayer])
        XCTAssertTrue(hiddenLayers.isEmpty)
        controller.setVisible(true, animated: false)
        defer { controller.setVisible(false, animated: false) }
        let lineLayers = try XCTUnwrap(Mirror(reflecting: canvas).children.first { $0.label == "karaokeLayers" }?.value as? [CALayer])
        let currentLine = try XCTUnwrap(lineLayers.first)
        let nextLine = try XCTUnwrap(lineLayers.dropFirst().first)
        let laterLine = try XCTUnwrap(lineLayers.last)
        let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let adjacentBlur = increasedContrast ? 0.0 : 0.4
        let contextOpacity = nextLine.opacity
        func blurRadius(on layer: CALayer) -> Double {
            let filter = layer.filters?.first as? CIFilter
            return (filter?.value(forKey: kCIInputRadiusKey) as? NSNumber)?.doubleValue ?? 0
        }
        XCTAssertEqual(blurRadius(on: nextLine), adjacentBlur, accuracy: 0.001)
        XCTAssertEqual(blurRadius(on: laterLine), increasedContrast ? 0 : 0.825, accuracy: 0.001)
        XCTAssertTrue(panel.hasShadow)
        controller.setGlassTransparency(0.95)
        XCTAssertEqual(material.alphaValue, 0.05, accuracy: 0.001)
        XCTAssertEqual(blurRadius(on: nextLine), adjacentBlur, accuracy: 0.001)
        XCTAssertFalse(panel.hasShadow)

        controller.setGlassTransparency(1)
        XCTAssertTrue(material.isHidden)
        XCTAssertFalse(surface.content.isHidden)
        XCTAssertTrue(canvas.layerUsesCoreImageFilters)
        XCTAssertEqual(blurRadius(on: nextLine), adjacentBlur, accuracy: 0.001)
        XCTAssertEqual(nextLine.opacity, contextOpacity)
        XCTAssertLessThan(nextLine.opacity, currentLine.opacity)
        XCTAssertEqual(blurRadius(on: currentLine), 0)
        XCTAssertFalse(panel.hasShadow)

        controller.setGlassTransparency(0)
        XCTAssertFalse(material.isHidden)
        XCTAssertTrue(canvas.layerUsesCoreImageFilters)
        XCTAssertEqual(material.alphaValue, 1)
        XCTAssertEqual(blurRadius(on: nextLine), adjacentBlur, accuracy: 0.001)
        XCTAssertEqual(blurRadius(on: currentLine), 0)
        XCTAssertTrue(panel.hasShadow)

        let mask = try XCTUnwrap(canvas.layer?.mask as? CAGradientLayer)
        let originalLocations = mask.locations
        for opacity in [0.0, 0.25, 0.5, 0.75, 1.0] {
            controller.setGlassTransparency(1 - opacity)
            XCTAssertEqual(material.alphaValue, opacity, accuracy: 0.001)
            XCTAssertEqual(panel.alphaValue, 1)
            XCTAssertEqual(surface.content.alphaValue, 1)
            XCTAssertEqual(currentLine.opacity, 1)
            XCTAssertEqual(nextLine.opacity, contextOpacity)
            XCTAssertEqual(blurRadius(on: nextLine), adjacentBlur, accuracy: 0.001)
            XCTAssertEqual(mask.locations, originalLocations)
            let colors = try XCTUnwrap(mask.colors as? [CGColor])
            XCTAssertEqual(colors.map(\.alpha), [0, 1, 1, 0])
        }
        controller.setGlassTransparency(0)

        UserDefaults.standard.set(false, forKey: shadowKey)
        controller.updateBackdropAppearance()
        XCTAssertFalse(panel.hasShadow)
        XCTAssertEqual(material.alphaValue, 1)
        XCTAssertEqual(blurRadius(on: nextLine), adjacentBlur, accuracy: 0.001)
        UserDefaults.standard.set(true, forKey: shadowKey)
        controller.updateBackdropAppearance()
        XCTAssertTrue(panel.hasShadow)
    }

    func testManualVinylSizeAndPositionPersistAcrossWindowRecreation() throws {
        _ = NSApplication.shared
        let originalMode = AppPreferences.floatingLyricsMode
        let originalSize = AppPreferences.floatingLyricsVinylSize
        let originalFrames = AppPreferences.floatingLyricsFramesByDisplay
        let originalRelativePositions = AppPreferences.floatingLyricsRelativePositionsByDisplay
        let originalDisplay = AppPreferences.floatingLyricsLastDisplay
        let originalLock = AppPreferences.floatingPositionLocked
        defer {
            AppPreferences.floatingLyricsMode = originalMode
            AppPreferences.floatingLyricsVinylSize = originalSize
            AppPreferences.floatingLyricsFramesByDisplay = originalFrames
            AppPreferences.floatingLyricsRelativePositionsByDisplay = originalRelativePositions
            AppPreferences.floatingLyricsLastDisplay = originalDisplay
            AppPreferences.floatingPositionLocked = originalLock
        }
        AppPreferences.floatingLyricsMode = .vinyl
        AppPreferences.floatingLyricsFramesByDisplay = [:]
        AppPreferences.floatingLyricsRelativePositionsByDisplay = [:]
        AppPreferences.floatingPositionLocked = false
        let controller = FloatingLyricsController()
        let fields = Mirror(reflecting: controller).children
        let panel = try XCTUnwrap(fields.first { $0.label == "panel" }?.value as? NSPanel)
        let canvas = try XCTUnwrap(fields.first { $0.label == "canvas" }?.value as? NSView)
        let vinyl = try XCTUnwrap(fields.first { $0.label == "vinyl" }?.value as? NSView)
        let screen = try XCTUnwrap(panel.screen ?? NSScreen.main)
        let customSize = NSSize(width: min(1100, screen.visibleFrame.width), height: min(560, screen.visibleFrame.height))
        panel.setContentSize(customSize)
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: panel))
        let originalFrame = panel.frame
        XCTAssertGreaterThan(canvas.frame.width, 0)
        XCTAssertFalse(canvas.frame.intersects(vinyl.frame))
        controller.savePendingPosition()
        XCTAssertEqual(AppPreferences.floatingLyricsVinylSize, customSize)

        let restored = FloatingLyricsController()
        let restoredPanel = try XCTUnwrap(Mirror(reflecting: restored).children.first { $0.label == "panel" }?.value as? NSPanel)
        XCTAssertEqual(restoredPanel.frame, originalFrame)
    }

    func testFloatingVisibilityFadeKeepsWindowAlphaAtOne() async throws {
        _ = NSApplication.shared
        let controller = FloatingLyricsController()
        let panel = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "panel" }?.value as? NSPanel)
        defer { controller.setVisible(false, animated: false) }
        controller.setVisible(true)
        XCTAssertEqual(panel.alphaValue, 1)
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertEqual(panel.contentView?.alphaValue, 1)
        controller.setVisible(false)
        XCTAssertEqual(panel.alphaValue, 1)
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(panel.alphaValue, 1)
    }

    func testChangingFontSizePreservesTheActiveLineAndItsHighlight() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let fontScaleKey = "lyrics.fontScale"
        let originalFontScale = defaults.object(forKey: fontScaleKey)
        defer { defaults.set(originalFontScale, forKey: fontScaleKey) }
        AppPreferences.fontScale = 0.8

        let controller = FloatingLyricsController()
        let canvas = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "canvas" }?.value as? NSView)
        func lyricLayers() throws -> [CALayer] {
            try XCTUnwrap(Mirror(reflecting: canvas).children.first { $0.label == "karaokeLayers" }?.value as? [CALayer])
        }
        let track = TrackInfo(title: "Test", artist: "", album: "", duration: 30, position: 7, state: .paused)
        let lines = [LyricLine(time: 0, text: "Earlier"), LyricLine(time: 5, text: "Current", translation: "当前"),
                     LyricLine(time: 10, text: "Next")]
        let lyrics = LyricsDocument(lines: lines, plainText: nil, source: "test", isSynced: true, wordTiming: .none)
        controller.apply(status: .showing(track: track, lyrics: lyrics, currentLine: "Current"))
        controller.setVisible(true, animated: false)
        defer { controller.setVisible(false, animated: false) }
        let oldRowHeight = try lyricLayers()[1].bounds.height
        canvas.displayIfNeeded()

        let actions = SettingsActions()
        var previewedScales: [Double] = []
        actions.floatingLyricsFontSizeChanged = {
            previewedScales.append(AppPreferences.fontScale)
            controller.reloadLyricsFontSize()
        }
        actions.previewFloatingLyricsFontSize(0.95)
        actions.previewFloatingLyricsFontSize(1.15)
        let previewDeadline = Date().addingTimeInterval(0.5)
        while previewedScales.isEmpty, Date() < previewDeadline {
            RunLoop.main.run(mode: .eventTracking, before: previewDeadline)
        }
        XCTAssertEqual(previewedScales, [1.15])
        XCTAssertGreaterThan(try lyricLayers()[1].bounds.height, oldRowHeight)

        actions.previewFloatingLyricsFontSize(1.3)
        actions.flushFloatingLyricsFontSize()
        XCTAssertEqual(previewedScales, [1.15, 1.3])

        let layers = try lyricLayers()
        let current = layers[1]
        XCTAssertGreaterThan(current.bounds.height, oldRowHeight)
        XCTAssertFalse(current.isHidden)
        XCTAssertEqual(current.opacity, 1)
        XCTAssertLessThan(layers[0].opacity, current.opacity)
        XCTAssertLessThan(layers[2].opacity, current.opacity)
        XCTAssertNil(current.superlayer?.animation(forKey: "lineScroll"))
        let highlightPosition = Mirror(reflecting: current).children.first { $0.label == "lastProgressPosition" }?.value as? TimeInterval
        XCTAssertEqual(highlightPosition, track.position)
        XCTAssertFalse(canvas.needsDisplay)
    }

    func testCardWidthAndHeightScaleLyricsAndSupplementaryTextInBothModes() async throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let keys = [AppPreferences.floatingLyricsModeKey, "lyrics.fontScale", "floatingLyrics.vinylSize",
                    "floatingLyrics.minimalSize", "floatingLyrics.framesByDisplay", "floatingLyrics.lastDisplay"]
        let savedValues = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, savedValue) in zip(keys, savedValues) { defaults.set(savedValue, forKey: key) }
        }
        AppPreferences.fontScale = 1.1
        AppPreferences.floatingLyricsFramesByDisplay = [:]
        let controller = FloatingLyricsController()
        let canvas = try XCTUnwrap(Mirror(reflecting: controller).descendant("canvas") as? LyricsCanvasView)
        let track = TrackInfo(title: "Test", artist: "", album: "", duration: 30, position: 7, state: .paused)
        let lines = [LyricLine(time: 0, text: "Earlier"),
                     LyricLine(time: 5, text: "Current", translation: "当前", transliteration: "Kāna"),
                     LyricLine(time: 10, text: "Next")]
        let lyrics = LyricsDocument(lines: lines, plainText: nil, source: "test", isSynced: true, wordTiming: .none)

        func pointSizes() throws -> [CGFloat] {
            let rows = try XCTUnwrap(Mirror(reflecting: canvas).descendant("karaokeLayers") as? [CALayer])
            let current = Mirror(reflecting: rows[1])
            XCTAssertFalse(rows[1].isHidden)
            XCTAssertEqual(current.descendant("lastProgressPosition") as? TimeInterval, track.position)
            let upcoming = try XCTUnwrap(current.descendant("upcomingLayer") as? CALayer)
            let supplementary = try XCTUnwrap(current.descendant("supplementaryLayer") as? CALayer)
            let mainText = try XCTUnwrap(Mirror(reflecting: upcoming).descendant("storage") as? NSTextStorage)
            let secondaryText = try XCTUnwrap(Mirror(reflecting: supplementary).descendant("storage") as? NSTextStorage)
            return try [(mainText, 0), (secondaryText, 0), (secondaryText, secondaryText.length - 1)].map { text, index in
                try XCTUnwrap(text.attribute(.font, at: index, effectiveRange: nil) as? NSFont).pointSize
            }
        }

        func resize(_ size: NSSize, mode: FloatingLyricsMode) async throws -> [CGFloat] {
            controller.setSize(size, for: mode)
            try await Task.sleep(nanoseconds: 120_000_000)
            return try pointSizes()
        }

        for (mode, size) in [(FloatingLyricsMode.vinyl, FloatingLyricsMode.defaultVinylSize),
                             (.minimal, FloatingLyricsMode.minimalSize)] {
            AppPreferences.floatingLyricsMode = mode
            AppPreferences.setFloatingLyricsSize(size, for: mode)
            controller.applyPreferences()
            canvas.setSupplementaryLyrics(showTranslation: true, showTransliteration: true)
            canvas.update(track: track, lyrics: lyrics)
            let original = try pointSizes()
            let wider = NSSize(width: size.width + 100, height: size.height)
            let widened = try await resize(wider, mode: mode)
            let taller = NSSize(width: wider.width, height: wider.height + 100)
            let enlarged = try await resize(taller, mode: mode)
            let reduced = try await resize(mode.minimumSize, mode: mode)
            for index in original.indices {
                XCTAssertGreaterThan(widened[index], original[index])
                XCTAssertGreaterThan(enlarged[index], widened[index])
                XCTAssertLessThan(reduced[index], original[index])
            }
        }
        XCTAssertEqual(AppPreferences.fontScale, 1.1)
    }

    func testFloatingLyricsFollowNativeMenuBarAppearanceWhenSwitchingSongs() async throws {
        _ = NSApplication.shared
        let originalColor = AppPreferences.floatingLyricsTextColor
        defer { AppPreferences.floatingLyricsTextColor = originalColor }
        AppPreferences.floatingLyricsTextColor = nil

        let controller = FloatingLyricsController()
        let canvas = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "canvas" }?.value as? NSView)
        let menuBar = MenuBarController(floatingLyricsVisible: true)
        let fields = Mirror(reflecting: menuBar).children
        let lyricsItem = try XCTUnwrap(fields.first { $0.label == "statusItem" }?.value as? NSStatusItem)
        let toggleItem = try XCTUnwrap(fields.first { $0.label == "playbackStatusItem" }?.value as? NSStatusItem)
        let toggle = try XCTUnwrap(toggleItem.button)
        XCTAssertFalse(lyricsItem.isVisible)
        menuBar.onLyricsAppearanceChanged = { controller.setMenuBarAppearance($0) }
        defer { controller.setVisible(false, animated: false) }
        func showTrack(_ title: String) {
            let track = TrackInfo(title: title, artist: "", album: "", duration: 30, position: 1, state: .paused)
            let line = LyricLine(time: 0, text: title, translation: "译文")
            let lyrics = LyricsDocument(lines: [line], plainText: nil, source: "test", isSynced: true, wordTiming: .none)
            controller.apply(status: .showing(track: track, lyrics: lyrics, currentLine: line.text))
            if !controller.isVisible { controller.setVisible(true, animated: false) }
        }
        func textColors() throws -> [NSColor] {
            let rows = try XCTUnwrap(Mirror(reflecting: canvas).children.first { $0.label == "karaokeLayers" }?.value as? [CALayer])
            let row = try XCTUnwrap(rows.first)
            return try ["upcomingLayer", "supplementaryLayer"].map { label in
                let value = try XCTUnwrap(Mirror(reflecting: row).children.first { $0.label == label }?.value)
                let layer = try XCTUnwrap(value as? CALayer)
                let storage = try XCTUnwrap(Mirror(reflecting: layer).children.first { $0.label == "storage" }?.value as? NSTextStorage)
                return try XCTUnwrap(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
            }
        }

        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let appearances: [(NSAppearance.Name, NSAppearance, NSAppearance)] = [
            (.vibrantDark, dark, light),
            (.vibrantLight, light, dark)
        ]
        for (menuBarAppearance, cardAppearance, ambient) in appearances {
            toggle.appearance = try XCTUnwrap(NSAppearance(named: menuBarAppearance))
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            XCTAssertEqual(canvas.effectiveAppearance.name, cardAppearance.name)
            for title in ["First track", "Second track"] {
                ambient.performAsCurrentDrawingAppearance { showTrack(title) }
                let colors = try textColors()
                ambient.performAsCurrentDrawingAppearance {
                    for color in colors {
                        let brightness = color.usingColorSpace(.sRGB)?.redComponent ?? -1
                        if cardAppearance == dark { XCTAssertGreaterThan(brightness, 0.65) }
                        else { XCTAssertLessThan(brightness, 0.4) }
                    }
                }
            }
        }
    }

    func testOffscreenLyricRowsReleaseAndRegenerateTheirBitmaps() throws {
        _ = NSApplication.shared
        let controller = FloatingLyricsController()
        let canvas = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "canvas" }?.value as? NSView)
        let lines: [LyricLine] = (0..<60).map { index in
            let start = TimeInterval(index * 5)
            let text = "Line \(index + 1)"
            return LyricLine(
                time: start,
                text: text,
                words: [LyricWord(text: text, start: start, end: start + 4)],
                translation: "Translation \(index + 1)"
            )
        }
        let lyrics = LyricsDocument(lines: lines, plainText: nil, source: "test", isSynced: true, wordTiming: .exact)
        func show(at position: TimeInterval) {
            let track = TrackInfo(title: "Test", artist: "", album: "", duration: 300,
                                  position: position, state: .paused)
            controller.setVisible(false, animated: false)
            controller.apply(status: .showing(track: track, lyrics: lyrics, currentLine: "Line"))
            controller.setVisible(true, animated: false)
        }
        func contents(of row: CALayer, label: String) throws -> AnyObject? {
            let value = Mirror(reflecting: row).children.first { $0.label == label }?.value
            return (value as? CALayer)?.contents as AnyObject?
        }

        show(at: 0)
        defer { controller.setVisible(false, animated: false) }
        let rows = try XCTUnwrap(Mirror(reflecting: canvas).children.first { $0.label == "karaokeLayers" }?.value as? [CALayer])
        let nextRow = rows[1]
        XCTAssertNotNil(nextRow.superlayer)
        XCTAssertNil(rows[48].superlayer)
        XCTAssertNotNil(try contents(of: nextRow, label: "upcomingLayer"))
        XCTAssertNotNil(try contents(of: nextRow, label: "supplementaryLayer"))

        // The row adjacent to the previous active row is intentionally kept for
        // one transition; the next state update moves it outside the window.
        show(at: 240)
        show(at: 245)
        XCTAssertNil(nextRow.superlayer)
        XCTAssertNotNil(rows[48].superlayer)
        XCTAssertNil(try contents(of: nextRow, label: "upcomingLayer"))
        XCTAssertNil(try contents(of: nextRow, label: "supplementaryLayer"))

        show(at: 0)
        XCTAssertNotNil(nextRow.superlayer)
        XCTAssertNotNil(try contents(of: nextRow, label: "upcomingLayer"))
        XCTAssertNotNil(try contents(of: nextRow, label: "supplementaryLayer"))
    }

    func testKaraokeKeepsGradientOnlyOnThePartialGlyphAndRestoresItAfterSeeking() throws {
        _ = NSApplication.shared
        let controller = FloatingLyricsController()
        let canvas = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "canvas" }?.value as? NSView)
        let line = LyricLine(time: 1, text: "AB", words: [
            .init(text: "A", start: 1, end: 2),
            .init(text: "B", start: 2, end: 3)
        ])
        let next = LyricLine(time: 6, text: "CD", words: [
            .init(text: "C", start: 6, end: 7),
            .init(text: "D", start: 7, end: 8)
        ])
        let lyrics = LyricsDocument(lines: [line, next], plainText: nil, source: "test", isSynced: true, wordTiming: .exact)
        func track(at position: TimeInterval) -> TrackInfo {
            TrackInfo(title: "Test", artist: "", album: "", duration: 10, position: position, state: .paused)
        }
        func show(at position: TimeInterval) {
            // Showing renders the latest sample even when the test window is occluded.
            controller.setVisible(false, animated: false)
            controller.apply(status: .showing(track: track(at: position), lyrics: lyrics, currentLine: line.text))
            controller.setVisible(true, animated: false)
        }
        show(at: 1.5)
        defer { controller.setVisible(false, animated: false) }

        let rows = try XCTUnwrap(Mirror(reflecting: canvas).children.first { $0.label == "karaokeLayers" }?.value as? [CALayer])
        let units = try XCTUnwrap(rows.first?.sublayers)
        let nextRow = try XCTUnwrap(rows.last)
        XCTAssertEqual(nextRow.sublayers?.count, 1)
        XCTAssertNil(nextRow.sublayers?.first?.sublayers)
        let glyphs = try units.map { try XCTUnwrap($0.sublayers?.last) }
        XCTAssertEqual(glyphs.count, 2)
        XCTAssertEqual(glyphs.map(\.isHidden), [false, true])
        XCTAssertEqual(glyphs.map { $0.mask != nil }, [true, false])

        show(at: 2.5)
        XCTAssertEqual(glyphs.map(\.isHidden), [false, false])
        XCTAssertEqual(glyphs.map { $0.mask != nil }, [false, true])

        show(at: 4)
        XCTAssertEqual(glyphs.map(\.isHidden), [false, false])
        XCTAssertTrue(glyphs.allSatisfy { $0.mask == nil })

        show(at: 1.5)
        XCTAssertEqual(glyphs.map(\.isHidden), [false, true])
        XCTAssertEqual(glyphs.map { $0.mask != nil }, [true, false])

        show(at: 6.5)
        let nextGlyphs = try XCTUnwrap(nextRow.sublayers).map { try XCTUnwrap($0.sublayers?.last) }
        XCTAssertEqual(nextGlyphs.map { $0.mask != nil }, [true, false])
        show(at: 1.5)
        XCTAssertEqual(nextRow.sublayers?.count, 1)
        XCTAssertNil(nextRow.sublayers?.first?.sublayers)
    }

    func testKaraokeReversesOverlappingGlyphTimingsAcrossExactBoundaries() throws {
        _ = NSApplication.shared
        let controller = FloatingLyricsController()
        defer { controller.setVisible(false, animated: false) }
        let canvas = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "canvas" }?.value as? NSView)
        let line = LyricLine(time: 1, text: "ABC", words: [
            .init(text: "A", start: 1, end: 3),
            .init(text: "B", start: 2, end: 2.004),
            .init(text: "C", start: 1.5, end: 2.5)
        ])
        let lyrics = LyricsDocument(lines: [line], plainText: nil, source: "test", isSynced: true, wordTiming: .exact)
        func show(at position: TimeInterval) {
            let track = TrackInfo(title: "Test", artist: "", album: "", duration: 10, position: position, state: .paused)
            controller.setVisible(false, animated: false)
            controller.apply(status: .showing(track: track, lyrics: lyrics, currentLine: line.text))
            controller.setVisible(true, animated: false)
        }

        show(at: 1)
        let rows = try XCTUnwrap(Mirror(reflecting: canvas).children.first { $0.label == "karaokeLayers" }?.value as? [CALayer])
        let units = try XCTUnwrap(rows.first?.sublayers)
        let glyphs = try units.map { try XCTUnwrap($0.sublayers?.last) }
        func assertState(at position: TimeInterval, partial: [Bool], hidden: [Bool], lifted: [Bool],
                         file: StaticString = #filePath, line: UInt = #line) {
            show(at: position)
            XCTAssertEqual(glyphs.map { $0.mask != nil }, partial, file: file, line: line)
            XCTAssertEqual(glyphs.map(\.isHidden), hidden, file: file, line: line)
            XCTAssertEqual(units.map { $0.transform.m42 < 0 }, lifted, file: file, line: line)
        }

        assertState(at: 1, partial: [false, false, false], hidden: [true, true, true], lifted: [true, false, false])
        assertState(at: 2, partial: [true, false, true], hidden: [false, true, false], lifted: [true, true, true])
        assertState(at: 2.007, partial: [true, true, true], hidden: [false, false, false], lifted: [true, true, true])
        assertState(at: 2 + 0.01, partial: [true, false, true], hidden: [false, false, false], lifted: [true, true, true])
        assertState(at: 4, partial: [false, false, false], hidden: [false, false, false], lifted: [true, true, true])
        assertState(at: 2.007, partial: [true, true, true], hidden: [false, false, false], lifted: [true, true, true])
        assertState(at: 1.25, partial: [true, false, false], hidden: [false, true, true], lifted: [true, false, false])
        assertState(at: 0.5, partial: [false, false, false], hidden: [true, true, true], lifted: [false, false, false])
    }

    func testFloatingLyricsKeepsShortPausesQuietAndShowsOnlyTheActiveLongGap() throws {
        _ = NSApplication.shared
        let controller = FloatingLyricsController()
        defer { controller.setVisible(false, animated: false) }
        let canvas = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "canvas" }?.value as? NSView)
        let lines = [
            LyricLine(time: 0, text: "First line", confirmedEnd: 2),
            LyricLine(time: 4, text: "Second line", confirmedEnd: 6),
            LyricLine(time: 10, text: "Third line", confirmedEnd: 12)
        ]
        let lyrics = LyricsDocument(lines: lines, plainText: nil, source: "test", isSynced: true, wordTiming: .none)
            .addingGaps(duration: 16)
        func show(at position: TimeInterval) {
            let track = TrackInfo(title: "Test", artist: "", album: "", duration: 16, position: position, state: .paused)
            controller.setVisible(false, animated: false)
            controller.apply(status: .showing(track: track, lyrics: lyrics, currentLine: ""))
            controller.setVisible(true, animated: false)
        }
        func scrollIndex() -> Int? {
            Mirror(reflecting: canvas).children.first { $0.label == "visualScrollIndex" }?.value as? Int
        }

        show(at: 1)
        let fields = Mirror(reflecting: canvas).children
        let rows = try XCTUnwrap(fields.first { $0.label == "karaokeLayers" }?.value as? [CALayer])
        let heights = try XCTUnwrap(fields.first { $0.label == "lineHeights" }?.value as? [CGFloat])
        XCTAssertLessThan(heights[1], heights[3])
        XCTAssertLessThan(heights[3], heights[2])
        let gapRows = [rows[1], rows[3], rows[5]]
        XCTAssertTrue(gapRows.allSatisfy(\.isHidden))
        XCTAssertEqual(scrollIndex(), 0)

        show(at: 3)
        XCTAssertTrue(gapRows.allSatisfy(\.isHidden))
        XCTAssertEqual(scrollIndex(), 0)
        XCTAssertNil(rows[0].filters)

        show(at: 7)
        XCTAssertEqual(gapRows.map(\.isHidden), [true, false, true])
        XCTAssertEqual(scrollIndex(), 3)

        show(at: 10.5)
        XCTAssertTrue(gapRows.allSatisfy(\.isHidden))
        XCTAssertEqual(scrollIndex(), 4)
        let content = try XCTUnwrap(rows[4].superlayer)
        let finalLyricY = content.bounds.origin.y

        show(at: 13)
        XCTAssertEqual(gapRows.map(\.isHidden), [true, true, false])
        XCTAssertEqual(content.bounds.origin.y, finalLyricY, accuracy: 0.001)
        show(at: 16)
        XCTAssertTrue(gapRows.allSatisfy(\.isHidden))
        XCTAssertEqual(content.bounds.origin.y, finalLyricY, accuracy: 0.001)
    }

    private func browseToLastRow(in canvas: LyricsCanvasView) throws {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                          wheel1: -9000, wheel2: 0, wheel3: 0))
        canvas.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
    }

    private func browsingDocument() -> LyricsDocument {
        let lines = (0..<72).map { index in LyricLine(time: Double(index) * 5, text: "Lyric row \(index)") }
        return LyricsDocument(lines: lines, plainText: nil, source: "test", isSynced: true, wordTiming: .none)
    }

    private func browsingTrack(at row: Int) -> TrackInfo {
        TrackInfo(title: "Manual browse", artist: "", album: "", duration: 360,
                  position: Double(row) * 5 + 1, state: .paused)
    }

    func testLastLyricStopsScrollAndAllowsReversingDirection() async throws {
        _ = NSApplication.shared
        let previous = UserDefaults.standard.object(forKey: "lyrics.smoothScrolling")
        defer { UserDefaults.standard.set(previous, forKey: "lyrics.smoothScrolling") }
        AppPreferences.smoothScrolling = true

        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 360, height: 96))
        defer { canvas.setWindowVisible(false) }
        canvas.layoutSubtreeIfNeeded()
        canvas.setWindowVisible(true)
        let lyrics = browsingDocument()
        let last = lyrics.lines.count - 1
        canvas.update(track: browsingTrack(at: last - 1), lyrics: lyrics)
        let rows = try XCTUnwrap(Mirror(reflecting: canvas).descendant("karaokeLayers") as? [CALayer])
        let content = try XCTUnwrap(rows[last - 1].superlayer)
        let previousLyricY = content.bounds.origin.y

        canvas.update(track: browsingTrack(at: last), lyrics: lyrics)
        let finalLyricY = content.bounds.origin.y
        XCTAssertLessThan(finalLyricY, previousLyricY)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let spring = try XCTUnwrap(content.animation(forKey: "lineScroll") as? CASpringAnimation)
            XCTAssertGreaterThanOrEqual(spring.damping, 2 * sqrt(spring.mass * spring.stiffness),
                                        "The last lyric's spring must settle without going past the endpoint")
        }

        try browseToLastRow(in: canvas)
        try browseToLastRow(in: canvas)
        XCTAssertEqual(content.bounds.origin.y, finalLyricY, accuracy: 0.001)
        let timeout = ProcessInfo.processInfo.systemUptime + 1
        while Mirror(reflecting: canvas).descendant("isManualScrolling") as? Bool == true,
              ProcessInfo.processInfo.systemUptime < timeout {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(Mirror(reflecting: canvas).descendant("isManualScrolling") as? Bool, false)
        XCTAssertEqual(content.bounds.origin.y, finalLyricY, accuracy: 0.001)
        XCTAssertNil(content.animation(forKey: "lineScroll"))

        let reverse = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                            wheel1: 60, wheel2: 0, wheel3: 0))
        canvas.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: reverse)))
        XCTAssertGreaterThan(content.bounds.origin.y, finalLyricY)
    }

    func testLastLyricStaysAtTheBottomOnceFullyVisible() throws {
        _ = NSApplication.shared
        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 360, height: 220))
        canvas.layoutSubtreeIfNeeded()
        let lyrics = browsingDocument()
        let last = lyrics.lines.count - 1
        canvas.update(track: browsingTrack(at: last - 1), lyrics: lyrics)
        let rows = try XCTUnwrap(Mirror(reflecting: canvas).descendant("karaokeLayers") as? [CALayer])
        let content = try XCTUnwrap(rows[last].superlayer)
        let reachedY = content.bounds.origin.y

        canvas.update(track: browsingTrack(at: last), lyrics: lyrics)
        XCTAssertEqual(content.bounds.origin.y, reachedY, accuracy: 0.001)
        XCTAssertNil(content.animation(forKey: "lineScroll"))
        let textBottom = content.bounds.maxY - rows[last].frame.minY
        XCTAssertEqual(textBottom, canvas.bounds.height * 0.88, accuracy: 1)
    }

    func testOutroKeepsTheFinalHarmonyPhraseInPlaceForBothPlayers() throws {
        _ = NSApplication.shared
        let lead = LyricLine(time: 10, text: "Lead", words: [.init(text: "Lead", start: 10, end: 20)],
                             confirmedEnd: 20,
                             harmonies: [LyricHarmony(time: 15, words: [.init(text: "（Echo）", start: 15, end: 18)])])
        let lyrics = LyricsDocument(lines: [lead], plainText: nil, source: "Test", isSynced: true, wordTiming: .exact)
            .addingGaps(duration: 40)
        for source in [PlaybackSource.appleMusic, .netease] {
            for height: CGFloat in [96, 200] {
                let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 360, height: height))
                canvas.layoutSubtreeIfNeeded()
                func show(at time: TimeInterval) {
                    canvas.update(track: TrackInfo(title: "Test", artist: "", album: "", duration: 40,
                                                   position: time, state: .paused, source: source), lyrics: lyrics)
                }
                show(at: 16)
                let rows = try XCTUnwrap(Mirror(reflecting: canvas).descendant("karaokeLayers") as? [CALayer])
                let content = try XCTUnwrap(rows[1].superlayer)
                let phraseY = content.bounds.origin.y
                let harmonyBottom = content.bounds.maxY - rows[2].frame.minY
                XCTAssertLessThanOrEqual(harmonyBottom, height * 0.88 + 1)
                let leadTop = content.bounds.maxY - rows[1].frame.maxY
                XCTAssertGreaterThanOrEqual(leadTop, 0)
                show(at: 21)
                XCTAssertEqual(content.bounds.origin.y, phraseY, accuracy: 0.001)
                XCTAssertFalse(try XCTUnwrap(rows.last).isHidden)
                if height == 200 {
                    let cueBottom = content.bounds.maxY - (try XCTUnwrap(rows.last).frame.minY)
                    XCTAssertLessThanOrEqual(cueBottom, height * 0.88 + 1)
                }
                show(at: 40)
                XCTAssertEqual(content.bounds.origin.y, phraseY, accuracy: 0.001)
                XCTAssertTrue(try XCTUnwrap(rows.last).isHidden)
            }
        }
    }

    func testManualBrowseKeepsItsPlaceUntilReturningToTheLatestPlayingLine() async throws {
        _ = NSApplication.shared
        let previous = UserDefaults.standard.object(forKey: "lyrics.smoothScrolling")
        defer { UserDefaults.standard.set(previous, forKey: "lyrics.smoothScrolling") }
        AppPreferences.smoothScrolling = false

        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 360, height: 200))
        defer { canvas.setWindowVisible(false) }
        let lyrics = browsingDocument()
        canvas.setWindowVisible(true)
        canvas.update(track: browsingTrack(at: 3), lyrics: lyrics)
        let rows = try XCTUnwrap(Mirror(reflecting: canvas).descendant("karaokeLayers") as? [CALayer])
        let content = try XCTUnwrap(rows[3].superlayer)
        let expectedY = content.bounds.origin.y
        canvas.update(track: browsingTrack(at: 0), lyrics: lyrics)
        let initialY = content.bounds.origin.y
        XCTAssertNotEqual(initialY, expectedY)

        var seeks: [TimeInterval] = []
        canvas.onSeek = { seeks.append($0) }
        try browseToLastRow(in: canvas)
        let browsedY = content.bounds.origin.y
        XCTAssertGreaterThan(abs(initialY - browsedY), canvas.bounds.height * 3)
        canvas.update(track: browsingTrack(at: 3), lyrics: lyrics)
        XCTAssertEqual(content.bounds.origin.y, browsedY, accuracy: 1)

        // Exercise the real debounce/timer path while paused. A new player sample
        // has already arrived, so the return must use row 3 instead of row 0.
        let timeout = ProcessInfo.processInfo.systemUptime + 6
        while abs(content.bounds.origin.y - expectedY) > 1 && ProcessInfo.processInfo.systemUptime < timeout {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(content.bounds.origin.y, expectedY, accuracy: 1)
        XCTAssertTrue(content.sublayers?.contains(rows[3]) == true)
        XCTAssertFalse(rows[3].isHidden)
        XCTAssertNil(content.animation(forKey: "lineScroll"))
        XCTAssertTrue(seeks.isEmpty)
    }

    func testLongManualReturnShowsIntermediateLyricsAndCanBeInterrupted() throws {
        _ = NSApplication.shared
        let previous = UserDefaults.standard.object(forKey: "lyrics.smoothScrolling")
        defer { UserDefaults.standard.set(previous, forKey: "lyrics.smoothScrolling") }
        AppPreferences.smoothScrolling = true

        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 360, height: 200))
        defer { canvas.setWindowVisible(false) }
        canvas.layoutSubtreeIfNeeded()
        canvas.setWindowVisible(true)
        canvas.update(track: browsingTrack(at: 0), lyrics: browsingDocument())
        let rows = try XCTUnwrap(Mirror(reflecting: canvas).descendant("karaokeLayers") as? [CALayer])
        let content = try XCTUnwrap(rows.first?.superlayer)
        XCTAssertEqual(content.bounds.height, canvas.bounds.height)
        let target = content.bounds.origin.y
        try browseToLastRow(in: canvas)
        let start = content.bounds.origin.y
        XCTAssertGreaterThan(target - start, canvas.bounds.height * 3)
        canvas.resumeAfterManualScroll()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertEqual(content.bounds.origin.y, target, accuracy: 1)
            XCTAssertNil(content.animation(forKey: "lineScroll"))
            return
        }
        XCTAssertEqual(content.bounds.origin.y, start, accuracy: 1)
        let frameStart = CACurrentMediaTime()
        var previousY = start
        var sawIntermediateLyrics = false
        // Drive the display link's actual entry point. Even without a screen in CI,
        // these frames exercise row preparation, clipping and the paused player clock.
        for frame in 1...180 {
            canvas.updateLayerPresentation(at: frameStart + Double(frame) / 60)
            let y = content.bounds.origin.y
            XCTAssertGreaterThanOrEqual(y, previousY - 0.5)
            XCTAssertLessThanOrEqual(y, target + 0.5)
            if y > start + canvas.bounds.height && y < target - canvas.bounds.height {
                let visible = rows.filter {
                    $0.superlayer === content && !$0.isHidden && $0.opacity > 0
                        && $0.frame.intersects(content.bounds) && !($0.sublayers?.isEmpty ?? true)
                }
                XCTAssertFalse(visible.isEmpty, "The returning viewport must contain rendered lyric rows")
                sawIntermediateLyrics = true
            }
            previousY = y
        }
        XCTAssertTrue(sawIntermediateLyrics)
        XCTAssertEqual(content.bounds.origin.y, target, accuracy: 1)

        try browseToLastRow(in: canvas)
        canvas.resumeAfterManualScroll()
        let nextStart = CACurrentMediaTime()
        canvas.updateLayerPresentation(at: nextStart + 0.12)
        let inFlight = content.bounds.origin.y
        XCTAssertGreaterThan(inFlight, start + 1)
        XCTAssertLessThan(inFlight, target - 1)
        try browseToLastRow(in: canvas)
        let interruptedY = content.bounds.origin.y
        XCTAssertLessThan(interruptedY, inFlight)
        canvas.updateLayerPresentation(at: nextStart + 2)
        XCTAssertEqual(content.bounds.origin.y, interruptedY, accuracy: 1)
    }

    func testManualReturnRetargetsContinuouslyWhenTheSongAdvancesOneLine() throws {
        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            throw XCTSkip("The system disables the return animation")
        }
        let previous = UserDefaults.standard.object(forKey: "lyrics.smoothScrolling")
        defer { UserDefaults.standard.set(previous, forKey: "lyrics.smoothScrolling") }
        AppPreferences.smoothScrolling = true
        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 360, height: 200))
        defer { canvas.setWindowVisible(false) }
        let lyrics = browsingDocument()
        canvas.layoutSubtreeIfNeeded()
        canvas.setWindowVisible(true)
        canvas.update(track: browsingTrack(at: 1), lyrics: lyrics)
        let rows = try XCTUnwrap(Mirror(reflecting: canvas).descendant("karaokeLayers") as? [CALayer])
        let content = try XCTUnwrap(rows[1].superlayer)
        let nextLineY = content.bounds.origin.y
        canvas.update(track: browsingTrack(at: 0), lyrics: lyrics)
        let firstLineY = content.bounds.origin.y

        try browseToLastRow(in: canvas)
        let startY = content.bounds.origin.y
        canvas.update(track: TrackInfo(title: "Manual browse", artist: "", album: "", duration: 360,
                                       position: 4.75, state: .playing), lyrics: lyrics)
        let sampledAt = try XCTUnwrap(Mirror(reflecting: canvas).descendant("sampledAt") as? CFTimeInterval)
        canvas.resumeAfterManualScroll()

        // The production player clock crosses the 5-second timestamp during the return.
        let boundary = sampledAt + 0.25
        canvas.updateLayerPresentation(at: boundary - 0.001)
        let first = content.bounds.origin.y
        canvas.updateLayerPresentation(at: boundary - 0.00001)
        let before = content.bounds.origin.y
        XCTAssertGreaterThan(before, startY + 1)
        XCTAssertLessThan(before, nextLineY - 1)
        canvas.updateLayerPresentation(at: boundary + 0.00001)
        let after = content.bounds.origin.y
        XCTAssertEqual(after, before, accuracy: 0.5, "Changing the target row should not jump the viewport")
        canvas.updateLayerPresentation(at: boundary + 0.001)
        let last = content.bounds.origin.y
        XCTAssertGreaterThan(before - first, 0)
        XCTAssertEqual(last - after, before - first, accuracy: max(0.08, (before - first) * 0.15),
                       "The viewport should carry its velocity across a changing playback target")

        for frame in 1...120 { canvas.updateLayerPresentation(at: boundary + Double(frame) / 60) }
        XCTAssertNotEqual(firstLineY, nextLineY)
        XCTAssertEqual(content.bounds.origin.y, nextLineY, accuracy: 1)
        XCTAssertFalse(rows[1].isHidden)
    }

    func testLineTimedNetEaseHarmonyStaysVisibleWithTheLead() throws {
        _ = NSApplication.shared
        let payload = try JSONDecoder().decode(NetEaseLyricParser.Payload.self, from: Data(
            #"{ "code": 200, "lrc": { "lyric": "[00:01]Lead\n[00:01]（Echo）\n[00:04]Next" } }"#.utf8
        ))
        let lyrics = NetEaseLyricParser.document(payload, artworkURL: nil)
        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 360, height: 200))
        let track = TrackInfo(title: "Harmony", artist: "", album: "", duration: 8,
                              position: 2, state: .paused, source: .netease)
        canvas.update(track: track, lyrics: lyrics)
        let rows = try XCTUnwrap(Mirror(reflecting: canvas).descendant("karaokeLayers") as? [CALayer])
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map { $0.anchorPoint.x }, [1, 0, 0])
        XCTAssertEqual(rows[0].opacity, 1)
        XCTAssertEqual(rows[1].opacity, 1)
    }

    func testParenthesizedPartnerHarmonyRendersOnTheRight() throws {
        _ = NSApplication.shared
        let words = [LyricWord(text: "（回声）", start: 2, end: 4)]
        let lead = LyricLine(time: 1, text: "Partner", vocalRole: .partner)
        let harmony = LyricLine(time: 2, text: "（回声）", words: words, translation: "Echo", vocalRole: .partnerHarmony)
        let lyrics = LyricsDocument(lines: [lead, harmony], plainText: nil, source: "Test", isSynced: true,
                                    wordTiming: .exact)
        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 360, height: 200))
        canvas.update(track: TrackInfo(title: "Test", artist: "", album: "", duration: 5, position: 3,
                                           state: .paused), lyrics: lyrics)
        let rows = try XCTUnwrap(Mirror(reflecting: canvas).descendant("karaokeLayers") as? [CALayer])
        XCTAssertEqual(rows.map { $0.anchorPoint.x }, [1, 1])
        let glyph = try XCTUnwrap(rows[1].sublayers?.compactMap { $0.sublayers?.last }.first)
        XCTAssertGreaterThan(glyph.frame.minX, rows[1].bounds.width / 2)
    }

    func testHarmonyTailUsesTheSelectedPlayersFocusRule() throws {
        _ = NSApplication.shared
        let lead = LyricLine(time: 1, text: "Lead", words: [.init(text: "Lead", start: 1, end: 2)],
                             harmonies: [LyricHarmony(time: 1.5, words: [.init(text: "Echo", start: 1.5, end: 3)])])
        let lyrics = LyricsDocument(lines: [lead, LyricLine(time: 4, text: "Next")], plainText: nil,
                                    source: "Test", isSynced: true, wordTiming: .exact)
        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 360, height: 200))
        func show(at position: TimeInterval, source: PlaybackSource) {
            let track = TrackInfo(title: "Harmony", artist: "", album: "", duration: 8,
                                  position: position, state: .paused, source: source)
            canvas.update(track: track, lyrics: lyrics)
        }
        func focus() -> Int? {
            Mirror(reflecting: canvas).descendant("visualScrollIndex") as? Int
        }
        show(at: 1.75, source: .netease)
        XCTAssertEqual(focus(), 0)
        show(at: 2.6, source: .netease)
        XCTAssertEqual(focus(), 0)
        show(at: 4.1, source: .netease)
        XCTAssertEqual(focus(), 2)

        show(at: 1.75, source: .appleMusic)
        XCTAssertEqual(focus(), 0)
        show(at: 2.6, source: .appleMusic)
        XCTAssertEqual(focus(), 1)
        show(at: 4.1, source: .appleMusic)
        XCTAssertEqual(focus(), 2)
    }

    func testCanvasUsesCalibratedPositionAndRateFromTheOriginalSampleTime() {
        _ = NSApplication.shared
        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 360, height: 200))
        let lyrics = LyricsDocument(lines: [LyricLine(time: 0, text: "First"), LyricLine(time: 4.75, text: "Second")],
                                    plainText: nil, source: "Test", isSynced: true, wordTiming: .none)
        let now = CACurrentMediaTime()
        let track = TrackInfo(title: "Song", artist: "", album: "", duration: 10,
                              position: 0.5, state: .playing, source: .netease,
                              positionSampledAt: now - 4, positionRate: 1.12)
        canvas.update(track: track, lyrics: lyrics)
        XCTAssertEqual(Mirror(reflecting: canvas).descendant("activeIndex") as? Int, 1)

        // A confirmed backward seek supplies a new anchor and is still rendered.
        let sought = TrackInfo(title: "Song", artist: "", album: "", duration: 10,
                               position: 0.4, state: .playing, source: .netease, positionSampledAt: CACurrentMediaTime())
        canvas.update(track: sought, lyrics: lyrics)
        XCTAssertEqual(Mirror(reflecting: canvas).descendant("activeIndex") as? Int, 0)
    }

    func testFloatingLyricsReusesTheWakeTimerUntilPlaybackStops() throws {
        _ = NSApplication.shared
        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        defer { canvas.setWindowVisible(false) }
        let line = LyricLine(time: 20, text: "After the introduction")
        let lyrics = LyricsDocument(lines: [line], plainText: nil, source: "test",
                                    isSynced: true, wordTiming: .none)
        func track(at position: TimeInterval) -> TrackInfo {
            TrackInfo(title: "Test", artist: "", album: "", duration: 30, position: position, state: .playing)
        }
        func wakeTimer() -> Timer? {
            Mirror(reflecting: canvas).descendant("displayLinkResumeTimer") as? Timer
        }

        canvas.update(track: track(at: 0), lyrics: lyrics)
        canvas.setWindowVisible(true)
        let timer = try XCTUnwrap(wakeTimer())
        let originalFireDate = timer.fireDate
        canvas.update(track: track(at: 3), lyrics: lyrics)
        XCTAssertTrue(wakeTimer() === timer)
        XCTAssertLessThan(timer.fireDate, originalFireDate)

        canvas.showMessage("Stopped")
        XCTAssertNil(wakeTimer())
        XCTAssertFalse(timer.isValid)
    }

    func testKaraokePositionsVocalsOnOppositeSidesAndUpdatesBothDuringOverlap() throws {
        _ = NSApplication.shared
        let controller = FloatingLyricsController()
        defer { controller.setVisible(false, animated: false) }
        let fields = Mirror(reflecting: controller).children
        let canvas = try XCTUnwrap(fields.first { $0.label == "canvas" }?.value as? NSView)
        let panel = try XCTUnwrap(fields.first { $0.label == "panel" }?.value as? NSPanel)
        let lead = LyricLine(time: 1, text: "A", words: [.init(text: "A", start: 1, end: 5)],
                             harmonies: [LyricHarmony(time: 2, words: [.init(text: "（H）", start: 2, end: 3.5)])])
        let partner = LyricLine(time: 4, text: "B", words: [.init(text: "B", start: 4, end: 7)],
                                translation: "译文", vocalRole: .partner)
        let lyrics = LyricsDocument(lines: [lead, partner], plainText: nil, source: "test",
                                    isSynced: true, wordTiming: .exact)
        func show(at position: TimeInterval) {
            let track = TrackInfo(title: "Duet", artist: "", album: "", duration: 10, position: position, state: .paused)
            controller.setVisible(false, animated: false)
            controller.apply(status: .showing(track: track, lyrics: lyrics, currentLine: "A"))
            controller.setVisible(true, animated: false)
            canvas.layoutSubtreeIfNeeded()
        }
        func glyph(in row: CALayer) throws -> CALayer {
            try XCTUnwrap(row.sublayers?.compactMap { $0.sublayers?.last }.first)
        }

        show(at: 2.5)
        let rows = try XCTUnwrap(Mirror(reflecting: canvas).children.first { $0.label == "karaokeLayers" }?.value as? [CALayer])
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map { $0.anchorPoint.x }, [0, 1, 1])
        XCTAssertEqual(rows[0].opacity, 1)
        XCTAssertEqual(rows[1].opacity, 1)
        XCTAssertEqual(rows[1].sublayers?.count, 1)
        let leadGlyph = try glyph(in: rows[0])
        let harmonyGlyph = try glyph(in: rows[1])
        XCTAssertNotNil(leadGlyph.mask)
        XCTAssertNotNil(harmonyGlyph.mask)
        XCTAssertLessThan(leadGlyph.frame.minX, rows[0].bounds.width / 2)
        XCTAssertGreaterThan(harmonyGlyph.frame.minX, rows[1].bounds.width / 2)
        XCTAssertEqual(Mirror(reflecting: canvas).children.first { $0.label == "visualScrollIndex" }?.value as? Int, 0)

        show(at: 4.5)
        XCTAssertEqual(rows[0].opacity, 1)
        XCTAssertLessThan(rows[1].opacity, 1)
        XCTAssertEqual(rows[2].opacity, 1)
        XCTAssertNotNil(leadGlyph.mask)
        XCTAssertNotNil(try glyph(in: rows[2]).mask)
        XCTAssertNil(harmonyGlyph.mask)

        show(at: 2.5)
        var seekTarget: TimeInterval?
        controller.onSeek = { seekTarget = $0 }
        let container = try XCTUnwrap(rows[1].superlayer)
        let location = canvas.convert(
            NSPoint(x: rows[1].position.x - 10, y: container.bounds.maxY - rows[1].position.y),
            to: nil
        )
        func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                             windowNumber: panel.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try mouse(.leftMouseDown))
        canvas.mouseUp(with: try mouse(.leftMouseUp))
        XCTAssertEqual(seekTarget, 2)
    }

    func testLyricsRenderUprightInTheCompositedWindow() async throws {
        guard ProcessInfo.processInfo.environment["FLOATING_LYRICS_WINDOW_INTEGRATION"] == "1",
              #available(macOS 14.4, *) else {
            throw XCTSkip("Run on a Mac desktop with FLOATING_LYRICS_WINDOW_INTEGRATION=1.")
        }
        _ = NSApplication.shared
        let originalMode = AppPreferences.floatingLyricsMode
        defer { AppPreferences.floatingLyricsMode = originalMode }
        AppPreferences.floatingLyricsMode = .vinyl
        let controller = FloatingLyricsController()
        let panel = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "panel" }?.value as? NSPanel)
        panel.appearance = NSAppearance(named: .aqua)
        panel.center()
        let lines = ["FIRST LINE", "SECOND LINE", "THIRD LINE", "FOURTH LINE"].enumerated().map { index, text in
            let start = Double(index) * 5
            return LyricLine(time: start, text: text, words: [.init(text: text, start: start, end: start + 4)],
                             translation: "Translation \(index + 1)", vocalRole: index == 2 ? .partner : .lead)
        }
        let lyrics = LyricsDocument(lines: lines, plainText: nil, source: "test", isSynced: true, wordTiming: .exact)
        let track = TrackInfo(title: "Orientation probe", artist: "", album: "", duration: 30, position: 6, state: .paused)
        controller.apply(status: .showing(track: track, lyrics: lyrics, currentLine: lines[1].text))
        controller.setVisible(true, animated: false)
        defer { controller.setVisible(false, animated: false) }

        for transparency in [0.0, 0.25, 0.5, 0.75, 1.0] {
            controller.setGlassTransparency(transparency)
            try await Task.sleep(nanoseconds: 300_000_000)
            // Capture our own test window after the WindowServer composes it.
            let shareable = try await SCShareableContent.currentProcess
            let window = try XCTUnwrap(shareable.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
            let configuration = SCStreamConfiguration()
            configuration.width = Int(panel.frame.width * 2)
            configuration.height = Int(panel.frame.height * 2)
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration
            )
            let bitmap = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            bitmap.setFillColor(NSColor.white.cgColor)
            bitmap.fill(rect)
            bitmap.draw(image, in: rect)
            let request = VNRecognizeTextRequest()
            request.regionOfInterest = CGRect(x: 0.39, y: 0, width: 0.61, height: 1)
            try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.makeImage())).perform([request])
            let observations = (request.results ?? []).compactMap { observation -> (text: String, x: CGFloat)? in
                guard let text = observation.topCandidates(1).first?.string else { return nil }
                return (text.lowercased(), observation.boundingBox.midX)
            }
            let recognized = observations.map(\.text).joined(separator: " ")
            for expected in ["second line", "translation 2", "third line", "translation 3"] {
                XCTAssertTrue(recognized.contains(expected), "Transparency \(transparency), recognized \(recognized)")
            }
            for (left, right) in [("second line", "third line"), ("translation 2", "translation 3")] {
                let leftX = try XCTUnwrap(observations.first { $0.text.contains(left) }?.x)
                let rightX = try XCTUnwrap(observations.first { $0.text.contains(right) }?.x)
                XCTAssertLessThan(leftX, rightX)
            }
        }
    }

    func testWindowFocusRedrawsTrafficLightsAndOutlinesTransparentWindow() throws {
        _ = NSApplication.shared
        let controller = FloatingLyricsController()
        let fields = Mirror(reflecting: controller).children
        let panel = try XCTUnwrap(fields.first { $0.label == "panel" }?.value as? NSPanel)
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        let buttons = try ["closeButton", "lockButton", "modeButton"].map { name in
            try XCTUnwrap(fields.first { $0.label == name }?.value as? NSButton)
        }
        let surfaceLayer = try XCTUnwrap(panel.contentView?.layer)
        controller.setGlassTransparency(1)
        XCTAssertEqual(surfaceLayer.borderWidth, 0)

        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            buttons.forEach { $0.layer?.displayIfNeeded() }
            XCTAssertTrue(buttons.allSatisfy { $0.layer?.needsDisplay() == false })
            NotificationCenter.default.post(name: name, object: panel)
            XCTAssertTrue(buttons.allSatisfy { $0.layer?.needsDisplay() == true })
            let showsOutline = name == NSWindow.didBecomeKeyNotification
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            XCTAssertEqual(surfaceLayer.borderWidth, showsOutline ? 1 : 0)
        }

        controller.setGlassTransparency(0)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: panel)
        XCTAssertEqual(surfaceLayer.borderWidth, 0)
    }

    func testLockedFloatingWindowKeepsAllThreeButtonsAtTheirScreenPositions() throws {
        _ = NSApplication.shared
        let originalLock = AppPreferences.floatingPositionLocked
        defer { AppPreferences.floatingPositionLocked = originalLock }
        AppPreferences.floatingPositionLocked = false

        let controller = FloatingLyricsController()
        let fields = Mirror(reflecting: controller).children
        let panel = try XCTUnwrap(fields.first { $0.label == "panel" }?.value as? NSPanel)
        let buttons = try ["closeButton", "lockButton", "modeButton"].map { name in
            try XCTUnwrap(fields.first { $0.label == name }?.value as? NSButton)
        }
        func screenFrames() -> [NSRect] {
            buttons.map { $0.window!.convertToScreen($0.convert($0.bounds, to: nil)) }
        }

        controller.setVisible(true, animated: false)
        defer { controller.setVisible(false, animated: false) }
        let originalFrames = screenFrames()
        buttons[1].performClick(nil)
        let child = try XCTUnwrap(panel.childWindows?.first)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(child.ignoresMouseEvents)
        XCTAssertTrue(buttons.allSatisfy { $0.window === child })
        XCTAssertEqual(screenFrames(), originalFrames)

        buttons[0].performClick(nil)
        XCTAssertFalse(controller.isVisible)
        CATransaction.flush()
        let deadline = Date().addingTimeInterval(1)
        while (panel.isVisible || child.isVisible) && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(child.isVisible)
        controller.setVisible(true, animated: false)
        XCTAssertTrue(buttons.allSatisfy { $0.window === child })

        buttons[1].performClick(nil)
        XCTAssertFalse(AppPreferences.floatingPositionLocked)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertFalse(child.isVisible)
        XCTAssertTrue(buttons.allSatisfy { $0.window === panel })
        XCTAssertEqual(screenFrames(), originalFrames)
    }

    func testLockedVinylKeepsOnlyThePlaybackButtonInteractive() throws {
        _ = NSApplication.shared
        let originalMode = AppPreferences.floatingLyricsMode
        let originalLock = AppPreferences.floatingPositionLocked
        let originalSize = AppPreferences.floatingLyricsVinylSize
        defer {
            AppPreferences.floatingLyricsMode = originalMode
            AppPreferences.floatingPositionLocked = originalLock
            AppPreferences.floatingLyricsVinylSize = originalSize
        }
        AppPreferences.floatingLyricsMode = .vinyl
        AppPreferences.floatingPositionLocked = true
        AppPreferences.floatingLyricsVinylSize = FloatingLyricsMode.minimumVinylSize
        let controller = FloatingLyricsController()
        let fields = Mirror(reflecting: controller).children
        let panel = try XCTUnwrap(fields.first { $0.label == "panel" }?.value as? NSPanel)
        let vinyl = try XCTUnwrap(fields.first { $0.label == "vinyl" }?.value as? VinylPlayerView)
        let button = try XCTUnwrap(Mirror(reflecting: vinyl).children.first { $0.label == "tonearmButton" }?.value as? NSButton)
        let track = TrackInfo(title: "Test", artist: "", album: "", duration: 60, position: 2, state: .playing)
        controller.apply(status: .noLyrics(track))
        controller.setVisible(true, animated: false)
        defer { controller.setVisible(false, animated: false) }

        let child = try XCTUnwrap(button.window)
        XCTAssertTrue(child.parent === panel)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(child.ignoresMouseEvents)
        XCTAssertTrue(panel.frame.contains(child.frame))
        XCTAssertEqual(child.frame, panel.convertToScreen(vinyl.convert(vinyl.needleButtonFrame, to: nil)).integral)
        XCTAssertLessThan(child.frame.width, vinyl.frame.width)
        let pivot = try XCTUnwrap(Mirror(reflecting: vinyl).children.first { $0.label == "pivot" }?.value as? CAShapeLayer)
        let contentLayer = try XCTUnwrap(child.contentView?.layer)
        XCTAssertTrue(pivot.superlayer === contentLayer)
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: Int(child.frame.width), height: Int(child.frame.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        contentLayer.render(in: bitmap)
        let pixels = try XCTUnwrap(bitmap.data?.assumingMemoryBound(to: UInt8.self))
        let centerAlpha = Int(child.frame.height / 2) * bitmap.bytesPerRow + Int(child.frame.width / 2) * 4 + 3
        XCTAssertEqual(pixels[centerAlpha], 255)
        var presses = 0
        controller.onVinylTogglePlayPause = { presses += 1 }
        button.performClick(nil)
        XCTAssertEqual(presses, 1)

        AppPreferences.floatingLyricsMode = .minimal
        controller.applyPreferences()
        XCTAssertFalse(child.isVisible)
        XCTAssertTrue(button.window === panel)
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    func testLockedMinimalKeepsPlaybackControlsInteractive() throws {
        _ = NSApplication.shared
        let originalMode = AppPreferences.floatingLyricsMode
        let originalLock = AppPreferences.floatingPositionLocked
        let originalSize = AppPreferences.floatingLyricsSize(for: .minimal)
        defer {
            AppPreferences.floatingLyricsMode = originalMode
            AppPreferences.floatingPositionLocked = originalLock
            AppPreferences.setFloatingLyricsSize(originalSize, for: .minimal)
        }
        AppPreferences.floatingLyricsMode = .minimal
        AppPreferences.floatingPositionLocked = true
        AppPreferences.setFloatingLyricsSize(FloatingLyricsMode.minimal.minimumSize, for: .minimal)
        let controller = FloatingLyricsController()
        let fields = Mirror(reflecting: controller).children
        let panel = try XCTUnwrap(fields.first { $0.label == "panel" }?.value as? NSPanel)
        let canvas = try XCTUnwrap(fields.first { $0.label == "canvas" }?.value as? NSView)
        let controls = try XCTUnwrap(fields.first { $0.label == "controls" }?.value as? PlaybackControls)
        let controlFields = Mirror(reflecting: controls).children
        let playButton = try XCTUnwrap(controlFields.first { $0.label == "play" }?.value as? ActionButton)
        let prevButton = try XCTUnwrap(controlFields.first { $0.label == "previous" }?.value as? ActionButton)
        let nextButton = try XCTUnwrap(controlFields.first { $0.label == "next" }?.value as? ActionButton)

        let track = TrackInfo(title: "Minimal Test", artist: "Artist", album: "Album", duration: 180, position: 10, state: .playing)
        controller.apply(status: .noLyrics(track))
        controller.setVisible(true, animated: false)
        defer { controller.setVisible(false, animated: false) }

        let child = try XCTUnwrap(controls.window)
        XCTAssertTrue(child.parent === panel)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(child.ignoresMouseEvents)
        XCTAssertEqual(panel.frame.size, FloatingLyricsMode.minimal.minimumSize)
        XCTAssertTrue(panel.frame.contains(child.frame))
        XCTAssertGreaterThanOrEqual(canvas.frame.height, 70)
        XCTAssertFalse(panel.convertToScreen(canvas.convert(canvas.bounds, to: nil)).intersects(child.frame))

        var togglePresses = 0
        var prevPresses = 0
        var nextPresses = 0
        controller.onTogglePlayPause = { togglePresses += 1 }
        controller.onPreviousTrack = { prevPresses += 1 }
        controller.onNextTrack = { nextPresses += 1 }

        playButton.performClick(nil)
        XCTAssertEqual(togglePresses, 1)

        prevButton.performClick(nil)
        XCTAssertEqual(prevPresses, 1)

        nextButton.performClick(nil)
        XCTAssertEqual(nextPresses, 1)

        AppPreferences.floatingPositionLocked = false
        controller.applyPositionLock()
        XCTAssertFalse(child.isVisible)
        XCTAssertTrue(controls.window === panel)
        XCTAssertFalse(panel.ignoresMouseEvents)

        AppPreferences.floatingPositionLocked = true
        controller.applyPositionLock()
        XCTAssertTrue(child.isVisible)
        XCTAssertTrue(controls.window === child)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(child.ignoresMouseEvents)

        AppPreferences.floatingLyricsMode = .vinyl
        controller.applyPreferences()
        XCTAssertFalse(child.isVisible)
        XCTAssertTrue(controls.window === panel)
    }

    func testAlwaysOnTopSettingChangesBothTheFloatingWindowAndItsLockedControls() throws {
        _ = NSApplication.shared
        let originalLock = AppPreferences.floatingPositionLocked
        let originalAlwaysOnTop = AppPreferences.floatingLyricsShowOverFullScreen
        defer {
            AppPreferences.floatingPositionLocked = originalLock
            AppPreferences.floatingLyricsShowOverFullScreen = originalAlwaysOnTop
        }
        AppPreferences.floatingPositionLocked = true
        AppPreferences.floatingLyricsShowOverFullScreen = true

        let controller = FloatingLyricsController()
        let panel = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "panel" }?.value as? NSPanel)
        controller.setVisible(true, animated: false)
        defer { controller.setVisible(false, animated: false) }
        let controls = try XCTUnwrap(panel.childWindows?.first)
        XCTAssertEqual(panel.level, .floating)
        XCTAssertEqual(controls.level, .floating)
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllApplications))

        AppPreferences.floatingLyricsShowOverFullScreen = false
        controller.applyPreferences()
        XCTAssertEqual(panel.level, .normal)
        XCTAssertFalse(panel.isFloatingPanel)
        XCTAssertEqual(controls.level, .normal)
        XCTAssertFalse(panel.collectionBehavior.contains(.canJoinAllApplications))
        XCTAssertEqual(controls.collectionBehavior, panel.collectionBehavior)

        AppPreferences.floatingLyricsShowOverFullScreen = true
        controller.applyPreferences()
        XCTAssertEqual(panel.level, .floating)
        XCTAssertEqual(controls.level, .floating)
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllApplications))
    }

    func testMoveBurstSavesOnlyFinalPosition() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("Window positioning requires a screen") }
        let originalFrames = AppPreferences.floatingLyricsFramesByDisplay
        let originalRelativePositions = AppPreferences.floatingLyricsRelativePositionsByDisplay
        let originalDisplay = AppPreferences.floatingLyricsLastDisplay
        defer {
            AppPreferences.floatingLyricsFramesByDisplay = originalFrames
            AppPreferences.floatingLyricsRelativePositionsByDisplay = originalRelativePositions
            AppPreferences.floatingLyricsLastDisplay = originalDisplay
        }

        let controller = FloatingLyricsController()
        let panel = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "panel" }?.value as? NSPanel)
        let notification = Notification(name: NSWindow.didMoveNotification, object: panel)
        let origin = panel.frame.origin
        for dx in 1...120 {
            panel.setFrameOrigin(NSPoint(x: origin.x + CGFloat(dx) / 10, y: origin.y))
            controller.windowDidMove(notification)
        }
        XCTAssertEqual(AppPreferences.floatingLyricsFramesByDisplay, originalFrames)

        // Exercise the same flush path used on quit and window hide.
        controller.savePendingPosition()
        let display = try XCTUnwrap(AppPreferences.floatingLyricsLastDisplay)
        XCTAssertEqual(AppPreferences.floatingLyricsFramesByDisplay[display], NSStringFromRect(panel.frame))
    }

    func testKaraokePoolReusesProgressMaskAcrossSequentialSyllablesAndRestoresScrolledHistory() throws {
        _ = NSApplication.shared
        let controller = FloatingLyricsController()
        let canvas = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "canvas" }?.value as? NSView)
        let words = (0..<12).map { index in
            LyricWord(text: "字", start: 1 + TimeInterval(index), end: 2 + TimeInterval(index))
        }
        let sequentialLine = LyricLine(time: 1, text: String(repeating: "字", count: 12), words: words)
        let trailingLines = (1..<50).map { index in
            let start = TimeInterval(20 + index * 3)
            return LyricLine(time: start, text: "Line \(index)", words: [LyricWord(text: "Line \(index)", start: start, end: start + 2)])
        }
        let lyrics = LyricsDocument(lines: [sequentialLine] + trailingLines, plainText: nil, source: "test", isSynced: true, wordTiming: .exact)
        func show(at position: TimeInterval) {
            let track = TrackInfo(title: "Pool", artist: "", album: "", duration: 200, position: position, state: .paused)
            controller.setVisible(false, animated: false)
            controller.apply(status: .showing(track: track, lyrics: lyrics, currentLine: sequentialLine.text))
            controller.setVisible(true, animated: false)
        }
        defer { controller.setVisible(false, animated: false) }

        show(at: 1.5)
        let rows = try XCTUnwrap(Mirror(reflecting: canvas).children.first { $0.label == "karaokeLayers" }?.value as? [CALayer])
        let firstRow = try XCTUnwrap(rows.first)
        let units = try XCTUnwrap(firstRow.sublayers)
        let glyphs = try units.map { try XCTUnwrap($0.sublayers?.last) }
        let firstMask = try XCTUnwrap(glyphs[0].mask)

        show(at: 6.5)
        XCTAssertNil(glyphs[0].mask)
        XCTAssertTrue(glyphs[5].mask === firstMask)
        let pool = try XCTUnwrap(Mirror(reflecting: firstRow).children.first { $0.label == "maskPool" }?.value as? [CALayer])
        XCTAssertEqual(pool.count, 0)

        // Jump far forward so row 0 leaves the adjacent transition buffer and is discarded.
        show(at: 160)
        show(at: 163)
        XCTAssertNil(firstRow.superlayer)
        show(at: 24)
        XCTAssertNotNil(firstRow.superlayer)
        let rebuiltUnits = try XCTUnwrap(firstRow.sublayers)
        let rebuiltGlyphs = try rebuiltUnits.map { try XCTUnwrap($0.sublayers?.last) }
        XCTAssertTrue(rebuiltGlyphs.allSatisfy { !$0.isHidden && $0.mask == nil })
    }

    func testRepeatedPauseSkipsRenderingButSeekAndClockResetStillApply() throws {
        _ = NSApplication.shared
        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        let lyrics = LyricsDocument(lines: [LyricLine(time: 0, text: "First"), LyricLine(time: 3, text: "Second")],
                                    plainText: nil, source: "test", isSynced: true, wordTiming: .none)
        func update(time: TimeInterval, position: TimeInterval, canSeek: Bool = true) {
            let track = TrackInfo(title: "Test", artist: "", album: "", duration: 20, position: position,
                                  state: .paused, canSeek: canSeek, positionSampledAt: time)
            canvas.update(track: track, lyrics: lyrics)
        }
        func lastSample() -> TimeInterval? {
            Mirror(reflecting: canvas).descendant("sampledAt") as? TimeInterval
        }

        update(time: 10, position: 1)
        canvas.layoutSubtreeIfNeeded()
        update(time: 11, position: 1)
        XCTAssertEqual(lastSample(), 10)

        update(time: 12, position: 4)
        let fields = Mirror(reflecting: canvas)
        XCTAssertEqual(fields.descendant("visualActiveIndex") as? Int, 1)
        XCTAssertEqual(lastSample(), 12)

        update(time: 13, position: 4, canSeek: false)
        XCTAssertEqual(lastSample(), 13)
        canvas.resetPlaybackClock()
        update(time: 14, position: 4, canSeek: false)
        XCTAssertEqual(lastSample(), 14)
    }

    func testSteadyKaraokePlaybackUsesServerSideSweepWithoutDisplayLinkAndFreezesOnPause() throws {
        _ = NSApplication.shared
        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        defer { canvas.setWindowVisible(false) }
        let lyrics = LyricsDocument(
            lines: [
                LyricLine(time: 1, text: "Hello", words: [LyricWord(text: "Hello", start: 1, end: 3)]),
                LyricLine(time: 5, text: "World", words: [LyricWord(text: "World", start: 5, end: 7)])
            ],
            plainText: nil,
            source: "test",
            isSynced: true,
            wordTiming: .exact
        )
        let playingTrack = TrackInfo(title: "Test", artist: "", album: "", duration: 20, position: 1.2, state: .playing)
        canvas.setWindowVisible(true)
        canvas.update(track: playingTrack, lyrics: lyrics)

        let displayLinkObj = Mirror(reflecting: canvas).descendant("displayLink")
        if let link = displayLinkObj.flatMap({ Mirror(reflecting: $0).descendant("displayLink") as? NSObject }),
           let paused = link.value(forKey: "paused") as? Bool {
            XCTAssertTrue(paused)
        }
        XCTAssertNotNil(Mirror(reflecting: canvas).descendant("displayLinkResumeTimer") as? Timer)

        let rows = try XCTUnwrap(Mirror(reflecting: canvas).descendant("karaokeLayers") as? [CALayer])
        let firstGlyph = try XCTUnwrap(rows.first?.sublayers?.first?.sublayers?.last)
        let mask = try XCTUnwrap(firstGlyph.mask)
        let wipeLayer = try XCTUnwrap(mask.sublayers?.first)
        XCTAssertNotNil(wipeLayer.animation(forKey: "karaokeSweep"))

        let pausedTrack = TrackInfo(title: "Test", artist: "", album: "", duration: 20, position: 1.5, state: .paused)
        canvas.update(track: pausedTrack, lyrics: lyrics)
        XCTAssertNil(wipeLayer.animation(forKey: "karaokeSweep"))

        canvas.update(track: playingTrack, lyrics: lyrics)
        XCTAssertNotNil(wipeLayer.animation(forKey: "karaokeSweep"))
        canvas.setWindowVisible(false)
        XCTAssertNil(wipeLayer.animation(forKey: "karaokeSweep"))
    }

    func testRelativePositionPreservesPerDisplayLayoutAcrossReactivationAndDisplaySwitch() throws {
        let builtIn = FloatingLyricsDisplayScreen(
            id: "UUID-BUILTIN",
            legacyID: "1",
            visibleFrame: NSRect(x: 0, y: 40, width: 1512, height: 900)
        )
        let external = FloatingLyricsDisplayScreen(
            id: "UUID-EXTERNAL",
            legacyID: "2",
            visibleFrame: NSRect(x: 1512, y: 0, width: 2560, height: 1415)
        )
        let externalRescaled = FloatingLyricsDisplayScreen(
            id: "UUID-EXTERNAL",
            legacyID: "7",
            visibleFrame: NSRect(x: -1920, y: 0, width: 1920, height: 1055)
        )
        let brandNewDisplay = FloatingLyricsDisplayScreen(
            id: "UUID-OFFICE",
            legacyID: "9",
            visibleFrame: NSRect(x: 0, y: 25, width: 3440, height: 1390)
        )
        let windowSize = NSSize(width: 640, height: 260)
        let minimumSize = FloatingLyricsMode.minimumVinylSize

        // Display A (bottom-left) and Display B (top-right) each store their own relative position.
        let builtInPos = FloatingLyricsRelativePosition(x: 0.1, y: 0.15)
        let externalPos = FloatingLyricsRelativePosition(x: 0.9, y: 0.85)
        let saved: [String: FloatingLyricsRelativePosition] = [
            builtIn.id: builtInPos,
            external.id: externalPos
        ]

        // 1. Both displays connected, preferred is external -> placed at external's relative position.
        let onExternal = try XCTUnwrap(FloatingLyricsPlacementResolver.resolve(
            screens: [builtIn, external],
            preferredDisplayID: external.id,
            relativePositions: saved,
            legacyFrames: [:],
            fallbackPosition: nil,
            windowSize: windowSize,
            minimumSize: minimumSize
        ))
        XCTAssertEqual(onExternal.screenID, external.id)
        XCTAssertEqual(onExternal.relativePosition, externalPos)
        XCTAssertEqual(onExternal.frame, externalPos.resolvedFrame(size: windowSize, in: external.visibleFrame))

        // 2. External display disconnects -> falls back to built-in using built-in's own saved relative position.
        let whileDisconnected = try XCTUnwrap(FloatingLyricsPlacementResolver.resolve(
            screens: [builtIn],
            preferredDisplayID: external.id,
            relativePositions: saved,
            legacyFrames: [:],
            fallbackPosition: externalPos,
            windowSize: windowSize,
            minimumSize: minimumSize
        ))
        XCTAssertEqual(whileDisconnected.screenID, builtIn.id)
        XCTAssertEqual(whileDisconnected.relativePosition, builtInPos)
        XCTAssertEqual(whileDisconnected.frame, builtInPos.resolvedFrame(size: windowSize, in: builtIn.visibleFrame))

        // 3. External display reactivates with different coordinates, resolution, and CGDirectDisplayID ->
        //    returns to external at its exact saved relative position.
        let reactivated = try XCTUnwrap(FloatingLyricsPlacementResolver.resolve(
            screens: [builtIn, externalRescaled],
            preferredDisplayID: external.id,
            relativePositions: saved,
            legacyFrames: [:],
            fallbackPosition: builtInPos,
            windowSize: windowSize,
            minimumSize: minimumSize
        ))
        XCTAssertEqual(reactivated.screenID, externalRescaled.id)
        XCTAssertEqual(reactivated.relativePosition, externalPos)
        XCTAssertEqual(reactivated.frame, externalPos.resolvedFrame(size: windowSize, in: externalRescaled.visibleFrame))

        // 4. Switching to an unseen display inherits the active relative position instead of clamping old coordinates.
        let onNewDisplay = try XCTUnwrap(FloatingLyricsPlacementResolver.resolve(
            screens: [brandNewDisplay],
            preferredDisplayID: external.id,
            relativePositions: saved,
            legacyFrames: [:],
            fallbackPosition: externalPos,
            windowSize: windowSize,
            minimumSize: minimumSize
        ))
        XCTAssertEqual(onNewDisplay.screenID, brandNewDisplay.id)
        XCTAssertEqual(onNewDisplay.relativePosition, externalPos)
        XCTAssertEqual(onNewDisplay.frame, externalPos.resolvedFrame(size: windowSize, in: brandNewDisplay.visibleFrame))
    }

    func testLegacyDisplayFrameMigratesToRelativePosition() throws {
        let screen = FloatingLyricsDisplayScreen(
            id: "UUID-LEGACY",
            legacyID: "42",
            visibleFrame: NSRect(x: 0, y: 25, width: 1440, height: 875)
        )
        let oldFrame = NSRect(x: 720, y: 500, width: 640, height: 260)
        let resolved = try XCTUnwrap(FloatingLyricsPlacementResolver.resolve(
            screens: [screen],
            preferredDisplayID: "42",
            relativePositions: [:],
            legacyFrames: ["42": NSStringFromRect(oldFrame)],
            fallbackPosition: nil,
            windowSize: oldFrame.size,
            minimumSize: FloatingLyricsMode.minimumVinylSize
        ))
        XCTAssertEqual(resolved.screenID, screen.id)
        XCTAssertEqual(resolved.frame, oldFrame)
    }

    func testScreenParameterChangeRestoresSavedRelativePositionAndDiscardsTransientMove() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("Window positioning requires a screen") }
        let originalFrames = AppPreferences.floatingLyricsFramesByDisplay
        let originalRelativePositions = AppPreferences.floatingLyricsRelativePositionsByDisplay
        let originalDisplay = AppPreferences.floatingLyricsLastDisplay
        defer {
            AppPreferences.floatingLyricsFramesByDisplay = originalFrames
            AppPreferences.floatingLyricsRelativePositionsByDisplay = originalRelativePositions
            AppPreferences.floatingLyricsLastDisplay = originalDisplay
        }
        AppPreferences.floatingLyricsFramesByDisplay = [:]
        AppPreferences.floatingLyricsRelativePositionsByDisplay = [:]

        let controller = FloatingLyricsController()
        let panel = try XCTUnwrap(Mirror(reflecting: controller).children.first { $0.label == "panel" }?.value as? NSPanel)
        let savedPosition = FloatingLyricsRelativePosition(x: 0.85, y: 0.2)
        let displayID = FloatingLyricsController.displayID(for: screen)
        let targetFrame = savedPosition.resolvedFrame(size: panel.frame.size, in: screen.visibleFrame)
        panel.setFrameOrigin(targetFrame.origin)
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: panel))
        controller.savePendingPosition()
        XCTAssertEqual(AppPreferences.floatingLyricsLastDisplay, displayID)

        let expectedSavedFrame = panel.frame
        // Simulate WindowServer shifting the panel right before a display reactivation notification.
        panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX, y: screen.visibleFrame.minY))
        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: panel))
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)

        XCTAssertEqual(panel.frame.origin.x, expectedSavedFrame.origin.x, accuracy: 0.5)
        XCTAssertEqual(panel.frame.origin.y, expectedSavedFrame.origin.y, accuracy: 0.5)
        XCTAssertEqual(AppPreferences.floatingLyricsLastDisplay, displayID)
        let persisted = try XCTUnwrap(AppPreferences.floatingLyricsRelativePositionsByDisplay[displayID])
        XCTAssertEqual(persisted.x, savedPosition.x, accuracy: 0.01)
        XCTAssertEqual(persisted.y, savedPosition.y, accuracy: 0.01)
    }
}
