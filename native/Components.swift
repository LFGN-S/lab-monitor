import SwiftUI
import AppKit

// MARK: - LFGN Adaptive Theme (Light & Dark)

enum LFGN {
    static let contentInset: CGFloat = 26
    static let sectionInset: CGFloat = 8
    static let popoverInset: CGFloat = 16

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        })
    }

    static let sidebar = dynamic(light: 0xEFEEEA, dark: 0x202122)
    static let selection = dynamic(light: 0xE5E0D6, dark: 0x40392F)
    static let paper       = dynamic(light: 0xF7F7F5, dark: 0x191A1B)
    static let surface     = dynamic(light: 0xFFFFFF, dark: 0x232425)
    static let popover     = dynamic(light: 0xF1F1EF, dark: 0x303133)
    static let surfaceSub  = dynamic(light: 0xFBFBF9, dark: 0x202122)
    static let ink         = dynamic(light: 0x161616, dark: 0xF4F2EB)
    static let secondary   = dynamic(light: 0x434440, dark: 0xD6D3CC)
    static let label       = dynamic(light: 0x60615C, dark: 0xBBBCB6)
    static let muted       = dynamic(light: 0x6B6B66, dark: 0xAFAEA7)
    static let line        = dynamic(light: 0xE1E1DD, dark: 0x3D3F41)
    static let otherUsage  = dynamic(light: 0x92928F, dark: 0x88898A)
    static let controlLine = dynamic(light: 0x8C8C87, dark: 0x91938F)
    static let gold        = dynamic(light: 0xA8834E, dark: 0xD7AF74)
    static let series      = dynamic(light: 0xA07437, dark: 0xE1AF67)
    static let online      = dynamic(light: 0x327458, dark: 0x83C7A2)
    static let warning     = dynamic(light: 0x9A5808, dark: 0xF4B961)
    static let danger      = dynamic(light: 0x9C4335, dark: 0xFF9985)
}

// Measure the outer view once. Both overlay and always-visible scrollers live
// inside the same trailing margin, even when a page is wider than its cards.
struct StableScrollView<Content: View>: View {
    var inset = LFGN.contentInset
    var fitHeight = false
    @ViewBuilder var content: () -> Content
    @State private var height: CGFloat?

    var body: some View {
        GeometryReader { area in
            ScrollView {
                content()
                    .frame(width: max(0, area.size.width - 2 * inset))
                    .padding(.leading, inset)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { fitHeight ? ceil($0.size.height) : 0 } action: {
                        if fitHeight { height = $0 }
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(idealHeight: height, maxHeight: height)
    }
}

// MARK: - Native Card (LFGN Paper + Crisp Hairline)

struct NativeCard<Content: View>: View {
    var leftAccent: Color? = nil
    var padding: CGFloat = 15
    var fillHeight: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LFGN.surface)
            )
            .overlay(alignment: .leading) {
                if let leftAccent {
                    UnevenRoundedRectangle(
                        topLeadingRadius: 8,
                        bottomLeadingRadius: 8,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: 0
                    )
                    .fill(leftAccent)
                    .frame(width: 2.5)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(LFGN.line, lineWidth: 0.75)
            )
    }
}

// Focus belongs to the button, not to the label drawn by ButtonStyle.
struct InteractiveStyle: PrimitiveButtonStyle {
    var card = false
    var disclosure = false

    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(ActionAppearance(card: card, disclosure: disclosure))
            .modifier(ClickPointer())
    }
}

private struct ActionAppearance: ButtonStyle {
    let card: Bool
    let disclosure: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let active = card && enabled && (hovered || configuration.isPressed)
        Group {
            if disclosure {
                HStack(spacing: 12) {
                    configuration.label.foregroundStyle(LFGN.ink)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(active ? LFGN.series : LFGN.controlLine)
                        .accessibilityHidden(true)
                }.padding(14)
            } else {
                configuration.label
            }
        }
        .overlay {
            if active {
                let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                shape.fill(LFGN.series.opacity(configuration.isPressed ? 0.13 : 0.065))
                    .overlay { shape.strokeBorder(LFGN.series.opacity(0.55), lineWidth: 1) }
                    .allowsHitTesting(false)
            }
        }
        .contrast(enabled && hovered && !card ? 1.22 : 1)
        .opacity(enabled ? (!card && configuration.isPressed ? 0.7 : 1) : 0.45)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

// AppKit can focus either a toolbar item's host or a SwiftUI child of that host.
// Leave the responder chain and native text editing in the dashboard alone.
final class MonitorWindow: NSWindow {
    private let toolbarFocus = CALayer()
    private var firstActivation = true

