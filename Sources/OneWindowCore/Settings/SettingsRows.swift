import AppKit
import SwiftUI

// Settings rows and layout, taken from Wicher (~/Projects/wicher, SettingsRows.swift) so both
// apps' Settings look and behave the same: a grouped column of boxes, labelled rows,
// small switches, and AppKit's Liquid Glass segmented control.

/// A labelled slider with its value printed beside it.
struct ValueSlider: View {
    let title: String
    var subtitle: String?
    var info: String?
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1
    let unit: String

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                // Snapped here, not with `Slider(step:)`, which draws tick marks.
                Slider(value: $value[sliderStep: step],
                       in: Double(range.lowerBound)...Double(range.upperBound))
                    .labelsHidden()
                    .frame(minWidth: 120, maxWidth: 220)
                Text("\(value) \(unit)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 64, alignment: .trailing)
            }
        } label: {
            SettingLabel(title, hint: subtitle, info: info)
        }
    }
}

private extension Int {
    /// The value as a slider position; set, it snaps to a multiple of `step`
    /// and writes only when that differs, so a drag doesn't write (and post)
    /// once per pixel.
    subscript(sliderStep step: Int) -> Double {
        get { Double(self) }
        set {
            let snapped = Int((newValue / Double(step)).rounded()) * step
            if snapped != self { self = snapped }
        }
    }
}

/// A setting's title with an optional hint under it — spaced and leaded more
/// generously than a grouped Form's built-in subtitle — and an optional info
/// button beside it for text that shouldn't take up a line.
struct SettingLabel: View {
    let title: String
    let hint: String?
    let info: String?

    init(_ title: String, hint: String? = nil, info: String? = nil) {
        self.title = title
        self.hint = hint
        self.info = info
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(title)
                if let info { InfoButton(text: info) }
            }
            if let hint {
                Text(hint)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, hint == nil ? 0 : 2)
    }
}

/// An ⓘ that shows `text` as a tooltip on hover, and in a popover when
/// clicked or pressed with Space (a tooltip can't be opened from the
/// keyboard). VoiceOver reads the text as the button's help.
struct InfoButton: View {
    let text: String
    @State private var isShown = false

    var body: some View {
        Button { isShown.toggle() } label: {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help(text)
        .accessibilityLabel("More Info")
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 240, alignment: .leading)
                .padding(12)
        }
    }
}

/// A switch sized to sit beside the Form's sliders and pop-ups: regular is
/// too big next to them, the Form's default mini too small.
struct SettingToggle: View {
    let title: String
    var hint: String?
    @Binding var isOn: Bool

    init(_ title: String, hint: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.hint = hint
        self._isOn = isOn
    }

    var body: some View {
        Toggle(isOn: $isOn) { SettingLabel(title, hint: hint) }
            .toggleStyle(SettingsToggleStyle())
    }
}

// MARK: - Grouped layout

/// The panes' scrolling column of boxes. It stands in for
/// `Form { … }.formStyle(.grouped)`, which looks the same but caps its column's
/// width: in a wide window its boxes sat in the middle with wide margins, and
/// widening one row (which a Form allows) left its separators behind.
/// This spans the whole pane, at any width.
struct SettingsForm<Content: View>: View {
    @ViewBuilder var content: Content

    /// Around the column, and between a box's edge and its rows.
    static var margin: CGFloat { 20 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content }
                .padding(.horizontal, Self.margin)
                .padding(.top, 12)
                .padding(.bottom, Self.margin)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .labeledContentStyle(SettingsRowStyle())
    }
}

/// A titled box of rows with a separator between rows, like a grouped Form's
/// Section. Header and footer sit outside the box, aligned with its rows.
struct SettingsSection<Content: View, Header: View, Footer: View>: View {
    @ViewBuilder var content: Content
    @ViewBuilder var header: Header
    @ViewBuilder var footer: Footer

    /// Between a box's edge and its rows' content.
    static var inset: CGFloat { 10 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
                .font(.headline)
                .padding(.horizontal, Self.inset)
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id {
                            Divider().padding(.horizontal, Self.inset)
                        }
                        row
                            .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                            .padding(.horizontal, Self.inset)
                            .padding(.vertical, 8)
                    }
                }
            }
            .padding(.vertical, 2)
            .background(.quinary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.separator.opacity(0.5), lineWidth: 0.5)
            }
            footer
        }
    }
}

