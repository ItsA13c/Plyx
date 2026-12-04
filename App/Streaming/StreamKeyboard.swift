import SwiftUI
import UIKit

/// Non-text keys sent to the host alongside typed text.
enum StreamSpecialKey {
    case backspace, enter, tab, escape
}

/// Software keyboard for remote streams. It's an invisible `UIKeyInput` responder
/// with a slim accessory bar on top of the iOS keyboard: Esc / Tab / Enter, plus a
/// Hide button, since iPhone keyboards have no dismiss key of their own.
struct StreamKeyboardHost: UIViewRepresentable {
    @Binding var isPresented: Bool
    let accent: UIColor
    let onText: (String) -> Void
    let onKey: (StreamSpecialKey) -> Void

    func makeUIView(context: Context) -> StreamKeyInputView {
        let view = StreamKeyInputView()
        view.configureAccessory(accent: accent)
        return view
    }

    func updateUIView(_ view: StreamKeyInputView, context: Context) {
        view.onText = onText
        view.onKey = onKey
        view.onDismiss = { DispatchQueue.main.async { if isPresented { isPresented = false } } }
        if isPresented, !view.isFirstResponder {
            // Defer so the HUD's own dismissal doesn't race the first-responder change.
            DispatchQueue.main.async { _ = view.becomeFirstResponder() }
        } else if !isPresented, view.isFirstResponder {
            _ = view.resignFirstResponder()
        }
    }
}

final class StreamKeyInputView: UIView, UIKeyInput {
    var onText: ((String) -> Void)?
    var onKey: ((StreamSpecialKey) -> Void)?
    var onDismiss: (() -> Void)?

    private var bar: UIView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: UIKeyInput

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true } // keep Backspace enabled even though nothing is stored locally

    func insertText(_ text: String) {
        if text == "\n" {
            onKey?(.enter)
        } else if text == "\t" {
            onKey?(.tab)
        } else {
            onText?(text)
        }
    }

    func deleteBackward() {
        onKey?(.backspace)
    }

    // Plain typing: no autocorrect rewriting text that's already been sent to the PC.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var keyboardType: UIKeyboardType = .default
    var returnKeyType: UIReturnKeyType = .default
    var inlinePredictionType: UITextInlinePredictionType = .no

    override var inputAccessoryView: UIView? { bar }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onDismiss?() }
        return resigned
    }

    // MARK: Accessory bar

    func configureAccessory(accent: UIColor) {
        let bar = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: 44))
        bar.autoresizingMask = .flexibleWidth
        bar.backgroundColor = UIColor(red: 0x20 / 255, green: 0x22 / 255, blue: 0x27 / 255, alpha: 0.98)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 8
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])

        stack.addArrangedSubview(keyButton("Esc") { [weak self] in self?.onKey?(.escape) })
        stack.addArrangedSubview(keyButton("Tab") { [weak self] in self?.onKey?(.tab) })
        stack.addArrangedSubview(keyButton("Enter") { [weak self] in self?.onKey?(.enter) })

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(spacer)

        var hideConfig = UIButton.Configuration.filled()
        hideConfig.title = "Hide"
        hideConfig.image = UIImage(systemName: "keyboard.chevron.compact.down")
        hideConfig.imagePadding = 6
        hideConfig.baseBackgroundColor = accent
        hideConfig.baseForegroundColor = UIColor(red: 0.05, green: 0.1, blue: 0.13, alpha: 1)
        hideConfig.cornerStyle = .medium
        hideConfig.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16)
        let hide = UIButton(configuration: hideConfig, primaryAction: UIAction { [weak self] _ in
            _ = self?.resignFirstResponder()
        })
        stack.addArrangedSubview(hide)

        self.bar = bar
    }

    private func keyButton(_ title: String, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.baseBackgroundColor = UIColor(red: 0x2B / 255, green: 0x2E / 255, blue: 0x35 / 255, alpha: 1)
        config.baseForegroundColor = UIColor(red: 0xF1 / 255, green: 0xF2 / 255, blue: 0xF5 / 255, alpha: 1)
        config.cornerStyle = .medium
        config.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
            return a
        }
        return UIButton(configuration: config, primaryAction: UIAction { _ in action() })
    }
}

/// While the keyboard is up, a tap anywhere on the stream hides it instead of clicking.
struct StreamKeyboardTapCatcher: View {
    @Binding var isPresented: Bool

    var body: some View {
        if isPresented {
            Color.black.opacity(0.001)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { isPresented = false }
        }
    }
}
