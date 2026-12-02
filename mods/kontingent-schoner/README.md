# kontingent-schoner

Schont das Kontingent: Einfache Fragen und Kleinkram beantwortet das kleine,
günstige Modell (Haiku), richtige Arbeit das Modell der Sitzung. Die
Statuszeile unter der Eingabe zeigt nach jeder Antwort, welches Modell sie
gegeben hat, und zählt mit:

    ● Antwort von Haiku 5.5 (Kleinkram) · Sitzung: 4× klein · 2× groß
    ● Antwort von Opus 5.5 (richtige Arbeit) · Sitzung: 4× klein · 3× groß
    ● Antwort von Haiku 5.5 → Opus 5.5 (hochgestuft: Edit nötig) · …

## So entscheidet es

Vor der ersten Modellanfrage eines Zuges im Hauptgespräch:

1. Fester Modus (`/kontingent klein` oder `gross`): der gilt.
2. Ohne Text (Fortsetzung), über 1500 Zeichen oder ein Gespräch über der
   Kontextgrenze (Standard 100 000 Tokens): großes Modell, ohne Rückfrage.
3. Sonst stuft das kleine Modell die Nachricht ein (`KLEIN` oder `GROSS`, ein
   paar Dutzend Tokens) und sieht dabei das Ende der letzten Antwort, damit ein
   „ja, mach das“ nach einem Plan als Arbeit zählt. Im Zweifel, bei einem
   Fehler oder nach fünf Sekunden ohne Antwort: groß.

Kleinkram läuft auf dem kleinen Modell mit Effort `low`. Will es Dateien
ändern (`Edit`, `Write`, `NotebookEdit`) oder Agenten starten, wird der
Aufruf abgelehnt und der Rest des Zuges geht an das große Modell, das die
Arbeit dann selbst macht. Nach vier Schritten mit Werkzeugen stuft es
ebenfalls hoch. Subagenten behalten ihr eigenes Modell.

## Befehle und Optionen

- `/kontingent` zeigt Modus, Modell und Zähler.
- `/kontingent auto | klein | gross` stellt den Modus um; er bleibt über
  Sitzungen hinweg gespeichert.
- Option `kleinesModell` (Standard `haiku`) und `kontextGrenze` (Standard
  `100000`) unter `/config`.

## Tests

    claude plugin test mods/kontingent-schoner
