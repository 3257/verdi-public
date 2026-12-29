import AppKit
import SwiftUI

/// Source selections map directly to the existing nil / empty / explicit effort values.
enum SettingsEffortSource: String, CaseIterable {
    case inherited, cli, custom

    static func resolve(_ value: String?) -> Self {
        guard let value else { return .inherited }
        return value.isEmpty ? .cli : .custom
    }
}

enum SettingsEffortScale {
    static let levels = ["low", "medium", "high", "xhigh", "max"]

    static func index(for value: String) -> Int? { levels.firstIndex(of: value) }
    static func value(at index: Int) -> String { levels[min(max(index, 0), levels.count - 1)] }
}

/// Keeps a drag local to the control, committing once on release. Keyboard changes commit per step.
/// An unfamiliar stored value is displayed unchanged until the user explicitly edits it.
struct SettingsIntegerSlider: View {
    @Environment(\.settingsSearchAnchor) private var searchAnchor
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var showsField = false
    var showsTitle = true
    let identifier: String
    var tickLabels: [String]
    var valueLabel: (Int) -> String = { String($0) }

    @State private var draft: Int
    @State private var isDragging = false
    @State private var isDirty = false
    @FocusState private var fieldFocused: Bool

    init(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, showsField: Bool = false, showsTitle: Bool = true,
         identifier: String, tickLabels: [String] = [], valueLabel: @escaping (Int) -> String = { String($0) }) {
        self.title = title
        _value = value
        self.range = range
        self.showsField = showsField
        self.showsTitle = showsTitle
        self.identifier = identifier
        self.tickLabels = tickLabels
        self.valueLabel = valueLabel
        _draft = State(initialValue: value.wrappedValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if showsTitle { SettingsSearchableText(title).fixedSize(horizontal: false, vertical: true) }
                Spacer()
                if showsField {
                    TextField(title, value: Binding(get: { draft }, set: { draft = $0; isDirty = true }), format: .number)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 65)
                        .focused($fieldFocused)
                        .onSubmit(commit)
                        .accessibilityIdentifier("\(identifier)-value")
                } else {
                    SettingsSearchableText(valueLabel(draft)).monospacedDigit().foregroundStyle(.secondary)
                        .accessibilityIdentifier("\(identifier)-value")
                }
            }
            SettingsNativeSlider(value: Double(draft), range: range, tickLabels: tickLabels,
                captionSize: AppTypography.pointSize(.caption2), title: title, identifier: identifier,
                valueDescription: valueLabel(draft), onValueChange: { newValue in
                    draft = Int(newValue.rounded())
                    isDirty = true
                    if !isDragging { commit() }
                }, onEditingChanged: { editing in
                    isDragging = editing
                    if !editing { commit() }
                })
                .frame(maxWidth: .infinity)

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .labelsHidden()
        .settingsSearchContent(tickLabels, anchor: searchAnchor)
        .onChange(of: value) { _, newValue in
            if !isDirty { draft = newValue }
        }
        .onChange(of: fieldFocused) { _, focused in if !focused { commit() } }
        .onDisappear(perform: commit)
    }

    private func commit() {
        guard isDirty else { return }
        draft = min(max(draft, range.lowerBound), range.upperBound)
        isDirty = false
        if value != draft { value = draft }
    }
}

struct SettingsEffortControl: View {
    let title: String
    @Binding var value: String?
    var inheritedLabel: String? = nil
    var inheritedValue: String? = nil
    let identifier: String

    private var source: Binding<SettingsEffortSource> {
        Binding(get: { SettingsEffortSource.resolve(value) }, set: { source in
            guard source != SettingsEffortSource.resolve(value) else { return }
            switch source {
            case .inherited: value = nil
            case .cli: value = ""
            case .custom:
                value = inheritedValue.flatMap { SettingsEffortScale.index(for: $0) == nil ? nil : $0 } ?? "medium"
            }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SettingsSearchableText(title)
                Spacer()
            SettingsPicker(title, selection: source) {
                if let inheritedLabel { SettingsSearchableText(inheritedLabel).tag(SettingsEffortSource.inherited) }
                SettingsSearchableText("CLI default").tag(SettingsEffortSource.cli)
                SettingsSearchableText("Custom").tag(SettingsEffortSource.custom)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 340)
            .accessibilityIdentifier("\(identifier)-source")
            }
            if SettingsEffortSource.resolve(value) == .custom {
                if let index = SettingsEffortScale.index(for: value ?? "") {
                    SettingsIntegerSlider(title, value: Binding(get: { SettingsEffortScale.index(for: value ?? "") ?? index },
                        set: { value = SettingsEffortScale.value(at: $0) }), range: 0...4, showsTitle: false, identifier: identifier,
                        tickLabels: SettingsEffortScale.levels.map { ReviewEffortSettings.label(for: $0) },
                        valueLabel: { ReviewEffortSettings.label(for: SettingsEffortScale.value(at: $0)) })

                } else {
                    HStack {
                        SettingsSearchableText("Stored effort: \(value ?? "")")
                        SettingsButton("Choose a level") { value = "medium" }
                    }
                }
            } else if SettingsEffortSource.resolve(value) == .inherited {
                SettingsSearchableText(inheritedValue.map { "Effective effort: \(ReviewEffortSettings.label(for: $0))" }
                     ?? "Effort follows the review configuration and PR size.")
                    .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
            } else {
                SettingsSearchableText("The provider’s CLI configuration chooses effort.")
                    .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
            }
            SettingsSearchableText("Higher effort can take longer and cost more. Supported levels depend on the model.")
                .font(AppTypography.font(.caption)).foregroundStyle(.secondary)
        }
    }
}


