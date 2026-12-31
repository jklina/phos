// Finds a name for a few photos taken at one event, with Apple's model on this Mac. Nothing leaves it: the
// model that runs on Apple's servers is a different one, which is never asked for. FoundationModels can only be
// used from Swift, so this is a library of its own that native/title.m opens. Built by scripts/build-title.sh.
import CoreGraphics
import Foundation
import FoundationModels

public typealias Done = @convention(c) (UnsafePointer<CChar>, UInt32) -> Void

@available(macOS 27, *)
@Generable struct Named {
    @Guide(description: "What most of the photos have in common, in a few words: the subject or activity seen in them")
    var subject: String
    @Guide(description: "A title of 2 to 4 words for the whole group, like on a photo album. Only what is plainly seen. No places, dates or names of people")
    var title: String
}

/// `pictures` is a CFArray of CGImage. Calls `done` once, with a name and 1, "" and 1 when it finds none, or "" and 0
/// when the model can't be used on this Mac now. The system's model can fail for a while, so it tries for a few
/// minutes before it says that.
@_cdecl("phos_title")
public func title(_ pictures: UnsafeRawPointer, _ done: @escaping Done) {
    let all = Unmanaged<CFArray>.fromOpaque(pictures).takeUnretainedValue() as! [CGImage]
    guard #available(macOS 27, *), SystemLanguageModel.default.isAvailable, SystemLanguageModel.default.capabilities.contains(.vision) else { return done("", 0) }
    Task {
        for pause in [10, 30, 60, 120, 0] {
            do {
                let session = LanguageModelSession(instructions: "You name groups of photos in someone's own photo library, plainly and briefly.")
                let reply = try await session.respond(generating: Named.self, options: GenerationOptions(samplingMode: .greedy)) {
                    "These photos were taken at one event. Name what they show together."
                    for p in all { Attachment(p) }
                }
                var name = reply.content.title.trimmingCharacters(in: .whitespacesAndNewlines)
                for article in ["a ", "an ", "the "] where name.lowercased().hasPrefix(article) { name = String(name.dropFirst(article.count)); break }
                return done(name.prefix(1).uppercased() + name.dropFirst(), 1)
            } catch LanguageModelError.guardrailViolation, LanguageModelError.refusal {
                return done("", 1)
            } catch {
                NSLog("phos: event name, trying again in %d s: %@", pause, error.localizedDescription)
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            }
        }
        done("", 0)
    }
}
