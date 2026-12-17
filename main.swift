import SwiftUI

struct Overlay: View {
    @ObservedObject var scribe: Scribe
    @AppStorage("subtitleSize") var size = 25.0
    @State private var copied = false
    let panel: NSPanel
    @State private var original: NSRect?

    var body: some View {
        VStack(spacing: 9) {
            GeometryReader { bar in
                HStack(spacing: bar.size.width < 300 ? 7 : 15) {
                    HStack(spacing: 7) {
                        Circle().fill(scribe.live ? Color.mint : .orange).frame(width: 8, height: 8)
                        Menu(scribe.source.rawValue) {
                            ForEach(AudioSource.allCases, id: \.self) { source in
                                Button { scribe.source = source } label: {
                                    if source == scribe.source { Label(source.rawValue, systemImage: "checkmark") }
                                    else { Text(source.rawValue) }
                                }
                            }
                        }.menuStyle(.borderlessButton).fixedSize()
                        if !scribe.live { Text(scribe.status).lineLimit(1).help(scribe.status) }
                    }
                    Spacer(minLength: 0)
                    Button { size = max(16, size - 2) } label: { Image(systemName: "textformat.size.smaller") }
                        .help("Smaller text")
                    Button { size = min(48, size + 2) } label: { Image(systemName: "textformat.size.larger") }
                        .help("Larger text")
                    Divider().frame(height: 14)
                    Button {
                        let board = NSPasteboard.general
                        board.clearContents()
                        board.setString(scribe.captions.transcript, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                    .help("Copy session transcript")
                    .disabled(scribe.captions.fixed.isEmpty && scribe.captions.draft.isEmpty)
                    Button { scribe.running ? scribe.stop() : scribe.start() } label: {
                        Image(systemName: scribe.running ? "pause.fill" : "play.fill")
                    }.help(scribe.running ? "Pause audio" : "Resume audio")
                    Button { NSApp.terminate(nil) } label: { Image(systemName: "xmark") }.help("Stop subtitles")
                }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.78))
            .buttonStyle(.plain)
            .frame(height: 20)
            captionLines
        }
        .padding(.horizontal, 19).padding(.vertical, 14)
        .background(Color(white: 0.065).opacity(0.94), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.16)))
        .contentShape(Rectangle())
        .gesture(WindowDragGesture())
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.65))
                .padding(7).contentShape(Rectangle()).help("Drag to resize subtitles")
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let start = original ?? panel.frame
                    original = start
                    let w = max(panel.minSize.width, start.width + drag.translation.width)
                    let h = max(panel.minSize.height, start.height + drag.translation.height)
                    panel.setFrame(NSRect(x: start.minX, y: start.maxY - h, width: w, height: h), display: true)
                }.onEnded { _ in original = nil })
        }
        .preferredColorScheme(.dark)
    }

    private var captionLines: some View {
        let captions = scribe.captions
        let words = captions.fixed + captions.draft
        return Canvas { context, area in
            let line = ceil(size * 1.32)
            let capacity = max(1, Int(area.height / line))
            var rows: [[(GraphicsContext.ResolvedText, CGFloat)]] = [[]]
            var x = 0.0
            for (index, word) in words.enumerated() {
                if word.isEmpty { x = area.width; continue }
                let ink = index < captions.fixed.count ? Color.white : .white.opacity(0.62)
                let text = context.resolve(Text(word).font(.system(size: size, weight: .medium)).foregroundColor(ink))
                let width = text.measure(in: CGSize(width: .infinity, height: line)).width
                if x > 0 && x + width > area.width { rows.append([]); x = 0 }
                rows[rows.count - 1].append((text, x))
                x += width + size * 0.26
            }
            for (i, row) in rows.suffix(capacity).enumerated() {
                for (text, left) in row {
                    context.draw(text, at: CGPoint(x: left, y: line * (Double(i) + 0.5)), anchor: .leading)
                }
            }
        }
        .overlay(alignment: .leading) {
            if words.isEmpty {
                Text(scribe.live ? "Listening for speech…" : scribe.status)
                    .font(.system(size: size, weight: .medium)).foregroundStyle(.white.opacity(0.66))
            }
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let scribe = Scribe()
    let visible = NSScreen.main!.visibleFrame
    let panel = NSPanel(contentRect: NSRect(x: visible.midX - 380, y: visible.minY + 65, width: 760, height: 161),
                        styleMask: [.nonactivatingPanel, .resizable, .borderless], backing: .buffered, defer: false)
    panel.title = "Fast Captions"
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.contentView = NSHostingView(rootView: Overlay(scribe: scribe, panel: panel))
    panel.minSize = NSSize(width: 270, height: 94)
    panel.setFrameAutosaveName("LiveSubtitles")
    panel.orderFrontRegardless()
    scribe.start()
    app.run()
}