/// AppKit owns the track and caption geometry together, avoiding Form's implicit label column.
/// Native thumb travel is the single source of truth for the five effort captions.
struct SettingsNativeSlider: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.settingsSearchScope) private var searchScope
    let value: Double
    let range: ClosedRange<Int>
    let tickLabels: [String]
    let captionSize: CGFloat
    let title: String
    let identifier: String
    let valueDescription: String
    let onValueChange: (Double) -> Void
    let onEditingChanged: (Bool) -> Void

    func makeNSView(context: Context) -> SettingsSliderTrackView { SettingsSliderTrackView() }

    func updateNSView(_ view: SettingsSliderTrackView, context: Context) {
        view.configure(range: range, captions: tickLabels, fontSize: captionSize, query: searchScope.query)
        view.slider.doubleValue = min(max(value, Double(range.lowerBound)), Double(range.upperBound))
        view.slider.setAccessibilityLabel(title)
        view.slider.setAccessibilityIdentifier(identifier)
        view.slider.valueDescription = valueDescription
        view.slider.isEnabled = isEnabled
        view.slider.trackFillColor = NSColor(Color.appPrimary)
        view.onValueChange = onValueChange
        view.slider.onEditingChanged = onEditingChanged
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SettingsSliderTrackView, context: Context) -> CGSize? {
        CGSize(width: max(0, proposal.width ?? 300), height: nsView.intrinsicContentSize.height)
    }
}

final class SettingsSteppedSlider: NSSlider {
    var onEditingChanged: ((Bool) -> Void)?
    var valueDescription = ""

    override func mouseDown(with event: NSEvent) {
        onEditingChanged?(true)
        super.mouseDown(with: event)
        onEditingChanged?(false)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 125: changeValue(doubleValue - 1)
        case 124, 126: changeValue(doubleValue + 1)
        case 115: changeValue(minValue)
        case 119: changeValue(maxValue)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityValueDescription() -> String? { valueDescription }

    override func accessibilityPerformIncrement() -> Bool {
        guard isEnabled else { return false }
        changeValue(doubleValue + 1)
        return true
    }
    override func accessibilityPerformDecrement() -> Bool {
        guard isEnabled else { return false }
        changeValue(doubleValue - 1)
        return true
    }

    private func changeValue(_ value: Double) {
        guard isEnabled else { return }
        doubleValue = min(max(value.rounded(), minValue), maxValue)
        sendAction(action, to: target)
    }
}

final class SettingsSliderTrackView: NSView {
    let slider = SettingsSteppedSlider()
    private(set) var captionFields: [NSTextField] = []
    var onValueChange: ((Double) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(changed)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(slider)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: captionFields.isEmpty ? 26 : 34 + (captionFields.first?.font?.pointSize ?? 11))
    }

    func configure(range: ClosedRange<Int>, captions: [String], fontSize: CGFloat, query: String = "") {
        slider.minValue = Double(range.lowerBound)
        slider.maxValue = Double(range.upperBound)
        slider.numberOfTickMarks = captions.count
        slider.allowsTickMarkValuesOnly = !captions.isEmpty
        slider.tickMarkPosition = .below
        let font = NSFont.systemFont(ofSize: fontSize)
        if captionFields.map(\.stringValue) != captions || captionFields.first?.font != (captions.isEmpty ? nil : font) {
            captionFields.forEach { $0.removeFromSuperview() }
            captionFields = captions.map { text in
                let field = NSTextField(labelWithString: text)
                field.font = font
                field.textColor = .secondaryLabelColor
                field.alignment = .center
                field.setAccessibilityElement(false)
                addSubview(field)
                return field
            }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
        for field in captionFields {
            let text = field.stringValue
            let attributed = NSMutableAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: NSColor.secondaryLabelColor
            ])
            for range in SettingsSearchableText.matchingRanges(in: text, query: query) {
                attributed.addAttributes([.backgroundColor: NSColor.systemYellow.withAlphaComponent(0.42),
                                          .foregroundColor: NSColor.labelColor],
                                         range: NSRange(range, in: text))
            }
            if !field.attributedStringValue.isEqual(to: attributed) { field.attributedStringValue = attributed }
        }
    }

    override func layout() {
        super.layout()
        let captionHeight = captionFields.first.map { ceil($0.fittingSize.height) } ?? 0
        let inset = captionFields.isEmpty ? 0 : ceil(max(captionFields.first!.fittingSize.width, captionFields.last!.fittingSize.width) / 2)
        slider.frame = NSRect(x: min(inset, bounds.width / 2), y: captionFields.isEmpty ? 0 : captionHeight + 4,
                              width: max(0, bounds.width - inset * 2), height: 26)
        slider.layoutSubtreeIfNeeded()
        slider.cell?.calcDrawInfo(slider.bounds)
        layoutCaptions()
    }

    private func layoutCaptions() {
        // Modern AppKit draws tick marks along the thumb's travel, but its legacy
        // rectOfTickMark API reports the full bounds. Native knob geometry matches the
        // actual visible stops, including the inset at each end of the control.
        let knobWidth = (slider.cell as? NSSliderCell)?.knobRect(flipped: slider.isFlipped).width ?? slider.knobThickness
        let travel = max(0, slider.bounds.width - knobWidth)
        for (index, label) in captionFields.enumerated() {
            let size = label.fittingSize
            let fraction = CGFloat(index) / CGFloat(max(1, captionFields.count - 1))
            let center = slider.frame.minX + min(knobWidth / 2, slider.bounds.width / 2) + travel * fraction
            let frame = NSRect(x: center - size.width / 2, y: 0, width: size.width, height: size.height)
            if label.frame != frame { label.frame = frame }
            label.isHidden = bounds.width < 180
        }
    }

    @objc private func changed() {
        slider.doubleValue = slider.doubleValue.rounded()
        onValueChange?(slider.doubleValue)
    }
}
