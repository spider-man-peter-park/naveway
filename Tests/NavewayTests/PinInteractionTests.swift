import AppKit
import CoreText
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Naveway

struct PinInteractionTests {
    @Test func doubleClickPreferenceCannotBeConfusedWithClosingTheCurrentPin() {
        #expect(PinDoubleClickAction.close.title != "Close Pin")
        #expect(PinDoubleClickAction.close.title == "Close on Double-Click")
        #expect(PinDoubleClickAction(rawValue: "close") == .close)
        #expect(PinDoubleClickAction.allCases.map(\.rawValue) == ["zoom", "thumbnail", "close", "none"])
    }

    func image() throws -> CGImage {
        let width = 600, height = 280
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 50, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ]
        for (line, y) in [("NAVEWAY PIN", 190), ("SECOND LINE", 60)] {
            context.textPosition = CGPoint(x: 25, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes)), context)
        }
        return try #require(context.makeImage())
    }

    @MainActor @Test func menuRecognitionStartsOnlyForOptedInImageContextClicks() async throws {
        let domain = "Naveway.MenuText.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        _ = NSApplication.shared
        let panel = PinPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 180),
                             styleMask: [.titled], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let source = NSImage(cgImage: try image(), size: NSSize(width: 300, height: 140))
        var reads = 0
        let pin = FloatingPin(media: .image(source), title: "Pin", defaults: defaults) { pixels in
            reads += 1
            return "\(pixels.width) × \(pixels.height) 文字 🐋"
        }
        panel.pin = pin
        pin.window = panel
        func click(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags = [], x: CGFloat = 60) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 60), modifierFlags: flags,
                                            timestamp: 1, windowNumber: panel.windowNumber, context: nil,
                                            eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let secondary = try click(.rightMouseDown)
        let control = try click(.leftMouseDown, flags: [.control])
        #expect(panel.isImageContextClick(secondary) && pin.prepareMenuText() == nil)
        defaults.set(false, forKey: PinAppearance.showsOCRButtonKey)
        #expect(panel.isImageContextClick(control) && pin.prepareMenuText() == nil)
        defaults.set(true, forKey: PinAppearance.recognizeOnContextClickKey)
        for event in try [click(.leftMouseDown), click(.leftMouseDown, flags: [.command]),
                          click(.rightMouseUp), click(.rightMouseDown, x: -1)] {
            #expect(!panel.isImageContextClick(event))
        }
        #expect(!pin.recognizing && reads == 0)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(board.setString("unchanged", forType: .string))
        let revision = board.changeCount
        let job = try #require(pin.prepareMenuText())
        #expect(pin.recognizing && !pin.showsOCR && !pin.copyMenuText(to: board))
        #expect(pin.prepareMenuText() == job)
        await job.value
        #expect(!panel.isVisible && !pin.showsOCR && pin.canCopyMenuText)
        #expect(pin.prepareMenuText() == nil && reads == 1)
        #expect(board.changeCount == revision)
        #expect(pin.copyMenuText(to: board))
        #expect(board.string(forType: .string) == "600 × 280 文字 🐋")
        pin.discardMenuText()
        let second = try #require(pin.prepareMenuText())
        await second.value
        #expect(reads == 2 && pin.canCopyMenuText)
        defaults.set(false, forKey: PinAppearance.recognizeOnContextClickKey)
        #expect(!pin.copyMenuText(to: board))
        #expect(pin.prepareMenuText() == nil)
        let text = FloatingPin(media: .text("No OCR"), title: "Other pin", defaults: defaults)
        panel.pin = text
        #expect(!panel.isImageContextClick(secondary) && !panel.isImageContextClick(control))
    }

    @MainActor @Test func firstMenuCopyWaitsForOneReadAndCannotOverwriteANewerCopy() async throws {
        let domain = "Naveway.MenuCopy.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var reads = 0
        let pin = FloatingPin(media: .image(NSImage(cgImage: try image(), size: .zero)), title: "Pin", defaults: defaults) { _ in
            reads += 1
            return "Selected 🐋 \(reads)"
        }
        #expect(pin.requestMenuCopy(to: board) == nil && reads == 0)
        defaults.set(true, forKey: PinAppearance.recognizeOnContextClickKey)
        let prefetch = try #require(pin.prepareMenuText())
        let copy = try #require(pin.requestMenuCopy(to: board))
        await copy.value
        #expect(!prefetch.isCancelled && reads == 1 && !pin.showsOCR)
        #expect(board.string(forType: .string) == "Selected 🐋 1")
        pin.discardMenuText()
        let stale = try #require(pin.requestMenuCopy(to: board))
        board.clearContents()
        #expect(board.setString("More recent", forType: .string))
        let revision = board.changeCount
        await stale.value
        #expect(board.changeCount == revision && board.string(forType: .string) == "More recent")
        #expect(pin.requestMenuCopy(to: board) == nil && reads == 2)
        #expect(board.string(forType: .string) == "Selected 🐋 2")
        pin.discardMenuText()
        let pending = try #require(pin.requestMenuCopy(to: board))
        pin.setVisible(false)
        await pending.value
        #expect(!pin.showsOCR && board.string(forType: .string) == "Selected 🐋 2")
    }

    @MainActor @Test func aFailedRequestedCopyShowsTheErrorAndOptingOutCancelsDelivery() async throws {
        let domain = "Naveway.MenuDelivery.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: PinAppearance.recognizeOnContextClickKey)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let revision = board.changeCount
        var fail = true
        let pin = FloatingPin(media: .image(NSImage(cgImage: try image(), size: .zero)), title: "Pin", defaults: defaults) { _ in
            if fail { throw CocoaError(.fileReadCorruptFile) }
            return "Ignored"
        }
        let failed = try #require(pin.requestMenuCopy(to: board))
        await failed.value
        #expect(pin.showsOCR && pin.recognitionError != nil && board.changeCount == revision)
        pin.showsOCR = false
        fail = false
        let disabled = try #require(pin.requestMenuCopy(to: board))
        defaults.set(false, forKey: PinAppearance.recognizeOnContextClickKey)
        await disabled.value
        #expect(!pin.showsOCR && !pin.canCopyMenuText && board.changeCount == revision)
    }

    @MainActor @Test func explicitOCRReusesPendingAndCompletedMenuReadsButNeverForARegion() async throws {
        let domain = "Naveway.MenuReuse.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: PinAppearance.recognizeOnContextClickKey)
        var widths: [Int] = []
        let pin = FloatingPin(media: .image(NSImage(cgImage: try image(), size: .zero)), title: "Pin", defaults: defaults) { pixels in
            widths.append(pixels.width)
            return "Width \(pixels.width)"
        }
        let pending = try #require(pin.prepareMenuText())
        #expect(pin.recognize() == pending)
        pin.discardMenuText()
        await pending.value
        #expect(pin.showsOCR && pin.recognizedText == "Width 600" && widths == [600])
        #expect(pin.prepareMenuText() == nil)
        pin.showsOCR = false
        let full = try #require(pin.prepareMenuText())
        await full.value
        #expect(pin.recognize() == nil)
        #expect(pin.showsOCR && pin.recognizedText == "Width 600" && widths == [600, 600])
        pin.showsOCR = false
        let cached = try #require(pin.prepareMenuText())
        await cached.value
        let region = try #require(pin.recognize(region: CGRect(x: 0, y: 0, width: 0.25, height: 1)))
        await region.value
        #expect(widths == [600, 600, 600, 150])
        #expect(pin.showsOCR && pin.recognizedText == "Width 150" && !pin.canCopyMenuText)
        pin.showsOCR = false
        let again = try #require(pin.prepareMenuText())
        await again.value
        #expect(pin.canCopyMenuText && pin.recognizedText == "Width 600")
    }

    @MainActor @Test func aLateMenuReadCannotReplaceAnotherResultOrSurviveHidingAndEditing() async throws {
        let domain = "Naveway.MenuLate.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: PinAppearance.recognizeOnContextClickKey)
        var resume: CheckedContinuation<String, Never>?
        var reads = 0
        let pin = FloatingPin(media: .image(NSImage(cgImage: try image(), size: .zero)), title: "Pin", defaults: defaults) { _ in
            reads += 1
            if reads == 1 { return await withCheckedContinuation { resume = $0 } }
            return "Current"
        }
        let late = try #require(pin.prepareMenuText())
        let deadline = ContinuousClock.now + .seconds(2)
        while resume == nil && ContinuousClock.now < deadline { await Task.yield() }
        try #require(resume != nil)
        defer { resume?.resume(returning: "Cancelled") }
        pin.setVisible(false)
        #expect(late.isCancelled && !pin.recognizing && pin.prepareMenuText() == nil)
        pin.setVisible(true)
        let current = try #require(pin.prepareMenuText())
        await current.value
        resume?.resume(returning: "Old")
        resume = nil
        await late.value
        #expect(pin.recognizedText == "Current" && pin.canCopyMenuText)
        pin.beginAnnotation()
        #expect(pin.presentation != nil && pin.recognizedText.isEmpty && !pin.canCopyMenuText)
        #expect(pin.prepareMenuText() == nil)
        pin.presentation = nil
        let next = try #require(pin.prepareMenuText())
        await next.value
        pin.beginRegionRecognition()
        #expect(pin.selectingRegion && pin.prepareMenuText() == nil && !pin.canCopyMenuText)
        pin.selectingRegion = false
        let last = try #require(pin.prepareMenuText())
        pin.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        await last.value
        #expect(last.isCancelled && !pin.visible && pin.recognizedText.isEmpty)
    }

    @MainActor @Test func failedMenuRecognitionCanRetryAndOtherTypesNeverStartIt() async throws {
        let domain = "Naveway.MenuRetry.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(true, forKey: PinAppearance.recognizeOnContextClickKey)
        let text = FloatingPin(media: .text("Example"), title: "Text", defaults: defaults)
        #expect(text.prepareMenuText() == nil)
        var reads = 0
        let pin = FloatingPin(media: .image(NSImage(cgImage: try image(), size: .zero)), title: "Pin", defaults: defaults) { _ in
            reads += 1
            guard reads > 1 else { throw CocoaError(.fileReadCorruptFile) }
            return "New"
        }
        let failed = try #require(pin.prepareMenuText())
        await failed.value
        #expect(!pin.canCopyMenuText && !pin.showsOCR && pin.recognitionError != nil)
        let retry = try #require(pin.prepareMenuText())
        await retry.value
        #expect(pin.canCopyMenuText && pin.recognitionError == nil && reads == 2)
    }

    @Test func imageCoordinatesStayAnchoredAndPanningStopsAtEdges() throws {
        let image = CGSize(width: 400, height: 200), view = CGSize(width: 200, height: 200)
        var v = PinViewport()
        #expect(v.displayedScale(image: image, view: CGSize(width: 300, height: 100), angle: 0) == 0.5)
        #expect(v.displayedScale(image: image, view: CGSize(width: 300, height: 100), angle: 90) == 0.25)
        let point = CGPoint(x: 60, y: 100)
        let before = point.applying(v.transform(image: image, view: view, angle: 0, flipped: false).inverted())
        v.magnify(by: 3, at: point, image: image, view: view, angle: 0)
        let after = before.applying(v.transform(image: image, view: view, angle: 0, flipped: false))
        #expect(abs(point.x-after.x) < 0.001 && abs(point.y-after.y) < 0.001)
        v.pan(by: .init(width: -900, height: 800), image: image, view: view, angle: 0)
        #expect(v.offset == CGSize(width: -200, height: 50))
        for angle in [0,90,180,270] {
            for flip in [false,true] {
                let source = CGRect(x: 60, y: 70, width: 80, height: 40)
                let transform = v.transform(image: image, view: view, angle: angle, flipped: flip)
                #expect(hypot(transform.a, transform.b) == v.displayedScale(image: image, view: view, angle: angle))
                let rectangle = source.applying(transform)
                let recovered = try #require(v.normalizedSelection(rectangle, image: image, view: view, angle: angle, flipped: flip))
                #expect(abs(recovered.minX - 0.15) < 0.0001)
                #expect(abs(recovered.minY - 0.35) < 0.0001)
                #expect(abs(recovered.width - 0.2) < 0.0001 && abs(recovered.height - 0.2) < 0.0001)
            }
        }
        v.magnify(by: 0.001, at: point, image: image, view: view, angle: 0)
        #expect(v.zoom == 1 && v.offset == .zero)
        #expect(v.normalizedSelection(CGRect(x: -100, y: -100, width: 10, height: 10),
                                      image: image, view: view, angle: 0, flipped: false) == nil)
    }

    @MainActor @Test func zoomedPinOCRDoesNotReadBeyondTheVisibleDrag() async throws {
        _ = NSApplication.shared
        let size = CGSize(width: 300, height: 140)
        let display = NSImage(cgImage: try image(), size: size)
        var crops = [CGSize]()
        let pin = FloatingPin(media: .image(display), title: "Visible crop") { pixels in
            crops.append(CGSize(width: pixels.width, height: pixels.height))
            return "Visible text"
        }
        let canvas = PinCanvas.Canvas(pin: pin, image: display)
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                            backing: .buffered, defer: true)
        panel.contentView = canvas
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(CGPoint(x: x, y: y), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
        }
        pin.viewport.magnify(by: 2, at: CGPoint(x: 150, y: 70), image: size, view: size, angle: 0)
        pin.beginRegionRecognition()
        canvas.mouseDown(with: try mouse(.leftMouseDown, 200, 90))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, 390, 175))
        canvas.mouseUp(with: try mouse(.leftMouseUp, 390, 175))
        for _ in 0..<100 where pin.recognizing { await Task.yield() }
        #expect(crops == [CGSize(width: 100, height: 50)])
        #expect(!pin.selectingRegion && pin.recognizedText == "Visible text")
        #expect(!panel.isVisible)
    }

    @MainActor @Test func imageSelectionCropsExactSourcePixelsAcrossRotationsAndFlips() throws {
        let size = CGSize(width: 400, height: 212)
        let selection = CGRect(x: 280, y: 68, width: 64, height: 64)
        let context = try #require(CGContext(data: nil, width: 400, height: 212, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: selection.minX, y: size.height - selection.maxY, width: 64, height: 64))
        let image = NSImage(cgImage: try #require(context.makeImage()), size: size)
        for angle in [0, 90, 180, 270] {
            for flip in [false, true] {
                var viewport = PinViewport()
                func transform() -> CGAffineTransform {
                    viewport.transform(image: size, view: size, angle: angle, flipped: flip)
                }
                let anchor = CGPoint(x: selection.midX, y: selection.midY).applying(transform())
                viewport.magnify(by: 2, at: anchor, image: size, view: size, angle: angle)
                viewport.pan(by: CGSize(width: 9, height: 4), image: size, view: size, angle: angle)
                let region = try #require(viewport.normalizedSelection(selection.applying(transform()), image: size,
                                                                        view: size, angle: angle, flipped: flip))
                let pixels = try PinOCR.pixels(image, region: region)
                #expect(pixels.width == 64 && pixels.height == 64)
                let crop = NSBitmapImageRep(cgImage: pixels)
                for (x, y) in [(0, 0), (63, 63)] {
                    let color = try #require(crop.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    #expect(color.redComponent > 0.99)
                }
            }
        }
    }

    @MainActor @Test func imageSelectionIncludesPartialPixelsAndClipsAtImageEdges() throws {
        let source = NSImage(cgImage: try image(), size: CGSize(width: 300, height: 140))
        func crop(_ rect: CGRect) throws -> CGImage {
            try PinOCR.pixels(source, region: rect.applying(CGAffineTransform(scaleX: 1.0 / 600, y: 1.0 / 280)))
        }
        let partial = try crop(CGRect(x: 24.99999, y: 39.25, width: 10.00002, height: 8))
        #expect(partial.width == 12 && partial.height == 9)
        let clipped = try crop(CGRect(x: -3, y: 275.5, width: 20, height: 10))
        #expect(clipped.width == 17 && clipped.height == 5)
        #expect(throws: CocoaError.self) { try crop(CGRect(x: 600, y: 10, width: 2, height: 2)) }
    }

    @Test func pinKeyboardActionsRecognizeShiftedPlusAndIgnoreUnrelatedModifiers() {
        #expect(PinKeyAction(characters: " ", modifiers: []) == .annotate)
        #expect(PinKeyAction(characters: "T", modifiers: [.capsLock]) == .thumbnail)
        #expect(PinKeyAction(characters: "+", modifiers: [.shift]) == .zoom(1.5))
        #expect(PinKeyAction(characters: "=", modifiers: [.command]) == .opacity(0.25))
        #expect(PinKeyAction(characters: "+", modifiers: [.command, .shift]) == .opacity(0.25))
        #expect(PinKeyAction(characters: "-", modifiers: [.command, .numericPad]) == .opacity(-0.25))
        #expect(PinKeyAction(characters: "c", modifiers: [.command]) == .copySelectedText)
        #expect(PinKeyAction(characters: "A", modifiers: [.command, .capsLock]) == .selectAllText)
        #expect(PinKeyAction(characters: "\u{1b}", modifiers: []) == .endTextSelection)
        #expect(PinKeyAction(characters: "c", modifiers: [.command, .control]) == nil)
        #expect(PinKeyAction(characters: "t", modifiers: [.command]) == nil)
        #expect(PinKeyAction(characters: " ", modifiers: [.shift]) == nil)
        #expect(PinKeyAction(characters: "t", modifiers: [.option, .control]) == nil)
        #expect(PinKeyAction(characters: "-", modifiers: [.function]) == nil)
    }

    @MainActor @Test func closeShortcutRoundTripsAndPreservesExistingPinKeys() throws {
        _ = NSApplication.shared
        func key(_ code: UInt16, _ character: String, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1,
                                         windowNumber: 0, context: nil, characters: character,
                                         charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
        }
        let escape = try key(53, "\u{1b}")
        let shortcut = try #require(PinCloseShortcut.recorded(from: escape))
        #expect(shortcut.label == "⎋" && shortcut.matches(escape))
        #expect(PinCloseShortcut.load(try JSONEncoder().encode(shortcut)) == shortcut)
        #expect(PinCloseShortcut.load(Data([5, 10, 15])) == .standard)
        #expect(try PinCloseShortcut.recorded(from: key(17, "t")) == nil)
        #expect(try PinCloseShortcut.recorded(from: key(8, "c", flags: .command)) == nil)
        #expect(try PinCloseShortcut.recorded(from: key(0, "a", flags: .command)) == nil)
        #expect(try PinCloseShortcut.recorded(from: key(12, "q", flags: .command)) == nil)
        let control = try key(11, "b", flags: [.control, .shift, .capsLock])
        let chord = try #require(PinCloseShortcut.recorded(from: control))
        #expect(chord.label == "⌃⇧B" && chord.matches(control))
        #expect(try !chord.matches(key(11, "b", flags: [.control])))
    }

    @MainActor @Test func closeShortcutOnlyClosesTheIdleFocusedPinEvenWithTheButtonHidden() throws {
        _ = NSApplication.shared
        let suite = "naveway.pin-close.fixture." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: PinAppearance.showsCloseButtonKey)
        let pin = FloatingPin(media: .text("Close only this window"), title: "Pin close fixture", defaults: defaults)
        let other = FloatingPin(media: .text("Other window"), title: "Other", defaults: defaults)
        let panel = CloseTestPanel(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100),
                                   styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { if pin.visible { panel.close() } }
        panel.pin = pin
        panel.delegate = pin
        pin.window = panel
        #expect(panel.standardWindowButton(.closeButton)?.isHidden == true)
        func escape(repeating: Bool = false, window: Int? = nil) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                                         windowNumber: window ?? panel.windowNumber, context: nil, characters: "\u{1b}",
                                         charactersIgnoringModifiers: "\u{1b}", isARepeat: repeating, keyCode: 53))
        }
        let event = try escape()
        let shortcut = try #require(PinCloseShortcut.recorded(from: event))
        defaults.set(try JSONEncoder().encode(shortcut), forKey: PinCloseShortcut.storageKey)
        #expect(!panel.handlePinKey(event) && pin.visible)
        panel.simulatedKey = true
        #expect(try !panel.handlePinKey(escape(window: -20)) && pin.visible)
        pin.showsOCR = true
        #expect(!panel.handlePinKey(event) && pin.visible)
        pin.showsOCR = false
        pin.selectingRegion = true
        #expect(!panel.handlePinKey(event) && pin.visible)
        pin.selectingRegion = false
        #expect(try panel.handlePinKey(escape(repeating: true)) && pin.visible)
        #expect(panel.handlePinKey(event))
        #expect(!pin.visible && other.visible)
    }

    @MainActor @Test func commandDragRoutesOnlyTheOriginalContentMouseDownToAppKit() throws {
        _ = NSApplication.shared
        let pin = FloatingPin(media: .text("Select this text"), title: "Drag fixture")
        let panel = DragTestPanel(contentRect: CGRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled],
                                 backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.pin = pin
        pin.window = panel
        let content = try #require(panel.contentView)
        let inside = content.convert(CGPoint(x: 80, y: 80), to: nil)
        let outside = content.convert(CGPoint(x: -8, y: 80), to: nil)
        func mouseDown(_ modifiers: NSEvent.ModifierFlags, point: CGPoint, type: NSEvent.EventType = .leftMouseDown) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                            timestamp: 1, windowNumber: panel.windowNumber, context: nil,
                                            eventNumber: 1, clickCount: 1, pressure: 1))
        }
        #expect(!panel.isKeyWindow)
        let command = try mouseDown([.command, .capsLock], point: inside)
        panel.sendEvent(command)
        #expect(panel.dragEvents.first === command && panel.dragEvents.count == 1)
        #expect(try !panel.beginPinDrag(with: mouseDown([], point: inside)))
        #expect(try !panel.beginPinDrag(with: mouseDown([.command, .shift], point: inside)))
        #expect(try !panel.beginPinDrag(with: mouseDown(.command, point: outside)))
        #expect(try !panel.beginPinDrag(with: mouseDown(.command, point: inside, type: .rightMouseDown)))
        pin.selectingRegion = true
        #expect(!panel.beginPinDrag(with: command))
        pin.selectingRegion = false
        pin.showsOCR = true
        #expect(!panel.beginPinDrag(with: command))
        pin.showsOCR = false
        panel.isMovable = false
        #expect(!panel.beginPinDrag(with: command))
        #expect(panel.dragEvents.count == 1)
    }

    @MainActor @Test func pinWindowOptionsApplyIndependentlyAndNewDefaultsOnlyAffectNewPins() throws {
        let suite = "naveway.pin-window.fixture." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let existing = FloatingPin(media: .text("Original"), title: "Original", defaults: defaults)
        #expect(existing.windowOptions.staysOnTop && existing.windowOptions.allSpaces)
        defaults.set(false, forKey: PinWindowOptions.staysOnTopKey)
        defaults.set(false, forKey: PinWindowOptions.allSpacesKey)

        let pin = FloatingPin(media: .text("New pin"), title: "New pin", defaults: defaults)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 160),
                            styleMask: [.titled, .utilityWindow], backing: .buffered, defer: true)
        pin.window = panel
        #expect(existing.windowOptions.staysOnTop && existing.windowOptions.allSpaces)
        #expect(!panel.isFloatingPanel && panel.level == .normal)
        #expect(!panel.collectionBehavior.contains(.canJoinAllSpaces) && !panel.collectionBehavior.contains(.fullScreenAuxiliary))

        let menu = NSMenu()
        pin.addTextPinActions(to: menu)
        #expect(menu.items.first?.title == NavewayPreferences.shared.text("Copy Text"))
        let floating = try #require(menu.items.last { $0.title == NavewayPreferences.shared.text("Keep Above Other Windows") })
        #expect(floating.state == .off)
        #expect(NSApplication.shared.sendAction(try #require(floating.action), to: floating.target, from: floating))
        #expect(pin.windowOptions.staysOnTop && !pin.windowOptions.allSpaces)
        #expect(panel.isFloatingPanel && panel.level == .floating)

        pin.setStaysOnTop(false)
        pin.setAllSpaces(true)
        #expect(!panel.isFloatingPanel && panel.level == .normal)
        #expect(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        #expect(!panel.isVisible)
        #expect(!defaults.bool(forKey: PinWindowOptions.staysOnTopKey) && !defaults.bool(forKey: PinWindowOptions.allSpacesKey))
    }

    @MainActor @Test func thumbnailRetainsTheImageViewAndRestoresItsSizeAtTheNewPosition() throws {
        let original = NSImage(cgImage: try image(), size: CGSize(width: 300, height: 140))
        let pin = FloatingPin(media: .image(original), title: "Thumbnail fixture")
        let visible = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 800, height: 600)
        let panel = NSPanel(contentRect: CGRect(x: visible.midX - 160, y: visible.midY - 100, width: 300, height: 170),
                            styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        panel.minSize = CGSize(width: 140, height: 100)
        pin.window = panel
        pin.zoom(by: 2)
        pin.rotate()
        pin.flipped = true
        pin.setOpacity(0.75)
        let viewport = pin.viewport, originalFrame = panel.frame

        pin.toggleThumbnail()
        #expect(pin.isThumbnail)
        #expect(panel.frame.width < originalFrame.width && panel.frame.height < originalFrame.height)
        #expect(panel.frame.minX == originalFrame.minX && panel.frame.maxY == originalFrame.maxY)
        pin.zoom(by: 1.5)
        #expect(pin.viewport == viewport)

        let moved = panel.frame.offsetBy(dx: 18, dy: 24)
        panel.setFrameOrigin(moved.origin)
        pin.toggleThumbnail()
        #expect(!pin.isThumbnail)
        #expect(panel.frame.size == originalFrame.size)
        #expect(panel.frame.minX == moved.minX && panel.frame.maxY == moved.maxY)
        #expect(pin.viewport == viewport && pin.angle == 90 && pin.flipped && panel.alphaValue == 0.75)
    }

    @MainActor @Test func doubleClickCanZoomOrDoNothingAndNeverInterruptsARegionSelection() throws {
        let suite = "naveway.double-click.fixture." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = NSImage(cgImage: try image(), size: CGSize(width: 300, height: 140))
        let pin = FloatingPin(media: .image(original), title: "Double-click fixture", defaults: defaults)
        let view = CGSize(width: 250, height: 125), point = CGPoint(x: 65, y: 70)
        defaults.set(PinDoubleClickAction.zoom.rawValue, forKey: PinDoubleClickAction.defaultsKey)
        #expect(pin.handleDoubleClick(at: point, view: view))
        #expect(pin.viewport.zoom == 2 && pin.viewport.offset.width > 0)
        #expect(pin.handleDoubleClick(at: point, view: view))
        #expect(pin.viewport == PinViewport())

        defaults.set(PinDoubleClickAction.none.rawValue, forKey: PinDoubleClickAction.defaultsKey)
        #expect(!pin.handleDoubleClick(at: point, view: view))
        defaults.set(PinDoubleClickAction.zoom.rawValue, forKey: PinDoubleClickAction.defaultsKey)
        pin.selectingRegion = true
        #expect(!pin.handleDoubleClick(at: point, view: view))
        #expect(pin.viewport == PinViewport() && pin.selectingRegion)
    }

    @MainActor @Test func pinOCRReadsOriginalAndDraggedPixelsWithIndependentState() async throws {
        let cg = try image(), display = NSImage(cgImage: cg, size: CGSize(width: 300, height: 140))
        let one = FloatingPin(media: .image(display), title: "First")
        let two = FloatingPin(media: .image(display), title: "Second")
        one.zoom(by: 2); one.setShadow(false)
        #expect(!one.shadow && two.shadow && two.viewport.zoom == 1)
        let panel = NSPanel(contentRect: CGRect(x: 0,y: 0,width: 220,height: 190), styleMask: [.titled], backing: .buffered, defer: true)
        one.window = panel
        one.setShadow(false); #expect(!panel.hasShadow)
        one.setShadow(true); #expect(panel.hasShadow)
        one.window = nil
        let jobOne = try #require(one.recognize(region: CGRect(x: 0, y: 0, width: 1, height: 0.5)))
        let jobTwo = try #require(two.recognize())
        await jobOne.value; await jobTwo.value
        #expect(one.recognizedText.contains("NAVEWAY PIN"))
        #expect(!one.recognizedText.contains("SECOND"))
        #expect(two.recognizedText.contains("NAVEWAY PIN") && two.recognizedText.contains("SECOND LINE"))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let range = (two.recognizedText as NSString).range(of: "SECOND")
        #expect(PinOCR.copy(two.recognizedText, range: range, to: board))
        #expect(board.string(forType: .string) == "SECOND")
        #expect(!PinOCR.copy(two.recognizedText, range: NSRange(location: NSNotFound, length: 2), to: board))
        #expect(board.string(forType: .string) == "SECOND")
        panel.orderOut(nil)
    }

    @MainActor @Test func imageTextSelectionCopiesRecognizedWordsAndEndsWhenAnnotationOpens() async throws {
        let display = NSImage(cgImage: try image(), size: CGSize(width: 300, height: 140))
        let pin = FloatingPin(media: .image(display), title: "Image text fixture")
        let job = try #require(pin.beginImageTextSelection())
        await job.value
        guard case .ready(let layout, _) = pin.imageText else {
            Issue.record("Expected positioned image text")
            return
        }
        let text = layout.text as NSString
        let first = try #require(layout.fragments.firstIndex { text.substring(with: $0.range) == "PIN" })
        let second = try #require(layout.fragments.firstIndex { text.substring(with: $0.range) == "SECOND" })
        try #require(first < second)

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(board.setString("untouched", forType: .string))
        #expect(!pin.copyImageTextSelection(to: board))
        #expect(board.string(forType: .string) == "untouched")
        pin.setImageTextSelection(first...first)
        #expect(pin.copyImageTextSelection(to: board))
        #expect(board.string(forType: .string) == "PIN")
        pin.setImageTextSelection(first...second)
        #expect(pin.copyImageTextSelection(to: board))
        #expect(board.string(forType: .string) == "PIN\nSECOND")
        pin.selectAllImageText()
        #expect(pin.copyImageTextSelection(to: board))
        #expect(board.string(forType: .string) == "NAVEWAY PIN\nSECOND LINE")

        pin.beginAnnotation()
        #expect(pin.presentation != nil && pin.imageText == nil)
        #expect(!pin.copyImageTextSelection(to: board))
    }

    @Test func positionedTextKeepsUTF16RangesAndFollowsImageTransforms() throws {
        let firstWord = "藍🌱"
        let text = ImageTextRecognition.PositionedText(text: "\(firstWord) OK\nSECOND", fragments: [
            .init(range: NSRange(location: 0, length: firstWord.utf16.count), bounds: CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.1)),
            .init(range: NSRange(location: 4, length: 2), bounds: CGRect(x: 0.4, y: 0.2, width: 0.1, height: 0.1)),
            .init(range: NSRange(location: 7, length: 6), bounds: CGRect(x: 0.1, y: 0.6, width: 0.3, height: 0.1)),
        ])
        let range = try #require(text.textRange(for: 0...1))
        #expect((text.text as NSString).substring(with: range) == "藍🌱 OK")
        #expect(text.textRange(for: -1...1) == nil && text.textRange(for: 1...3) == nil)

        let image = CGSize(width: 400, height: 200)
        let view = CGRect(x: 0, y: 0, width: 300, height: 450)
        var viewport = PinViewport()
        viewport.magnify(by: 1.15, at: CGPoint(x: view.midX, y: view.midY), image: image, view: view.size, angle: 90)
        let transform = viewport.transform(image: image, view: view.size, angle: 90, flipped: true)
        let box = text.fragments[1].bounds
        let point = CGPoint(x: box.midX * image.width, y: box.midY * image.height).applying(transform)
        #expect(PinOCR.fragment(in: text, at: point, image: image, transform: transform, view: view, extending: false) == 1)
        #expect(PinOCR.fragment(in: text, at: .zero, image: image, transform: transform, view: view, extending: false) == nil)
    }

    @MainActor @Test func finderServiceAcceptsMultipleFilesUsingOnlyItsProvidedPasteboard() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let png = home.appendingPathComponent("fixture.png"), txt = home.appendingPathComponent("notes.txt")
        let destination = try #require(CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try image(), nil)
        try #require(CGImageDestinationFinalize(destination))
        try "note".write(to: txt, atomically: true, encoding: .utf8)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(board.writeObjects([png as NSURL, txt as NSURL]))
        var media: [PinMedia] = []
        try NavewayMacServices.pinFiles(from: board) { media.append(try PinLibrary.readFile($0)) }
        #expect(media.count == 2)
        #expect(media.filter { if case .image = $0 { return true }; return false }.count == 1)
        #expect(media.filter { if case .text("note") = $0 { return true }; return false }.count == 1)
        #expect(NavewayMacServices.shared.responds(to: NSSelectorFromString("pinSelectedFiles:userData:error:")))
        board.clearContents()
        #expect(throws: NSError.self) { try NavewayMacServices.pinFiles(from: board) { _ in Issue.record("Unexpected file") } }
    }

    @MainActor @Test func clipboardPinsEverySupportedFileInOrderAndReportsOnlyTheFailures() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let files = ["first.txt", "empty.txt", "second.txt", "folder", "third.txt"].map {
            home.appendingPathComponent($0)
        }
        for file in files where file.pathExtension == "txt" {
            try (file == files[1] ? "" : file.lastPathComponent).write(to: file, atomically: true, encoding: .utf8)
        }
        try FileManager.default.createDirectory(at: files[3], withIntermediateDirectories: false)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(board.writeObjects(files as [NSURL]))
        var titles: [String] = []
        do {
            try PinLibrary.paste(from: board) { media, title in
                guard case .text(let value) = media else { Issue.record("Expected text"); return }
                #expect(value == title)
                titles.append(title)
            }
            Issue.record("The two invalid items were not reported")
        } catch {
            let failures = error.localizedDescription.components(separatedBy: "\n")
            #expect(failures.count == 2)
            #expect(failures.first?.hasPrefix("empty.txt — ") == true && failures.last?.hasPrefix("folder — ") == true)
        }
        #expect(titles == ["first.txt", "second.txt", "third.txt"])
    }

    @MainActor @Test func clipboardSeparatesAnUnreadableTextFileFromAnEmptyClipboard() throws {
        guard geteuid() != 0 else { return }
        let files = FileManager.default
        let url = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("txt")
        try "test".write(to: url, atomically: true, encoding: .utf8)
        defer { try? files.removeItem(at: url) }
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        #expect(throws: PinLibrary.PinError.accessDenied) { try PinLibrary.readFile(url) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(throws: PinLibrary.PinError.empty) { try PinLibrary.paste(from: board) { _, _ in Issue.record("Empty") } }
        #expect(board.writeObjects([url as NSURL]))
        do {
            try PinLibrary.paste(from: board) { _, _ in Issue.record("Unreadable") }
            Issue.record("Expected a permission error")
        } catch {
            let message = NavewayPreferences.shared.text(PinLibrary.PinError.accessDenied.localizedDescription)
            #expect(error.localizedDescription == url.lastPathComponent + " — " + message)
        }
    }

    @MainActor @Test func clipboardAndFinderAcceptSixteenButNeverOpenPartOfAnOversizedSelection() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let urls = (1...17).map { home.appendingPathComponent("note-\($0).txt") }
        for url in urls { try "pin".write(to: url, atomically: true, encoding: .utf8) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(board.writeObjects(Array(urls.prefix(16)) as [NSURL]))
        var pasted: [String] = [], served: [String] = []
        try PinLibrary.paste(from: board) { _, title in pasted.append(title) }
        try NavewayMacServices.pinFiles(from: board) { served.append($0.lastPathComponent) }
        #expect(pasted == served && pasted == urls.prefix(16).map(\.lastPathComponent))
        board.clearContents()
        #expect(board.writeObjects(urls as [NSURL]))
        #expect(throws: NSError.self) { try PinLibrary.paste(from: board) { _, _ in Issue.record("Unexpected pin") } }
        #expect(throws: NSError.self) { try NavewayMacServices.pinFiles(from: board) { _ in Issue.record("Unexpected file") } }
    }

    @MainActor @Test func htmlClipboardPreservesMarkupAndCopiesItsOriginalPlainRepresentation() throws {
        let source = NSPasteboard.withUniqueName(), output = NSPasteboard.withUniqueName()
        defer { source.releaseGlobally(); output.releaseGlobally() }
        let html = #"<pre style="background:#202020"><span style="color:#6ca9ff">let</span>&nbsp;值 = 3</pre>"#
        let plain = "let 值 = 3\n\t"
        let item = NSPasteboardItem()
        #expect(item.setData(try #require(html.data(using: .utf16)), forType: .html))
        #expect(item.setString(plain, forType: .string))
        #expect(source.writeObjects([item]))

        let unformatted = try PinLibrary.readClipboardMedia(source, ignoreFormatting: true)
        if case .text(let value) = unformatted.media { #expect(value == plain) }
        else { Issue.record("Original clipboard text was not used") }
        let content = try PinLibrary.readClipboardMedia(source)
        guard case .formattedText(.html(let document)) = content.media else {
            Issue.record("HTML clipboard content became plain text")
            return
        }
        #expect(document.markup == html && document.plainText == plain)
        let pin = FloatingPin(media: content.media, title: content.title)
        pin.receiveHTMLText("a browser-normalized version")
        #expect(pin.copyText(to: output))
        #expect(output.string(forType: .string) == plain)
    }

    @MainActor @Test func clipboardHTMLRespectsByteOrderAndStripsOnlyTheTransportMarkers() throws {
        let html = " \t\n<pre>café · 中文 👩🏻‍💻<br>e\u{301}</pre>\n "
        for encoding in [String.Encoding.utf8, .utf16, .utf16LittleEndian, .utf16BigEndian, .utf32] {
            let item = NSPasteboardItem()
            let bytes = try #require((html + "\0").data(using: encoding))
            let mark = encoding == .utf8 ? Data([0xef, 0xbb, 0xbf]) : Data()
            try #require(item.setData(mark + bytes, forType: .html))
            try #require(item.setString("Plain text", forType: .string))
            guard case .html(let decoded) = FormattedPinText.read(from: item) else {
                Issue.record("Could not decode HTML for \(encoding)")
                continue
            }
            #expect(decoded.markup.utf8.elementsEqual(html.utf8))
            #expect(decoded.plainText == "Plain text")
        }
    }

    @MainActor @Test func invalidClipboardHTMLCannotMaskTheUsablePlainRepresentation() throws {
        let source = NSPasteboard.withUniqueName()
        defer { source.releaseGlobally() }
        for data in [Data("<b>bad\0markup</b>".utf8), Data([60, 0, 97, 0, 62]), Data([0, 0, 0])] {
            source.clearContents()
            let item = NSPasteboardItem()
            try #require(item.setData(data, forType: .html))
            try #require(item.setString("Plain text", forType: .string))
            try #require(source.writeObjects([item]))
            let content = try PinLibrary.readClipboardMedia(source)
            guard case .text(let text) = content.media else { Issue.record("Broken HTML won"); continue }
            #expect(text == "Plain text")
        }
    }

    @MainActor @Test func rtfClipboardRetainsNativeFontAndColor() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let font = NSFont.monospacedSystemFont(ofSize: 17, weight: .bold)
        let expected = NSAttributedString(string: "Rich 文字", attributes: [.font: font, .foregroundColor: NSColor.systemRed])
        let range = NSRange(location: 0, length: expected.length)
        let data = try expected.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let item = NSPasteboardItem()
        #expect(item.setData(data, forType: .rtf))
        #expect(board.writeObjects([item]))

        let content = try PinLibrary.readClipboardMedia(board)
        guard case .formattedText(.rtf(let decoded, _)) = content.media else {
            Issue.record("RTF clipboard content was not decoded")
            return
        }
        #expect(decoded.string == expected.string)
        #expect((decoded.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 17)
        let color = try #require((decoded.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.usingColorSpace(.deviceRGB))
        #expect(color.redComponent > color.blueComponent && color.redComponent > color.greenComponent)
    }

    @MainActor @Test func textPinSettingsAffectNewPinsAndKeepTheOriginalPlainRepresentation() throws {
        let suite = "naveway.text-pins." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let document = HTMLPinDocument(markup: "<strong>example</strong>", plainText: "example\n\t")
        let original = FloatingPin(media: .formattedText(.html(document)), title: "original", defaults: defaults)
        defaults.set(true, forKey: PinTextOptions.ignoreFormattingKey)
        defaults.set(23, forKey: PinTextOptions.fontSizeKey)
        let new = FloatingPin(media: .formattedText(.html(document)), title: "new", defaults: defaults)
        guard case .formattedText = original.media, case .text(let text) = new.media else {
            Issue.record("Unexpected change to clipboard formatting")
            return
        }
        #expect(text == document.plainText && !new.canCopyFormattedText)
        #expect(original.textOptions.fontSize == 14 && new.textOptions.fontSize == 23)
        let font = new.textOptions.plainText(text).attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        #expect(font?.pointSize == 23)
        defaults.set(Int.max, forKey: PinTextOptions.fontSizeKey)
        #expect(PinTextOptions(defaults: defaults).fontSize == 14)
        let plain = FloatingPin(media: .formattedText(.rtf(NSAttributedString(string: "abc"), background: nil)),
                                title: "rtf", defaults: defaults)
        #expect(plain.copyableText == "abc" && !plain.canCopyFormattedText)
    }

    @MainActor @Test func formattedClipboardCopyRetainsTextAndFontWithNoLinkAndDoesNotClearOnFailure() throws {
        let source = NSPasteboard.withUniqueName(), output = NSPasteboard.withUniqueName()
        defer { source.releaseGlobally(); output.releaseGlobally() }
        let value = NSAttributedString(string: "Hello 文字", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 19), .link: "https://example.invalid/", .foregroundColor: NSColor.red
        ])
        let data = try #require(value.rtf(from: NSRange(location: 0, length: value.length), documentAttributes: [:]))
        #expect(source.setData(data, forType: .rtf))
        let clipboard = try PinLibrary.readClipboardMedia(source)
        let pin = FloatingPin(media: clipboard.media, title: clipboard.title)
        #expect(pin.canCopyFormattedText && pin.copyFormattedText(to: output))
        let exported = try #require(output.data(forType: .rtf))
        let decoded = try #require(NSAttributedString(rtf: exported, documentAttributes: nil))
        #expect(decoded.string == value.string && output.string(forType: .string) == value.string)
        #expect(decoded.attribute(.link, at: 0, effectiveRange: nil) == nil)
        #expect((decoded.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 19)
        let menu = NSMenu()
        pin.addTextPinActions(to: menu)
        #expect(menu.items[1].title == NavewayPreferences.shared.text("Copy Formatted Text"))
        let revision = output.changeCount
        let plain = FloatingPin(media: .text("plain"), title: "plain")
        #expect(!plain.copyFormattedText(to: output) && output.changeCount == revision)
        #expect(pin.copyText(to: output) && output.data(forType: .rtf) == nil)
    }

    @MainActor @Test func htmlPinsCopyOnlyDisplayedTypographyAndCanExtractPlainTextWithoutAPasteboardFallback() async throws {
        let suite = "naveway.html-pins." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let document = HTMLPinDocument(markup: """
            <body style="background:#111111"><pre><a href="https://example.invalid/">A</a><span style="color:#00aa11">BC</span></pre>
            <script>removeMe()</script><i hidden>invisible</i></body>
            """, plainText: nil)
        for ignore in [true, false] {
            defaults.set(ignore, forKey: PinTextOptions.ignoreFormattingKey)
            let pin = FloatingPin(media: .formattedText(.html(document)), title: "test", defaults: defaults)
            let web = PinHTMLBrowser(document: document, pin: pin)
            web.frame = NSRect(x: 0, y: 0, width: 370, height: 160)
            defer { web.stopLoading() }
            for _ in 0..<160 where pin.copyableText == nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(pin.copyableText?.trimmingCharacters(in: .whitespacesAndNewlines) == "ABC")
            if ignore {
                guard case .text = pin.media else { Issue.record("Expected plain text"); return }
                #expect(!pin.canCopyFormattedText)
            } else {
                let output = NSPasteboard.withUniqueName()
                defer { output.releaseGlobally() }
                #expect(pin.copyFormattedText(to: output))
                let html = try #require(output.string(forType: .html))
                #expect(html.contains("rgb(0, 170, 17)") && html.contains("rgb(17, 17, 17)"))
                #expect(!html.contains("example.invalid") && !html.contains("removeMe") && !html.contains("invisible"))
                #expect(output.string(forType: .string) == pin.copyableText)
            }
        }
    }

    @MainActor @Test func pinWindowAppearanceChangesApplyToNewWindowsAndLocalOverridesStayLocal() throws {
        let suite = "naveway.pin-appearance." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = FloatingPin(media: .text("old"), title: "first", defaults: defaults)
        #expect(original.shadow && original.opacity == 1)
        defaults.set(0.75, forKey: PinAppearance.opacityKey)
        defaults.set(false, forKey: PinAppearance.shadowKey)
        let pin = FloatingPin(media: .text("new"), title: "second", defaults: defaults)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 160),
                            styleMask: [.titled, .utilityWindow], backing: .buffered, defer: true)
        pin.window = panel
        #expect(!panel.hasShadow && panel.alphaValue == 0.75)
        #expect(original.shadow && original.opacity == 1)
        pin.setOpacity(0.5)
        pin.setShadow(true)
        #expect(panel.hasShadow && panel.alphaValue == 0.5)
        let other = FloatingPin(media: .text("next"), title: "third", defaults: defaults)
        #expect(other.opacity == 0.75 && !other.shadow)
        for invalid in [-1.0, 0, 0.2, 0.73, 1.2] {
            defaults.set(invalid, forKey: PinAppearance.opacityKey)
            #expect(PinAppearance.opacity(in: defaults) == 1)
        }
        #expect(!panel.isVisible)
    }

    @MainActor @Test func transparencyGridFollowsTheRotatedImageWithoutChangingSourcePixels() throws {
        let source = try #require(CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        source.clear(CGRect(x: 0, y: 0, width: 64, height: 32))
        source.setFillColor(NSColor.red.cgColor)
        source.fill(CGRect(x: 24, y: 8, width: 16, height: 16))
        let image = NSImage(cgImage: try #require(source.makeImage()), size: NSSize(width: 64, height: 32))
        let pin = FloatingPin(media: .image(image), title: "transparency")
        let canvas = PinCanvas.Canvas(pin: pin, image: image)
        canvas.frame.size = CGSize(width: 64, height: 64)
        func draw() throws -> NSBitmapImageRep {
            let output = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
            let graphics = try #require(NSGraphicsContext(bitmapImageRep: output))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = graphics
            graphics.cgContext.clear(canvas.bounds)
            canvas.draw(canvas.bounds)
            return output
        }
        let plain = try draw()
        #expect(plain.colorAt(x: 4, y: 28)?.alphaComponent == 0)
        canvas.showsGrid = true
        let grid = try draw()
        #expect(grid.colorAt(x: 4, y: 28)?.alphaComponent == 1)
        #expect(grid.colorAt(x: 4, y: 28) != grid.colorAt(x: 12, y: 28))
        #expect(grid.colorAt(x: 32, y: 4)?.alphaComponent == 0)
        #expect(grid.colorAt(x: 32, y: 32) == plain.colorAt(x: 32, y: 32))
        pin.rotate()
        pin.flipped = true
        let rotated = try draw()
        #expect(rotated.colorAt(x: 32, y: 4)?.alphaComponent == 1)
        #expect(rotated.colorAt(x: 4, y: 28)?.alphaComponent == 0)
        let export = NSBitmapImageRep(cgImage: try PinOCR.pixels(image, region: nil))
        #expect(export.colorAt(x: 4, y: 16)?.alphaComponent == 0)
    }

    @MainActor @Test func clipboardTextImagesAreOptionalAndFollowWidthAndMarginSettings() throws {
        let suite = "naveway.clip-image." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let text = String(repeating: "Naveway 中文‼️ ", count: 12)
        func paste() -> FloatingPin {
            let pin = FloatingPin(media: .text(text), title: "text", defaults: defaults)
            pin.prepareClipboardTextImage()
            return pin
        }
        let first = paste()
        guard case .text = first.media else { Issue.record("Image mode must be opt-in"); return }
        defaults.set(true, forKey: PinTextOptions.asImageKey)
        defaults.set(0, forKey: PinTextOptions.marginKey)
        let wide = paste()
        defaults.set(160, forKey: PinTextOptions.widthKey)
        let narrow = paste()
        defaults.set(12, forKey: PinTextOptions.marginKey)
        let padded = paste()
        guard case .image(let a, _) = wide.media, case .image(let b, _) = narrow.media,
              case .image(let c, _) = padded.media else { Issue.record("Expected three text images"); return }
        #expect(b.size.width <= 160 && b.size.height > a.size.height)
        #expect(c.size.width == b.size.width + 24 && c.size.height == b.size.height + 24)
        let pixels = try PinOCR.pixels(c, region: nil)
        #expect(pixels.width == Int(c.size.width * 2) && pixels.height == Int(c.size.height * 2))
        #expect(padded.copyableText == text && padded.textImageError == nil)
        defaults.set(Int.max, forKey: PinTextOptions.widthKey)
        defaults.set(-1, forKey: PinTextOptions.marginKey)
        let options = PinTextOptions(defaults: defaults)
        #expect(options.width == 560 && options.margin == 16)
    }

    @MainActor @Test func applyingAnnotationsRemovesTheTextBehindTheImage() throws {
        let suite = "naveway.rich-image." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let output = NSPasteboard.withUniqueName()
        defer { defaults.removePersistentDomain(forName: suite); output.releaseGlobally() }
        defaults.set(true, forKey: PinTextOptions.asImageKey)
        let value = NSAttributedString(string: "Redact me", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 20), .foregroundColor: NSColor.red
        ])
        let pin = FloatingPin(media: .formattedText(.rtf(value, background: .white)), title: "rtf", defaults: defaults)
        pin.prepareClipboardTextImage()
        #expect(pin.copyFormattedText(to: output) && output.string(forType: .string) == value.string)
        pin.beginAnnotation()
        guard case let .annotation(source, dpi) = pin.presentation else { Issue.record("Missing image"); return }
        pin.applyAnnotation(Data())
        #expect(pin.copyableText == value.string)
        let fill = AnnotationMark(tool: .rectangle, start: .zero, end: CGPoint(x: 1, y: 1),
                                  ink: .black, style: AnnotationStyle(filled: true))
        let changed = try #require(AnnotationDrawing.render(source, marks: [fill]))
        pin.applyAnnotation(try CaptureExport.png(changed, dpi: dpi))
        #expect(pin.copyableText == nil && !pin.canCopyFormattedText)
        output.clearContents()
        #expect(!pin.copyText(to: output) && !pin.copyFormattedText(to: output))
        #expect(output.pasteboardItems?.isEmpty != false)
    }

    @MainActor @Test func oversizedTextImagesPreserveTheEntireSelectableText() throws {
        let suite = "naveway.long-image." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PinTextOptions.asImageKey)
        for value in [String(repeating: "line\n", count: 1000), String(repeating: "A", count: 200_001)] {
            let text = value + "尾"
            let pin = FloatingPin(media: .text(text), title: "long", defaults: defaults)
            pin.prepareClipboardTextImage()
            #expect(pin.textImageError == PinTextImage.Failure.tooLarge.rawValue)
            guard case .text = pin.media else { Issue.record("Clipped text"); return }
            #expect(pin.copyableText == text)
        }
    }

    @MainActor @Test func offlineHTMLImageIncludesContentBeyondTheWindowAndRespectsPlainMode() async throws {
        let suite = "naveway.html-image." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: PinTextOptions.asImageKey)
        let document = HTMLPinDocument(markup: """
            <div style="width:420px;height:330px;background:#00f">Start</div>
            <div style="height:44px;background:#f00">End</div>
            """, plainText: nil)
        for ignore in [true, false] {
            defaults.set(ignore, forKey: PinTextOptions.ignoreFormattingKey)
            let pin = FloatingPin(media: .formattedText(.html(document)), title: "HTML", defaults: defaults)
            pin.prepareClipboardTextImage()
            let browser = PinHTMLBrowser(document: document, pin: pin)
            browser.frame = NSRect(x: 0, y: 0, width: 340, height: 200)
            defer { browser.stopLoading() }
            for _ in 0..<160 where pin.awaitingHTMLImage { try await Task.sleep(for: .milliseconds(50)) }
            #expect(pin.textImageError == nil)
            #expect(pin.copyableText?.contains("End") == true && pin.canCopyFormattedText == !ignore)
            guard case .image(let image, _) = pin.media else { Issue.record("Missing HTML snapshot"); return }
            if ignore {
                #expect(image.size.height < 120)
            } else {
                #expect(image.size == NSSize(width: 452, height: 406))
                let bitmap = NSBitmapImageRep(cgImage: try PinOCR.pixels(image, region: nil))
                let color = try #require(bitmap.colorAt(x: bitmap.pixelsWide * 9 / 10, y: bitmap.pixelsHigh * 9 / 10))
                let rgb = try #require(color.usingColorSpace(.deviceRGB))
                #expect(rgb.redComponent > 0.8 && rgb.greenComponent < 0.2 && rgb.blueComponent < 0.2)
            }
        }
    }

    @MainActor @Test func malformedRichClipboardDataFallsBackToTheSamePlainText() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        #expect(item.setData(Data([0xff, 0, 0]), forType: .html))
        #expect(item.setData(Data("not rtf".utf8), forType: .rtf))
        #expect(item.setString("text fallback", forType: .string))
        #expect(board.writeObjects([item]))
        if case .text("text fallback") = try PinLibrary.readClipboardMedia(board).media { return }
        Issue.record("The plain pasteboard representation was not used")
    }

    @MainActor @Test func applyingAnnotationChangesCanvasPixelsAndInvalidatesOCRWithoutResettingThePin() async throws {
        let source = try image(), size = CGSize(width: 300, height: 140)
        let original = NSImage(cgImage: source, size: size)
        let pin = FloatingPin(media: .image(original), title: "Source")
        let canvas = PinCanvas.Canvas(pin: pin, image: original)
        let reading = try #require(pin.recognize())
        await reading.value
        #expect(pin.recognizedText.contains("NAVEWAY PIN"))
        pin.showsOCR = false
        pin.zoom(by: 2)
        pin.rotate()
        pin.flipped = true
        pin.setOpacity(0.75)
        pin.setShadow(false)
        let viewport = pin.viewport

        pin.beginAnnotation()
        guard case let .annotation(_, dpi) = pin.presentation else { Issue.record("Pin annotation did not open"); return }
        #expect(dpi == 144)
        pin.applyAnnotation(Data())
        #expect(pin.annotationError != nil)
        #expect(pin.recognizedText.contains("NAVEWAY PIN"))
        let drawing = AnnotationMark(tool: .rectangle, start: .zero, end: CGPoint(x: 1, y: 1),
                                     ink: .black, style: AnnotationStyle(filled: true))
        let edited = try #require(AnnotationDrawing.render(source, marks: [drawing]))
        let png = try CaptureExport.png(edited, dpi: dpi)
        let oneX = try CaptureExport.encode(png, format: .jpeg, resolution: .points)
        let copiedSize = try #require(NSBitmapImageRep(data: oneX))
        #expect(copiedSize.pixelsWide == 300 && copiedSize.pixelsHigh == 140)
        pin.applyAnnotation(png)

        guard case let .image(updated, nil) = pin.media else { Issue.record("Edited image is unavailable"); return }
        canvas.updateImage(updated)
        #expect(canvas.image === updated && updated !== original && updated.size == size)
        let currentPixels = try PinOCR.pixels(updated, region: nil)
        #expect(currentPixels.width == source.width && currentPixels.height == source.height)
        let color = try #require(NSBitmapImageRep(cgImage: currentPixels).colorAt(x: 1, y: 1)?.usingColorSpace(.deviceRGB))
        #expect(color.redComponent < 0.05)
        #expect(pin.presentation == nil && pin.annotationError == nil)
        #expect(pin.recognizedText.isEmpty && !pin.recognizing && !pin.showsOCR)
        #expect(pin.viewport == viewport && pin.angle == 90 && pin.flipped && pin.opacity == 0.75 && !pin.shadow)
    }
}

@MainActor
private final class DragTestPanel: PinPanel {
    var dragEvents: [NSEvent] = []

    override func performDrag(with event: NSEvent) { dragEvents.append(event) }
}

@MainActor
private final class CloseTestPanel: PinPanel {
    var simulatedKey = false
    override var isKeyWindow: Bool { simulatedKey }
}