    private func toolbarView(for responder: NSResponder?) -> NSView? {
        guard let view = responder as? NSView, !(view is NSText) else { return nil }
        guard let toolbar else { return nil }
        for item in toolbar.items {
            guard let host = item.view else { continue }
            if view.isDescendant(of: host) { return host }
            if host.superview === view, view !== contentView { return host }
        }
        return nil
    }

    @discardableResult
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let item = toolbarView(for: responder)
        if let item {
            item.focusRingType = .none
            (responder as? NSView)?.focusRingType = .none
        }
        guard super.makeFirstResponder(responder) else { return false }
        toolbarFocus.removeFromSuperlayer()
        if let item, firstResponder === responder, let event = NSApp.currentEvent,
           event.type == .keyDown, !event.modifierFlags.contains(.command) {
            item.wantsLayer = true
            let y = item.isFlipped ? item.bounds.maxY - 5 : item.bounds.minY + 3
            toolbarFocus.frame = CGRect(x: item.bounds.midX - 7, y: y, width: 14, height: 2)
            toolbarFocus.cornerRadius = 1
            toolbarFocus.backgroundColor = NSColor(LFGN.series).cgColor
            item.layer?.addSublayer(toolbarFocus)
        }
        return true
    }

    @discardableResult
    func leaveToolbar() -> Bool {
        toolbarView(for: firstResponder) != nil && makeFirstResponder(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.charactersIgnoringModifiers == "\u{1b}", leaveToolbar() {
            return
        }
        let pointer = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
        let previous = pointer ? firstResponder : nil
        super.sendEvent(event)
        guard pointer, isKeyWindow, !KeyboardNavigation.shared.active else { return }
        finishPointerAction(previous: previous, point: event.locationInWindow)
    }

    // The click may have started a new edit or opened an inspector. Only
    // release an existing target when the click actually landed outside it.
    func finishPointerAction(previous: NSResponder?, point: NSPoint) {
        if leaveToolbar() { return }
        if firstResponder is NSButton { makeFirstResponder(nil); return }
        guard let view = firstResponder as? NSView, view === previous,
              !view.bounds.contains(view.convert(point, from: nil)) else { return }
        if let editor = view as? NSTextView {
            guard editor.isFieldEditor, !editor.hasMarkedText() else { return }
            if let owner = editor.delegate as? NSView,
               owner.bounds.contains(owner.convert(point, from: nil)) { return }
        } else if view is NSTextInputClient || view is NSDatePicker {
            return
        }
        makeFirstResponder(nil)
    }

    override func becomeKey() {
        super.becomeKey()
        let initial = firstActivation
        firstActivation = false
        guard !KeyboardNavigation.shared.active else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, isKeyWindow, !KeyboardNavigation.shared.active,
                  !(firstResponder is NSTextInputClient), !(firstResponder is NSDatePicker) else { return }
            if !leaveToolbar(), initial || firstResponder is NSButton { makeFirstResponder(nil) }
        }
    }

    override func resignKey() {
        leaveToolbar()
        super.resignKey()
    }
}

@MainActor @Observable final class KeyboardNavigation {
    static let shared = KeyboardNavigation()
    var active = false
}

struct ClickPointer: ViewModifier {
    var chart = false
    var toolbar = false
    @Environment(\.isEnabled) private var enabled
    @State private var inside = false
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        if chart || toolbar {
            pointer(content)
        } else {
            pointer(content)
                .focused($focused)
                .focusEffectDisabled()
                .overlay {
                    if enabled && focused && KeyboardNavigation.shared.active {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(LFGN.series, lineWidth: 1.25)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    @ViewBuilder private func pointer(_ content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(enabled ? (chart ? .rectSelection : .link) : nil)
        } else {
            let pointer = chart ? NSCursor.crosshair : NSCursor.pointingHand
            content
                .onHover { over in
                    inside = over
                    if enabled { (over ? pointer : NSCursor.arrow).set() }
                }
                .onChange(of: enabled) {
                    if inside { (enabled ? pointer : NSCursor.arrow).set() }
                }
                .onDisappear {
                    if inside && enabled { NSCursor.arrow.set() }
                    inside = false
                }
        }
    }
}

// MARK: - Quiet Status Indicator (Dot + Text, no loud pill fill)

struct StatusIndicator: View {
    let text: String
    let color: Color
    var prominent: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
            Text(text)
                .font(.system(size: 12).weight(prominent ? .semibold : .medium))
                .foregroundStyle(prominent ? color : LFGN.secondary)
                .lineLimit(1)
        }
    }
}

