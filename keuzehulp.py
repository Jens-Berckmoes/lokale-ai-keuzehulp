#!/usr/bin/env python3
import json
import os
import platform
import random
import shutil
import subprocess
import sys
import urllib.request
from datetime import datetime, timedelta
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
MODELS_FILE = BASE_DIR / "models.json"
STATE_FILE = Path.home() / ".ai-keuzehulp-state.json"
REMOTE_MODELS_URL = "https://raw.githubusercontent.com/Jens-Berckmoes/lokale-ai-keuzehulp/main/models.json"

CATEGORIES = {
    "1": ("code", "Snelle & slimme code"),
    "2": ("intelligentie", "Algemene intelligentie, tekst & samenvatten"),
    "3": ("foto", "Beeldanalyse & screenshots (Vision)"),
    "4": ("voice", "Voice-to-Text & spraakworkflows"),
    "5": ("muziek", "Muziek & audio-generatie"),
}


def load_models_config():
    remote_url = REMOTE_MODELS_URL.strip()
    if remote_url:
        try:
            with urllib.request.urlopen(remote_url, timeout=5) as resp:
                remote_data = json.loads(resp.read().decode("utf-8"))
                if isinstance(remote_data, dict) and "models" in remote_data:
                    with open(MODELS_FILE, "w", encoding="utf-8") as f:
                        json.dump(remote_data, f, indent=2, ensure_ascii=False)
                    return remote_data
        except Exception:
            pass  # Val stil terug op lokale cache als offline of URL onbereikbaar is

    if MODELS_FILE.exists():
        with open(MODELS_FILE, "r", encoding="utf-8") as f:
            return json.load(f)

    print(
        f"[Fout] Kon de modellijst niet ophalen via {REMOTE_MODELS_URL} "
        f"en geen lokale cache gevonden op {MODELS_FILE}."
    )
    sys.exit(1)


def load_state():
    if STATE_FILE.exists():
        try:
            with open(STATE_FILE, "r", encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            pass
    return {}


def save_state(state):
    with open(STATE_FILE, "w", encoding="utf-8") as f:
        json.dump(state, f, indent=2, ensure_ascii=False)


def run_cmd(cmd):
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=6)
        if res.returncode == 0:
            return res.stdout.strip()
    except Exception:
        pass
    return ""


def scan_hardware():
    os_name = platform.system()
    arch = platform.machine()
    ram_gb = 8.0
    gpu_name = "Geen aparte GPU gedetecteerd (CPU-modus)"
    vram_gb = 0.0
    is_apple_silicon = False

    # RAM ophalen
    if os_name == "Windows":
        out = run_cmd(["powershell", "-NoProfile", "-Command", "(Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory"])
        if out.isdigit():
            ram_gb = round(int(out) / (1024**3), 1)
    elif os_name == "Darwin":
        out = run_cmd(["sysctl", "-n", "hw.memsize"])
        if out.isdigit():
            ram_gb = round(int(out) / (1024**3), 1)
        chip = run_cmd(["sysctl", "-n", "machdep.cpu.brand_string"])
        if "Apple" in chip or arch == "arm64":
            is_apple_silicon = True
            gpu_name = f"{chip or 'Apple Silicon'} (Unified Memory)"
            # Apple Silicon kan ~70% van RAM als VRAM gebruiken
            vram_gb = round(ram_gb * 0.7, 1)
    else:  # Linux
        try:
            with open("/proc/meminfo", "r") as f:
                for line in f:
                    if line.startswith("MemTotal:"):
                        kb = int(line.split()[1])
                        ram_gb = round(kb / (1024**2), 1)
                        break
        except Exception:
            pass

    # NVIDIA GPU check (Windows & Linux)
    if not is_apple_silicon:
        nv = run_cmd(["nvidia-smi", "--query-gpu=name,memory.total", "--format=csv,noheader,nounits"])
        if nv:
            parts = [p.strip() for p in nv.splitlines()[0].split(",")]
            if len(parts) == 2 and parts[1].isdigit():
                gpu_name = parts[0]
                vram_gb = round(int(parts[1]) / 1024, 1)
        elif os_name == "Windows":
            wmi = run_cmd([
                "powershell", "-NoProfile", "-Command",
                "Get-CimInstance Win32_VideoController | Select-Object -First 1 Name,AdapterRAM | ConvertTo-Json"
            ])
            if wmi:
                try:
                    info = json.loads(wmi)
                    gpu_name = info.get("Name", gpu_name)
                    adapter_ram = info.get("AdapterRAM") or 0
                    if adapter_ram > 0:
                        vram_gb = round(adapter_ram / (1024**3), 1)
                except Exception:
                    pass

    # Vrije schijfruimte
    free_disk_gb = round(shutil.disk_usage(Path.home()).free / (1024**3), 1)

    # Effectief budget voor modellen (als geen aparte GPU, gebruik max 55% van systeem-RAM)
    effective_budget_gb = vram_gb if vram_gb >= 4 else round(ram_gb * 0.55, 1)

    return {
        "os": f"{os_name} ({arch})",
        "ram_gb": ram_gb,
        "gpu_name": gpu_name,
        "vram_gb": vram_gb,
        "effective_budget_gb": effective_budget_gb,
        "free_disk_gb": free_disk_gb,
        "has_ollama": shutil.which("ollama") is not None,
    }


