import Foundation
import Testing

@testable import BilbyUI

struct StringTests {
    @Test(arguments: [
        ("Levels", "Niveaux"),
        ("your voice %@, the call %@", "ta voix %1$@, l'appel %2$@"),
        ("medium", "moyen"),
    ])
    func frenchTranslation(key: String, expected: String) throws {
        let path = try #require(Bundle.module.path(forResource: "fr", ofType: "lproj"))
        let french = try #require(Bundle(path: path))
        #expect(french.localizedString(forKey: key, value: nil, table: nil) == expected)
    }
}