struct QuietBadge: View {
    let text: String
    var color: Color = LFGN.secondary
    var tinted: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 12).monospacedDigit().weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(tinted ? color.opacity(0.10) : LFGN.paper)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(tinted ? color.opacity(0.28) : LFGN.line, lineWidth: 0.75)
            )
    }
}

// MARK: - Resource and progress bars

struct ResourceBar: View {
    let percent: Double
    var color: Color = LFGN.ink
    var height: CGFloat = 6
    var minePercent: Double?

    var body: some View {
        GeometryReader { geo in
            let fraction = max(0, min(1, percent / 100))
            LFGN.line
                .overlay(alignment: .leading) {
                    if fraction > 0 {
                        color.frame(width: minePercent == nil ? max(1, geo.size.width * fraction) : geo.size.width * fraction)
                            .overlay(alignment: .leading) {
                                if let minePercent {
                                    LFGN.ink.frame(width: geo.size.width * minePercent / 100)
                                }
                            }
                    }
                }
                .clipShape(Capsule())
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

struct CapacityBar: View {
    let usage: UsageSplit
    let personalLabel: String
    let zh: Bool

    var body: some View {
        let summary = usage.summary(personalLabel, zh: zh)
        ResourceBar(percent: usage.used, color: usage.mine == nil ? LFGN.secondary : LFGN.otherUsage,
                    height: 7, minePercent: usage.mine)
            .padding(.vertical, 4)
            .contentShape(Rectangle()).help(summary)
            .accessibilityElement(children: .ignore).accessibilityLabel(summary)
    }
}

// Usage is device-wide. Only reported compute VRAM has an owner.
struct GPUQuickStats: View {
    let title: String
    let utilization, used, total, mine, temperature: Double?
    let tile, selected, zh: Bool

    static func grid<Rows: View>(count: Int, width: CGFloat, zh: Bool,
                                 @ViewBuilder rows: @escaping (Bool) -> Rows) -> some View {
        let columns = count <= 4 && width >= CGFloat(count) * 216 ? count : 1
        let tile = columns > 1 || width < 630
        return NativeCard(padding: 4) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: columns), spacing: 2) {
                if !tile {
                    HStack(spacing: 16) {
                        Text("GPU").frame(width: 88, alignment: .leading)
                        Text(zh ? "利用率" : "Utilization").frame(maxWidth: .infinity, alignment: .leading)
                        Text(zh ? "显存" : "VRAM").frame(maxWidth: .infinity, alignment: .leading)
                        Text(zh ? "温度" : "Temp").frame(width: 60, alignment: .trailing)
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(LFGN.label)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
                rows(tile)
            }
        }
    }

    var body: some View {
        let load = HStack(spacing: 8) {
            ResourceBar(percent: utilization ?? 0, color: LFGN.secondary, height: 5)
                .opacity(utilization == nil ? 0 : 1)
            Text(Fmt.pct(utilization)).frame(width: 45, alignment: .trailing)
        }
        let memory = HStack(spacing: 8) {
            VRAMBar(used: used, total: total, mine: mine, zh: zh)
            Text(Fmt.mib(used) + " / " + Fmt.mib(total))
                .frame(width: tile ? nil : 126, alignment: .trailing)
        }
        let name = Text(title).fontWeight(.semibold).foregroundStyle(selected ? LFGN.ink : LFGN.secondary)
        let temp = Text(temperature.map { Fmt.cores($0) + " °C" } ?? "—").foregroundStyle(LFGN.label)
        Group {
            if tile {
                VStack(spacing: 6) {
                    HStack { name; Spacer(); temp }
                    load
                    memory
                }
            } else {
                HStack(spacing: 16) {
                    name.frame(width: 88, alignment: .leading)
                    load.frame(minWidth: 0, maxWidth: .infinity)
                    memory.frame(minWidth: 0, maxWidth: .infinity)
                    temp.frame(width: 60, alignment: .trailing)
                }
            }
        }
        .font(.system(size: 12).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.85)
        .padding(.horizontal, 12).padding(.vertical, tile ? 11 : 7)
        .background(selected ? LFGN.selection.opacity(0.45) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
    }
}

struct VRAMBar: View {
    let used, total, mine: Double?
    let zh: Bool

    var body: some View {
        if let used, let total, total > 0 {
            CapacityBar(usage: UsageSplit(usedPercent: 100 * used / total, personal: mine, total: total),
                        personalLabel: zh ? "我的计算显存" : "My compute VRAM", zh: zh)
        } else {
            Color.clear.frame(height: 15)
        }
    }
}

// Focus the reading area before its buttons. Keeping keyboard focus in the
// presentation lets Escape close just the innermost popover.
struct InspectorFocus: ViewModifier {
    @FocusState private var reading: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focused($reading)
            .focusEffectDisabled()
            .onAppear { reading = true }
            .background {
                Color.clear.contentShape(Rectangle()).onTapGesture { reading = true }
            }
    }
}

// MARK: - Anchored popovers

struct PopoverButton<Label: View, Panel: View>: View {
    @Binding var isPresented: Bool
    let width: CGFloat
    var horizontalInset: CGFloat = LFGN.popoverInset
    var prepare: () -> Void = {}
    @ViewBuilder var label: () -> Label
    @ViewBuilder var panel: () -> Panel
    @State private var openingFrame = CGRect.null

    var body: some View {
        Button {
            if !isPresented { prepare() }
            isPresented.toggle()
        } label: { label() }
        .buttonStyle(InteractiveStyle())
        .background {
            // In a process list only the open row needs an AppKit anchor.
            if isPresented {
                // AppKit follows small shifts during scroll settling. Dismiss
                // when the button leaves its original hit area.
                GeometryReader { geometry in
                    let frame = geometry.frame(in: .global)
                    PopoverAnchor(isPresented: $isPresented, content: panel()
                        .padding(.vertical, LFGN.popoverInset)
                        .padding(.horizontal, horizontalInset)
                        .frame(width: width)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(LFGN.popover.ignoresSafeArea())
                        .tint(LFGN.series)
                        .modifier(InspectorFocus()))
                        .allowsHitTesting(false)
                        .onAppear { openingFrame = frame }
                        .onChange(of: frame) {
                            if !openingFrame.intersects(frame) { isPresented = false }
                        }
                }
            }
        }
    }
}

// One popover is active across the dashboard and its inspectors. A change
// of key window alone must not dismiss it before Escape reaches the app.
@MainActor final class MonitorPopover: NSObject, NSPopoverDelegate {
    static let shared = MonitorPopover()
    private let popover = NSPopover()
    private weak var anchor: NSView?
    private var presented: Binding<Bool>?

    private override init() {
        super.init()
        popover.animates = false
        popover.behavior = .applicationDefined
        popover.delegate = self
    }

    fileprivate func show(_ host: NSViewController, at view: NSView, presented: Binding<Bool>) {
        guard let window = view.window, presented.wrappedValue else { return }
        close()
        self.presented = presented
        anchor = view
        popover.contentViewController = host
        // AppKit uses the initial size to choose the arrow position.
        let size = host.view.fittingSize
        host.preferredContentSize = size
        popover.contentSize = size
        let roomAbove = window.frame.height - view.convert(view.bounds, to: nil).maxY
        let edge: NSRectEdge = roomAbove >= size.height + 12 ? .maxY : .minY
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: edge)
        if !popover.isShown { reset() }
    }

    func close() {
        if popover.isShown { popover.close() }
    }

    fileprivate func detach(_ view: NSView) {
        guard anchor === view else { return }
        presented = nil  // SwiftUI has already removed the anchor.
        close()
    }

    func popoverDidClose(_ notification: Notification) { reset() }

    private func reset() {
        let binding = presented
        anchor = nil
        presented = nil
        popover.contentViewController = nil
        binding?.wrappedValue = false
    }

    // The keyboard can stay in the parent window. Consume Escape once,
    // but let editors finish text composition first.
    func route(_ event: NSEvent) -> NSEvent? {
        guard popover.isShown, let anchor else { return event }
        let inside = event.window === popover.contentViewController?.view.window
        switch event.type {
        case .keyDown:
            if inside || event.window === anchor.window,
               event.charactersIgnoringModifiers == "\u{1b}",
               (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true {
                close()
                return nil
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if !inside {
                let sameButton = event.window === anchor.window &&
                    anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil))
                if !sameButton || event.type != .leftMouseDown { close() }
            }
        default: break
        }
        return event
    }
}

private struct PopoverAnchor<Panel: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    let content: Panel

