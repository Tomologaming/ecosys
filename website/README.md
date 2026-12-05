# Ecosys Bridge – statische Website

Dieser Ordner enthält `index.html` als Einstiegspunkt der Website. Die Seite ist eine Browser-Vorschau und ändert keine Dateien in der Ecosys-App. Die verfügbaren Übertragungswege und Plattformgrenzen werden in der Oberfläche erklärt.

## In ein Repository übernehmen

1. ZIP entpacken und den enthaltenen Ordner `website` in das Repository kopieren.
2. Für GitHub Pages den Ordner `website` als Veröffentlichungsquelle in einer GitHub-Actions-Workflow-Konfiguration verwenden (Upload-Artefakt-Pfad: `website`). Alternativ den Inhalt in den von Pages konfigurierten Veröffentlichungsordner kopieren.
3. Vor dem Veröffentlichen die Verbindung mit den Zielgeräten testen; diese Website wurde hier nicht auf echter Hardware verifiziert.

## Current security state

Web Bluetooth discovery and GATT connection are still available, and files can be selected and previewed locally. Sending and receiving application data are disabled: the legacy HELLO/file-transfer writer is blocked and incoming BLE bytes are discarded before ECS1 or JSON parsing. The bridge must not be used to transfer files until an authenticated Noise XX session is integrated.
