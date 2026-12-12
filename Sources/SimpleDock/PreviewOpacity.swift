import AppKit

/// Saves the large preview's opacity as a whole percentage in the app's preferences.
struct PreviewOpacity {
    static let range = 0...100
    private static let defaultPercentage = 95
    private static let key = "largePreviewOpacityPercentage"

    let defaults: UserDefaults

    var percentage: Int {
        get {
            let stored = defaults.object(forKey: Self.key) as? Int ?? Self.defaultPercentage
            return Self.bounded(stored)
        }
        nonmutating set { defaults.set(Self.bounded(newValue), forKey: Self.key) }
    }

    var alpha: CGFloat { CGFloat(percentage) / CGFloat(Self.range.upperBound) }

    private static func bounded(_ percentage: Int) -> Int {
        min(max(percentage, range.lowerBound), range.upperBound)
    }
}

/// Hosts a native slider and its percentage readout inside the menu-bar menu.
@MainActor
final class PreviewOpacityMenuView: NSView {
    static let label = "Large Preview Opacity"

    private let opacity: PreviewOpacity
    private let onChange: (CGFloat) -> Void
    private let valueLabel = NSTextField(labelWithString: "")

    init(opacity: PreviewOpacity, onChange: @escaping (CGFloat) -> Void) {
        self.opacity = opacity
        self.onChange = onChange
        super.init(frame: CGRect(x: 0, y: 0, width: 236, height: 56))
        autoresizingMask = .width

        let titleLabel = NSTextField(labelWithString: Self.label)
        titleLabel.font = .menuFont(ofSize: 0)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.stringValue = "\(opacity.percentage)%"

        let slider = NSSlider(
            value: Double(opacity.percentage), minValue: Double(PreviewOpacity.range.lowerBound),
            maxValue: Double(PreviewOpacity.range.upperBound), target: self, action: #selector(opacityChanged(_:))
        )
        slider.isContinuous = true
        slider.setAccessibilityLabel(Self.label)
        slider.setAccessibilityIdentifier("largePreviewOpacity")

        for view in [titleLabel, valueLabel, slider] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let inset: CGFloat = 16
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            valueLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            valueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8),
            slider.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: valueLabel.trailingAnchor),
            slider.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Updates the preview and the menu readout as the user drags the slider.
    @objc private func opacityChanged(_ slider: NSSlider) {
        opacity.percentage = Int(slider.doubleValue.rounded())
        valueLabel.stringValue = "\(opacity.percentage)%"
        onChange(opacity.alpha)
    }
}
