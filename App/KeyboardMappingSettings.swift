import SwiftUI

struct KeyboardMappingSettings: View {
    let model: SettingsModel
    @State private var devices: [MappingKeyboard] = []
    @State private var selected: UInt64?
    @State private var choices: [KeyboardModifier: KeyboardModifier] = [:]
    @State private var remember = false
    @State private var message = ""

    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Picker("外接设备", selection: Binding(get: { selected }, set: {
                        selected = $0
                        choices = $0.map(model.currentKeyboardChoices) ?? [:]
                        remember = $0.map(model.remembersKeyboardMapping) ?? false
                        message = ""
                    })) {
                        Text("请选择键盘").tag(UInt64?.none)
                        ForEach(devices) { device in
                            Text("\(device.name) · \(device.transport)").tag(Optional(device.id))
                        }
                    }
                    Button("刷新", action: reload)
                }
                if let selected {
                    ForEach(KeyboardModifier.allCases) { key in
                        Picker(key.label, selection: Binding(
                            get: { choices[key] ?? key }, set: { choices[key] = $0 }
                        )) {
                            ForEach(KeyboardModifier.allCases) { target in
                                Text(target.label).tag(target)
                            }
                        }
                    }
                    if devices.first(where: { $0.id == selected })?.canRemember == true {
                        Toggle("应用后记住此键盘，重连时恢复", isOn: $remember)
                    } else {
                        Text("此键盘缺少唯一标识，仅支持本次连接的映射。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("载入 Alt ↔ Win") { choices = KeyboardMapping.swapped }
                        Spacer()
                        Button("恢复并取消记忆") {
                            message = model.restoreKeyboardMapping(selected)
                            choices = model.currentKeyboardChoices(selected)
                            remember = model.remembersKeyboardMapping(selected)
                        }
                        Button("应用到此设备") {
                            message = model.applyKeyboardMapping(choices, to: selected, remember: remember)
                        }
                    }
                }
                Text(message.isEmpty ? "仅影响所选外接设备。兼具键盘接口的外设也可能列在这里。" : message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear(perform: reload)
    }

    private func reload() {
        devices = model.mappingKeyboards()
        if let selected, !devices.contains(where: { $0.id == selected }) {
            self.selected = nil
            choices = [:]
            remember = false
            message = "键盘已断开。"
        }
    }
}
