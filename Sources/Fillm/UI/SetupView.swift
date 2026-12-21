import AppKit
import AVFoundation
import SwiftUI

struct SetupView: View {
    let model: SetupModel
    private var shortcuts: Shortcuts { .shared }
    private var cohere: CohereModel { .shared }

    var body: some View {
        VStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // The last page says it itself.
            if !isDone { SpeechPill().padding(.bottom, 16) }
            HStack {
                if model.step != .welcome { Button("Back") { model.back() }.look(prominent: false) }
                Spacer()
                primary
            }
            .controlSize(.large)
            .overlay {
                HStack(spacing: 7) {
                    ForEach(SetupStep.allCases, id: \.self) { s in
                        Circle().fill(s == model.step ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary)).frame(width: 6, height: 6)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Step \(model.step.rawValue + 1) of \(SetupStep.allCases.count)")
            }
        }
        .padding(EdgeInsets(top: 48, leading: 24, bottom: 24, trailing: 24))
        .frame(width: 500, height: 560)
        .tint(Look.red)
    }

    @ViewBuilder private var content: some View {
        switch model.step {
        case .welcome:
            page(nil, "Show your agent what to change", nil) {
                points {
                    point("record.circle", "Record while you talk", "\(shortcuts.how(.record).capitalizedFirst) to start, and again to stop.")
                    point("pencil.tip.crop.circle", "Draw on the screen", "\(shortcuts.howToDraw.capitalizedFirst) to draw.")
                    point("text.bubble", "It lands in your agent's chat", "As a transcript with pictures of what you pointed at.")
                }
            }
        case .privacy:
            page("laptopcomputer", "Everything stays on your Mac", nil) {
                points {
                    point("icloud.slash", "Your recordings are never uploaded")
                    point("waveform", "Transcription happens in real time on your Mac")
                    point("trash", "Automatically deleted after \(days)")
                }
            }
        case .permissions:
            page("hand.raised.fill", "Let it see and hear", "Everything stays on your Mac.", .blue) {
                VStack(spacing: 0) {
                    permission("mic", "Microphone", microphoneText, on: p.microphone == .authorized, warns: p.microphoneIsOff || (p.microphone == .authorized && !p.hasMicrophone)) {
                        Button(p.microphone == .notDetermined ? "Allow…" : "Open Settings") { model.turnOn(.microphone) }
                    }
                    Divider().padding(.leading, 54)
                    permission("rectangle.dashed.badge.record", "Screen Recording", screenText, on: p.screen, help: model.showsListHint && !model.needsRestart && !p.screen) {
                        if model.needsRestart {
                            Button("Restart Fillm") { SetupModel.reopen() }
                        } else {
                            Button(model.askedForScreen ? "Open Settings" : "Allow…") { model.turnOn(.screen) }
                        }
                    }
                    Divider().padding(.leading, 54)
                    permission("command", usesLoneKey ? "Shortcuts and pasting" : "Paste for you", pasteText, on: p.accessibility) {
                        Button("Open Settings") { model.turnOn(.accessibility) }
                    }
                }
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                if p.screen, p.microphone == .authorized, !p.accessibility {
                    Button("Skip, and \(usesLoneKey ? "use \(Shortcuts.Action.voiceNote.combination.label) and ⌘V" : "press ⌘V") instead") { model.next() }.buttonStyle(.link)
                }
                if p.screen, p.microphoneIsOff {
                    Button("Continue Without Voice") { model.next() }
                }
            }
        case .record:
            if isDone {
                page("checkmark.circle.fill", "Done", doneText, .green) { EmptyView() }
            } else {
                page("record.circle", "Make your first recording", "Say what you'd change about something on your screen.") { GuideSteps(model: model) }
            }
        }
    }

    private var isDone: Bool { model.step == .record && model.guide == .done }

    private var doneText: String {
        if model.isCopied { return "It's on your clipboard. Paste it into your agent's chat." }
        switch cohere.state {
        case .downloading(let part, _): return "Your words will be added as soon as\nthe speech model finishes (\(Int(part * 100))%)."
        case .preparing: return "Your words will be added as soon as the speech model is ready."
        case .off, .ready, .failed: return "It's almost on your clipboard."
        }
    }

    private var p: Permissions { model.permissions }
    private var days: String { Settings.shared.keepDays == 1 ? "1 day" : "\(Settings.shared.keepDays) days" }

    private var microphoneText: String {
        if p.microphone == .restricted { return "It isn't allowed on this Mac. Ask whoever manages it." }
        if p.microphone == .denied { return "It's turned off for Fillm in System Settings." }
        if p.microphone == .authorized, !p.hasMicrophone { return "No microphone found. Plug one in." }
        return "So your agent knows what you said."
    }

