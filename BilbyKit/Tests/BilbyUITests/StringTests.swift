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
        ("Drop to transcribe with %@", "Dépose pour transcrire avec %@"),
        ("The audio is kept. %@", "L’audio est gardé. %@"),
        (
            "The audio, reduced from %@ to %@ MB, is going to %@.",
            "L’audio, allégé de %1$@ à %2$@\u{00A0}Mo, part vers %3$@."
        ),
        ("Me", "Moi"),
        (
            "The two tracks are going separately to %@, without the silences and compressed: %@ MB recorded, %@ MB sent.",
            "Les deux pistes partent séparément vers %1$@, sans les silences et compressées\u{00A0}: %2$@\u{00A0}Mo enregistrés, %3$@\u{00A0}Mo envoyés."
        ),
        ("%@ is transcribing %@ of the call, in two tracks", "%1$@ transcrit %2$@ d’appel, en deux pistes"),
        ("Preparing the audio", "Préparation de l’audio"),
        (
            "No sound was recorded, on your side or in the call. You can delete this meeting.",
            "Aucun son n’a été enregistré, ni de ton côté ni dans l’appel. Tu peux supprimer cette réunion."
        ),
        ("medium level", "niveau moyen"),
        ("silent", "silence"),
        ("Recording at %@", "Enregistrement de %@"),
        ("Call in %@ at %@", "Appel dans %1$@ de %2$@"),
        ("%@ call at %@", "Appel %1$@ de %2$@"),
        ("%@, even if you’re muted in the call", "%@, même si tu es en muet dans l’appel"),
        ("source missing", "source absente"),
        ("your voice: %@, the call: %@", "ta voix\u{00A0}: %1$@, l’appel\u{00A0}: %2$@"),
        ("Recently Deleted", "Suppressions récentes"),
        ("Deleted %lld days ago", "Supprimée il y a %lld jours"),
        ("%lld days left", "encore %lld jours"),
        ("Recover", "Récupérer"),
        ("Recover All", "Tout récupérer"),
        ("Delete All", "Tout supprimer"),
        ("Delete Forever", "Supprimer définitivement"),
        ("Delete “%@” forever?", "Supprimer définitivement «\u{00A0}%@\u{00A0}»\u{00A0}?"),
    ])
    func frenchTranslation(key: String, expected: String) throws {
        let path = try #require(Bundle.module.path(forResource: "fr", ofType: "lproj"))
        let french = try #require(Bundle(path: path))
        #expect(french.localizedString(forKey: key, value: nil, table: nil) == expected)
    }
}
