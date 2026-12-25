import Foundation
import os

/// Every text of the app stands in the code in both languages side by side: L("Stop", "Зупинити").
public func L(_ en: String, _ uk: String) -> String { AppLanguage.isUkrainian ? uk : en }

public enum AppLanguage {
    /// English until the app says otherwise, so tests give the same result on any Mac.
    private static let ukrainian = OSAllocatedUnfairLock(initialState: false)
    /// For tests, which run side by side and must not change each other's language.
    @TaskLocal static var forced: String?

    public static func use(_ code: String) { ukrainian.withLock { $0 = code == "uk" } }
    public static var isUkrainian: Bool { forced.map { $0 == "uk" } ?? ukrainian.withLock { $0 } }

    /// Ukrainian on a Mac set to Ukrainian, English on any other.
    public static var system: String { of(Locale.preferredLanguages) }
    static func of(_ preferred: [String]) -> String { (preferred.first ?? "").split { $0 == "-" || $0 == "_" }.first == "uk" ? "uk" : "en" }
}

/// The question card and progress words, in the language the user picked. The facts of a question
/// are written here by the app, never by the model: which files, what happens to them, and
/// whether the earlier version is kept.
public struct Phrases: Sendable {
    public static let languages: [(code: String, name: String)] = [
        ("en", "English"), ("uk", "Українська"), ("ru", "Русский"), ("pl", "Polski"),
        ("de", "Deutsch"), ("fr", "Français"), ("es", "Español"), ("it", "Italiano"),
    ]

    let code: String
    private let column: Int
    public init(_ code: String) {
        column = Self.languages.firstIndex { $0.code == code } ?? 0
        self.code = Self.languages[column].code
    }

    public enum Key: String, CaseIterable, Sendable {
        case title, yes, no, details, comment, allowed, declined, more
        case trash, noUndo, partial, contained, unlimited, later
        case working, waiting, steps, hide
        case look, learn, tools, helper, video, images, document, files, save
        case show, replace, original
    }

    public subscript(_ k: Key) -> String { Self.table[k]![column] }

    /// One line of the question.
    /// Files below the working folder `base` are named with the way to them ("Small/a.png").
    public func fact(_ r: Risk.Reason, in base: String = "") -> String {
        let row = Self.facts[r.kind]!
        // Files with the same name in different folders are shown with their folder.
        var seen = Set<String>()
        var paths = (r.targets ?? []).map { base.isEmpty ? $0 : Paths.canonical($0, followLast: false) }.filter { seen.insert($0).inserted }
        // What moves, not the places it goes to.
        if r.kind == .move { let there = paths.filter { Paths.kind($0) != nil }; if !there.isEmpty { paths = there } }
        let last = paths.map { ($0 as NSString).lastPathComponent }
        let count = Dictionary(last.map { ($0, 1) }, uniquingKeysWith: +)
        var names = zip(paths, last).map { p, n in
            if !base.isEmpty, p.hasPrefix(base + "/") { return Risk.clean(String(p.dropFirst(base.count + 1)), limit: 70) }
            if !base.isEmpty { return Risk.clean(Risk.display(p), limit: 110) }      // elsewhere: say where
            let folder = (((p as NSString).deletingLastPathComponent) as NSString).lastPathComponent
            return Risk.clean(count[n]! > 1 ? folder + "/" + n : n, limit: 70)
        }
        if [.saveOutside, .readOutside].contains(r.kind) { names = (r.targets ?? []).map { Risk.clean(Risk.display($0), limit: 110) } }
        if r.kind == .keep { names = (r.targets ?? []).map { Risk.clean($0, limit: 70) } }
        if names.isEmpty, !r.subject.isEmpty { names = [Risk.clean(r.subject, limit: 80)] }
        guard !names.isEmpty else { return row.unknown[column] }
        var list = names.prefix(4).map { "“\($0)”" }.joined(separator: ", ")
        if names.count > 4 { list += " " + self[.more].replacingOccurrences(of: "%d", with: String(names.count - 4)) }
        return row.known[column].replacingOccurrences(of: "%@", with: list)
    }

