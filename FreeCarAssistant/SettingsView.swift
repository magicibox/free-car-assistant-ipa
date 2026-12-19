import SwiftUI
import UIKit

struct SettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var engine = AssistantEngine.shared
    @State private var savedMessage = ""
    @State private var diagnosticsLog = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Talk now") {
                    Text(engine.status)
                    Button(engine.isRecording ? "Stop and send" : "Tap to talk") {
                        engine.toggle()
                    }
                    .disabled(engine.isBusy && !engine.isRecording)

                    if !engine.lastTranscript.isEmpty {
                        LabeledContent("Heard", value: engine.lastTranscript)
                    }
                    if !engine.lastReply.isEmpty {
                        LabeledContent("Reply", value: engine.lastReply)
                    }
                }

                Section("Speech to text (STT)") {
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

                Section("Chat reply provider") {
                    Picker("Provider", selection: $settings.provider) {
                        ForEach(ChatProvider.allCases) { provider in
                            Text(provider.label).tag(provider)
                        }
                    }

                    switch settings.provider {
                    case .groq:
                        TextField("Base URL", text: $settings.groqBaseURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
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
                        Toggle("Reuse the STT API key", isOn: $settings.reuseSTTKeyForCustom)
                        if !settings.reuseSTTKeyForCustom {
                            SecureField("API Key", text: $settings.customAPIKey)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                }

                Section {
                    Button("Save settings") {
                        settings.save()
                        savedMessage = "Saved — API keys are stored in Keychain"
                    }
                    Button("Clear Keys", role: .destructive) {
                        settings.clearSavedKeys()
                        savedMessage = "Saved API keys cleared from Keychain"
                    }
                    if !savedMessage.isEmpty {
                        Text(savedMessage)
                            .foregroundStyle(.secondary)
                    }
                    Text("No API keys are built into the app. Enter your own keys; they are stored in Keychain on this device only.")
                        .foregroundStyle(.secondary)
                }

                Section("Diagnostics") {
                    Text(diagnosticsLog.isEmpty ? "No diagnostic log yet. Open CarAssist on CarPlay, then return here." : diagnosticsLog)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                    Button("Copy Log") {
                        UIPasteboard.general.string = diagnosticsLog
                        savedMessage = "Diagnostic log copied"
                    }
                    Button("Refresh Log") {
                        diagnosticsLog = DiagnosticsLog.read()
                    }
                    Button("Clear Log", role: .destructive) {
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
    }
}