    func makeCoordinator() -> NSHostingController<Panel> { NSHostingController(rootView: content) }

    func makeNSView(context: Context) -> NSView {
        let anchor = NSView()
        // Wait for SwiftUI to place the anchor in the scaled dashboard.
        DispatchQueue.main.async { [weak anchor, weak host = context.coordinator, binding = $isPresented] in
            if let anchor, let host { MonitorPopover.shared.show(host, at: anchor, presented: binding) }
        }
        return anchor
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.rootView = content
    }

    static func dismantleNSView(_ view: NSView, coordinator: NSHostingController<Panel>) {
        MonitorPopover.shared.detach(view)
    }
}

// MARK: - Search and table headers

struct MonitorSearchField: View {
    let prompt: String
    @Binding var text: String
    let zh: Bool
    @FocusState private var focused: Bool

    init(_ prompt: String, text: Binding<String>, zh: Bool) {
        self.prompt = prompt
        self._text = text
        self.zh = zh
    }

    private func clear() {
        text = ""
        focused = false
    }

    var body: some View {
        HStack(spacing: 5) {
            Button {
                focused = true
            } label: {
                Image(systemName: "magnifyingglass").frame(width: 16, height: 20)
            }
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel(prompt).help(prompt + " (⌘F)")
            TextField(prompt, text: $text)
                .textFieldStyle(.plain).focused($focused)
                .foregroundStyle(LFGN.ink).accessibilityLabel(prompt)
                .onExitCommand(perform: clear)
            if !text.isEmpty {
                Button(action: clear) {
                    Image(systemName: "xmark.circle.fill").frame(width: 16, height: 20)
                }.accessibilityLabel(zh ? "清除搜索" : "Clear search")
            }
        }
        .buttonStyle(InteractiveStyle()).font(.system(size: 13)).foregroundStyle(LFGN.label)
        .padding(.horizontal, 7).frame(minWidth: 132, idealWidth: 170, maxWidth: 170, minHeight: 28)
        .background(LFGN.surface, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .strokeBorder(focused ? LFGN.series : LFGN.line, lineWidth: focused ? 1.25 : 1))
    }
}

