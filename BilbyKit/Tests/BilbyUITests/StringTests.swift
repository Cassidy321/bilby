import Foundation
import Testing

@testable import BilbyUI

struct StringTests {
    @Test(arguments: [
        ("Meetings", "Réunions"),
        ("No engine", "Aucun moteur"),
        ("medium level", "niveau moyen"),
        ("your voice: %@, the call: %@", "ta voix\u{00A0}: %1$@, l'appel\u{00A0}: %2$@"),
    ])
    func frenchTranslation(key: String, expected: String) throws {
        let path = try #require(Bundle.module.path(forResource: "fr", ofType: "lproj"))
        let french = try #require(Bundle(path: path))
        #expect(french.localizedString(forKey: key, value: nil, table: nil) == expected)
    }
}
