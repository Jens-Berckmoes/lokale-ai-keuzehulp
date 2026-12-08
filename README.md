# Lokale AI Keuzehulp

Met deze tool ontdek je binnen 30 seconden welke lokale AI-modellen soepel op jouw werk-laptop of pc draaien — zonder dat je zelf hoeft te rekenen met VRAM of quantizations.

Voor elke categorie en voorkeur (*Snelheid* = `55%` RAM-budget, *Intelligentie* = `65%` RAM-budget) krijg je een helder drietal modellen dat gegarandeerd op jouw hardware past:
- **⭐ Aanbevolen:** de beste totaalbalans voor dagelijks gebruik.
- **⚡ Sneller alternatief:** lichter en direct responsief bij zware multitasking.
- **🧠 Maximale capaciteit (of MoE):** haalt het maximale uit jouw geheugenbudget.

## Vereisten
1. **Ollama** geïnstalleerd via [ollama.com/download](https://ollama.com/download).
2. **Geen Python nodig!** Gebruik het script voor jouw besturingssysteem hieronder. De nieuwste `models.json` wordt automatisch opgehaald (met lokale cache als vangnet wanneer je offline bent).

## Gebruik (zonder Python)

### Windows (zonder Python — dubbelklikken)
1. Pak de `.zip` uit en open de map.
2. Dubbelklik op **`keuzehulp.bat`**.
   *(Dat bestand start automatisch het onderliggende script uit `internals/` zonder dat je PowerShell-commando's hoeft te typen.)*

### macOS & Linux (Terminal — standaard aanwezig)
1. Open **Terminal** in deze map.
2. Start de keuzehulp:
   ```bash
   bash keuzehulp.sh
   ```

### Alternatief: met Python 3
Heb je Python 3 al geïnstalleerd, dan werkt ook:
```bash
python keuzehulp.py
```

> **Opmerking:** De map `internals/` bevat de beheerde modellijst (`models.json`) en het PowerShell-subscript. Daar hoef je als gebruiker niets in aan te passen.