extension SettingsSection where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(content: content, header: { EmptyView() }, footer: { EmptyView() })
    }
}

extension SettingsSection where Footer == EmptyView {
    init(@ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
        self.init(content: content, header: header, footer: { EmptyView() })
    }
}

extension SettingsSection where Header == Text, Footer == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { Text(title) }, footer: { EmptyView() })
    }
}

/// A row's two sides, label and control, centered on the label's first line
/// (so a hint under the label doesn't push the control down).
extension VerticalAlignment {
    private enum SettingsRowAlignment: AlignmentID {
        /// The middle of a 13 pt line's height, for a label.
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[.top] + 8 }
    }

    static let settingsRow = VerticalAlignment(SettingsRowAlignment.self)
}

/// Label at the leading edge, control at the trailing edge, as in a grouped
/// Form.
struct SettingsRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .settingsRow, spacing: 16) {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
            configuration.content
                .alignmentGuide(.settingsRow) { $0[VerticalAlignment.center] }
        }
    }
}

/// A switch at the trailing edge of its row, its label at the leading one.
struct SettingsToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            // Small: regular is too big beside the sliders and pop-ups. The
            // switch keeps the label for VoiceOver; the visible copy is hidden
            // from it, or the title was read twice.
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        } label: {
            configuration.label.accessibilityHidden(true)
        }
    }
}

// MARK: - Segmented control

/// The panes' segmented control: AppKit's, in macOS 27's `.tabs` role, which
/// draws the selection as a Liquid Glass capsule that swells while pressed —
/// every other role (and SwiftUI's segmented Picker) fills it with the accent
/// color. On macOS 26 a capsule with a clear selected bezel comes closest.
/// Each segment can carry an image beside its title, which SwiftUI's
/// segmented Picker drops.
struct GlassSegmentedControl<Value: Hashable>: View {
    struct Segment {
        var value: Value
        var title: String
        var image: NSImage?
    }

    let accessibilityLabel: String
    let segments: [Segment]
    @Binding var selection: Value

    var body: some View {
        Control(accessibilityLabel: accessibilityLabel, segments: segments, selection: $selection)
            // Large: a full capsule, as in System Settings; regular is squarer.
            // Set here: SwiftUI hands its control size to the AppKit control.
            .controlSize(.large)
            // Its natural width, not the whole row's.
            .fixedSize()
    }
}

private struct Control<Value: Hashable>: NSViewRepresentable {
    typealias Segment = GlassSegmentedControl<Value>.Segment

    let accessibilityLabel: String
    let segments: [Segment]
    @Binding var selection: Value

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: [], trackingMode: .selectOne,
                                         target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        if #available(macOS 27.0, *) {
            control.role = .tabs
        } else {
            control.borderShape = .capsule
            control.selectedSegmentBezelColor = .clear
        }
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.parent = self
        // Segments are synced here, not only in `makeNSView`, so a caller whose
        // segments change sees them. Images compare by identity.
        if control.segmentCount != segments.count { control.segmentCount = segments.count }
        for (i, segment) in segments.enumerated() {
            if control.label(forSegment: i) != segment.title { control.setLabel(segment.title, forSegment: i) }
            if control.image(forSegment: i) !== segment.image {
                control.setImage(segment.image, forSegment: i)
                control.setImageScaling(.scaleProportionallyDown, forSegment: i)
            }
        }
        control.setAccessibilityLabel(accessibilityLabel)
        let index = segments.firstIndex { $0.value == selection } ?? -1
        if control.selectedSegment != index { control.selectedSegment = index }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor final class Coordinator: NSObject {
        var parent: Control
        init(parent: Control) { self.parent = parent }

        @objc func changed(_ control: NSSegmentedControl) {
            guard parent.segments.indices.contains(control.selectedSegment) else { return }
            parent.selection = parent.segments[control.selectedSegment].value
        }
    }
}
