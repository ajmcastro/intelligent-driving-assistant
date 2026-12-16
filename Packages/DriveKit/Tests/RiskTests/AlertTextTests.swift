import Testing

@testable import Risk

/// Alert words must be readable, and audible, in a glance (M5 alert design review).
struct AlertTextTests {
    private func words(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == " " || $0 == "·" }).map(String.init)
    }

    @Test func spokenPhrasesAreAtMostThreeWords() {
        for kind in HazardKind.allCases {
            for child in [false, true] {
                if let s = kind.speech(child: child) {
                    #expect(words(s).count <= 3, "\(kind): \(s)")
                    let hasDigit = s.contains { $0.isNumber }
                    #expect(!hasDigit, "\(kind): spoken numbers read badly")
                }
            }
        }
    }

    @Test func screenTitlesAreShort() {
        // Particles ("a", "à", "do") don't cost a glance; at most three words besides them.
        let small: Set<String> = ["a", "à", "na", "de", "do"]
        for kind in HazardKind.allCases {
            for child in [false, true] {
                let t = kind.text(child: child)
                #expect(words(t).filter { !small.contains($0) }.count <= 3, "\(kind): \(t)")
            }
        }
    }

    @Test func criticalAlertsAlwaysSpeak() {
        #expect(HazardKind.brakeNow.speech(child: nil) != nil)
        #expect(HazardKind.redLight.speech(child: nil) != nil)
    }
}