def get_installed_ollama_models():
    out = run_cmd(["ollama", "list"])
    installed = set()
    for line in out.splitlines()[1:]:
        parts = line.split()
        if parts:
            installed.add(parts[0])
    return installed


def check_weekly_update(config, hw, state):
    last_check_str = state.get("last_update_check")
    installed_tag = state.get("active_model_tag")
    category = state.get("active_category")

    if not installed_tag or not category:
        return

    should_check = True
    if last_check_str:
        try:
            last_check = datetime.fromisoformat(last_check_str)
            if datetime.now() - last_check < timedelta(days=7):
                should_check = False
        except Exception:
            pass

    if not should_check:
        return

    print("\n--- Wekelijkse Update Check ---")
    state["last_update_check"] = datetime.now().isoformat()
    save_state(state)

    candidates = [
        m for m in config["models"]
        if m["category"] == category and m["min_vram_gb"] <= hw["effective_budget_gb"]
    ]
    if not candidates:
        return

    best_model = sorted(candidates, key=lambda x: (x["quality_score"], x["speed_score"]), reverse=True)[0]

    if best_model["ollama_tag"] != installed_tag:
        print(f"Er is een beter/nieuwer model beschikbaar voor jouw categorie ({category}):")
        print(f"  Huidig model : {installed_tag}")
        print(f"  Nieuw model  : {best_model['name']} ({best_model['ollama_tag']})")
        ans = input("Wil je graag updaten? (j/N): ").strip().lower()
        if ans == "j":
            installed_now = get_installed_ollama_models()
            if installed_tag in installed_now:
                del_ans = input(f"Wil je '{installed_tag}' eerst verwijderen om schijfruimte vrij te maken? (J/n): ").strip().lower()
                if del_ans != "n":
                    print(f"Verwijderen van {installed_tag}...")
                    subprocess.run(["ollama", "rm", installed_tag])
            install_model(best_model, state, config)
    else:
        ans = input(f"Je hebt al het best passende model ({installed_tag}). Wil je controleren op een nieuwere versie ervan? (j/N): ").strip().lower()
        if ans == "j":
            install_model(best_model, state, config)


def install_model(model, state, config):
    tag = model["ollama_tag"]
    print(f"\nStarten met downloaden van {model['name']} ({tag})...")
    tip = random.choice(config.get("general_tips", ["Veel plezier met lokaal testen!"]))
    print(f"💡 Wist je dat? {tip}\n")

    res = subprocess.run(["ollama", "pull", tag])
    if res.returncode == 0:
        print(f"\n✅ Klaar! {model['name']} is geïnstalleerd.")
        print(f"💡 Pro-tip: {model['pro_tip']}\n")
        state["active_model_tag"] = tag
        state["active_category"] = model["category"]
        state["last_update_check"] = datetime.now().isoformat()
        save_state(state)

        run_now = input("Wil je het model nu direct starten in de terminal? (j/N): ").strip().lower()
        if run_now == "j":
            print(f"Starten van {tag}... (typ '/bye' om af te sluiten)\n")
            subprocess.run(["ollama", "run", tag])
        else:
            print(f"Prima! Je kunt het later altijd starten met: ollama run {tag}\n")
    else:
        print("\n[Fout] Downloaden via Ollama is mislukt. Controleer of de Ollama-app draait.")


