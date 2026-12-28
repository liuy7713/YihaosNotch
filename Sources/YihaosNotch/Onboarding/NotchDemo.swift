import SwiftUI

/// A small looping animation of the top of a MacBook screen, in three scenes that
/// match the tips beside it (`activeTip` follows along so the right one lights up):
/// 0. the closed notch speaks up on its own: music, charging, a meeting countdown, and a
///    click on that opens the panel on the meeting;
/// 1. resting the pointer opens it, then a two-finger swipe does;
/// 2. in the open panel, the clock, cup (which fills), camera and gear are clicked in turn;
/// 3. a photo is dragged onto the notch, dropped, and turned into a JPEG, which is still in
///    the tray when the panel is opened again; then, on a Mac
///    with Apple's AI, a document is dropped and asked about;
/// 4. the gear is right-clicked, Clean Keyboard chosen, and a countdown runs;
/// 5. two files are dropped one after the other, held meanwhile, and swapped round;
/// 6. a coding agent needs input, and a click on its wings goes to it; then the counter in
///    the open panel lists the sessions;
/// 7. the clock is clicked, Pomodoro chosen, and focus gives way to a break;
/// 8. on a screen without a notch, the lip pops out to meet a file being dragged.
/// With Reduce Motion it's a still picture of the open panel.
struct NotchDemo: View {
    @Binding var activeTip: Int
    /// For people updating: the newest scene plays first, then the usual loop.
    var startsWithNew = false
    /// This Mac's screen has no notch, so every scene plays on one without.
    var isDrawnHere = false
    /// This Mac has Apple's AI: documents can be asked about.
    var canAsk = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = false
    @State private var wing: Wing?
    @State private var highlight: HeaderItem?
    @State private var pointer = Spot.away
    @State private var pointerVisible = false
    @State private var fingersVisible = false
    @State private var fingersDown = false
    @State private var convertStage: ConvertStage?
    @State private var askStage: AskStage?
    @State private var file = Spot.fileStart
    @State private var fileVisible = false
    @State private var chipPressed = false
    @State private var cleanStage: CleanStage?
    @State private var cleanBar: CGFloat = 1
    @State private var holdStage: HoldStage?
    @State private var agentsStage: AgentsStage?
    @State private var cupIsFull = false
    /// The meeting's row stands out: the notch was clicked for it.
    @State private var meetingLit = false
    /// The tray in the header has the last conversion; `trayOpen` once it's clicked.
    @State private var showsTray = false
    @State private var trayOpen = false
    @State private var showingTiles = false
    @State private var tilePressed = false
    /// Scene 8 is on a screen without a notch whatever this Mac's is like.
    @State private var showsLip = false
    @State private var pull: DragPull?

    private let screenSize = CGSize(width: 280, height: 178)
    private let closedSize = CGSize(width: 62, height: 13)
    private static let pages = "1, 4-6"
    private let openSize = CGSize(width: 230, height: 82)
    /// Wider for an agent, whose wings are words.
    private var wingWidth: CGFloat { wing == .agent ? 44 : isDrawn ? 24 : 30 }
    private var isDrawn: Bool { isDrawnHere || showsLip }
    /// The width hidden behind the hardware notch.
    private var gap: CGFloat { isDrawn ? 0 : closedSize.width }

    enum Wing { case music, meeting, charging, holding, agent, focus, rest }

    /// The holding scene's panel: the first file's drop and the second's, the two of
    /// them in order, then swapped.
    enum HoldStage { case drop, add, strip, swapped }

    /// The agents scene's panel: the counter in the header, then the list it opens.
    enum AgentsStage { case counter, list }

    /// The converting scene's panel: the drop well, the formats, then done.
    enum ConvertStage { case drop, chips, done }

    /// The document scenes' panel: the drop well, the buttons (Ask… or Pick pages… lit once
    /// clicked), then an answer, or the pages being typed and the new PDF.
    enum AskStage: Equatable { case drop, chips, chosen, answer, picking, pages(typed: String), made }

    /// The Clean Keyboard scene: the gear's menu (with the item lit once chosen), the
    /// countdown, then "Back on".
    enum CleanStage: Equatable {
        case menu(chosen: Bool)
        case counting(Int)
        case done

        var isMenu: Bool {
            if case .menu = self { return true }
            return false
        }
    }

    /// The open panel's header controls, with their centres measured from the middle
    /// of the notch (the clock sits left of the hardware notch, the icons right of it).
    enum HeaderItem: CaseIterable {
        case clock, cup, camera, gear

        var x: CGFloat {
            switch self {
            case .clock: -50
            case .cup: 44
            case .camera: 58
            case .gear: 72
            }
        }
    }

    /// Where the pointer is, as an offset of its centre from the top middle. The arrow's
    /// tip sits about 4 pt left of and 6 pt above that centre.
    enum Spot: Equatable {
        case away, notch, leaving
        /// Just under the lip, so what it says can be read past the file.
        case lip
        case item(HeaderItem)
        /// Where the photo starts, and the JPEG button in the open panel.
        case fileStart, chip
        /// "Ask…" in the open panel.
        case ask
        /// "Pick pages…" beside it, then the button its box has.
        case pickPages, makePDF
        /// "Clean Keyboard" in the gear's menu.
        case menuItem
        /// The two held files' places in the open panel.
        case firstHeld, secondHeld
        /// The right wing.
        case wing
        /// The Pomodoro tile in the open panel.
        case pomodoro
        /// The agents' counter in the open panel's header.
        case counter