    //                    en, uk, ru, pl, de, fr, es, it
    private static let table: [Key: [String]] = [
        .title: ["Needs your OK", "Потрібна ваша згода", "Нужно ваше согласие", "Potrzebna twoja zgoda", "Ihre Zustimmung ist nötig", "Votre accord est nécessaire", "Se necesita tu permiso", "Serve il tuo consenso"],
        .yes: ["Yes, do it", "Так, виконати", "Да, выполнить", "Tak, wykonaj", "Ja, ausführen", "Oui, continuer", "Sí, hazlo", "Sì, procedi"],
        .no: ["No", "Ні", "Нет", "Nie", "Nein", "Non", "No", "No"],
        .details: ["Details", "Подробиці", "Подробности", "Szczegóły", "Details", "Détails", "Detalles", "Dettagli"],
        .comment: ["The assistant explains", "Пояснення асистента", "Пояснение ассистента", "Wyjaśnienie asystenta", "Erklärung des Assistenten", "Explication de l'assistant", "Explicación del asistente", "Spiegazione dell'assistente"],
        .allowed: ["You allowed it", "Ви дозволили", "Вы разрешили", "Zezwolono", "Erlaubt", "Autorisé", "Permitido", "Consentito"],
        .declined: ["You declined", "Ви відмовили", "Вы отказали", "Odrzucono", "Abgelehnt", "Refusé", "Rechazado", "Rifiutato"],
        .more: ["and %d more", "і ще %d", "и ещё %d", "i jeszcze %d", "und %d weitere", "et %d de plus", "y %d más", "e altri %d"],
        .trash: ["The earlier version will be in the Trash.", "Попередня версія буде у Смітнику.", "Прежняя версия будет в Корзине.", "Poprzednia wersja trafi do Kosza.", "Die frühere Version liegt danach im Papierkorb.", "La version précédente sera dans la corbeille.", "La versión anterior quedará en la papelera.", "La versione precedente sarà nel Cestino."],
        .noUndo: ["This cannot be undone.", "Це не можна скасувати.", "Отменить это будет нельзя.", "Tego nie da się cofnąć.", "Das lässt sich nicht rückgängig machen.", "Cette action est irréversible.", "Esto no se puede deshacer.", "Non si può annullare."],
        .partial: ["The app cannot promise that this can be undone.", "Програма не може обіцяти, що це вдасться скасувати.", "Приложение не может обещать, что это удастся отменить.", "Aplikacja nie gwarantuje, że da się to cofnąć.", "Die App kann nicht versprechen, dass sich das rückgängig machen lässt.", "L'app ne peut pas garantir que ce soit réversible.", "La app no puede asegurar que se pueda deshacer.", "L'app non può garantire che si possa annullare."],
        .contained: ["It can only add new files; what you already have stays closed to it.", "Це може лише додати нові файли; наявні залишаться закритими.", "Это может только добавить новые файлы, существующие останутся закрытыми.", "Może tylko dodać nowe pliki; istniejące pozostaną zamknięte.", "Es kann nur neue Dateien anlegen; Vorhandenes bleibt gesperrt.", "Cela peut seulement ajouter des fichiers ; les vôtres restent verrouillés.", "Solo puede añadir archivos nuevos; los que ya tienes quedan cerrados.", "Può solo aggiungere file nuovi; quelli esistenti restano chiusi."],
        .unlimited: ["This step runs without the app's safety limits.", "Цей крок виконується без захисних обмежень програми.", "Этот шаг выполняется без защитных ограничений приложения.", "Ten krok działa bez ograniczeń ochronnych aplikacji.", "Dieser Schritt läuft ohne die Schutzgrenzen der App.", "Cette étape s'exécute sans les limites de protection de l'app.", "Este paso se ejecuta sin los límites de protección de la app.", "Questo passaggio viene eseguito senza i limiti di protezione dell'app."],
        .later: ["Later tasks could use it. If you did not expect this, say no: the result of this task stays.", "Наступні завдання зможуть це використовувати. Якщо ви цього не очікували, відмовте: результат цього завдання залишиться.", "Следующие задачи смогут это использовать. Если вы этого не ожидали, откажите: результат этой задачи останется.", "Kolejne zadania będą mogły z tego korzystać. Jeśli się tego nie spodziewasz, odmów: wynik tego zadania zostanie.", "Spätere Aufgaben könnten das verwenden. Wenn Sie das nicht erwartet haben, lehnen Sie ab: Das Ergebnis dieser Aufgabe bleibt.", "Les tâches suivantes pourront s'en servir. Si vous ne vous y attendiez pas, refusez : le résultat de cette tâche reste.", "Las próximas tareas podrán usarlo. Si no lo esperabas, di que no: el resultado de esta tarea se conserva.", "Le prossime attività potranno usarlo. Se non te lo aspettavi, rifiuta: il risultato di questa attività resta."],
        .working: ["Working…", "Працюю…", "Работаю…", "Pracuję…", "In Arbeit…", "En cours…", "Trabajando…", "Al lavoro…"],
        .waiting: ["Waiting for your answer…", "Чекаю на вашу відповідь…", "Жду вашего ответа…", "Czekam na odpowiedź…", "Warte auf Ihre Antwort…", "En attente de votre réponse…", "Esperando tu respuesta…", "In attesa della risposta…"],
        .steps: ["steps", "кроків", "шагов", "kroków", "Schritte", "étapes", "pasos", "passaggi"],
        .hide: ["Hide", "Сховати", "Скрыть", "Ukryj", "Ausblenden", "Masquer", "Ocultar", "Nascondi"],
        .look: ["Looking at the files", "Переглядаю файли", "Смотрю файлы", "Przeglądam pliki", "Dateien ansehen", "Examen des fichiers", "Mirando los archivos", "Esamino i file"],
        .learn: ["Picking the best way", "Обираю найкращий спосіб", "Выбираю лучший способ", "Wybieram najlepszy sposób", "Besten Weg wählen", "Choix de la meilleure méthode", "Eligiendo la mejor forma", "Scelgo il modo migliore"],
        .tools: ["Getting tools ready", "Готую інструменти", "Готовлю инструменты", "Przygotowuję narzędzia", "Werkzeuge vorbereiten", "Préparation des outils", "Preparando herramientas", "Preparo gli strumenti"],
        .helper: ["Preparing a helper", "Готую помічника", "Готовлю помощника", "Przygotowuję skrypt", "Helfer vorbereiten", "Préparation d'un script", "Preparando un ayudante", "Preparo uno script"],
        .video: ["Processing video and sound", "Обробляю відео та звук", "Обрабатываю видео и звук", "Przetwarzam wideo i dźwięk", "Video und Ton verarbeiten", "Traitement vidéo et son", "Procesando vídeo y sonido", "Elaboro video e audio"],
        .images: ["Processing images", "Обробляю зображення", "Обрабатываю изображения", "Przetwarzam obrazy", "Bilder verarbeiten", "Traitement des images", "Procesando imágenes", "Elaboro le immagini"],
        .document: ["Making the document", "Роблю документ", "Делаю документ", "Tworzę dokument", "Dokument erstellen", "Création du document", "Creando el documento", "Creo il documento"],
        .files: ["Working on the files", "Працюю з файлами", "Работаю с файлами", "Pracuję na plikach", "Dateien bearbeiten", "Travail sur les fichiers", "Trabajando con los archivos", "Lavoro sui file"],
        .save: ["Saving the result", "Зберігаю результат", "Сохраняю результат", "Zapisuję wynik", "Ergebnis sichern", "Enregistrement du résultat", "Guardando el resultado", "Salvo il risultato"],
        .show: ["Show in Finder", "Показати у Finder", "Показать в Finder", "Pokaż w Finderze", "Im Finder zeigen", "Afficher dans le Finder", "Mostrar en el Finder", "Mostra nel Finder"],
        .replace: ["Replace the original", "Замінити оригінал", "Заменить оригинал", "Zastąp oryginał", "Original ersetzen", "Remplacer l'original", "Reemplazar el original", "Sostituisci l'originale"],
        .original: ["New file. The original is unchanged.", "Новий файл. Оригінал не змінено.", "Новый файл. Оригинал не изменён.", "Nowy plik. Oryginał bez zmian.", "Neue Datei. Das Original ist unverändert.", "Nouveau fichier. L'original est inchangé.", "Archivo nuevo. El original no ha cambiado.", "Nuovo file. L'originale è invariato."],
    ]