struct SortHeading: View {
    let title: String
    let ascending: Bool?
    let zh: Bool
    var leading = false
    let action: () -> Void

    var body: some View {
        let direction = ascending.map { $0 ? (zh ? "升序" : "Ascending") : (zh ? "降序" : "Descending") }
        let arrow = Image(systemName: ascending.map { $0 ? "arrow.up" : "arrow.down" } ?? "chevron.up.chevron.down")
            .font(.system(size: ascending == nil ? 8 : 10, weight: .medium))
            .frame(width: 10)
            .foregroundStyle(ascending == nil ? LFGN.controlLine : LFGN.series)
            .accessibilityHidden(true)
        Button(action: action) {
            HStack(spacing: 3) {
                if !leading { arrow }
                Text(title).font(.system(size: 12, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.9)
                    .foregroundStyle(ascending == nil ? LFGN.label : LFGN.ink)
                if leading { arrow }
            }
            .frame(maxWidth: .infinity, alignment: leading ? .leading : .trailing)
        }
        .buttonStyle(InteractiveStyle())
        .accessibilityValue(direction ?? "")
    }
}

struct DisclosureArrow: View {
    let open: Bool

    var body: some View {
        Image(systemName: open ? "chevron.down" : "chevron.right")
            .font(.system(size: 10, weight: .semibold)).foregroundStyle(LFGN.label)
            .frame(width: 12).accessibilityHidden(true)
    }
}

struct WorkflowHeading: View {
    let summary: WorkflowSummary
    let zh: Bool
    let onIssue: (String) -> Void

