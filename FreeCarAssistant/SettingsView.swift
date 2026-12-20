import SwiftUI
import UIKit

/// iPhone settings only. Arabic RTL by default, English LTR when
/// selected; URL/token fields stay LTR internally so addresses and
/// secrets are never mirrored, and icons keep their orientation.
struct SettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var engine = AssistantEngine.shared
    @State private var savedMessage = ""
    @State private var diagnosticsLog = ""

    private var isEnglish: Bool { settings.isEnglish }
    private func pick(_ arabic: String, _ english: String) -> String {
        isEnglish ? english : arabic
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(pick("المحادثة", "Conversation")) {
                    Text(engine.status)
                    Button {
                        engine.toggle()
                    } label: {
                        Label(
                            engine.isRecording ? pick("إيقاف وإرسال", "Stop and send") : L10n.idleButton,
                            systemImage: engine.isRecording ? "stop.circle" : "mic.circle"
                        )
                    }
                    .disabled(engine.isBusy && !engine.isRecording)

                    if engine.hasLastQuestion {
                        Button {
                            engine.resendLastQuestion()
                        } label: {
                            Label(L10n.resendLastQuestion, systemImage: "arrow.clockwise")
                        }
                        .disabled(engine.phase != .idle)
                    }
                    if engine.hasLastReplyAudio {
                        Button {
                            engine.replayReply()
                        } label: {
                            Label(L10n.replayReply, systemImage: "play.circle")
                        }
                        .disabled(engine.phase != .idle)
                    }

                    if !engine.lastTranscript.isEmpty {
                        LabeledContent(L10n.heard, value: engine.lastTranscript)
                    }
                    if !engine.lastReply.isEmpty {
                        LabeledContent(L10n.reply, value: engine.lastReply)
                    }
                }

                Section(pick("اللغة", "Language")) {
                    Picker(pick("اللغة", "Language"), selection: $settings.selectedLanguage) {
                        Text("العربية").tag("ar")
                        Text("English").tag("en")
                    }
                    .pickerStyle(.segmented)
                }

                Section(pick("خادم المساعد الشخصي", "Personal assistant server")) {
                    TextField(pick("رابط الخادم", "Server URL"), text: $settings.serverURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .multilineTextAlignment(.leading)
                        .environment(\.layoutDirection, .leftToRight)
                    SecureField(pick("رمز السيارة (X-Car-Token)", "Car token (X-Car-Token)"), text: $settings.carToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.leading)
                        .environment(\.layoutDirection, .leftToRight)
                    Picker(L10n.voice, selection: $settings.selectedVoice) {
                        ForEach(AssistantVoice.allCases) { voice in
                            Text(voice.label).tag(voice)
                        }
                    }
                }

                Section {
                    Button(L10n.saveSettings) {
                        settings.save()
                        savedMessage = pick(
                            "تم الحفظ — الرمز محفوظ في Keychain على هذا الجهاز فقط",
                            "Saved — the token is stored in Keychain on this device only"
                        )
                    }
                    Button(pick("مسح الرمز المحفوظ", "Clear saved token"), role: .destructive) {
                        settings.clearSavedKeys()
                        savedMessage = pick("تم مسح الرمز المحفوظ", "Saved token cleared")
                    }
                    if !savedMessage.isEmpty {
                        Text(savedMessage)
                            .foregroundStyle(.secondary)
                    }
                    Text(pick(
                        "لا يوجد أي رمز أو مفتاح مدمج في التطبيق. الصق رمز السيارة هنا بعد التثبيت، وتأكد أن Tailscale متصل قبل الاستخدام في السيارة.",
                        "No token or key is built into the app. Paste the car token here after installing, and make sure Tailscale is connected before using it in the car."
                    ))
                    .foregroundStyle(.secondary)
                }

                Section(pick("التشخيص", "Diagnostics")) {
                    Text(diagnosticsLog.isEmpty
                         ? pick("لا يوجد سجل تشخيص بعد. افتح CarAssist على CarPlay ثم عد هنا.",
                                "No diagnostic log yet. Open CarAssist on CarPlay, then return here.")
                         : diagnosticsLog)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .environment(\.layoutDirection, .leftToRight)
                    Button(pick("نسخ السجل", "Copy log")) {
                        UIPasteboard.general.string = diagnosticsLog
                        savedMessage = pick("تم نسخ سجل التشخيص", "Diagnostic log copied")
                    }
                    Button(pick("تحديث السجل", "Refresh log")) {
                        diagnosticsLog = DiagnosticsLog.read()
                    }
                    Button(pick("مسح السجل", "Clear log"), role: .destructive) {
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
        .environment(\.layoutDirection, settings.selectedLanguage == "ar" ? .rightToLeft : .leftToRight)
        .environment(\.locale, Locale(identifier: isEnglish ? "en" : "ar"))
    }
}
