#!/usr/bin/env bash
# Lokale AI Keuzehulp (macOS & Linux — werkt zonder Python of jq)
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODELS_FILE="$SCRIPT_DIR/internals/models.json"
STATE_FILE="$HOME/.ai-keuzehulp-state.json"
REMOTE_MODELS_URL="https://raw.githubusercontent.com/Jens-Berckmoes/lokale-ai-keuzehulp/main/internals/models.json"

# --- 1. Modellijst ophalen (met lokale cache als vangnet) ---
load_models_config() {
    if command -v curl >/dev/null 2>&1; then
        local tmp_file
        tmp_file="$(mktemp 2>/dev/null || echo "/tmp/keuzehulp-models-$$.json")"
        if curl -fsSL --max-time 5 "$REMOTE_MODELS_URL" -o "$tmp_file" 2>/dev/null; then
            if grep -q '"models"' "$tmp_file" 2>/dev/null; then
                mv "$tmp_file" "$MODELS_FILE"
                return 0
            fi
        fi
        rm -f "$tmp_file"
    fi

    if [ -f "$MODELS_FILE" ]; then
        return 0
    fi

    echo "[Fout] Kon de modellijst niet ophalen via $REMOTE_MODELS_URL en geen lokale cache gevonden op $MODELS_FILE."
    exit 1
}

# --- 2. State laden/opslaan (compatibel met keuzehulp.py / keuzehulp.ps1) ---
STATE_TAG=""
STATE_CATEGORY=""
STATE_LAST_CHECK=""

load_state() {
    [ -f "$STATE_FILE" ] || return 0
    STATE_TAG="$(awk -F'"' '/"active_model_tag"/ {print $4; exit}' "$STATE_FILE" 2>/dev/null || true)"
    STATE_CATEGORY="$(awk -F'"' '/"active_category"/ {print $4; exit}' "$STATE_FILE" 2>/dev/null || true)"
    STATE_LAST_CHECK="$(awk -F'"' '/"last_update_check"/ {print $4; exit}' "$STATE_FILE" 2>/dev/null || true)"
}

save_state() {
    local tag="$1"
    local cat="$2"
    local ts="$3"
    cat > "$STATE_FILE" <<EOF
{
  "active_model_tag": "$tag",
  "active_category": "$cat",
  "last_update_check": "$ts"
}
EOF
}

# --- 3. Hardware-scan (macOS & Linux) ---
OS_NAME="$(uname -s)"
ARCH="$(uname -m)"
RAM_GB="8.0"
GPU_NAME="Geen aparte GPU gedetecteerd (CPU-modus)"
VRAM_GB="0.0"
IS_APPLE_SILICON=0
IS_DEDICATED_GPU=0