    private func issueButton(_ status: String) -> some View {
        let stalled = status == "stalled"
        let hint = stalled ? (zh ? "定位疑似停滞的工作流" : "Show a possibly stalled workflow")
                           : (zh ? "定位有报错的工作流" : "Show a workflow with errors")
        return Button { onIssue(status) } label: {
            HStack(spacing: 5) {
                Image(systemName: stalled ? "clock" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                Text(summary.issueLabel(status, zh: zh))
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            }
            .font(.system(size: 13, weight: .medium).monospacedDigit())
            .foregroundStyle(LFGN.warning)
            .padding(.horizontal, 8).frame(height: 24)
            .background(LFGN.warning.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(InteractiveStyle()).fixedSize().help(hint).accessibilityHint(hint)
    }

    var body: some View {
        let heading = HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Snakemake")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(LFGN.ink)
            Text(summary.activeLabel(zh))
                .font(.system(size: 13).monospacedDigit()).foregroundStyle(LFGN.label)
        }.fixedSize()
        let issues = HStack(spacing: 8) {
            if summary.errors > 0 { issueButton("error") }
            if summary.stalled > 0 { issueButton("stalled") }
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { heading; issues; Spacer(minLength: 0) }
            VStack(alignment: .leading, spacing: 8) {
                heading
                issues
            }
        }
    }
}

private func workflowStatusBadge(_ status: String, zh: Bool) -> (String, Color) {
    switch status {
    case "error": return (zh ? "运行中，有报错" : "Running with errors", LFGN.warning)
    case "stalled": return (zh ? "疑似停滞" : "Possibly stalled", LFGN.warning)
    case "completed": return (zh ? "已完成" : "Completed", LFGN.online)
    case "failed": return (zh ? "失败" : "Failed", LFGN.danger)
    case "interrupted": return (zh ? "已中断" : "Interrupted", LFGN.warning)
    case "running": return (zh ? "运行中" : "Running", LFGN.controlLine)
    default: return (zh ? "结果未知" : "Unknown", LFGN.controlLine)
    }
}

struct WorkflowStatus: View {
    let status: String
    let zh: Bool

    var body: some View {
        let (label, color) = workflowStatusBadge(status, zh: zh)
        if status == "error" || status == "stalled" {
            HStack(spacing: 5) {
                Image(systemName: status == "error" ? "exclamationmark.triangle.fill" : "clock")
                    .font(.system(size: 11))
                Text(label).font(.system(size: 12, weight: .medium))
            }.foregroundStyle(color).fixedSize().help(label)
                .accessibilityElement(children: .ignore).accessibilityLabel(label)
        } else {
            StatusIndicator(text: label, color: color, prominent: status == "failed").fixedSize()
        }
    }
}

// MARK: - Status Notice Banner (Matches LFGN left-bordered card style)

struct StatusBanner: View {
    let store: MonitorStore

    var body: some View {
        let zh = store.zh
        if store.liveStatus == .localError {
            bannerView(color: LFGN.danger, title: zh ? "本地数据异常" : "Local data error",
                       message: store.connectionError ?? "—")
        } else if let err = store.connectionError ?? store.state?.issue(zh) {
            bannerView(
                color: LFGN.danger,
                title: store.isStale
                    ? (zh ? "数据过期 · \(Fmt.stamp(store.snapshot?.timestamp))" : "Stale · \(Fmt.stamp(store.snapshot?.timestamp))")
                    : (zh ? "连接中断" : "Disconnected"),
                message: err + (store.state?.paused == true ? (zh ? " · 已暂停重试" : " · Retries paused") :
                    (store.state?.retry != nil ? (zh ? " · 等待重试" : " · Retry pending") : ""))
            )
        } else if store.isStale {
            let ref = store.state?.received ?? store.snapshot?.timestamp ?? 0
            TimelineView(.periodic(from: Date(), by: 30)) { clock in
                bannerView(
                    color: LFGN.danger,
                    title: zh ? "数据过期 · \(Fmt.stamp(store.snapshot?.timestamp))" : "Stale · \(Fmt.stamp(store.snapshot?.timestamp))",
                    message: Fmt.ago(max(0, clock.date.timeIntervalSince1970 - ref), zh: zh)
                )
            }
        } else if store.liveStatus == .offline {
            bannerView(color: LFGN.danger, title: zh ? "连接中断" : "Disconnected",
                       message: zh ? "暂时无法获取采样。" : "No live readings available.")
        } else if let failure = store.state?.storageError {
            let conflict = failure == "clockConflict"
            let last = store.state?.savedAt.map { (zh ? "上次保存 " : "Last saved ") + Fmt.stamp($0) }
            bannerView(color: LFGN.warning,
                       title: conflict ? (zh ? "采样时间与归档重叠" : "Overlapping sample time")
                                       : (zh ? "本地历史暂停保存" : "Local history not saved"),
                       message: conflict ? (zh ? "异常样本已单独保留。" : "This sample was kept separately.")
                                         : (last ?? (zh ? "实时采样继续，正在重试。" : "Live readings continue. Retrying.")))
        } else if store.state?.demo == true {
            bannerView(
                color: LFGN.gold,
                title: zh ? "演示模式" : "Demo mode",
                message: zh ? "当前展示模拟的 Lab 指标。" : "Simulated Lab telemetry."
            )
        }
    }

    private func bannerView(color: Color, title: String, message: String) -> some View {
        NativeCard(leftAccent: color, padding: 11) {
            HStack(spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack { Text(title).fontWeight(.semibold); Text(message) }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).fontWeight(.semibold)
                        Text(message).fixedSize(horizontal: false, vertical: true)
                    }
                }.font(.system(size: 13)).foregroundStyle(color == LFGN.danger ? LFGN.danger : LFGN.secondary)
                Spacer(minLength: 0)
                if color == LFGN.danger {
                    let configuration = ["unknownHost", "changed", "identity", "keyPermissions", "key", "auth", "refused"]
                    if store.state?.paused == true || configuration.contains(store.state?.errorKind ?? "") {
                        Button(store.zh ? "服务器设置…" : "Server Settings…") { store.openSettings?(.servers) }
                            .fixedSize().modifier(ClickPointer())
                    } else {
                        Button(store.zh ? "立即重试" : "Retry now") { Task { await store.manualRefresh() } }
                            .fixedSize().modifier(ClickPointer()).disabled(store.isConnecting || store.isRefreshing)
                    }
                }
            }
        }
    }
}

