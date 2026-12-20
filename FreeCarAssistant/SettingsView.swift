import SwiftUI
import UIKit

/// iPhone settings only. Arabic RTL layout; URL/token fields stay LTR
/// internally so addresses and secrets are never mirrored, and icons
/// keep their original orientation.
struct SettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var engine = AssistantEngine.shared
    @State private var savedMessage = ""
    @State private var diagnosticsLog = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("المحادثة") {
                    Text(engine.status)
                    Button {
                        engine.toggle()
                    } label: {
                        Label(
                            engine.isRecording ? "إيقاف وإرسال" : "اضغط للتحدث",
                            systemImage: engine.isRecording ? "stop.circle" : "mic.circle"
                        )
                    }
                    .disabled(engine.isBusy && !engine.isRecording)

                    if !engine.lastTranscript.isEmpty {
                        LabeledContent("سمعت", value: engine.lastTranscript)
                    }
                    if !engine.lastReply.isEmpty {
                        LabeledContent("الرد", value: engine.lastReply)
                    }
                }

                Section("خادم المساعد الشخصي") {
                    TextField("رابط الخادم", text: $settings.serverURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .multilineTextAlignment(.leading)
                        .environment(\.layoutDirection, .leftToRight)
                    SecureField("رمز السيارة (X-Car-Token)", text: $settings.carToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.leading)
                        .environment(\.layoutDirection, .leftToRight)
                    Picker("الصوت", selection: $settings.selectedVoice) {
                        ForEach(AssistantVoice.allCases) { voice in
                            Text(voice.label).tag(voice)
                        }
                    }
                }

                Section {
                    Button("حفظ الإعدادات") {
                        settings.save()
                        savedMessage = "تم الحفظ — الرمز محفوظ في Keychain على هذا الجهاز فقط"
                    }
                    Button("مسح الرمز المحفوظ", role: .destructive) {
                        settings.clearSavedKeys()
                        savedMessage = "تم مسح الرمز المحفوظ"
                    }
                    if !savedMessage.isEmpty {
                        Text(savedMessage)
                            .foregroundStyle(.secondary)
                    }
                    Text("لا يوجد أي رمز أو مفتاح مدمج في التطبيق. الصق رمز السيارة هنا بعد التثبيت، وتأكد أن Tailscale متصل قبل الاستخدام في السيارة.")
                        .foregroundStyle(.secondary)
                }

                Section("التشخيص") {
                    Text(diagnosticsLog.isEmpty ? "لا يوجد سجل تشخيص بعد. افتح CarAssist على CarPlay ثم عد هنا." : diagnosticsLog)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)
                    Button("نسخ السجل") {
                        UIPasteboard.general.string = diagnosticsLog
                        savedMessage = "تم نسخ سجل التشخيص"
                    }
                    Button("تحديث السجل") {
                        diagnosticsLog = DiagnosticsLog.read()
                    }
                    Button("مسح السجل", role: .destructive) {
                        DiagnosticsLog.clear()
                        diagnosticsLog = ""
                    }
                }
            }
            .navigationTitle("CarAssist")
            .onAppear {
                diagnosticsLog = DiagnosticsLog.read()
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .environment(\.locale, Locale(identifier: "ar"))
    }
}