scan_hardware() {
    if [ "$OS_NAME" = "Darwin" ]; then
        local mem_bytes
        mem_bytes="$(sysctl -n hw.memsize 2>/dev/null || echo "")"
        if [ -n "$mem_bytes" ]; then
            RAM_GB="$(awk -v b="$mem_bytes" 'BEGIN { printf "%.1f", b / (1024*1024*1024) }')"
        fi
        local chip
        chip="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "")"
        if echo "$chip" | grep -qi "Apple" || [ "$ARCH" = "arm64" ]; then
            IS_APPLE_SILICON=1
            GPU_NAME="${chip:-Apple Silicon} (Unified Memory)"
            VRAM_GB="$(awk -v r="$RAM_GB" 'BEGIN { printf "%.1f", r * 0.65 }')"
        fi
    else
        if [ -r /proc/meminfo ]; then
            local mem_kb
            mem_kb="$(awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo)"
            if [ -n "$mem_kb" ]; then
                RAM_GB="$(awk -v kb="$mem_kb" 'BEGIN { printf "%.1f", kb / (1024*1024) }')"
            fi
        fi
    fi

    if [ "$IS_APPLE_SILICON" -eq 0 ] && command -v nvidia-smi >/dev/null 2>&1; then
        local nv_line
        nv_line="$(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader,nounits 2>/dev/null | head -n 1 || true)"
        if [ -n "$nv_line" ]; then
            local nv_name nv_mb
            nv_name="$(echo "$nv_line" | awk -F',' '{gsub(/^ +| +$/, "", $1); print $1}')"
            nv_mb="$(echo "$nv_line" | awk -F',' '{gsub(/^ +| +$/, "", $2); print $2}')"
            if [ -n "$nv_mb" ] && echo "$nv_mb" | grep -Eq '^[0-9]+$'; then
                GPU_NAME="$nv_name"
                VRAM_GB="$(awk -v mb="$nv_mb" 'BEGIN { printf "%.1f", mb / 1024 }')"
                if awk -v v="$VRAM_GB" 'BEGIN { exit !(v >= 4.0) }'; then
                    IS_DEDICATED_GPU=1
                fi
            fi
        fi
    fi

    FREE_DISK_GB="$(df -k "$HOME" 2>/dev/null | awk 'NR==2 { printf "%.1f", $4 / (1024*1024) }')"
    [ -n "$FREE_DISK_GB" ] || FREE_DISK_GB="0.0"

    if [ "$IS_DEDICATED_GPU" -eq 1 ]; then
        BUDGET_SPEED_GB="$(awk -v v="$VRAM_GB" 'BEGIN { printf "%.1f", v * 0.80 }')"
        BUDGET_INTEL_GB="$(awk -v v="$VRAM_GB" 'BEGIN { printf "%.1f", v * 0.90 }')"
    else
        BUDGET_SPEED_GB="$(awk -v r="$RAM_GB" 'BEGIN { printf "%.1f", r * 0.55 }')"
        BUDGET_INTEL_GB="$(awk -v r="$RAM_GB" 'BEGIN { printf "%.1f", r * 0.65 }')"
    fi

    if command -v ollama >/dev/null 2>&1; then
        HAS_OLLAMA=1
    else
        HAS_OLLAMA=0
    fi
}