// MARK: - Key-Value Micro Stat

struct MicroStat: View {
    let label: String
    let value: String
    var alignment: HorizontalAlignment = .leading
    var emphasized = false

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(label).font(.system(size: 12)).foregroundStyle(LFGN.label).lineLimit(1)
            Text(value)
                .font(.system(size: emphasized ? 17 : 13, weight: emphasized ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(LFGN.ink)
                .lineLimit(1).minimumScaleFactor(0.9)
        }
    }
}

struct DiskChange: View {
    let disk: DiskMetrics
    let hours: Int
    let zh: Bool
    var alignment: HorizontalAlignment = .trailing
    var emphasized = false

    var body: some View {
        let key = String(hours)
        let value: Double? = disk.changes?[key] ?? nil
        let age = disk.changeAges?[key]
        let duration = age.map { seconds -> String in
            let minutes = Int((seconds/60).rounded())
            if minutes == hours * 60 { return zh ? "\(hours) 小时" : "\(hours)h" }
            if hours == 1 { return zh ? "\(minutes) 分钟" : "\(minutes)m" }
            return zh ? "\(minutes/60)时\(minutes%60)分" : "\(minutes/60)h \(minutes%60)m"
        }
        let nominal = zh ? "\(hours) 小时" : "\(hours)h"
        let label = duration ?? nominal
        let detail = duration.map {
            zh ? "\(nominal)前缺少采样，按约 \($0) 的间隔计算剩余空间变化。" :
                "No \(nominal) baseline. Free space compared with the reading \($0) ago."
        } ?? (value == nil ? (zh ? "没有接近目标时间的有效磁盘读数。" : "No valid disk reading near the target time.")
                           : (zh ? "剩余空间变化" : "Change in free space"))
        MicroStat(label: zh ? "\(label)变化" : "\(label) change",
                  value: Fmt.deltaGib(value), alignment: alignment, emphasized: emphasized).help(detail)
    }
}