    private static let facts: [Risk.Kind: (known: [String], unknown: [String])] = [
        .delete: (["Delete %@.", "Видалити %@.", "Удалить %@.", "Usunąć %@.", "%@ löschen.", "Supprimer %@.", "Eliminar %@.", "Eliminare %@."],
                  ["Delete files; which ones is only known when the step runs.", "Видалити файли; які саме, стане відомо лише під час виконання.", "Удалить файлы; какие именно, станет известно только при выполнении.", "Usunąć pliki; które, będzie wiadomo dopiero podczas wykonania.", "Dateien löschen; welche, zeigt sich erst bei der Ausführung.", "Supprimer des fichiers ; lesquels, on ne le saura qu'à l'exécution.", "Eliminar archivos; cuáles, solo se sabrá al ejecutarlo.", "Eliminare file; quali, si saprà solo durante l'esecuzione."]),
        .overwrite: (["Replace the existing %@.", "Замінити наявний %@.", "Заменить существующий %@.", "Zastąpić istniejący %@.", "Vorhandenes ersetzen: %@.", "Remplacer l'élément existant %@.", "Reemplazar lo existente: %@.", "Sostituire l'esistente %@."],
                     ["Possibly replace existing files with the same names.", "Можливо, замінити наявні файли з такими самими іменами.", "Возможно, заменить существующие файлы с такими же именами.", "Być może zastąpić istniejące pliki o tych samych nazwach.", "Möglicherweise vorhandene Dateien mit gleichem Namen ersetzen.", "Peut-être remplacer des fichiers existants du même nom.", "Posiblemente reemplazar archivos con el mismo nombre.", "Forse sostituire file esistenti con lo stesso nome."]),
        .edit: (["Change %@ itself, not a copy.", "Змінити сам %@, а не копію.", "Изменить сам %@, а не копию.", "Zmienić sam %@, a nie kopię.", "%@ selbst ändern, nicht eine Kopie.", "Modifier %@ directement, pas une copie.", "Cambiar %@ directamente, no una copia.", "Modificare direttamente %@, non una copia."],
                ["Change your existing files, not copies.", "Змінити ваші наявні файли, а не копії.", "Изменить ваши существующие файлы, а не копии.", "Zmienić istniejące pliki, a nie kopie.", "Ihre vorhandenen Dateien ändern, nicht Kopien.", "Modifier vos fichiers existants, pas des copies.", "Cambiar tus archivos existentes, no copias.", "Modificare i file esistenti, non delle copie."]),
        .append: (["Add text to the end of %@.", "Дописати текст у кінець %@.", "Дописать текст в конец %@.", "Dopisać tekst na końcu %@.", "Text an das Ende von %@ anfügen.", "Ajouter du texte à la fin de %@.", "Añadir texto al final de %@.", "Aggiungere testo alla fine di %@."],
                  ["Add text to one of your files.", "Дописати текст в один із ваших файлів.", "Дописать текст в один из ваших файлов.", "Dopisać tekst do jednego z plików.", "Text an eine Ihrer Dateien anfügen.", "Ajouter du texte à l'un de vos fichiers.", "Añadir texto a uno de tus archivos.", "Aggiungere testo a uno dei tuoi file."]),
        .move: (["Move or rename %@.", "Перемістити або перейменувати %@.", "Переместить или переименовать %@.", "Przenieść lub zmienić nazwę: %@.", "%@ verschieben oder umbenennen.", "Déplacer ou renommer %@.", "Mover o renombrar %@.", "Spostare o rinominare %@."],
                ["Move or rename your files.", "Перемістити або перейменувати ваші файли.", "Переместить или переименовать ваши файлы.", "Przenieść pliki lub zmienić ich nazwy.", "Ihre Dateien verschieben oder umbenennen.", "Déplacer ou renommer vos fichiers.", "Mover o renombrar tus archivos.", "Spostare o rinominare i tuoi file."]),
        .permissions: (["Change who can open or edit %@.", "Змінити, хто може відкривати чи редагувати %@.", "Изменить, кто может открывать или менять %@.", "Zmienić, kto może otwierać lub edytować %@.", "Ändern, wer %@ öffnen oder bearbeiten darf.", "Changer qui peut ouvrir ou modifier %@.", "Cambiar quién puede abrir o editar %@.", "Cambiare chi può aprire o modificare %@."],
                       ["Change access rights or hidden properties of files.", "Змінити права доступу або приховані властивості файлів.", "Изменить права доступа или скрытые свойства файлов.", "Zmienić prawa dostępu lub ukryte właściwości plików.", "Zugriffsrechte oder versteckte Eigenschaften von Dateien ändern.", "Changer les droits d'accès ou des propriétés cachées.", "Cambiar permisos o propiedades ocultas de archivos.", "Cambiare i permessi o le proprietà nascoste dei file."]),
        .saveOutside: (["Save outside the chosen folder: %@.", "Зберегти поза вибраною папкою: %@.", "Сохранить вне выбранной папки: %@.", "Zapisać poza wybranym folderem: %@.", "Außerhalb des gewählten Ordners speichern: %@.", "Enregistrer hors du dossier choisi : %@.", "Guardar fuera de la carpeta elegida: %@.", "Salvare fuori dalla cartella scelta: %@."],
                       ["Save outside the chosen folder.", "Зберегти поза вибраною папкою.", "Сохранить вне выбранной папки.", "Zapisać poza wybranym folderem.", "Außerhalb des gewählten Ordners speichern.", "Enregistrer hors du dossier choisi.", "Guardar fuera de la carpeta elegida.", "Salvare fuori dalla cartella scelta."]),
        .readOutside: (["Read something you did not pick: %@.", "Прочитати те, чого ви не вибирали: %@.", "Прочитать то, что вы не выбирали: %@.", "Odczytać coś, czego nie wybrano: %@.", "Etwas lesen, das Sie nicht gewählt haben: %@.", "Lire un élément que vous n'avez pas choisi : %@.", "Leer algo que no elegiste: %@.", "Leggere qualcosa che non hai scelto: %@."],
                       ["Read files you did not pick.", "Прочитати файли, яких ви не вибирали.", "Прочитать файлы, которые вы не выбирали.", "Odczytać pliki, których nie wybrano.", "Dateien lesen, die Sie nicht gewählt haben.", "Lire des fichiers que vous n'avez pas choisis.", "Leer archivos que no elegiste.", "Leggere file che non hai scelto."]),
        .internet: (["Connect to the internet: %@. Your files could be sent there.", "Під’єднатися до інтернету: %@. Туди можуть потрапити ваші файли.", "Подключиться к интернету: %@. Туда могут попасть ваши файлы.", "Połączyć się z internetem: %@. Mogą tam trafić twoje pliki.", "Mit dem Internet verbinden: %@. Ihre Dateien könnten dorthin gelangen.", "Se connecter à Internet : %@. Vos fichiers pourraient y être envoyés.", "Conectarse a internet: %@. Tus archivos podrían enviarse allí.", "Collegarsi a internet: %@. I tuoi file potrebbero finirci."],
                    ["Connect to the internet. Your files could be sent there.", "Під’єднатися до інтернету. Туди можуть потрапити ваші файли.", "Подключиться к интернету. Туда могут попасть ваши файлы.", "Połączyć się z internetem. Mogą tam trafić twoje pliki.", "Mit dem Internet verbinden. Ihre Dateien könnten dorthin gelangen.", "Se connecter à Internet. Vos fichiers pourraient y être envoyés.", "Conectarse a internet. Tus archivos podrían enviarse allí.", "Collegarsi a internet. I tuoi file potrebbero finirci."]),
        .program: (["Run %@, which the app cannot check in advance.", "Запустити %@: програма не може перевірити це заздалегідь.", "Запустить %@: приложение не может проверить это заранее.", "Uruchomić %@, czego aplikacja nie może sprawdzić z góry.", "%@ ausführen; die App kann das nicht vorab prüfen.", "Lancer %@, que l'app ne peut pas vérifier à l'avance.", "Ejecutar %@, que la app no puede comprobar antes.", "Eseguire %@, che l'app non può controllare prima."],
                   ["Run something the app cannot check in advance.", "Запустити те, що програма не може перевірити заздалегідь.", "Запустить то, что приложение не может проверить заранее.", "Uruchomić coś, czego aplikacja nie może sprawdzić z góry.", "Etwas ausführen, das die App nicht vorab prüfen kann.", "Lancer quelque chose que l'app ne peut pas vérifier à l'avance.", "Ejecutar algo que la app no puede comprobar antes.", "Eseguire qualcosa che l'app non può controllare prima."]),
        .install: (["Install or change software on this Mac: %@.", "Встановити або змінити програми на цьому Mac: %@.", "Установить или изменить программы на этом Mac: %@.", "Zainstalować lub zmienić oprogramowanie na tym Macu: %@.", "Software auf diesem Mac installieren oder ändern: %@.", "Installer ou modifier un logiciel sur ce Mac : %@.", "Instalar o cambiar software en este Mac: %@.", "Installare o modificare software su questo Mac: %@."],
                   ["Install or change software on this Mac.", "Встановити або змінити програми на цьому Mac.", "Установить или изменить программы на этом Mac.", "Zainstalować lub zmienić oprogramowanie na tym Macu.", "Software auf diesem Mac installieren oder ändern.", "Installer ou modifier un logiciel sur ce Mac.", "Instalar o cambiar software en este Mac.", "Installare o modificare software su questo Mac."]),
        .system: (["Change settings of this Mac or its apps (%@).", "Змінити налаштування цього Mac або програм (%@).", "Изменить настройки этого Mac или программ (%@).", "Zmienić ustawienia tego Maca lub aplikacji (%@).", "Einstellungen dieses Mac oder von Apps ändern (%@).", "Modifier les réglages de ce Mac ou d'une app (%@).", "Cambiar ajustes de este Mac o de sus apps (%@).", "Cambiare le impostazioni di questo Mac o delle app (%@)."],
                  ["Change settings of this Mac or its apps.", "Змінити налаштування цього Mac або програм.", "Изменить настройки этого Mac или программ.", "Zmienić ustawienia tego Maca lub aplikacji.", "Einstellungen dieses Mac oder von Apps ändern.", "Modifier les réglages de ce Mac ou d'une app.", "Cambiar ajustes de este Mac o de sus apps.", "Cambiare le impostazioni di questo Mac o delle app."]),
        .automation: (["Control other apps on this Mac: %@.", "Керувати іншими програмами на цьому Mac: %@.", "Управлять другими программами на этом Mac: %@.", "Sterować innymi aplikacjami na tym Macu: %@.", "Andere Apps auf diesem Mac steuern: %@.", "Contrôler d'autres apps de ce Mac : %@.", "Controlar otras apps de este Mac: %@.", "Controllare altre app di questo Mac: %@."],
                      ["Control other apps on this Mac.", "Керувати іншими програмами на цьому Mac.", "Управлять другими программами на этом Mac.", "Sterować innymi aplikacjami na tym Macu.", "Andere Apps auf diesem Mac steuern.", "Contrôler d'autres apps de ce Mac.", "Controlar otras apps de este Mac.", "Controllare altre app di questo Mac."]),
        .keep: (["Keep for later tasks: %@.", "Зберегти для наступних завдань: %@.", "Сохранить для следующих задач: %@.", "Zachować na kolejne zadania: %@.", "Für spätere Aufgaben aufbewahren: %@.", "Garder pour les tâches suivantes : %@.", "Guardar para próximas tareas: %@.", "Conservare per le prossime attività: %@."],
                ["Keep a script for later tasks.", "Зберегти скрипт для наступних завдань.", "Сохранить скрипт для следующих задач.", "Zachować skrypt na kolejne zadania.", "Ein Skript für spätere Aufgaben aufbewahren.", "Garder un script pour les tâches suivantes.", "Guardar un script para próximas tareas.", "Conservare uno script per le prossime attività."]),
        .stopPrograms: (["Stop a running program: %@. Unsaved work in it could be lost.", "Зупинити програму: %@. Незбережене в ній може зникнути.", "Остановить программу: %@. Несохранённое в ней может пропасть.", "Zatrzymać program: %@. Niezapisana praca może przepaść.", "Ein laufendes Programm beenden: %@. Ungesichertes kann verloren gehen.", "Arrêter un programme : %@. Le travail non enregistré pourrait être perdu.", "Detener un programa: %@. Lo no guardado podría perderse.", "Fermare un programma: %@. Il lavoro non salvato potrebbe andare perso."],
                        ["Stop running programs. Unsaved work could be lost.", "Зупинити програми. Незбережене може зникнути.", "Остановить программы. Несохранённое может пропасть.", "Zatrzymać programy. Niezapisana praca może przepaść.", "Laufende Programme beenden. Ungesichertes kann verloren gehen.", "Arrêter des programmes. Le travail non enregistré pourrait être perdu.", "Detener programas. Lo no guardado podría perderse.", "Fermare programmi. Il lavoro non salvato potrebbe andare perso."]),
    ]
}

