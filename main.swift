import SwiftUI

extension Speaker {
    var color: Color { [.mint, .orange, .cyan, .pink, .yellow, .purple][(number - 1) % 6] }
}

struct SpeakerEditor: View {
    let edit: SpeakerEdit
    var speaker: Speaker { edit.turn.speaker }
    var quote: String { edit.turn.words.map(\.text).joined(separator: " ") }
    let scribe: Scribe
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if edit.renameIdentity { Text("Rename saved speaker").font(.headline) }
            else if !quote.isEmpty { Text(quote).lineLimit(3).fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary) }
            TextField("Name or initials", text: $name).focused($focused).onSubmit {
                scribe.apply(edit, name.trimmingCharacters(in: .whitespacesAndNewlines))
                dismiss()
            }
            if let error = scribe.profiles.error ?? speaker.problem { Text(error).foregroundStyle(.orange) }
            else if !speaker.identified { Text("Waiting for enough speech to remember this voice.").font(.caption) }
            if !edit.renameIdentity, SpeakerEdit.saveCorrections {
                Text(edit.audio == nil ? "Saves correction without audio." : "Saves this clip on your Mac.").font(.caption)
            }
        }.frame(width: 240).padding(12).onAppear {
            name = edit.name
            focused = true
        }
    }
}
struct Overlay: View {
    @ObservedObject var scribe: Scribe
    @AppStorage("subtitleSize") var size = 25.0
    @State private var copied = false
    let panel: NSPanel
    @State private var original: NSRect?
    @State private var editing: SpeakerEdit?

    private func choices<T: RawRepresentable & Hashable>(_ choice: Binding<T>, _ options: [T]) -> some View where T.RawValue == String {
        ForEach(options, id: \.self) { option in
            Button { choice.wrappedValue = option } label: {
                if option == choice.wrappedValue { Label(option.rawValue, systemImage: "checkmark") }
                else { Text(option.rawValue) }
            }
        }
    }
    private func selector<T: RawRepresentable & Hashable>(_ choice: Binding<T>, _ options: [T],
                                                          icon: String?) -> some View where T.RawValue == String {
        Menu {
            choices(choice, options)
        } label: {
            if let icon { Image(systemName: icon) }
            else { Text(choice.wrappedValue.rawValue) }
        }.menuStyle(.borderlessButton).fixedSize().help(choice.wrappedValue.rawValue)
    }

    var body: some View {
        VStack(spacing: 9) {
            GeometryReader { bar in
                HStack(spacing: bar.size.width < 330 ? 6 : 12) {
                    HStack(spacing: 7) {
                        let compact = bar.size.width < 385
                        selector($scribe.source, AudioSource.allCases, icon: compact ? "speaker.wave.2" : nil)
                        selector($scribe.engine, Scribe.Engine.allCases, icon: compact ? "waveform" : nil)
                        if let error = scribe.recordingError ?? scribe.profiles.error ?? scribe.correctionError {
                            Text(error).foregroundStyle(.orange).lineLimit(1).help(error)
                        } else if !scribe.live { Text(scribe.status).lineLimit(1).help(scribe.status) }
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
                    .disabled(scribe.captions.isEmpty)
                    Menu {
                        Section("Default Input") { choices($scribe.defaultInput, AudioSource.allCases) }
                    } label: { Image(systemName: "gearshape") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Settings").help("Settings")
                    let recording = scribe.recording != nil
                    let action = recording ? "Stop recording" : "Start recording"
                    Button(action: scribe.toggleRecording) {
                        Image(systemName: recording ? "stop.circle.fill" : "record.circle")
                            .font(.system(size: 16))
                            .foregroundStyle(recording ? Color.red : Color.white.opacity(0.78))
                            .frame(width: 20, height: 20).contentShape(Rectangle())
                    }
                    .accessibilityLabel(action).help(action)
                    .disabled(!scribe.live)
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

    private struct Row {
        let turn: Turn?
        var fixed = "", draft = ""
    }

    private func lines(width: CGFloat, count: Int) -> [Row] {
        let captions = scribe.captions, font = NSFont.systemFont(ofSize: size, weight: .medium)
        var rows: [Row] = []
        for (n, part) in (captions.recent + [captions.current]).enumerated() {
            let words = part.words + (n == captions.recent.count ? captions.draft : [])
            var x = 0.0, turn: Turn?
            for (i, word) in words.enumerated() {
                let next = i < part.turns.count ? part.turns[i] : nil
                let changed = next != nil && next?.speaker !== turn?.speaker
                if changed { turn = next }
                let w = (word as NSString).size(withAttributes: [.font: font]).width
                if i == 0 || changed || x + w > width { rows.append(Row(turn: turn)); x = 0 }
                let token = (x == 0 ? "" : " ") + word
                if i < part.words.count { rows[rows.count - 1].fixed += token }
                else { rows[rows.count - 1].draft += token }
                x += w + size * 0.27
            }
        }
        return Array(rows.suffix(count))
    }

    private var captionLines: some View {
        let captions = scribe.captions, height = ceil(size * 1.32)
        return GeometryReader { area in
            let gutter = min(size * 2.4, area.size.width * 0.24)
            let rows = lines(width: area.size.width - gutter, count: max(1, Int(area.size.height / height)))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows.indices, id: \.self) { i in
                    let row = rows[i]
                    HStack(spacing: 0) {
                        Group {
                            if let turn = row.turn, i == 0 || rows[i-1].turn?.speaker !== turn.speaker {
                                let speaker = turn.speaker
                                Button { editing = scribe.edit(turn) } label: {
                                    Text(speaker.label).font(.system(size: size * 0.65, weight: speaker.confirmed ? .bold : .regular))
                                        .opacity(speaker.alias.isEmpty ? 0.65 : 1)
                                        .minimumScaleFactor(0.65).padding(.trailing, 6)
                                        .frame(width: gutter, height: height, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain).foregroundStyle(speaker.color).help("Correct speaker: \(speaker.label)")
                                    .contextMenu {
                                        if speaker.identified && !speaker.alias.isEmpty {
                                            Button("Rename saved speaker…") { editing = scribe.edit(turn, renameIdentity: true) }
                                        }
                                        Button("Forget voice", role: .destructive) { scribe.profiles.forget(speaker) }
                                    }
                            } else { Color.clear }
                        }.frame(width: gutter, alignment: .leading)
                        (Text(row.fixed) + Text(row.draft).foregroundColor(.white.opacity(0.62)))
                            .font(.system(size: size, weight: .medium)).foregroundStyle(.white).minimumScaleFactor(0.8)
                    }.frame(height: height).lineLimit(1)
                }
            }
        }
        .popover(item: $editing) { SpeakerEditor(edit: $0, scribe: scribe) }
        .overlay(alignment: .leading) {
            if captions.isEmpty {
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
    signal(SIGTERM, SIG_IGN)
    let quit = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    quit.setEventHandler { app.terminate(nil) }
    quit.resume()
    _ = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: app, queue: .main) { _ in
        MainActor.assumeIsolated { scribe.stop() }
    }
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
    withExtendedLifetime(quit) { app.run() }
}
