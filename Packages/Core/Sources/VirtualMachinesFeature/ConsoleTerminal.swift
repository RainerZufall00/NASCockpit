import SwiftUI
import UIKit
import SwiftTerm

/// The terminal emulator. SwiftTerm stays in this file; it exports names like `Color` that clash with SwiftUI.
@MainActor
final class ConsoleTerminal {
    static let fontSizes: ClosedRange<Double> = 7...20
    /// Small enough for the menus of the Helper-Scripts, which need about 60 columns.
    static var defaultFontSize: Double { UIDevice.current.userInterfaceIdiom == .pad ? 13 : 10 }

    /// Keys, pasted text and answers of the terminal itself.
    var onInput: (Data) -> Void = { _ in }
    var onResize: (_ columns: Int, _ rows: Int) -> Void = { _, _ in }

    fileprivate let view: TerminalView
    private let relay = Relay()

    init() {
        view = TerminalView(frame: .zero, font: Self.font(Self.defaultFontSize))
        view.contentInsetAdjustmentBehavior = .never
        view.nativeForegroundColor = UIColor(white: 0.92, alpha: 1)
        view.nativeBackgroundColor = .black
        view.backgroundColor = .black
        view.caretColor = .systemGreen
        view.keyboardAppearance = .dark
        relay.owner = self
        view.terminalDelegate = relay
    }

    /// The display link of the view would keep it alive forever. Not when SwiftUI takes the view down: it may show
    /// the same one again, for example after a change of the window size.
    isolated deinit { view.updateUiClosed() }

    var columns: Int { max(2, view.getTerminal().cols) }
    var rows: Int { max(2, view.getTerminal().rows) }

    func feed(_ data: Data) { view.feed(byteArray: [UInt8](data)[...]) }
    func setFontSize(_ size: Double) { view.font = Self.font(size) }
    func paste() { view.paste(nil) }
    func showKeyboard() { _ = view.becomeFirstResponder() }
    func hideKeyboard() { _ = view.resignFirstResponder() }

    private static func font(_ size: Double) -> UIFont { .monospacedSystemFont(ofSize: size, weight: .regular) }

    @MainActor
    private final class Relay: @preconcurrency TerminalViewDelegate {
        weak var owner: ConsoleTerminal?

        func send(source: TerminalView, data: ArraySlice<UInt8>) { owner?.onInput(Data(data)) }
        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { owner?.onResize(newCols, newRows) }

        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            // The text comes from the container: web pages only, no links into other apps.
            guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()) else { return }
            UIApplication.shared.open(url)
        }

        func setTerminalTitle(source: TerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func scrolled(source: TerminalView, position: Double) {}
        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}

struct ConsoleTerminalView: UIViewRepresentable {
    let terminal: ConsoleTerminal

    func makeUIView(context: Context) -> TerminalView { terminal.view }
    func updateUIView(_ view: TerminalView, context: Context) {}
}