/// One yes/no question. Only the user can answer it; nothing the model writes does.
public struct Question: Sendable, Identifiable {
    public let id = UUID()
    /// What will happen, line by line (written by the app).
    public let facts: [String]
    /// Whether it can be undone.
    public let undo: String
    /// The exact command or path.
    public let details: String
    /// Worth a second opinion from the model; not for the app's own buttons.
    public let explain: Bool
    /// The details are what the question is about: shown at once.
    public let showsDetails: Bool

    init(reasons: [Risk.Reason], access: Access, canSave: Bool, phrases: Phrases, folder: String = "", details: String, explain: Bool = true) {
        var seen = Set<String>()
        // The gravest first.
        facts = reasons.sorted { Self.rank($0.kind) < Self.rank($1.kind) }.map { phrases.fact($0, in: folder) }.filter { seen.insert($0).inserted }
        let kinds = Set(reasons.map(\.kind))
        let changes = !kinds.isDisjoint(with: [.delete, .overwrite, .edit, .append])
        if access.unlimited { undo = phrases[.unlimited] + " " + phrases[.noUndo] }
        else if access.otherApps { undo = phrases[.partial] }
        else if changes { undo = canSave ? phrases[.trash] : phrases[.noUndo] }
        else if kinds.contains(.keep) { undo = phrases[.later] }
        else if kinds.contains(.program) { undo = phrases[.contained] }
        else { undo = "" }
        self.details = details
        showsDetails = kinds.contains(.keep)
        // Plain deleting is said fully by the app; a model tends to add "for good", against the line about the Trash.
        self.explain = explain && kinds != [.delete]
    }