def main():
    print("=" * 60)
    print("  LOKALE AI KEUZEHULP — Vind jouw ideale lokale model")
    print("=" * 60)

    config = load_models_config()
    state = load_state()
    hw = scan_hardware()

    print("\n[1] Hardware-scan voltooid:")
    print(f"  • Systeem      : {hw['os']}")
    print(f"  • RAM          : {hw['ram_gb']} GB")
    print(f"  • GPU / Geheugen: {hw['gpu_name']} ({hw['vram_gb']} GB VRAM)" if hw["vram_gb"] > 0 else f"  • GPU          : {hw['gpu_name']}")
    print(f"  • Model-budget : ~{hw['effective_budget_gb']} GB beschikbaar voor modellen")
    print(f"  • Vrije opslag : {hw['free_disk_gb']} GB")

    if not hw["has_ollama"]:
        print("\n⚠️  Ollama is niet gevonden op deze pc.")
        print("   Gelieve Ollama eerst te installeren via https://ollama.com/download alvorens verder te gaan.")
        print("   Ga je toch verder, dan krijg je enkel modeladvies en worden er geen Ollama-commando's gegeven of uitgevoerd.")
        cont = input("Toch doorgaan voor enkel modeladvies? (j/N): ").strip().lower()
        if cont != "j":
            print("\nTot zo! Installeer eerst Ollama en start keuzehulp.py daarna opnieuw.")
            return
    else:
        check_weekly_update(config, hw, state)

    print("\n[2] Waarvoor wil je het model vooral gebruiken?")
    for key, (_, label) in CATEGORIES.items():
        print(f"  {key}. {label}")
    cat_choice = input("Kies een nummer (1-5) [standaard 1]: ").strip() or "1"
    category_key, category_label = CATEGORIES.get(cat_choice, CATEGORIES["1"])

    print("\n[3] Wat vind je belangrijker?")
    print("  1. Maximale snelheid (direct antwoord)")
    print("  2. Hoogste slimheid & kwaliteit (mag iets rustiger denken)")
    pref = input("Kies 1 of 2 [standaard 2]: ").strip() or "2"

    # Filter modellen op categorie en hardwarebudget
    matching = [
        m for m in config["models"]
        if m["category"] == category_key and m["min_vram_gb"] <= hw["effective_budget_gb"]
    ]

    # Fallback als pc zeer weinig geheugen heeft: toon lichtste model in categorie
    if not matching:
        all_in_cat = [m for m in config["models"] if m["category"] == category_key]
        matching = sorted(all_in_cat, key=lambda x: x["min_vram_gb"])[:1]
        print("\n⚠️  Je geheugen is aan de krappe kant; hier is het lichtste beschikbare model:")

    if pref == "1":
        ranked = sorted(matching, key=lambda x: (x["speed_score"], x["quality_score"]), reverse=True)[:3]
    else:
        ranked = sorted(matching, key=lambda x: (x["quality_score"], x["speed_score"]), reverse=True)[:3]

    print(f"\n🏆 Top {len(ranked)} voor '{category_label}' op jouw pc:")
    print("-" * 60)
    for idx, m in enumerate(ranked, start=1):
        print(f"#{idx}  {m['name']}  (min. ~{m['min_vram_gb']} GB geheugen)")
        print(f"    {m['summary']}")
        print(f"    💡 Tip: {m['pro_tip']}")
        if hw["has_ollama"]:
            print(f"    Commando: ollama pull {m['ollama_tag']}")
        print()

    if hw["has_ollama"] and ranked:
        pick = input(f"Wil je er meteen eentje proberen? Kies 1-{len(ranked)} om te installeren (of Enter om te stoppen): ").strip()
        if pick.isdigit() and 1 <= int(pick) <= len(ranked):
            chosen = ranked[int(pick) - 1]
            install_model(chosen, state, config)
    elif not hw["has_ollama"]:
        print("ℹ️  Installeer Ollama via https://ollama.com/download en start keuzehulp.py opnieuw om een model te downloaden.")


if __name__ == "__main__":
    main()