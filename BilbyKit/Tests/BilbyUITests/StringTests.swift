import Foundation
import Testing

@testable import BilbyUI

struct StringTests {
    @Test(arguments: [
        ("Meetings", "Réunions"),
        ("No engine", "Aucun moteur"),
        ("Ready", "Prêt"),
        ("No timing", "Sans minutage"),
        ("Ready · timing per passage · separate voices", "Prêt · minutage par passage · voix séparées"),
        ("Tested %@", "Testé %@"),
        ("Test of %@ cancelled", "Test de %@ annulé"),
        ("medium level", "niveau moyen"),
        ("silent", "silence"),
        ("source missing", "source absente"),
        ("your voice: %@, the call: %@", "ta voix\u{00A0}: %1$@, l’appel\u{00A0}: %2$@"),
    ])
    func frenchTranslation(key: String, expected: String) throws {
        let path = try #require(Bundle.module.path(forResource: "fr", ofType: "lproj"))
        let french = try #require(Bundle(path: path))
        #expect(french.localizedString(forKey: key, value: nil, table: nil) == expected)
    }
}