        var offset: CGSize {
            switch self {
            case .away: CGSize(width: 70, height: 118)
            case .notch: CGSize(width: 4, height: 4)
            case .lip: CGSize(width: 4, height: 22)
            case .leaving: CGSize(width: -84, height: 128)
            case .item(let item): CGSize(width: item.x + 4, height: 12)
            case .fileStart: CGSize(width: -78, height: 112)
            case .chip: CGSize(width: Self.chipX + 4, height: Self.chipY + 6)
            case .ask: CGSize(width: Self.chipX + 46, height: 62)
            case .pickPages: CGSize(width: Self.chipX + 13, height: 62)
            case .makePDF: CGSize(width: 32, height: 48)
            case .firstHeld: CGSize(width: -72, height: 48)
            case .secondHeld: CGSize(width: -36, height: 48)
            case .wing: CGSize(width: 54, height: 11)
            case .pomodoro: CGSize(width: 56, height: 62)
            case .counter: CGSize(width: Self.counterX + 4, height: 12)
            case .menuItem: CGSize(width: Self.menuX + 6, height: Self.menuY + 21)
            }
        }

        /// The gear menu's centre and top, from the top middle.
        static let menuX: CGFloat = 80
        static let menuY: CGFloat = 16

        static let counterX: CGFloat = 43

