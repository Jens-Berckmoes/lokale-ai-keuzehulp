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

### Windows (PowerShell — standaard aanwezig)
1. Open **PowerShell** in deze map.
2. Start de keuzehulp:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\keuzehulp.ps1
   ```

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
