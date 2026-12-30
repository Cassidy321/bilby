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
        ("Stop the recording to quit?", "Arrêter l’enregistrement pour quitter\u{00A0}?"),
        ("Continue Recording", "Continuer l’enregistrement"),
        ("Stop and Quit", "Arrêter et quitter"),
        (
            "The call has been recording for %@. If you quit, the audio is kept: you’ll start its transcription the next time you open Bilby.",
            "L’appel est enregistré depuis %@. Si tu quittes, l’audio est gardé\u{00A0}: tu lanceras sa transcription à la prochaine ouverture de Bilby."
        ),
        (
            "If someone spoke in the last %@, Bilby probably isn’t allowed to record your Mac’s sound.",
            "Si quelqu’un a parlé pendant ces %@, Bilby n’a sans doute pas l’autorisation d’enregistrer le son de ton Mac."
        ),
        ("%@ replaces %@, after a %@ gap.", "%1$@ remplace %2$@, après %3$@ de coupure."),
        ("%@ since %@", "%1$@ depuis %2$@"),
        ("Your voice is missing %@: no microphone.", "Ta voix manque %@\u{00A0}: aucun micro."),
        ("from %@ to %@", "de %1$@ à %2$@"),
        (
            "Your voice isn’t recorded here · %@ – %@",
            "Ta voix n’est pas enregistrée ici · %1$@ – %2$@"
        ),
        ("The call isn’t recorded here · %@ – %@", "L’appel n’est pas enregistré ici · %1$@ – %2$@"),
        (
            "Your voice and the call aren’t recorded here · %@ – %@",
            "Ta voix et l’appel ne sont pas enregistrés ici · %1$@ – %2$@"
        ),
        (
            "Recording stopped: there wasn’t enough space left. The audio is kept.",
            "Enregistrement arrêté\u{00A0}: il ne restait plus assez de place. L’audio est gardé."
        ),
        ("Since %@. The call is still being recorded.", "Depuis %@. L’appel reste enregistré."),
        ("muted", "coupée"),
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
        ("%@ is now %@, %lld passages", "%1$@ devient %2$@, %3$lld passages"),
        ("Transcribe again and lose the voice names?", "Retranscrire et perdre les noms des voix\u{00A0}?"),
        ("Name (verb)", "Nommer"),
        ("Update %@", "Mise à jour %@"),
        ("Install on Quit", "Installer à la fermeture"),
        ("Downloading %@ · %@", "Téléchargement de la %1$@ · %2$@"),
        (
            "Couldn’t check: %@ isn’t responding (error %@).",
            "Recherche impossible\u{00A0}: %1$@ ne répond pas (erreur %2$@)."
        ),
        (
            "%@ requires macOS %@ and your Mac has %@. Your version keeps working.",
            "La %1$@ demande macOS %2$@, ton Mac a la %3$@. Ta version continue de marcher."
        ),
        ("Check for Updates…", "Rechercher les mises à jour…"),
        ("Play a sample", "Écouter un extrait"),
        ("Notifications", "Notifications"),
        ("Parameters", "Paramètres"),
        ("Updates", "Mises à jour"),
        ("Record a call", "Enregistrer un appel"),
        ("%@ free", "%@ libres"),
        ("Or drag an audio or video file into the window.", "Ou glisse un fichier audio ou vidéo dans la fenêtre."),
        (
            "Remove the name and password from the address: they would not be kept secret.",
            "Retire le nom et le mot de passe de l’adresse\u{00A0}: ils ne resteraient pas secrets."
        ),
        (
            "Voice names not saved: your Mac is out of space.",
            "Noms des voix non enregistrés\u{00A0}: il n’y a plus de place sur ton Mac."
        ),
    ])
    func frenchTranslation(key: String, expected: String) throws {
        let path = try #require(Bundle.module.path(forResource: "fr", ofType: "lproj"))
        let french = try #require(Bundle(path: path))
        #expect(french.localizedString(forKey: key, value: nil, table: nil) == expected)
    }

    @Test func recentDaysAreNamedBeforeTheirDate() throws {
        let calendar = Calendar.current
        let now = Date(timeIntervalSince1970: 1_766_000_000)
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: now))
        let older = try #require(calendar.date(byAdding: .day, value: -3, to: now))
        #expect(Wording.dayHeader(now, now: now) == (localized("Today"), Wording.day(now, now: now)))
        #expect(Wording.dayHeader(yesterday, now: now) == (localized("Yesterday"), Wording.day(yesterday, now: now)))
        #expect(Wording.dayHeader(older, now: now) == (Wording.capitalized(Wording.day(older, now: now)), nil))
    }
}