        static let chipX: CGFloat = 8
        static let chipY: CGFloat = 46
    }

    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.2), Color(white: 0.1)],
                                     startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.hairline)
            // A faint menu bar, so it reads as the top of a screen.
            Rectangle()
                .fill(Color.white.opacity(0.07))
                .frame(height: closedSize.height)

            notch
            fingers
            DemoFile(isDocument: askStage != nil)
                .offset(CGSize(width: file.offset.width - 2, height: file.offset.height - 8))
                .opacity(fileVisible ? 1 : 0)
                .scaleEffect(fileVisible ? 1 : 0.6)
            Image(systemName: "cursorarrow")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 1.5, y: 1)
                .offset(pointer.offset)
                .opacity(pointerVisible ? 1 : 0)
        }
        .frame(width: screenSize.width, height: screenSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityHidden(true)
        .task { await loop() }
    }

    // MARK: The notch

    private var shapeSize: CGSize {
        if isOpen { return openSize }
        if isDrawn {
            switch pull {
            case .far: return CGSize(width: 40, height: 8)
            case .near: return CGSize(width: 66, height: 14)
            case .over: return CGSize(width: 76, height: 18)
            case nil: if wing == nil { return CGSize(width: 26, height: 3) }
            }
        }
        return CGSize(width: gap + (wing == nil ? 0 : wingWidth * 2), height: closedSize.height)
    }

    private var isLip: Bool { isDrawn && !isOpen && wing == nil && pull == nil }

    private var notch: some View {
        let topRadius: CGFloat = isOpen ? 8 : isLip ? 1 : 4
        return ZStack(alignment: .top) {
            NotchShape(topRadius: topRadius, bottomRadius: isOpen ? 16 : isLip ? 1.5 : 5)
                .fill(Color.black)
            if isOpen {
                openContent
                    .transition(.opacity.animation(.easeOut(duration: 0.2).delay(0.12)))
            } else if let pull {
                pulled(pull)
                    .transition(.opacity.animation(.easeOut(duration: 0.15)))
            } else if let wing {
                wings(wing)
                    .id(wing)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            }
        }
        .frame(width: shapeSize.width + topRadius * 2, height: shapeSize.height)
    }

    /// The lip, popped out while a file's being dragged.
    private func pulled(_ pull: DragPull) -> some View {
        HStack(spacing: 3) {
            Image(systemName: pull == .far ? "tray.and.arrow.down.fill" : "arrow.down.circle.fill")
                .font(.system(size: pull == .far ? 5 : 6.5, weight: .semibold))
            if pull != .far {
                Text(pull == .over ? "Let go to convert" : "Drop to convert")
                    .font(.system(size: 5.5, weight: .semibold))
                    .fixedSize()
            }
        }
        .foregroundStyle(Theme.primary)
        .frame(width: shapeSize.width, height: shapeSize.height)
    }

    private func wings(_ wing: Wing) -> some View {
        HStack(spacing: 0) {
            Group {
                switch wing {
                case .music:
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Self.artwork)
                        .frame(width: 9, height: 9)
                case .meeting:
                    Circle().fill(Color.blue).frame(width: 5, height: 5)
                case .charging:
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(Theme.charge)
                case .holding:
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(Theme.primary)
                case .agent:
                    HStack(spacing: 2.5) {
                        Circle().fill(Theme.attention).frame(width: 3.5, height: 3.5)
                        Text("Claude")
                            .font(.system(size: 6, weight: .semibold))
                            .foregroundStyle(Theme.primary)
                    }
                case .focus, .rest:
                    Text(wing == .focus ? "Focus" : "Break")
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(Theme.primary)
                }
            }
            .frame(width: wingWidth)
            Spacer(minLength: gap)
            Group {
                switch wing {
                case .music:
                    DemoBars()
                case .meeting:
                    Text("4 min")
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(Theme.primary)
                case .charging:
                    Text("65 W")
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(Theme.primary)
                case .holding:
                    Text("1")
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundStyle(Theme.primary)
                case .agent:
                    Text("Needs input")
                        .font(.system(size: 6, weight: .semibold))
                        .foregroundStyle(Theme.attention)
                        .fixedSize()
                case .focus, .rest:
                    Text(wing == .focus ? "25:00" : "5:00")
                        .font(.system(size: 7, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.primary)
                }
            }
            .frame(width: wingWidth)
        }
        .frame(width: gap + wingWidth * 2, height: closedSize.height)
    }

    /// The open panel in miniature: the header's clock, cup, camera and gear at their real
    /// places, then placeholder shapes for the music and calendar cards.
    private var openContent: some View {
        ZStack(alignment: .top) {
            Capsule().fill(Theme.tertiary)
                .frame(width: 20, height: 3)
                .frame(height: closedSize.height)
                .offset(x: HeaderItem.clock.x - 26)
            Text("17:43")
                .font(.system(size: 7, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.primary)
                .frame(width: 24, height: closedSize.height)
                .offset(x: HeaderItem.clock.x)

            ForEach([(HeaderItem.cup, cupIsFull ? "cup.and.saucer.fill" : "cup.and.saucer"),
                     (.camera, "video.fill"), (.gear, "gearshape.fill")], id: \.0) { item, symbol in
                Image(systemName: symbol)
                    .font(.system(size: 6.5, weight: .semibold))
                    .foregroundStyle(item == .cup && cupIsFull ? Theme.primary : Theme.secondary)
                    .frame(width: 13, height: closedSize.height)
                    // The counter goes before them.
                    .offset(x: item.x + (agentsStage == nil && !showsTray ? 0 : 15))
            }
            if showsTray {
                Image(systemName: "tray.fill")
                    .font(.system(size: 6.5, weight: .semibold))
                    .foregroundStyle(trayOpen ? Color.black : Theme.primary)
                    .frame(width: 13, height: 10)
                    .background(Capsule().fill(trayOpen ? Theme.primary : .clear))
                    .frame(height: closedSize.height)
                    .offset(x: Spot.counterX)
            }
            if let agentsStage {
                HStack(spacing: 2) {
                    Circle().fill(Theme.attention).frame(width: 3.5, height: 3.5)
                    Text("3").font(.system(size: 6.5, weight: .semibold))
                }
                .foregroundStyle(agentsStage == .list ? Color.black : Theme.primary)
                .frame(width: 17, height: 10)
                .background(Capsule().fill(agentsStage == .list ? Theme.primary : .clear))
                .frame(height: closedSize.height)
                .offset(x: Spot.counterX)
            }
            if BatteryService.isLaptop {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .strokeBorder(Theme.tertiary, lineWidth: 0.8)
                    .frame(width: 11, height: 6)
                    .frame(height: closedSize.height)
                    .offset(x: agentsStage == nil && !showsTray ? 89 : 102)
            }

            if let highlight {
                Capsule()
                    .strokeBorder(Theme.today, lineWidth: 1.2)
                    .frame(width: highlight == .clock ? 30 : 15, height: 15)
                    .offset(x: highlight.x, y: -1)
                    .transition(.scale(scale: 1.6).combined(with: .opacity))
            }

            if let convertStage {
                convertContent(convertStage)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            } else if let askStage {
                askContent(askStage)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            } else if let holdStage {
                holdContent(holdStage)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            } else if let cleanStage, !cleanStage.isMenu {
                cleanContent(cleanStage)
                    .padding(.horizontal, 22)
                    .padding(.top, 25)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            } else if showingTiles {
                timerTiles
                    .padding(.horizontal, 22)
                    .padding(.top, 25)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            } else {
                demoContent
                    .padding(.horizontal, 22)
                    .padding(.top, 25)
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            }

            if case .menu(let chosen) = cleanStage {
                gearMenu(chosen: chosen)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top))
                        .animation(.easeOut(duration: 0.15)))
            }
        }
    }

    /// The gear's right-click menu in miniature.
    private func gearMenu(chosen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(["Settings…", "Clean Keyboard", "Quit"], id: \.self) { title in
                let lit = chosen && title == "Clean Keyboard"
                Text(title)
                    .font(.system(size: 5.5, weight: .medium))
                    .foregroundStyle(lit ? Color.white : Theme.primary)
                    .frame(width: 50, height: 8, alignment: .leading)
                    .padding(.horizontal, 3)
                    .background(RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(lit ? Color.blue : .clear))
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color(white: 0.2)))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
        .offset(x: Spot.menuX, y: Spot.menuY)
    }

    /// Clean Keyboard's panel in miniature: the countdown and its bar, then "Back on".
    private func cleanContent(_ stage: CleanStage) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Group {
                    if case .counting(let seconds) = stage {
                        Text("\(seconds)")
                            .contentTransition(.numericText(countsDown: true))
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Theme.charge)
                    }
                }
                .font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(Theme.primary)
                .frame(height: 22, alignment: .leading)
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.fillStrong)
                    Capsule().fill(Theme.primary).frame(width: 50 * cleanBar)
                }
                .frame(width: 50, height: 2.5)
                .opacity(stage == .done ? 0 : 1)
            }
            .frame(width: 60, alignment: .leading)
            Rectangle().fill(Theme.hairline).frame(width: 0.5, height: 34)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 3) {
                    Image(systemName: "keyboard")
                    Text(stage == .done ? "Back on" : "Keys off")
                }
                .font(.system(size: 6.5, weight: .semibold))
                .foregroundStyle(Theme.primary)
                Capsule().fill(Theme.tertiary).frame(width: 58, height: 3)
                Capsule().fill(Theme.fillStrong).frame(width: 44, height: 3)
            }
            Spacer(minLength: 0)
        }
        .animation(.snappy(duration: 0.3), value: stage)
    }

    /// The converting panel in miniature, laid out by offsets from the top middle so
    /// the pointer can land on the JPEG button.
    @ViewBuilder
    private func convertContent(_ stage: ConvertStage) -> some View {
        switch stage {
        case .drop:
            dropWell("Drop to convert")
        case .chips, .done:
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Self.artwork)
                    .frame(width: 24, height: 24)
                    .offset(x: -78, y: 30)
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(Theme.primary).frame(width: 34, height: 4)
                    Capsule().fill(Theme.tertiary).frame(width: 24, height: 3)
                }
                .frame(width: 40, alignment: .leading)
                .offset(x: -40, y: 36)
                if stage == .chips {
                    Text("Convert to")
                        .font(.system(size: 5.5, weight: .semibold))
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 60, alignment: .leading)
                        .offset(x: Spot.chipX + 14, y: Spot.chipY - 16)
                    HStack(spacing: 3) {
                        ForEach(["JPEG", "PNG", "PDF", "Text"], id: \.self) { format in
                            chip(format, width: 20, lit: format == "JPEG")
                                .scaleEffect(format == "JPEG" && chipPressed ? 0.85 : 1)
                        }
                    }
                    .frame(width: 89, alignment: .leading)
                    .offset(x: Spot.chipX + 34.5, y: Spot.chipY - 4.5)
                } else {
                    HStack(spacing: 3) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Theme.charge)
                        Text("Saved to Downloads")
                            .foregroundStyle(Theme.primary)
                    }
                    .font(.system(size: 6.5, weight: .semibold))
                    .frame(width: 90, alignment: .leading)
                    .offset(x: Spot.chipX + 37, y: Spot.chipY - 10)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
        }
    }

    private func chip(_ title: String, width: CGFloat, lit: Bool) -> some View {
        Text(title)
            .font(.system(size: 5.5, weight: .bold))
            .foregroundStyle(lit ? Color.black : Theme.primary)
            .frame(width: width, height: 9)
            .background(Capsule().fill(lit ? Theme.primary : Theme.fillStrong))
    }

    /// The panel with a document in it in miniature: what it can become and what it can be
    /// asked, then an answer.
    @ViewBuilder
    private func askContent(_ stage: AskStage) -> some View {
        switch stage {
        case .drop:
            dropWell("Drop to convert")
        case .chips, .chosen, .picking:
            ZStack(alignment: .top) {
                DemoPage()
                    .frame(width: 20, height: 25)
                    .offset(x: -78, y: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(Theme.primary).frame(width: 34, height: 4)
                    Capsule().fill(Theme.tertiary).frame(width: 24, height: 3)
                }
                .frame(width: 40, alignment: .leading)
                .offset(x: -40, y: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Convert to")
                    HStack(spacing: 3) {
                        chip("PNG", width: 20, lit: false)
                        chip("Text", width: 20, lit: false)
                    }
                    Text("Or")
                        .padding(.top, 2)
                    HStack(spacing: 3) {
                        chip("Pick pages…", width: 38, lit: stage == .picking)
                            .scaleEffect(chipPressed && stage == .picking ? 0.85 : 1)
                        if canAsk {
                            chip("Ask…", width: 20, lit: stage == .chosen)
                                .scaleEffect(chipPressed && stage == .chosen ? 0.85 : 1)
                        }
                    }
                }
                .font(.system(size: 5.5, weight: .semibold))
                .foregroundStyle(Theme.secondary)
                .frame(width: 80, alignment: .leading)
                .offset(x: Spot.chipX + 30, y: 25)
            }
        case .pages(let typed):
            VStack(alignment: .leading, spacing: 4) {
                Text("Which pages?")
                    .font(.system(size: 7, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                HStack(spacing: 4) {
                    Text(typed.isEmpty ? Self.pages : typed)
                        .font(.system(size: 6.5, weight: .medium))
                        .foregroundStyle(typed.isEmpty ? Theme.tertiary : Theme.primary)
                        .padding(.horizontal, 6)
                        .frame(width: 100, height: 12, alignment: .leading)
                        .background(Capsule().fill(Theme.fill))
                    Text("Make PDF")
                        .font(.system(size: 5.5, weight: .bold))
                        .foregroundStyle(typed == Self.pages ? Color.black : Theme.tertiary)
                        .frame(width: 36, height: 12)
                        .background(Capsule().fill(typed == Self.pages ? Theme.primary : Theme.fill))
                        .scaleEffect(chipPressed ? 0.85 : 1)
                }
                Text(typed == Self.pages ? "A new PDF with 4 pages of 12." : "It has 12 pages.")
                    .font(.system(size: 5.5, weight: .medium))
                    .foregroundStyle(Theme.secondary)
            }
            .frame(width: 186, alignment: .leading)
            .offset(y: 28)
        case .made:
            HStack(spacing: 10) {
                DemoPage().frame(width: 20, height: 25)
                HStack(spacing: 3) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.charge)
                    Text("Saved to Downloads")
                        .foregroundStyle(Theme.primary)
                }
                .font(.system(size: 6.5, weight: .semibold))
            }
            .offset(y: 34)
        case .answer:
            VStack(alignment: .leading, spacing: 4) {
                Text("When does the train leave?")
                    .font(.system(size: 6, weight: .medium))
                    .foregroundStyle(Theme.secondary)
                Text("At 09:40, from platform 3.")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(Theme.primary)
                Text("Ask something else")
                    .font(.system(size: 5.5, weight: .medium))
                    .foregroundStyle(Theme.tertiary)
                    .padding(.horizontal, 5)
                    .frame(width: 186, height: 11, alignment: .leading)
                    .background(Capsule().fill(Theme.fill))
                    .padding(.top, 6)
            }
            .frame(width: 186, alignment: .leading)
            .offset(y: 25)
        }
    }

    private func dropWell(_ title: String) -> some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(Theme.tertiary, style: StrokeStyle(lineWidth: 0.8, dash: [3, 2.5]))
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.fill))
            .overlay {
                VStack(spacing: 2) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 9, weight: .medium))
                    Text(title)
                        .font(.system(size: 6.5, weight: .semibold))
                }
                .foregroundStyle(Theme.primary)
            }
            .frame(width: 186, height: 50)
            .offset(y: 23)
    }

    /// The held files in miniature: the drop wells, then the two in merging order.
    @ViewBuilder
    private func holdContent(_ stage: HoldStage) -> some View {
        switch stage {
        case .drop: dropWell("Drop to convert")
        case .add: dropWell("Drop to add")
        case .strip, .swapped:
            let swapped = stage == .swapped
            ZStack(alignment: .top) {
                Text("Merge order")
                    .font(.system(size: 5.5, weight: .semibold))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 60, alignment: .leading)
                    .offset(x: -59, y: 20)
                heldFile(Self.artwork, place: swapped ? 2 : 1)
                    .offset(x: swapped ? -40 : -76, y: 30)
                    .zIndex(1)
                heldFile(LinearGradient(colors: [Color(red: 0.36, green: 0.7, blue: 1), Color(red: 0.2, green: 0.36, blue: 0.8)],
                                        startPoint: .top, endPoint: .bottom), place: swapped ? 1 : 2)
                    .offset(x: swapped ? -76 : -40, y: 30)
                Text("One PDF")
                    .font(.system(size: 5.5, weight: .bold))
                    .foregroundStyle(Color.black)
                    .frame(width: 32, height: 10)
                    .background(Capsule().fill(Theme.primary))
                    .offset(x: 30, y: 41)
            }
        }
    }

    private func heldFile(_ fill: LinearGradient, place: Int) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(fill)
            .frame(width: 30, height: 34)
            .overlay(alignment: .bottomLeading) {
                Text("\(place)")
                    .font(.system(size: 5.5, weight: .bold))
                    .foregroundStyle(Color.black)
                    .frame(width: 8, height: 8)
                    .background(Circle().fill(Theme.primary))
                    .padding(2)
            }
    }

    /// The timer's tiles in miniature, beside the music card, with Pomodoro below.
    private var timerTiles: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Self.artwork)
                .frame(width: 38, height: 38)
            Spacer(minLength: 0)
            VStack(spacing: 3) {
                ForEach(0..<2, id: \.self) { _ in
                    HStack(spacing: 3) {
                        ForEach(0..<4, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Theme.fillStrong)
                        }
                    }
                    .frame(height: 11)
                }
                Text("Pomodoro")
                    .font(.system(size: 6.5, weight: .semibold))
                    .foregroundStyle(tilePressed ? Color.black : Theme.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 13)
                    .background(RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(tilePressed ? Theme.primary : Theme.fillStrong))
            }
            .frame(width: 92)
        }
    }

    /// Placeholder shapes standing in for the music and calendar cards.
    private var demoContent: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Self.artwork)
                .frame(width: 38, height: 38)
            if agentsStage == .list {
                Spacer(minLength: 0)
                sessionRows
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            } else {
                musicAndCalendar
                    .transition(.opacity.animation(.easeOut(duration: 0.2)))
            }
        }
    }

    /// The agents' sessions in miniature: one waiting, one working, one finished.
    private var sessionRows: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array([("Claude", "Needs approval", Theme.attention), ("Codex", "3m", Theme.secondary),
                           ("Claude", "Done", Theme.charge)].enumerated()), id: \.offset) { _, row in
                HStack(spacing: 4) {
                    Circle().fill(row.2).frame(width: 4, height: 4)
                    Text(row.0).foregroundStyle(Theme.primary)
                    Spacer(minLength: 0)
                    Text(row.1).foregroundStyle(row.2)
                }
                .font(.system(size: 6.5, weight: .semibold))
            }
        }
        .padding(.top, 2)
        .frame(width: 100)
    }

    private var musicAndCalendar: some View {
        Group {
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(Theme.primary).frame(width: 52, height: 5)
                Capsule().fill(Theme.tertiary).frame(width: 36, height: 4)
                Capsule().fill(Theme.fillStrong).frame(width: 60, height: 3).padding(.top, 6)
            }
            .padding(.top, 4)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array([Theme.today, Color.blue, Theme.charge].enumerated()), id: \.offset) { _, color in
                    HStack(spacing: 5) {
                        Circle().fill(color).frame(width: 5, height: 5)
                        Capsule().fill(Theme.secondary).frame(width: 34, height: 4)
                    }
                    .padding(3)
                    .background(RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(meetingLit && color == .blue ? Theme.fillStrong : .clear))
                    .padding(-3)
                }
            }
            .padding(.top, 3)
        }
    }

    private static let artwork = LinearGradient(
        colors: [Color(red: 1, green: 0.45, blue: 0.38), Color(red: 0.62, green: 0.2, blue: 0.42)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    private var fingers: some View {
        HStack(spacing: 7) {
            Circle().fill(.white.opacity(0.85)).frame(width: 10, height: 10)
            Circle().fill(.white.opacity(0.85)).frame(width: 10, height: 10)
        }
        .shadow(color: .black.opacity(0.4), radius: 2)
        .offset(y: fingersDown ? 46 : 18)
        .opacity(fingersVisible ? 1 : 0)
    }

    // MARK: Timeline

    private func loop() async {
        if reduceMotion {
            isOpen = true
            // Someone updating should still see the new tip lit.
            if startsWithNew {
                activeTip = 3
                askStage = .pages(typed: Self.pages)
            }
            return
        }
        if startsWithNew {
            guard await picksPages() else { return }
        }
        while !Task.isCancelled {
            guard await speaksUp(), await opens(), await panelControls(), await converts(),
                  await picksPages(), await asks(), await cleans(), await holds(), await needsYou(), await lists(), await focuses(), await popsOut()
            else { return }
        }
    }

    private func speaksUp() async -> Bool {
        activeTip = 0
        guard await pause(0.6) else { return false }
        withAnimation(Theme.open) { wing = .music }
        guard await pause(1.7) else { return false }
        if BatteryService.isLaptop {
            withAnimation(Theme.swap) { wing = .charging }
            guard await pause(1.7) else { return false }
        }
        withAnimation(Theme.swap) { wing = .meeting }
        pointer = .away
        guard await pause(1.2) else { return false }
        withAnimation(.easeOut(duration: 0.3)) { pointerVisible = true }
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .wing }
        guard await pause(1.1) else { return false }
        // Clicked: the panel opens on that meeting.
        meetingLit = true
        withAnimation(Theme.open) { isOpen = true }
        guard await pause(1.9) else { return false }
        wing = nil
        guard await leaves() else { return false }
        meetingLit = false
        return await pause(0.5)
    }

    private func opens() async -> Bool {
        activeTip = 1
        pointer = .away
        withAnimation(.easeOut(duration: 0.3)) { pointerVisible = true }
        guard await pause(0.5) else { return false }
        withAnimation(.easeInOut(duration: 0.9)) { pointer = .notch }
        guard await pause(1.3) else { return false }
        withAnimation(Theme.open) { isOpen = true }
        guard await pause(1.5) else { return false }
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .leaving }
        guard await pause(0.25) else { return false }
        withAnimation(Theme.close) { isOpen = false }
        guard await pause(0.8) else { return false }

        withAnimation(.easeOut(duration: 0.25)) { pointerVisible = false }
        fingersDown = false
        withAnimation(.easeOut(duration: 0.2)) { fingersVisible = true }
        guard await pause(0.45) else { return false }
        withAnimation(.easeIn(duration: 0.35)) { fingersDown = true }
        guard await pause(0.2) else { return false }
        withAnimation(Theme.open) { isOpen = true }
        withAnimation(.easeOut(duration: 0.25)) { fingersVisible = false }
        guard await pause(1.5) else { return false }
        withAnimation(Theme.close) { isOpen = false }
        return await pause(0.8)
    }

    private func panelControls() async -> Bool {
        activeTip = 2
        pointer = .notch
        withAnimation(Theme.open) { isOpen = true }
        withAnimation(.easeOut(duration: 0.3)) { pointerVisible = true }
        guard await pause(0.6) else { return false }
        for item in HeaderItem.allCases {
            withAnimation(.easeInOut(duration: 0.6)) { pointer = .item(item) }
            guard await pause(0.65) else { return false }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                highlight = item
                if item == .cup { cupIsFull = true }
            }
            guard await pause(0.9) else { return false }
            withAnimation(.easeOut(duration: 0.2)) { highlight = nil }
        }
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .leaving }
        guard await pause(0.25) else { return false }
        withAnimation(Theme.close) { isOpen = false }
        withAnimation(.easeOut(duration: 0.4).delay(0.4)) { pointerVisible = false }
        guard await pause(1.0) else { return false }
        cupIsFull = false
        return true
    }

    private func converts() async -> Bool {
        activeTip = 3
        file = .fileStart
        pointer = .fileStart
        withAnimation(.easeOut(duration: 0.3)) {
            fileVisible = true
            pointerVisible = true
        }
        guard await pause(0.7) else { return false }
        if isDrawn {
            guard await dragsToLip(slowly: false) else { return false }
            convertStage = .chips
            drop()
        } else {
            withAnimation(.easeInOut(duration: 1.0)) {
                file = .notch
                pointer = .notch
            }
            guard await pause(0.85) else { return false }
            convertStage = .drop
            withAnimation(Theme.open) { isOpen = true }
            guard await pause(0.9) else { return false }
            // Dropped: the photo goes into the panel.
            withAnimation(.easeIn(duration: 0.2)) { fileVisible = false }
            withAnimation(Theme.swap) { convertStage = .chips }
        }
        guard await pause(0.7) else { return false }
        withAnimation(.easeInOut(duration: 0.6)) { pointer = .chip }
        guard await pause(0.75) else { return false }
        withAnimation(.spring(response: 0.2, dampingFraction: 0.6)) { chipPressed = true }
        guard await pause(0.18) else { return false }
        chipPressed = false
        withAnimation(Theme.swap) { convertStage = .done }
        guard await pause(1.7) else { return false }
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .leaving }
        guard await pause(0.25) else { return false }
        withAnimation(Theme.close) { isOpen = false }
        withAnimation(.easeOut(duration: 0.4).delay(0.4)) { pointerVisible = false }
        guard await pause(0.9) else { return false }
        convertStage = nil

        // Opened again: the usual cards, with the JPEG still in the tray.
        showsTray = true
        pointer = .notch
        withAnimation(Theme.open) { isOpen = true }
        withAnimation(.easeOut(duration: 0.3)) { pointerVisible = true }
        guard await pause(0.8) else { return false }
        withAnimation(.easeInOut(duration: 0.6)) { pointer = .counter }
        guard await pause(0.8) else { return false }
        withAnimation(Theme.swap) {
            trayOpen = true
            convertStage = .done
        }
        guard await pause(1.7) else { return false }
        guard await leaves() else { return false }
        convertStage = nil
        showsTray = false
        trayOpen = false
        return await pause(0.5)
    }

    /// The pointer goes, and the panel closes after it.
    private func leaves() async -> Bool {
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .leaving }
        guard await pause(0.25) else { return false }
        withAnimation(Theme.close) { isOpen = false }
        withAnimation(.easeOut(duration: 0.4).delay(0.4)) { pointerVisible = false }
        return await pause(0.8)
    }

    /// A PDF is dragged to the notch and dropped: what it can become, and what else.
    private func bringsDocument() async -> Bool {
        file = .fileStart
        pointer = .fileStart
        askStage = .drop
        withAnimation(.easeOut(duration: 0.3)) {
            fileVisible = true
            pointerVisible = true
        }
        guard await pause(0.7) else { return false }
        if isDrawn {
            guard await dragsToLip(slowly: false) else { return false }
            askStage = .chips
            drop()
        } else {
            withAnimation(.easeInOut(duration: 1.0)) {
                file = .notch
                pointer = .notch
            }
            guard await pause(0.85) else { return false }
            withAnimation(Theme.open) { isOpen = true }
            guard await pause(0.9) else { return false }
            withAnimation(.easeIn(duration: 0.2)) { fileVisible = false }
            withAnimation(Theme.swap) { askStage = .chips }
        }
        return await pause(0.7)
    }

    /// Part of the converting tip: some of a PDF's pages, as a new one.
    private func picksPages() async -> Bool {
        activeTip = 3
        guard await bringsDocument() else { return false }
        withAnimation(.easeInOut(duration: 0.6)) { pointer = .pickPages }
        guard await pause(0.75) else { return false }
        withAnimation(.spring(response: 0.2, dampingFraction: 0.6)) {
            chipPressed = true
            askStage = .picking
        }
        guard await pause(0.25) else { return false }
        chipPressed = false
        withAnimation(Theme.swap) { askStage = .pages(typed: "") }
        guard await pause(0.7) else { return false }
        for count in 1...Self.pages.count {
            askStage = .pages(typed: String(Self.pages.prefix(count)))
            guard await pause(0.16) else { return false }
        }
        withAnimation(.easeInOut(duration: 0.6)) { pointer = .makePDF }
        guard await pause(0.85) else { return false }
        withAnimation(.spring(response: 0.2, dampingFraction: 0.6)) { chipPressed = true }
        guard await pause(0.18) else { return false }
        chipPressed = false
        withAnimation(Theme.swap) { askStage = .made }
        guard await pause(1.7) else { return false }
        guard await leaves() else { return false }
        askStage = nil
        return await pause(0.5)
    }

    /// Part of the converting tip, only where there's something to answer.
    private func asks() async -> Bool {
        guard canAsk else { return true }
        activeTip = 3
        guard await bringsDocument() else { return false }
        withAnimation(.easeInOut(duration: 0.6)) { pointer = .ask }
        guard await pause(0.75) else { return false }
        withAnimation(.spring(response: 0.2, dampingFraction: 0.6)) {
            chipPressed = true
            askStage = .chosen
        }
        guard await pause(0.25) else { return false }
        chipPressed = false
        withAnimation(Theme.swap) { askStage = .answer }
        guard await pause(2.4) else { return false }
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .leaving }
        guard await pause(0.25) else { return false }
        withAnimation(Theme.close) { isOpen = false }
        withAnimation(.easeOut(duration: 0.4).delay(0.4)) { pointerVisible = false }
        guard await pause(0.5) else { return false }
        askStage = nil
        return await pause(0.5)
    }

    private func cleans() async -> Bool {
        activeTip = 4
        pointer = .notch
        withAnimation(Theme.open) { isOpen = true }
        withAnimation(.easeOut(duration: 0.3)) { pointerVisible = true }
        guard await pause(0.6) else { return false }
        withAnimation(.easeInOut(duration: 0.6)) { pointer = .item(.gear) }
        guard await pause(0.7) else { return false }
        // A right-click: the gear lights and its menu opens.
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { highlight = .gear }
        guard await pause(0.2) else { return false }
        withAnimation { cleanStage = .menu(chosen: false) }
        guard await pause(0.5) else { return false }
        withAnimation(.easeInOut(duration: 0.45)) { pointer = .menuItem }
        guard await pause(0.6) else { return false }
        cleanStage = .menu(chosen: true)
        guard await pause(0.35) else { return false }
        // Chosen: the pointer hides, as it does for real, and the countdown runs.
        cleanBar = 1
        withAnimation(.easeOut(duration: 0.2)) {
            highlight = nil
            pointerVisible = false
            cleanStage = .counting(30)
        }
        withAnimation(.linear(duration: 2.6)) { cleanBar = 0 }
        for seconds in [29, 28, 27, 26] {
            guard await pause(0.65) else { return false }
            withAnimation { cleanStage = .counting(seconds) }
        }
        guard await pause(0.2) else { return false }
        withAnimation(Theme.swap) { cleanStage = .done }
        guard await pause(1.6) else { return false }
        pointer = .notch
        withAnimation(.easeOut(duration: 0.3)) { pointerVisible = true }
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .leaving }
        guard await pause(0.25) else { return false }
        withAnimation(Theme.close) { isOpen = false }
        withAnimation(.easeOut(duration: 0.4).delay(0.4)) { pointerVisible = false }
        guard await pause(0.5) else { return false }
        cleanStage = nil
        return await pause(0.5)
    }

    private func holds() async -> Bool {
        activeTip = 5
        guard await brings(.drop) else { return false }
        // Dropped, and the pointer leaves: the file stays.
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .leaving }
        guard await pause(0.25) else { return false }
        wing = .holding
        withAnimation(Theme.close) { isOpen = false }
        guard await pause(1.3) else { return false }
        convertStage = nil

        guard await brings(.add) else { return false }
        withAnimation(Theme.swap) { holdStage = .strip }
        guard await pause(0.6) else { return false }
        withAnimation(.easeInOut(duration: 0.5)) { pointer = .firstHeld }
        guard await pause(0.8) else { return false }
        withAnimation(.easeInOut(duration: 0.6)) {
            pointer = .secondHeld
            holdStage = .swapped
        }
        guard await pause(1.8) else { return false }
        wing = nil
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .leaving }
        guard await pause(0.25) else { return false }
        withAnimation(Theme.close) { isOpen = false }
        withAnimation(.easeOut(duration: 0.4).delay(0.4)) { pointerVisible = false }
        guard await pause(0.5) else { return false }
        holdStage = nil
        return await pause(0.5)
    }

    private func needsYou() async -> Bool {
        activeTip = 6
        pointer = .away
        guard await pause(0.5) else { return false }
        withAnimation(Theme.open) { wing = .agent }
        guard await pause(1.5) else { return false }
        withAnimation(.easeOut(duration: 0.3)) { pointerVisible = true }
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .wing }
        guard await pause(1.1) else { return false }
        // Clicked: off to the agent's app, so there's nothing left to say.
        withAnimation(Theme.close) { wing = nil }
        guard await pause(0.4) else { return false }
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .leaving }
        withAnimation(.easeOut(duration: 0.4).delay(0.4)) { pointerVisible = false }
        return await pause(1.2)
    }

    private func lists() async -> Bool {
        activeTip = 6
        agentsStage = .counter
        pointer = .notch
        withAnimation(Theme.open) { isOpen = true }
        withAnimation(.easeOut(duration: 0.3)) { pointerVisible = true }
        guard await pause(0.7) else { return false }
        withAnimation(.easeInOut(duration: 0.6)) { pointer = .counter }
        guard await pause(0.8) else { return false }
        withAnimation(Theme.swap) { agentsStage = .list }
        guard await pause(2.4) else { return false }
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .leaving }
        guard await pause(0.25) else { return false }
        withAnimation(Theme.close) { isOpen = false }
        withAnimation(.easeOut(duration: 0.4).delay(0.4)) { pointerVisible = false }
        guard await pause(0.8) else { return false }
        agentsStage = nil
        return await pause(0.5)
    }

    private func focuses() async -> Bool {
        activeTip = 7
        pointer = .notch
        withAnimation(Theme.open) { isOpen = true }
        withAnimation(.easeOut(duration: 0.3)) { pointerVisible = true }
        guard await pause(0.6) else { return false }
        withAnimation(.easeInOut(duration: 0.6)) { pointer = .item(.clock) }
        guard await pause(0.65) else { return false }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { highlight = .clock }
        guard await pause(0.3) else { return false }
        withAnimation(Theme.swap) { showingTiles = true }
        guard await pause(0.5) else { return false }
        withAnimation(.easeOut(duration: 0.2)) { highlight = nil }
        withAnimation(.easeInOut(duration: 0.6)) { pointer = .pomodoro }
        guard await pause(0.8) else { return false }
        withAnimation(.easeOut(duration: 0.1)) { tilePressed = true }
        guard await pause(0.35) else { return false }
        wing = .focus
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .leaving }
        guard await pause(0.25) else { return false }
        withAnimation(Theme.close) { isOpen = false }
        withAnimation(.easeOut(duration: 0.4).delay(0.4)) { pointerVisible = false }
        guard await pause(2.0) else { return false }
        showingTiles = false
        tilePressed = false
        withAnimation(Theme.swap) { wing = .rest }
        guard await pause(1.7) else { return false }
        withAnimation(Theme.close) { wing = nil }
        return await pause(0.8)
    }

    private func popsOut() async -> Bool {
        activeTip = 8
        withAnimation(Theme.swap) { showsLip = true }
        file = .fileStart
        pointer = .fileStart
        guard await pause(1.2) else { return false }
        withAnimation(.easeOut(duration: 0.3)) {
            fileVisible = true
            pointerVisible = true
        }
        guard await pause(0.7) else { return false }
        guard await dragsToLip(slowly: true) else { return false }
        convertStage = .chips
        drop()
        guard await pause(1.8) else { return false }
        withAnimation(.easeInOut(duration: 0.8)) { pointer = .leaving }
        guard await pause(0.25) else { return false }
        withAnimation(Theme.close) { isOpen = false }
        withAnimation(.easeOut(duration: 0.4).delay(0.4)) { pointerVisible = false }
        guard await pause(1.2) else { return false }
        convertStage = nil
        withAnimation(Theme.swap) { showsLip = false }
        return await pause(0.6)
    }

    /// The file is dragged up to the lip, which pops out as it starts, nears and arrives.
    private func dragsToLip(slowly: Bool) async -> Bool {
        withAnimation(Theme.close) { pull = .far }
        if slowly {
            guard await pause(0.5) else { return false }
        }
        withAnimation(.easeInOut(duration: 1.1)) {
            file = .lip
            pointer = .lip
        }
        guard await pause(0.5) else { return false }
        withAnimation(Theme.close) { pull = .near }
        guard await pause(0.5) else { return false }
        withAnimation(Theme.close) { pull = .over }
        return await pause(slowly ? 0.9 : 0.6)
    }

    /// Let go of over the lip: the panel opens with the file in it.
    private func drop() {
        withAnimation(.easeIn(duration: 0.2)) { fileVisible = false }
        withAnimation(Theme.open) {
            pull = nil
            isOpen = true
        }
    }

    /// Drags a file to the notch, which opens on `well`, and drops it.
    private func brings(_ well: HoldStage) async -> Bool {
        file = .fileStart
        withAnimation(.easeInOut(duration: 0.3)) { pointer = .fileStart }
        withAnimation(.easeOut(duration: 0.3)) {
            fileVisible = true
            pointerVisible = true
        }
        guard await pause(0.6) else { return false }
        if isDrawn {
            guard await dragsToLip(slowly: false) else { return false }
            // It opens once they're dropped, so on what comes after the well.
            if well == .drop { convertStage = .chips } else { holdStage = .strip }
            drop()
            return await pause(0.8)
        }
        withAnimation(.easeInOut(duration: 0.9)) {
            file = .notch
            pointer = .notch
        }
        guard await pause(0.75) else { return false }
        holdStage = well
        withAnimation(Theme.open) { isOpen = true }
        guard await pause(0.8) else { return false }
        withAnimation(.easeIn(duration: 0.2)) { fileVisible = false }
        return await pause(0.3)
    }

    /// Sleeps, returning false once the view has gone (the task is cancelled). It stops
    /// here while other windows cover this one, as System Settings may.
    private func pause(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds))
        return await Self.untilSeen { WelcomeWindowController.shared.isSeen }
    }

    /// Waits until `isSeen`, returning false if cancelled meanwhile.
    static func untilSeen(checkingEvery interval: Duration = .milliseconds(500), _ isSeen: () -> Bool) async -> Bool {
        while !Task.isCancelled, !isSeen() { try? await Task.sleep(for: interval) }
        return !Task.isCancelled
    }
}

