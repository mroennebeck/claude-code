# Claude-Limits für die Windows-Taskleiste

Ein Symbol im Infobereich der Taskleiste (rechts neben der Uhr) zeigt, wie viel
deines Claude-Kontingents verbraucht ist:

- **Die Zahl** ist das am stärksten ausgelastete Fenster in Prozent.
- **Die Farbe:** grün unter 60 %, gelb unter 85 %, rot darüber. `!` heißt: Limit erreicht.
- **Maus darüber:** alle Fenster in einer Zeile, z. B. `Claude · 5 Std. 23 % · Woche 41 %`.
- **Linksklick:** Details mit Balken für jedes Fenster (5 Stunden, Woche, Woche je
  Modell) und wann es zurückgesetzt wird.
- **Rechtsklick:** Jetzt aktualisieren · Nutzung auf claude.ai öffnen · Protokoll · Beenden.

Es braucht nur Windows 10 oder 11 und das eingebaute Windows PowerShell; es
installiert nichts weiter.

## Installieren

1. Den Ordner auf den PC kopieren (oder das ZIP entpacken).
2. Doppelklick auf **`Installieren.cmd`**.

Das Skript:

- kopiert die Dateien nach `%LOCALAPPDATA%\ClaudeLimits`,
- legt das Widget in den Autostart,
- trägt die Statuszeile in Claude Code ein (nur wenn du noch keine eigene hast,
  mit Sicherung `settings.json.vor-claude-limits.bak`),
- und startet das Widget.

Windows 11 legt neue Symbole erst in den Überlauf (Pfeil `^`). Das Widget holt
sich beim Start selbst in die sichtbare Leiste. Klappt das nicht, ziehst du es
mit der Maus aus dem Überlauf in die Leiste, oder du schaltest es frei unter
*Einstellungen › Personalisierung › Taskleiste › Andere Symbole in der Taskleiste*.

Entfernen: **`Deinstallieren.cmd`**.

## Woher die Zahlen kommen

Das Widget nutzt zwei Quellen; die jeweils neuere gewinnt.

1. **Live:** Alle 5 Minuten fragt es dieselbe Stelle ab, die auch `/usage` in
   Claude Code nutzt. Dafür liest es deine Claude-Code-Anmeldung aus
   `%USERPROFILE%\.claude\.credentials.json`. Die Datei wird nur gelesen, nie
   verändert, und der Schlüssel geht nur an `api.anthropic.com`. So sieht es
   auch, was du in der Claude-App oder auf claude.ai verbrauchst.
2. **Statuszeile:** Claude Code gibt der Statuszeile bei jeder Antwort die
   Limits mit. `statusline.ps1` zeigt sie unten in Claude Code an
   (`Opus 5.5 · 5 Std. 23 % · Woche 41 %`) und legt sie für das Widget in
   `usage-limits.json` ab.

Voraussetzung: Claude Code auf diesem PC, angemeldet mit deinem Claude-Abo
(Pro, Max, Team). Mit einem API-Schlüssel gibt es keine Abo-Limits.

## Wenn etwas nicht stimmt

Der Hinweis unten im Detailfenster sagt, was fehlt. Häufig:

| Hinweis | Was tun |
| --- | --- |
| Anmeldung abgelaufen / abgelehnt | Claude Code einmal öffnen: es erneuert die Anmeldung, das Widget liest sie danach wieder. Das Widget erneuert sie bewusst nicht selbst, damit es Claude Code nicht abmeldet. |
| Keine Claude-Code-Anmeldung gefunden | Claude Code ist nicht installiert, nicht angemeldet, oder speichert die Anmeldung woanders. Dann zählt nur die Statuszeile. |
| Live-Abfrage gedrosselt | Kurz zu oft gefragt; es versucht es in 15 Minuten wieder. |

Rechtsklick › *Protokoll öffnen* zeigt `%LOCALAPPDATA%\ClaudeLimits\widget.log`.

**Du hast schon eine eigene Statuszeile?** Dann trägt das Skript nichts ein, und
das Widget zeigt nur die Live-Werte. Damit es auch die Werte aus der
Statuszeile bekommt, ersetze in deiner `settings.json` unter `statusLine` den
`command` durch den aus `statusline.ps1`, oder lass dein eigenes Skript die
Eingabe zusätzlich an `statusline.ps1` weitergeben.

## Optionen

Beim Start von `ClaudeLimits.ps1`:

- `-IntervallMinuten 10`: seltener live abfragen (1 bis 120, Standard 5).
- `-OhneLiveAbfrage`: die Anmeldung nicht lesen, nur die Statuszeile nutzen.

Dafür die Verknüpfung `Claude-Limits` im Autostart-Ordner anpassen
(`Win + R`, `shell:startup`).

## Gut zu wissen

- Die Live-Abfrage nutzt eine Schnittstelle von Claude Code, die Anthropic
  nicht öffentlich dokumentiert. Ändert sie sich, meldet das Widget
  „Antwort nicht verstanden“; die Werte aus der Statuszeile laufen weiter.
- Ist ein Reset-Zeitpunkt vorbei, zeigt das Widget das Fenster mit 0 %, bis
  neue Werte kommen.
