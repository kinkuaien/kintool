import SwiftUI

struct AppInputRuleSettings: View {
    @ObservedObject var model: SettingsModel
    @State private var sources: [KeyboardInputSource] = []
    @State private var sourceToAdd = ""

    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 9) {
                Text("切到指定应用时选择输入法，使用期间可手动切换。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(model.state.inputRules) { rule in
                    HStack {
                        Picker(rule.appName, selection: Binding(
                            get: { rule.sourceID },
                            set: { model.changeInputRule(rule.id, sourceID: $0) }
                        )) {
                            if !sources.contains(where: { $0.id == rule.sourceID }) {
                                Text("输入法不可用").tag(rule.sourceID)
                            }
                            sourceOptions
                        }
                        Button("移除") { model.removeInputRule(rule.id) }
                            .accessibilityLabel("移除 \(rule.appName) 的输入法规则")
                    }
                }
                if !model.state.inputRules.isEmpty { Divider() }
                HStack {
                    Picker("新规则的输入法", selection: $sourceToAdd) {
                        if sources.isEmpty { Text("无可用输入法").tag("") }
                        sourceOptions
                    }
                    Button("添加应用…") { model.chooseInputRuleApp(sourceID: sourceToAdd) }
                        .disabled(sourceToAdd.isEmpty)
                    Button("刷新输入法", action: reload)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear(perform: reload)
    }

    private var sourceOptions: some View {
        ForEach(sources) { source in Text(source.name).tag(source.id) }
    }

    private func reload() {
        sources = model.keyboardInputSources()
        if !sources.contains(where: { $0.id == sourceToAdd }) {
            sourceToAdd = sources.first?.id ?? ""
        }
    }
}
