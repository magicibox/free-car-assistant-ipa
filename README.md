# FreeCarAssistant

An iOS 17 CarPlay **audio** push-to-talk assistant. Tap once in CarPlay to record,
tap again to transcribe (Arabic), get a concise Arabic chat reply, and hear it
spoken over the car speakers (`ar-SA`).

## Configure on iPhone first

Open the app on iPhone and fill in Settings. **No API key is hardcoded** — keys
you enter are stored in the iOS Keychain.

- **Speech-to-text (default Groq):** base URL `https://api.groq.com/openai/v1`,
  model `whisper-large-v3-turbo`, plus your STT API key.
- **Chat reply provider**, one of:
  1. **Groq** — `https://api.groq.com/openai/v1`, default model `qwen/qwen3.8-27b`
  2. **Gemini** — default model `gemini-3.8-flash`, Google AI Studio API key
  3. **Custom OpenAI-compatible** — your base URL, model name, and API key,
     called as `POST {base_url}/chat/completions`, with an option to reuse the
     STT API key when both use the same provider.

Model names are editable in Settings, so if a provider renames a model you can
change it without rebuilding.

## Build

The IPA is built for free on GitHub Actions (`macos-latest`) — see
`.github/workflows/build-ipa.yml`. It generates the Xcode project with
`xcodegen` from `project.yml`, builds unsigned for `iphoneos`, injects
`CarPlay.entitlements` (`com.apple.developer.carplay-audio`) with `ldid`, and
packages `Payload/FreeCarAssistant.app` into `FreeCarAssistant.ipa`, uploaded as
a workflow artifact and attached to the `v1.0.0` GitHub Release.

## Install

Download `FreeCarAssistant.ipa` from the Release and sideload it with AltStore,
SideStore, or a similar signer. CarPlay audio apps normally require an Apple
entitlement; this build injects the entitlement for sideloading, so whether
CarPlay accepts it depends on your signing method.