struct MonitorPicker<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, String)]
    var expanded = false
    var inline = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { option in
                let active = selection == option.0
                Button {
                    selection = option.0
                } label: {
                    ZStack {
                        // Reserve the selected label's width so neighbors don't move.
                        Text(option.1).fontWeight(.semibold).hidden()
                        Text(option.1).fontWeight(active ? .semibold : .regular)
                    }
                    .font(.system(size: inline ? 12 : 13))
                    .lineLimit(1)
                    .foregroundStyle(active ? LFGN.ink : LFGN.secondary)
                    .padding(.horizontal, expanded ? 3 : inline ? 8 : 10).frame(height: 26)
                    .frame(maxWidth: expanded ? .infinity : nil)
                    .background(active ? LFGN.selection : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(InteractiveStyle())
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .fixedSize(horizontal: !expanded, vertical: true)
        .padding(inline ? 0 : 3)
        .background(inline ? Color.clear : LFGN.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if !inline { RoundedRectangle(cornerRadius: 8).strokeBorder(LFGN.line) }
        }
    }
}

struct CalendarAction: View {
    let range: CalendarRange?
    let zh: Bool
    var clear: (() -> Void)? = nil
    let apply: (CalendarRange) -> Void
    @State private var showDates = false
    @State private var dates = CalendarRange(first: Date(), last: Date())

    private var filtering: Bool { clear != nil }
    private var title: String {
        filtering ? (zh ? "筛选日期" : "Filter dates") : (zh ? "自定义日期范围" : "Custom dates")
    }

    private func prepare() {
        let today = Date()
        let first = filtering ? today : Calendar.current.date(byAdding: .day, value: -6, to: today) ?? today
        dates = range ?? CalendarRange(first: first, last: today)
    }

    var body: some View {
        PopoverButton(isPresented: $showDates, width: 332, prepare: prepare) {
            Image(systemName: range == nil ? "calendar" : "calendar.badge.checkmark")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(LFGN.series)
                .frame(width: 36, height: 28)
                .background(range == nil ? LFGN.surface : LFGN.selection, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(LFGN.line))
        } panel: {
            VStack(alignment: .leading, spacing: 14) {
                CalendarFields(dates: $dates, zh: zh, heading: filtering
                    ? (zh ? "按发现结束的日期筛选" : "Filter by date the outcome was observed")
                    : (zh ? "自定义日期" : "Custom dates"))
                HStack {
                    Button(filtering ? (zh ? "所有日期" : "All dates") : (zh ? "取消" : "Cancel")) {
                        clear?()
                        showDates = false
                    }.modifier(ClickPointer())
                    Spacer()
                    Button(filtering ? (zh ? "应用" : "Apply") : (zh ? "查看" : "Show")) {
                        apply(dates)
                        showDates = false
                    }.modifier(ClickPointer()).disabled(!dates.valid).keyboardShortcut(.defaultAction)
                }
            }
            .environment(\.locale, Locale(identifier: zh ? "zh_CN" : "en_US"))
        }
        .accessibilityLabel(title)
        .accessibilityValue(range?.label ?? "")
        .help(range?.label ?? title)
    }
}

struct CalendarDayField: View {
    let label: String
    @Binding var date: Date

    var body: some View {
        // The native ISO-style field zero-pads both month and day. Keep the
        // user's time zone and the application's translated field label.
        DatePicker(label, selection: $date, in: ...Date(), displayedComponents: .date)
            .datePickerStyle(.stepperField)
            .environment(\.locale, Locale(identifier: "en_CA"))
            .monospacedDigit().fixedSize()
    }
}

struct CalendarFields: View {
    @Binding var dates: CalendarRange
    let zh: Bool
    var heading: String?

    var body: some View {
        let error = zh ? "结束日期早于开始日期。" : "End date is before start date."
        let start = CalendarDayField(label: zh ? "从" : "From", date: $dates.first)
        let end = CalendarDayField(label: zh ? "至" : "Through", date: $dates.last)
        VStack(alignment: .leading, spacing: 10) {
            // Validation must never move the fields or the action buttons.
            if let heading {
                Text(dates.valid ? heading : error)
                    .font(.headline).lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(dates.valid ? LFGN.ink : LFGN.danger)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { start; end }.fixedSize()
                VStack(alignment: .trailing, spacing: 10) { start; end }
            }
            if heading == nil {
                Text(error).foregroundStyle(LFGN.danger).fixedSize(horizontal: false, vertical: true)
                    .opacity(dates.valid ? 0 : 1).accessibilityHidden(dates.valid)
            }
        }
    }
}

func monitorColumns(_ width: CGFloat, limit: Int = 3) -> [GridItem] {
    let count = min(limit, width >= 880 ? 3 : width >= 600 ? 2 : 1)
    return Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: count)
}