    private var usesLoneKey: Bool { shortcuts.set[.voiceNote]?.isLone == true }

    private var pasteText: String {
        let what = shortcuts.set[.voiceNote].map { $0.isLone ? "Lets \($0.label) work, and pastes for you." : "" } ?? ""
        return "Recommended. \(what.isEmpty ? "Or press ⌘V yourself." : what) macOS calls this \(pasteName)."
    }

    /// The name of the page in System Settings.
    private var pasteName: String {
        if #available(macOS 27, *) { "Device Control and Data Access" } else { "Accessibility" }
    }

    private var screenText: String {
        if model.needsRestart { return "It's on. Fillm has to restart to use it." }
        return model.askedForScreen && !p.screen ? "Turn on Fillm in System Settings." : "So your agent can see what you see."
    }

    /// One button that always goes on, to the next missing permission first.
    @ViewBuilder private var primary: some View {
        switch model.step {
        case .welcome, .privacy: button("Continue") { model.next() }
        case .permissions:
            if p.microphone != .authorized {
                button(p.microphone == .notDetermined ? "Allow Microphone" : "Open System Settings") { model.turnOn(.microphone) }
            } else if !p.screen, model.needsRestart {
                button("Restart Fillm") { SetupModel.reopen() }
            } else if !p.screen {
                button(model.askedForScreen ? "Open System Settings" : "Allow Screen Recording") { model.turnOn(.screen) }
            } else if !p.accessibility {
                button("Open System Settings") { model.turnOn(.accessibility) }
            } else {
                button("Continue") { model.next() }
            }
        case .record:
            if isDone { button("Done") { model.next() } } else { Button("Skip") { model.next() }.buttonStyle(.plain).foregroundStyle(.secondary) }
        }
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(minWidth: 72) }.keyboardShortcut(.defaultAction).look(prominent: true)
    }

    private func page(_ symbol: String?, _ title: String, _ text: String?, _ color: Color = Look.red, @ViewBuilder _ more: () -> some View) -> some View {
        VStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 46, weight: .medium)).symbolRenderingMode(.hierarchical)
                    .foregroundStyle(color).frame(height: 64).accessibilityHidden(true)
            } else {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96).accessibilityHidden(true)
            }
            Text(title).font(.title.bold()).multilineTextAlignment(.center)
            if let text { Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 400) }
            VStack(spacing: 14) { more() }.padding(.top, 10)
        }
    }

    private func points(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 18) { content() }
    }

    private func point(_ symbol: String, _ title: String, _ text: String? = nil) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(Look.red).frame(width: 34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let text { Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func permission(_ symbol: String, _ title: String, _ text: String, on: Bool, warns: Bool = false, help: Bool = false, @ViewBuilder _ action: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(.secondary).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(warns ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).fixedSize(horizontal: false, vertical: true)
                if help {
                    Text("Not in the list? Click + there and choose Fillm.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Show Fillm in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }.buttonStyle(.link).font(.callout)
                }
            }
            Spacer(minLength: 8)
            if on { StatusLabel(on: true) } else { action() }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }
}

/// What to do in the first recording. The next step shows up once the one before is done.
struct GuideSteps: View {
    let model: SetupModel
    private var shortcuts: Shortcuts { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            step(.start, "\(shortcuts.press(.record) ?? "Choose Start Recording in Fillm's menu") to start your first recording")
            step(.draw, "\(shortcuts.howToDraw.capitalizedFirst) to draw on your screen")
            step(.stop, shortcuts.press(.record).map { "\($0) again to stop" } ?? "Choose Stop Recording in Fillm's menu")
        }
    }

    @ViewBuilder private func step(_ step: SetupModel.Guide, _ text: String) -> some View {
        if step.rawValue <= model.guide.rawValue {
            let isDone = step.rawValue < model.guide.rawValue
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle").foregroundStyle(isDone ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                    .contentTransition(.symbolEffect(.replace)).accessibilityLabel(isDone ? "Done" : "To do")
                Text(text).fontWeight(isDone ? .regular : .semibold).foregroundStyle(isDone ? .secondary : .primary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .transition(.opacity)
        }
    }
}

struct CornerGuide: View {
    let model: SetupModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GuideSteps(model: model).font(.system(size: 13))
            .padding(.horizontal, 16).padding(.vertical, 14).frame(maxWidth: 400, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            .pane(20).padding(Look.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: model.guide)
    }
}