# --- 4. Random tip ophalen uit models.json (puur POSIX awk) ---
get_random_tip() {
    awk '
        /"general_tips"[[:space:]]*:/ { in_tips = 1; next }
        in_tips && /\]/ { in_tips = 0; next }
        in_tips {
            line = $0
            sub(/^[[:space:]]*"/, "", line)
            sub(/"[[:space:]]*,?[[:space:]]*$/, "", line)
            if (length(line) > 0) {
                tips[++n] = line
            }
        }
        END {
            if (n > 0) {
                srand()
                idx = int(rand() * n) + 1
                print tips[idx]
            } else {
                print "Veel plezier met lokaal testen!"
            }
        }
    ' "$MODELS_FILE"
}

# --- 5. Trio-selectie (puur POSIX awk, 100% compatibel met macOS BSD awk & Linux GNU awk) ---
# Output: tab-gescheiden regels:
#   FALLBACK\t1   (optioneel als niets binnen budget past)
#   ROLE\tID\tTAG\tNAME\tMEM\tWHY\tTIP\tCAT
select_trio_tsv() {
    local target_cat="$1"
    local budget="$2"
    local pref="$3"

    awk -v target_cat="$target_cat" -v budget="$budget" -v pref="$pref" '
        function extract_str(line,    pos, rest, out, i, c, esc) {
            pos = index(line, ":")
            if (pos == 0) return ""
            rest = substr(line, pos + 1)
            sub(/^[[:space:]]*"/, "", rest)
            out = ""
            esc = 0
            for (i = 1; i <= length(rest); i++) {
                c = substr(rest, i, 1)
                if (esc) {
                    out = out c
                    esc = 0
                } else if (c == "\\") {
                    esc = 1
                } else if (c == "\"") {
                    break
                } else {
                    out = out c
                }
            }
            gsub(/\t/, " ", out)
            return out
        }
        function extract_num(line,    pos, rest) {
            pos = index(line, ":")
            if (pos == 0) return 0
            rest = substr(line, pos + 1)
            gsub(/[^0-9.]/, "", rest)
            return (rest == "" ? 0 : rest + 0)
        }
        function is_better_main(a, b) {
            if (pref == "1") {
                if (m_speed[a] != m_speed[b]) return m_speed[a] > m_speed[b]
                if (m_qual[a] != m_qual[b]) return m_qual[a] > m_qual[b]
                return m_mem[a] < m_mem[b]
            } else {
                if (m_qual[a] != m_qual[b]) return m_qual[a] > m_qual[b]
                if (m_speed[a] != m_speed[b]) return m_speed[a] > m_speed[b]
                return m_mem[a] > m_mem[b]
            }
        }
        function is_better_faster(a, b) {
            if (m_qual[a] != m_qual[b]) return m_qual[a] > m_qual[b]
            if (m_speed[a] != m_speed[b]) return m_speed[a] > m_speed[b]
            return m_mem[a] < m_mem[b]
        }
        function is_better_heavy(a, b,    am, bm) {
            if (m_qual[a] != m_qual[b]) return m_qual[a] > m_qual[b]
            am = (m_role[a] == "moe" ? 1 : 0)
            bm = (m_role[b] == "moe" ? 1 : 0)
            if (am != bm) return am > bm
            if (m_speed[a] != m_speed[b]) return m_speed[a] > m_speed[b]
            return m_mem[a] > m_mem[b]
        }
        function emit(label, idx,    why) {
            why = (m_why[idx] != "" ? m_why[idx] : m_sum[idx])
            printf "%s\t%s\t%s\t%s\t%g\t%s\t%s\t%s\n", label, m_id[idx], m_tag[idx], m_name[idx], m_mem[idx], why, m_tip[idx], m_cat[idx]
        }
        /"models"[[:space:]]*:/ { in_models = 1; next }
        in_models && /^[[:space:]]*\{/ {
            in_obj = 1
            n++
            m_mem[n] = 0
            next
        }
        in_models && in_obj && /^[[:space:]]*\}/ {
            in_obj = 0
            next
        }
        in_models && !in_obj && /^[[:space:]]*\]/ {
            in_models = 0
            next
        }
        in_obj {
            if ($0 ~ /"id"[[:space:]]*:/)            m_id[n]    = extract_str($0)
            else if ($0 ~ /"ollama_tag"[[:space:]]*:/) m_tag[n] = extract_str($0)
            else if ($0 ~ /"name"[[:space:]]*:/)     m_name[n]  = extract_str($0)
            else if ($0 ~ /"category"[[:space:]]*:/) m_cat[n]   = extract_str($0)
            else if ($0 ~ /"min_memory_gb"[[:space:]]*:/) m_mem[n] = extract_num($0)
            else if ($0 ~ /"min_vram_gb"[[:space:]]*:/)   { if (m_mem[n] == 0) m_mem[n] = extract_num($0) }
            else if ($0 ~ /"speed_score"[[:space:]]*:/)   m_speed[n] = extract_num($0)
            else if ($0 ~ /"quality_score"[[:space:]]*:/) m_qual[n]  = extract_num($0)
            else if ($0 ~ /"role_badge"[[:space:]]*:/)    m_role[n]  = extract_str($0)
            else if ($0 ~ /"why_included"[[:space:]]*:/)  m_why[n]   = extract_str($0)
            else if ($0 ~ /"summary"[[:space:]]*:/)       m_sum[n]   = extract_str($0)
            else if ($0 ~ /"pro_tip"[[:space:]]*:/)       m_tip[n]   = extract_str($0)
        }
        END {
            mc = 0
            for (i = 1; i <= n; i++) {
                if (m_cat[i] == target_cat && m_mem[i] <= budget + 0) {
                    match_idx[++mc] = i
                }
            }
            if (mc == 0) {
                # Fallback: lichtste model in categorie
                best_light = 0
                for (i = 1; i <= n; i++) {
                    if (m_cat[i] == target_cat) {
                        if (best_light == 0 || m_mem[i] < m_mem[best_light]) {
                            best_light = i
                        }
                    }
                }
                if (best_light > 0) {
                    printf "FALLBACK\t1\n"
                    emit("⭐ Aanbevolen", best_light)
                }
                exit
            }

            # 1. Aanbevolen
            rec = 0
            for (k = 1; k <= mc; k++) {
                i = match_idx[k]
                if (m_role[i] == "recommended") {
                    if (rec == 0 || is_better_main(i, rec)) rec = i
                }
            }
            if (rec == 0) {
                for (k = 1; k <= mc; k++) {
                    i = match_idx[k]
                    if (rec == 0 || is_better_main(i, rec)) rec = i
                }
            }
            used[rec] = 1
            emit("⭐ Aanbevolen", rec)
            emitted = 1

            # 2. Sneller alternatief
            faster = 0
            for (k = 1; k <= mc; k++) {
                i = match_idx[k]
                if (!used[i] && m_role[i] == "faster") {
                    if (faster == 0 || is_better_faster(i, faster)) faster = i
                }
            }
            if (faster == 0) {
                for (k = 1; k <= mc; k++) {
                    i = match_idx[k]
                    if (!used[i] && m_mem[i] < m_mem[rec]) {
                        if (faster == 0 || is_better_faster(i, faster)) faster = i
                    }
                }
            }
            if (faster > 0) {
                used[faster] = 1
                emit("⚡ Sneller alternatief", faster)
                emitted++
            }

            # 3. Maximale capaciteit / MoE
            heavy = 0
            for (k = 1; k <= mc; k++) {
                i = match_idx[k]
                if (!used[i] && (m_role[i] == "moe" || m_role[i] == "smarter")) {
                    if (heavy == 0 || is_better_heavy(i, heavy)) heavy = i
                }
            }
            if (heavy == 0) {
                for (k = 1; k <= mc; k++) {
                    i = match_idx[k]
                    if (!used[i]) {
                        if (heavy == 0 || is_better_heavy(i, heavy)) heavy = i
                    }
                }
            }
            if (heavy > 0) {
                used[heavy] = 1
                if (m_role[heavy] == "moe") badge = "🧠 Maximale capaciteit (MoE)"
                else if (m_role[heavy] == "smarter" || m_mem[heavy] > m_mem[rec]) badge = "🧠 Maximale capaciteit"
                else badge = "🔹 Alternatief"
                emit(badge, heavy)
                emitted++
            }

            # Aanvullen tot 3
            while (emitted < 3) {
                extra = 0
                for (k = 1; k <= mc; k++) {
                    i = match_idx[k]
                    if (!used[i]) {
                        if (extra == 0 || is_better_main(i, extra)) extra = i
                    }
                }
                if (extra == 0) break
                used[extra] = 1
                emit("🔹 Alternatief", extra)
                emitted++
            }
        }
    ' "$MODELS_FILE"
}

install_model() {
    local tag="$1"
    local name="$2"
    local tip="$3"
    local cat="$4"

    echo ""
    echo "Starten met downloaden van $name ($tag)..."
    local gtip
    gtip="$(get_random_tip)"
    echo "💡 Wist je dat? $gtip"
    echo ""

    if ollama pull "$tag"; then
        echo ""
        echo "✅ Klaar! $name is geïnstalleerd."
        echo "💡 Pro-tip: $tip"
        echo ""
        local now_ts
        now_ts="$(date +"%Y-%m-%dT%H:%M:%S")"
        save_state "$tag" "$cat" "$now_ts"

        printf "Wil je het model nu direct starten in de terminal? (j/N): "
        read -r run_now
        run_now="$(echo "$run_now" | tr '[:upper:]' '[:lower:]')"
        if [ "$run_now" = "j" ]; then
            echo "Starten van $tag... (typ '/bye' om af te sluiten)"
            echo ""
            ollama run "$tag"
        else
            echo "Prima! Je kunt het later altijd starten met: ollama run $tag"
            echo ""
        fi
    else
        echo ""
        echo "[Fout] Downloaden via Ollama is mislukt. Controleer of de Ollama-app draait."
    fi
}

check_weekly_update() {
    [ -n "$STATE_TAG" ] && [ -n "$STATE_CATEGORY" ] || return 0

    local now_epoch last_epoch diff_days
    now_epoch="$(date +%s)"
    last_epoch=0
    if [ -n "$STATE_LAST_CHECK" ]; then
        if [ "$OS_NAME" = "Darwin" ]; then
            last_epoch="$(date -j -f "%Y-%m-%dT%H:%M:%S" "${STATE_LAST_CHECK%%.*}" +%s 2>/dev/null || echo 0)"
        else
            last_epoch="$(date -d "${STATE_LAST_CHECK%%.*}" +%s 2>/dev/null || echo 0)"
        fi
    fi
    diff_days=$(( (now_epoch - last_epoch) / 86400 ))
    if [ "$last_epoch" -gt 0 ] && [ "$diff_days" -lt 7 ]; then
        return 0
    fi

    echo ""
    echo "--- Wekelijkse Update Check ---"
    save_state "$STATE_TAG" "$STATE_CATEGORY" "$(date +"%Y-%m-%dT%H:%M:%S")"

    local best_line
    best_line="$(select_trio_tsv "$STATE_CATEGORY" "$BUDGET_INTEL_GB" "2" | grep -v '^FALLBACK' | head -n 1 || true)"
    [ -n "$best_line" ] || return 0

    local _role _id best_tag best_name _mem _why best_tip best_cat
    IFS=$'\t' read -r _role _id best_tag best_name _mem _why best_tip best_cat <<< "$best_line"

    if [ "$best_tag" != "$STATE_TAG" ]; then
        echo "Er is een beter/nieuwer model beschikbaar voor jouw categorie ($STATE_CATEGORY):"
        echo "  Huidig model : $STATE_TAG"
        echo "  Nieuw model  : $best_name ($best_tag)"
        printf "Wil je graag updaten? (j/N): "
        read -r ans
        ans="$(echo "$ans" | tr '[:upper:]' '[:lower:]')"
        if [ "$ans" = "j" ]; then
            if ollama list 2>/dev/null | awk 'NR>1 {print $1}' | grep -Fxq "$STATE_TAG"; then
                printf "Wil je '%s' eerst verwijderen om schijfruimte vrij te maken? (J/n): " "$STATE_TAG"
                read -r del_ans
                del_ans="$(echo "$del_ans" | tr '[:upper:]' '[:lower:]')"
                if [ "$del_ans" != "n" ]; then
                    echo "Verwijderen van $STATE_TAG..."
                    ollama rm "$STATE_TAG" || true
                fi
            fi
            install_model "$best_tag" "$best_name" "$best_tip" "$best_cat"
        fi
    else
        printf "Je hebt al het best passende model (%s). Wil je controleren op een nieuwere versie ervan? (j/N): " "$STATE_TAG"
        read -r ans
        ans="$(echo "$ans" | tr '[:upper:]' '[:lower:]')"
        if [ "$ans" = "j" ]; then
            install_model "$best_tag" "$best_name" "$best_tip" "$best_cat"
        fi
    fi
}

# --- Hoofdprogramma ---
echo "================================================================"
echo "  LOKALE AI KEUZEHULP — Vind jouw ideale lokale model"
echo "================================================================"

load_models_config
load_state
scan_hardware

echo ""
echo "[1] Hardware-scan voltooid:"
echo "  • Systeem      : $OS_NAME ($ARCH)"
echo "  • RAM          : $RAM_GB GB"
if awk -v v="$VRAM_GB" 'BEGIN { exit !(v > 0) }'; then
    echo "  • GPU / Geheugen: $GPU_NAME ($VRAM_GB GB)"
else
    echo "  • GPU          : $GPU_NAME"
fi
if [ "$IS_DEDICATED_GPU" -eq 1 ]; then
    echo "  • Model-budget : ~$BUDGET_SPEED_GB GB (snelheid, 80% VRAM) / ~$BUDGET_INTEL_GB GB (intelligentie, 90% VRAM)"
else
    echo "  • Model-budget : ~$BUDGET_SPEED_GB GB (snelheid, 55% RAM) / ~$BUDGET_INTEL_GB GB (intelligentie, 65% RAM)"
fi
echo "  • Vrije opslag : $FREE_DISK_GB GB"

if [ "$HAS_OLLAMA" -eq 0 ]; then
    echo ""
    echo "⚠️  Ollama is niet gevonden op deze pc."
    echo "   Gelieve Ollama eerst te installeren via https://ollama.com/download alvorens verder te gaan."
    echo "   Ga je toch verder, dan krijg je enkel modeladvies en worden er geen Ollama-commando's gegeven of uitgevoerd."
    printf "Toch doorgaan voor enkel modeladvies? (j/N): "
    read -r cont
    cont="$(echo "$cont" | tr '[:upper:]' '[:lower:]')"
    if [ "$cont" != "j" ]; then
        echo ""
        echo "Tot zo! Installeer eerst Ollama en start keuzehulp.sh daarna opnieuw."
        exit 0
    fi
else
    check_weekly_update
fi

echo ""
echo "[2] Waarvoor wil je het model vooral gebruiken?"
echo "  1. Snelle & slimme code"
echo "  2. Algemene intelligentie, tekst & samenvatten"
echo "  3. Beeldanalyse & screenshots (Vision)"
echo "  4. Voice-to-Text & spraakworkflows"
echo "  5. Muziek & audio-generatie"
printf "Kies een nummer (1-5) [standaard 1]: "
read -r cat_choice
case "$cat_choice" in
    2) CATEGORY_KEY="intelligentie"; CATEGORY_LABEL="Algemene intelligentie, tekst & samenvatten" ;;
    3) CATEGORY_KEY="foto";          CATEGORY_LABEL="Beeldanalyse & screenshots (Vision)" ;;
    4) CATEGORY_KEY="voice";         CATEGORY_LABEL="Voice-to-Text & spraakworkflows" ;;
    5) CATEGORY_KEY="muziek";        CATEGORY_LABEL="Muziek & audio-generatie" ;;
    *) CATEGORY_KEY="code";          CATEGORY_LABEL="Snelle & slimme code" ;;
