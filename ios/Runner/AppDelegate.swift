import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "KagayakuTts") {
      KagayakuTts.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "KagayakuBackground") {
      KagayakuBackground.register(with: registrar)
    }
  }
}

/// Keeps Kagayaku running for a while (iOS allows about 30 s) after it goes to the background, so that the in-app
/// media server can still answer AnkiMobile's downloads. Without it iOS suspends the app as soon as AnkiMobile opens,
/// and AnkiMobile reports "Could not connect to server" whenever it starts fetching more than ~0.1 s later.
final class KagayakuBackground: NSObject, FlutterPlugin {
  private var task: UIBackgroundTaskIdentifier = .invalid

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "kagayaku/app", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(KagayakuBackground(), channel: channel)
  }

  private func end() {
    if task != .invalid {
      UIApplication.shared.endBackgroundTask(task)
      task = .invalid
    }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "beginBackgroundTask":
      end()
      task = UIApplication.shared.beginBackgroundTask(withName: "kagayaku-anki-media") { [weak self] in
        self?.end()
      }
      result(task != .invalid)
    case "refreshHomeIndicator":
      // Flutter sets the "auto-hide the home bar" flag once, when the player opens; asked during the rotation to
      // landscape, iOS can miss it. Ask again, and report what each view controller answers (for the log).
      var report = [String]()
      for scene in UIApplication.shared.connectedScenes {
        guard let windows = (scene as? UIWindowScene)?.windows else { continue }
        for window in windows {
          var next = window.rootViewController
          while let vc = next {
            vc.setNeedsUpdateOfHomeIndicatorAutoHidden()
            report.append("\(type(of: vc)) autoHide=\(vc.prefersHomeIndicatorAutoHidden) key=\(window.isKeyWindow)")
            next = vc.presentedViewController
          }
        }
      }
      result(report.joined(separator: ", "))
    case "endBackgroundTask":
      end()
      result(nil)
    case "excludeFromBackup":
      guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
        result(FlutterError(code: "args", message: "path missing", details: nil))
        return
      }
      var url = URL(fileURLWithPath: path)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      do {
        try url.setResourceValues(values)
        result(nil)
      } catch {
        result(FlutterError(code: "io", message: error.localizedDescription, details: nil))
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

/// Word audio for cards: renders text with an iOS Japanese voice (AVSpeechSynthesizer.write) and returns 16-bit mono
/// PCM samples; Dart wraps them in a WAV. Kept here because this file is already part of the Xcode project.
final class KagayakuTts: NSObject, FlutterPlugin {
  private let synth = AVSpeechSynthesizer()

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "kagayaku/tts", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(KagayakuTts(), channel: channel)
  }

  private static func japaneseVoices() -> [AVSpeechSynthesisVoice] {
    AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("ja") }
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "voices":
      result(KagayakuTts.japaneseVoices().map {
        ["id": $0.identifier, "name": $0.name, "quality": $0.quality.rawValue] as [String: Any]
      })
    case "synthesize":
      guard let args = call.arguments as? [String: Any], let text = args["text"] as? String else {
        result(FlutterError(code: "args", message: "text missing", details: nil))
        return
      }
      let utterance = AVSpeechUtterance(string: text)
      if let id = args["voice"] as? String, !id.isEmpty, let v = AVSpeechSynthesisVoice(identifier: id) {
        utterance.voice = v
      } else {
        // Best installed Japanese voice (Premium > Enhanced > default).
        utterance.voice = KagayakuTts.japaneseVoices().max { $0.quality.rawValue < $1.quality.rawValue }
          ?? AVSpeechSynthesisVoice(language: "ja-JP")
      }
      if let rate = args["rate"] as? Double { utterance.rate = Float(rate) }
      var samples = [Int16]()
      var sampleRate: Double = 0
      var finished = false
      synth.write(utterance) { buffer in
        if finished { return }
        guard let pcm = buffer as? AVAudioPCMBuffer else { return }
        let n = Int(pcm.frameLength)
        if n == 0 {
          finished = true
          let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
          let rate = sampleRate
          DispatchQueue.main.async {
            result(["rate": rate, "pcm": FlutterStandardTypedData(bytes: data)] as [String: Any])
          }
          return
        }
        sampleRate = pcm.format.sampleRate
        if let ch = pcm.int16ChannelData {
          samples.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: n))
        } else if let ch = pcm.floatChannelData {
          for i in 0..<n { samples.append(Int16(max(-1, min(1, ch[0][i])) * 32767)) }
        } else if let ch = pcm.int32ChannelData {
          for i in 0..<n { samples.append(Int16(truncatingIfNeeded: ch[0][i] >> 16)) }
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