    private static func rank(_ k: Risk.Kind) -> Int { Risk.Kind.allCases.firstIndex(of: k) ?? 0 }
}

/// What a step is for, in words anyone understands.
public enum Activity {
    public static func key(tool: String, detail: String) -> Phrases.Key {
        switch tool {
        case "read_file", "list_folder": return .look
        case "open_skill": return .learn
        case "write_file": return .save
        default: break
        }
        let d = detail.lowercased()
        if d.range(of: #"\b(pip3?|brew|npm)\s+(-\S+\s+)*install\b|-m venv"#, options: .regularExpression) != nil { return .tools }
        func has(_ re: String) -> Bool { d.range(of: re, options: .regularExpression) != nil }
        if has(#"<<\s*['"]?\w+"#), has(#"magic_(tmp|tools)"#), !has(#"\n(.*/)?(python|bash|node)\S* "#) { return .helper }
        if has(#"\b(ffmpeg|fit-to-size|split\.sh|join\.sh|afconvert|avconvert|sox|lame)\b"#) { return .video }
        if has(#"\b(sips|fit-image|cwebp|magick|mogrify|heif-enc|avifenc)\b"#) { return .images }
        if has(#"\b(textutil|pandoc|soffice|qpdf|pypdf|md-to-docx|openpyxl)\b|\.(docx|xlsx|pdf)\b"#), !has(#"^\s*(ls|file|mdls|stat)\b"#) { return .document }
        if has(#"^\s*(cd [^;&]*(&&|;)\s*)?(ffprobe|ls|cat|file|mdls|stat|du|command|wc|head|tail|exiftool|find)\b"#) { return .look }
        return .files
    }
}