esac

echo ""
echo "[3] Wat vind je belangrijker?"
echo "  1. Maximale snelheid (direct antwoord, budget max. ~$BUDGET_SPEED_GB GB)"
echo "  2. Hoogste slimheid & kwaliteit (mag iets rustiger denken, budget max. ~$BUDGET_INTEL_GB GB)"
printf "Kies 1 of 2 [standaard 2]: "
read -r pref
if [ "$pref" = "1" ]; then
    BUDGET_GB="$BUDGET_SPEED_GB"
    PREF_LABEL="Snelheid"
else
    pref="2"
    BUDGET_GB="$BUDGET_INTEL_GB"
    PREF_LABEL="Intelligentie"
fi

TRIO_RAW="$(select_trio_tsv "$CATEGORY_KEY" "$BUDGET_GB" "$pref")"

if echo "$TRIO_RAW" | grep -q '^FALLBACK'; then
    echo ""
    echo "⚠️  Je geheugenbudget (~$BUDGET_GB GB) is aan de krappe kant; hier is het lichtste beschikbare model:"
fi

# Resultaten in arrays laden
TRIO_ROLES=()
TRIO_TAGS=()
TRIO_NAMES=()
TRIO_MEMS=()
TRIO_WHYS=()
TRIO_TIPS=()
TRIO_CATS=()