/// A page of text.
private struct DemoPage: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(Color(white: 0.93))
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(0..<5, id: \.self) { line in
                        Capsule().fill(Color(white: 0.55)).frame(width: line == 4 ? 7 : 11, height: 1.2)
                    }
                }
                .padding(3)
            }
    }
}

/// A photo (or a document) being dragged: a little picture with its name.
private struct DemoFile: View {
    var isDocument = false

    var body: some View {
        VStack(spacing: 2) {
            if isDocument {
                DemoPage()
                    .frame(width: 17, height: 20)
                    .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
            } else {
                photo
            }
            Text(isDocument ? "Trip.pdf" : "IMG.HEIC")
                .font(.system(size: 5.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 2)
                .background(RoundedRectangle(cornerRadius: 1.5).fill(Color.blue.opacity(0.8)))
        }
    }

    private var photo: some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.36, green: 0.7, blue: 1), Color(red: 0.2, green: 0.36, blue: 0.8)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .bottom) {
                    Image(systemName: "mountain.2.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.bottom, 1)
                }
                .frame(width: 20, height: 20)
                .overlay(RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(.white, lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
    }
}

/// Three little bars that bob like the real ones while music plays.
private struct DemoBars: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 1.5) {
                ForEach(0..<3, id: \.self) { index in
                    Capsule()
                        .fill(Color(red: 1, green: 0.55, blue: 0.45))
                        .frame(width: 1.8, height: 3 + 4 * abs(sin(t * 4 + Double(index) * 1.3)))
                }
            }
            .frame(height: 8)
        }
    }
}
