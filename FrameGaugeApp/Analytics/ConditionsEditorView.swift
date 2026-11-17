import SwiftUI
import FrameGaugeCore

struct ConditionsEditorView: View {
    let analytics: SessionAnalytics
    let onSave: (SessionConditionOverride) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var value: SessionConditionOverride

    init(analytics: SessionAnalytics, onSave: @escaping (SessionConditionOverride) -> Void) {
        self.analytics = analytics
        self.onSave = onSave
        _value = State(initialValue: SessionConditionOverride.from(analytics.conditions, sessionID: analytics.session.id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("编辑测试条件").font(.title2.bold())
                    Text("只修改说明字段；原始采集数据、帧统计和硬件样本不会被改写。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            Form {
                Section("游戏与运行时") {
                    TextField("游戏名称", text: binding(\.gameName))
                    TextField("游戏版本", text: binding(\.gameVersion))
                    TextField("CrossOver / 运行时版本", text: binding(\.runtimeVersion))
                    TextField("图形后端", text: binding(\.backend))
                }
                Section("画面设置") {
                    TextField("游戏输出分辨率", text: binding(\.gameOutputResolution))
                    TextField("内部渲染分辨率", text: binding(\.internalRenderResolution))
                    TextField("超分方式", text: binding(\.upscalingMode))
                    TextField("帧生成", text: binding(\.frameGeneration))
                    TextField("画质预设", text: binding(\.qualityPreset))
                }
                Section("测试场景与备注") {
                    TextField("测试场景", text: binding(\.testScene))
                    TextField("备注", text: binding(\.notes), axis: .vertical)
                        .lineLimit(3...6)
                }
            }
            .formStyle(.grouped)
            HStack {
                Text("留空表示不提供手动标注；界面会回退到自动检测值或“未知”。")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("清除手动标注") { value = SessionConditionOverride(sessionID: analytics.session.id) }
                Button("取消") { dismiss() }
                Button("保存") {
                    onSave(value)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 620, height: 640)
    }

    private func binding(_ keyPath: WritableKeyPath<SessionConditionOverride, String?>) -> Binding<String> {
        Binding(
            get: { value[keyPath: keyPath] ?? "" },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                value[keyPath: keyPath] = trimmed.isEmpty ? nil : newValue
            })
    }
}
