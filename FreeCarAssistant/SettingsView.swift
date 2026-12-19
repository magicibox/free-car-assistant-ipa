import SwiftUI

struct SettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var engine = AssistantEngine.shared
    @State private var savedMessage = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("التحدث الآن") {
                    Text(engine.status)
                    Button(engine.isRecording ? "إيقاف وإرسال" : "اضغط للتحدث") {
                        engine.toggle()
                    }
                    .disabled(engine.isBusy && !engine.isRecording)

                    if !engine.lastTranscript.isEmpty {
                        LabeledContent("سمعت", value: engine.lastTranscript)
                    }
                    if !engine.lastReply.isEmpty {
                        LabeledContent("الرد", value: engine.lastReply)
                    }
                }

                Section("تحويل الصوت إلى نص (STT)") {
                    TextField("Base URL", text: $settings.sttBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("Model", text: $settings.sttModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("STT API Key", text: $settings.sttAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section("خدمة الرد") {
                    Picker("المزود", selection: $settings.provider) {
                        ForEach(ChatProvider.allCases) { provider in
                            Text(provider.label).tag(provider)
                        }
                    }

                    switch settings.provider {
                    case .groq:
                        TextField("Model", text: $settings.groqModel)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Groq API Key", text: $settings.groqAPIKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                    case .gemini:
                        TextField("Model", text: $settings.geminiModel)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Google AI Studio API Key", text: $settings.geminiAPIKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                    case .custom:
                        TextField("Base URL", text: $settings.customBaseURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                        TextField("Model name", text: $settings.customModel)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Toggle("استخدم مفتاح STT نفسه", isOn: $settings.reuseSTTKeyForCustom)
                        if !settings.reuseSTTKeyForCustom {
                            SecureField("API Key", text: $settings.customAPIKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                }

                Section {
                    Button("حفظ الإعدادات") {
                        settings.save()
                        savedMessage = "تم الحفظ — المفاتيح محفوظة في Keychain"
                    }
                    if !savedMessage.isEmpty {
                        Text(savedMessage)
                            .foregroundStyle(.secondary)
                    }
                    Text("لا توجد أي مفاتيح مدمجة في التطبيق. أدخل مفاتيحك أنت، وتُحفظ في Keychain على هذا الجهاز فقط.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("FreeCarAssistant")
        }
    }
}
