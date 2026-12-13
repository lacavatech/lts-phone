#if DEBUG
import AppKit
import SwiftUI

/// Mac App Store screenshots (debug builds only): with `-demo -demoShots <folder>`, shows each panel page in
/// a window, snapshots it, places it on a 2880×1800 background with a caption, writes PNGs, and quits.
@MainActor
enum DemoCapture {
    static var folder: URL? {
        let args = ProcessInfo.processInfo.arguments
        guard Demo.isOn, let i = args.firstIndex(of: "-demoShots"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1], isDirectory: true)
    }

    static func run(model: MacPhoneModel, to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await model.refreshMessages()
        let pages: [(String, MenuContent.Page, String, String)] = [
            ("1-keypad", .dialer, "Your business line, in the menu bar", "Calls, texts and voicemail on your Mac."),
            ("2-contacts", .contacts, "See who's free before you call", "Your company directory, with busy lamps."),
            ("4-recents", .recents, "Every call, in one place", "Including calls to your ring groups."),
            ("5-voicemail", .voicemail, "Your voicemail, on your Mac", "Play it, read the transcript, call back."),
        ]
        for (name, page, title, subtitle) in pages {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 400), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .aqua)
            // Not in a SwiftUI scene, so say it's active: the busy lamps only refresh while it is.
            let host = NSHostingController(rootView: MenuContent(model: model, page: page)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.scenePhase, .active))
            window.contentViewController = host
            window.setContentSize(host.view.fittingSize)
            window.center()
            window.orderFrontRegardless()
            try? await Task.sleep(for: .seconds(page == .contacts ? 6 : 2.5))
            window.setContentSize(host.view.fittingSize)
            try? await Task.sleep(for: .seconds(0.5))
            if let shot = snapshot(window.contentView!) { save(compose(shot, title, subtitle, rounded: 20), folder, name) }
            window.orderOut(nil)
        }

        model.showMessages(Demo.threadKey)
        if let window = model.messagesWindowForDemo {
            window.appearance = NSAppearance(named: .aqua)
            window.setContentSize(NSSize(width: 900, height: 600))
            window.center()
            try? await Task.sleep(for: .seconds(3))
            if let frame = window.contentView?.superview, let shot = snapshot(frame) {
                save(compose(shot, "Text from your business number", "Picture messages too, with your contacts' names.", rounded: 12),
                     folder, "3-messages")
            }
            window.orderOut(nil)
        }
        NSApp.terminate(nil)
    }

    /// Always at 2× (Retina), whatever the display.
    private static func snapshot(_ view: NSView) -> NSBitmapImageRep? {
        let bounds = view.bounds
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        return rep
    }

    /// 2880×1800: a blue background, the caption on top, and the screenshot below with a shadow.
    private static func compose(_ shot: NSBitmapImageRep, _ title: String, _ subtitle: String, rounded: CGFloat) -> NSBitmapImageRep {
        let size = NSSize(width: 2880, height: 1800)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2880, pixelsHigh: 1800, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGradient(starting: NSColor(red: 0.09, green: 0.16, blue: 0.25, alpha: 1),
                   ending: NSColor(red: 0.09, green: 0.45, blue: 0.73, alpha: 1))!.draw(in: NSRect(origin: .zero, size: size), angle: -60)

        let center = NSMutableParagraphStyle()
        center.alignment = .center
        NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 112, weight: .bold),
                                                         .foregroundColor: NSColor.white, .paragraphStyle: center])
            .draw(in: NSRect(x: 100, y: 1800 - 300, width: 2680, height: 160))
        NSAttributedString(string: subtitle, attributes: [.font: NSFont.systemFont(ofSize: 58, weight: .medium),
                                                            .foregroundColor: NSColor.white.withAlphaComponent(0.8), .paragraphStyle: center])
            .draw(in: NSRect(x: 100, y: 1800 - 400, width: 2680, height: 90))

        // Fit the screenshot in the space below the caption.
        let box = NSSize(width: 2500, height: 1300)
        let pixels = NSSize(width: CGFloat(shot.pixelsWide), height: CGFloat(shot.pixelsHigh))
        let scale = min(box.width / pixels.width, box.height / pixels.height, 1.8)
        let drawn = NSSize(width: pixels.width * scale, height: pixels.height * scale)
        let frame = NSRect(x: (2880 - drawn.width) / 2, y: 60 + (box.height - drawn.height) / 2, width: drawn.width, height: drawn.height)
        let path = NSBezierPath(roundedRect: frame, xRadius: rounded * scale, yRadius: rounded * scale)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 60
        shadow.shadowOffset = NSSize(width: 0, height: -20)
        shadow.set()
        NSColor.white.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        shot.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private static func save(_ rep: NSBitmapImageRep, _ folder: URL, _ name: String) {
        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
    }
}
#endif
