## ToDo-Listwerk 0.7.0 (macOS)

- **Zuletzt gelöscht:** Gelöschte Einträge (samt Unteraufgaben, auch aus gelöschten Listen) bleiben 30 Tage in der Seitenleiste unter „Zuletzt gelöscht“ und lassen sich wiederherstellen – auch nachdem schon abgeglichen wurde.
- **Abgleich im Hintergrund** alle 5 Minuten, solange die App läuft (auch nur in der Menüleiste); Fehler erscheinen still als Statuszeile. Unten in der Seitenleiste: „Zuletzt abgeglichen vor …“.
- **Abhaken im Widget** „Mein Tag“ (Kreis antippen).
- **Erinnerungen mit Knöpfen:** „Erledigt“ und „In 1 Stunde“.

### Aus 0.6.0


- **Tastenkürzel:** ⌘N neuer Eintrag, Leertaste erledigt, ⌫ löschen, ⌘D erledigt/offen, ⌘I wichtig, ⌘T „Mein Tag“, ⌘1–⌘5 intelligente Listen (Menüs „Eintrag“ und „Gehe zu“).
- **Rückgängig/Wiederholen (⌘Z, ⇧⌘Z)** für Anlegen, Bearbeiten, Erledigen, Wichtig, Löschen und Verschieben (Listen-Aktionen ausgenommen).
- **Mehrfachauswahl** mit ⌘/⇧: gemeinsam erledigen, markieren, verschieben, löschen (Kontextmenü oder rechter Bereich). Der gewählte Eintrag ist farbig hervorgehoben.
- **Spotlight** findet offene Einträge, **Kurzbefehle/Siri:** „Eintrag hinzufügen“ und „Heute fällige Einträge“.
- **Widget „Mein Tag“** (klein, mittel, groß).
- Schneller: Zähler und Unteraufgaben werden einmal je Änderung berechnet statt bei jedem Zeichnen; App 2,8 MB.
- Selbsttest: `ToDo-Listwerk.app/Contents/MacOS/ToDo-Listwerk --selftest`.

### Aus 0.5.1


- Beim Start öffnet immer die oberste Liste. „Als Favorit festlegen“ schiebt eine Liste nach oben.
- Neue Standardsortierung „Neueste zuerst“: zuletzt hinzugefügte Einträge stehen oben. „Eigene Reihenfolge“ bleibt im Sortiermenü wählbar.

### Aus 0.5.0

- **Englische Oberfläche**, standardmäßig aktiv. Umschalten unter Einstellungen → Darstellung → „Sprache / Language“ (English, Deutsch). Texte wechseln sofort, die Systemmenüs nach einem Neustart.
- **Schnelleingabe versteht auch Englisch:** „Call parents tomorrow 8am !“, today, next Monday, at 3:30pm, every 2 weeks, weekdays, in 3 days.
- Angezeigter Programmname jetzt **ToDo-Listwerk** (Daten, Schlüsselbund und Nextcloud-Ordner bleiben unverändert).

### Installieren

1. `ToDo-Listwerk-…-macOS.dmg` laden, öffnen und die App in den Ordner „Programme“ ziehen. Eine ältere `Listwerk.app` dort löschen.
2. Die App ist nur ad-hoc signiert (kein Apple-Developer-Zertifikat, nicht notarisiert). Beim ersten Start meldet macOS deshalb, dass die App nicht geprüft werden kann:
   Systemeinstellungen → Datenschutz & Sicherheit → „Dennoch öffnen“. Alternativ im Terminal:
   `xattr -dr com.apple.quarantine /Applications/ToDo-Listwerk.app`
3. Da die Signatur bei jedem Build neu ist, fragt macOS beim ersten Zugriff erneut nach dem Schlüsselbund („Immer erlauben“).

Universal-Build (Apple Silicon und Intel), macOS 14 oder neuer.
