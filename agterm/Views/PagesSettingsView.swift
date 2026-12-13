import agtermCore
import SwiftUI

/// Pages tab: how markdown and text pages look, in overlays and the folder view alike; `page.style` sets the same.
struct PagesSettingsView: View {
    let model: SettingsModel

    var body: some View {
        Form {
            Section("Markdown and text pages") {
                Picker(selection: part(\.tone)) {
                    Text("Terminal theme").tag(PageStyle.Tone.theme)
                    Text("Warm").tag(PageStyle.Tone.warm)
                    Text("Paper").tag(PageStyle.Tone.paper)
                } label: {
                    Text("Page colors").help("Terminal theme uses the theme's colors. Warm and Paper replace them, on code files too")
                }
                .accessibilityIdentifier("settings-page-tone")

                Picker(selection: part(\.width)) {
                    Text("Narrow").tag(PageStyle.Width.narrow)
                    Text("Wide").tag(PageStyle.Width.wide)
                } label: {
                    Text("Text width").help("How long a line of markdown text can be. Narrow is easier to read")
                }
                .accessibilityIdentifier("settings-page-width")

                Picker(selection: part(\.font)) {
                    Text("Sans-serif").tag(PageStyle.Font.sans)
                    Text("Serif").tag(PageStyle.Font.serif)
                } label: {
                    Text("Font").help("The font of markdown text. Code keeps its monospaced font")
                }
                .accessibilityIdentifier("settings-page-font")

                Picker(selection: part(\.size)) {
                    Text("Small").tag(PageStyle.Size.small)
                    Text("Medium").tag(PageStyle.Size.medium)
                    Text("Large").tag(PageStyle.Size.large)
                } label: {
                    Text("Text size").help("The size of markdown text. ⌘+ and ⌘− still zoom the whole page")
                }
                .accessibilityIdentifier("settings-page-size")
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private func part<Part>(_ path: WritableKeyPath<PageStyle, Part>) -> Binding<Part> {
        Binding(get: { model.settings.effectivePageStyle[keyPath: path] },
                set: { value in
                    var style = model.settings.effectivePageStyle
                    style[keyPath: path] = value
                    model.setPageStyle(style)
                })
    }
}

extension SettingsModel {
    /// setPageStyle is the one setter of Settings ▸ Pages and `page.style`.
    func setPageStyle(_ style: PageStyle) {
        guard style != settings.effectivePageStyle else { return }
        persistAndApply { $0.effectivePageStyle = style }
    }
}