while IFS=$'\t' read -r role _id tag name mem why tip cat; do
    [ "$role" = "FALLBACK" ] && continue
    [ -n "$tag" ] || continue
    TRIO_ROLES+=("$role")
    TRIO_TAGS+=("$tag")
    TRIO_NAMES+=("$name")
    TRIO_MEMS+=("$mem")
    TRIO_WHYS+=("$why")
    TRIO_TIPS+=("$tip")
    TRIO_CATS+=("$cat")
done <<< "$TRIO_RAW"

COUNT="${#TRIO_TAGS[@]}"
echo ""
echo "🏆 Top $COUNT voor '$CATEGORY_LABEL' — voorkeur: $PREF_LABEL (max. ~$BUDGET_GB GB):"
echo "----------------------------------------------------------------"

for ((i=0; i<COUNT; i++)); do
    idx=$((i + 1))
    echo "${TRIO_ROLES[$i]} — #$idx ${TRIO_NAMES[$i]} (~${TRIO_MEMS[$i]} GB)"
    echo "    Waarom deze : ${TRIO_WHYS[$i]}"
    echo "    💡 Tip      : ${TRIO_TIPS[$i]}"
    if [ "$HAS_OLLAMA" -eq 1 ]; then
        echo "    Commando    : ollama pull ${TRIO_TAGS[$i]}"
    fi
    echo ""
done

if [ "$HAS_OLLAMA" -eq 1 ] && [ "$COUNT" -gt 0 ]; then
    printf "Wil je er meteen eentje installeren? Kies 1-%s (of Enter om te stoppen): " "$COUNT"
    read -r pick
    if echo "$pick" | grep -Eq '^[0-9]+$' && [ "$pick" -ge 1 ] && [ "$pick" -le "$COUNT" ]; then
        sel=$((pick - 1))
        install_model "${TRIO_TAGS[$sel]}" "${TRIO_NAMES[$sel]}" "${TRIO_TIPS[$sel]}" "${TRIO_CATS[$sel]}"
    fi
elif [ "$HAS_OLLAMA" -eq 0 ]; then
    echo "ℹ️  Installeer Ollama via https://ollama.com/download en start keuzehulp.sh opnieuw om een model te downloaden."
fi
