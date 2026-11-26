#!/bin/bash
# =============================================================================
# PBS HLAVIČKA PRO ŘÍDICÍ SKRIPT (Běží jen chvilku, pouze rozdává úkoly)
# =============================================================================
#PBS -N HAC-6_0_0-MASTER_Parallel
#PBS -l select=1:ncpus=1:mem=2gb
#PBS -l walltime=0:10:00
#PBS -q default
#PBS -j oe
#PBS -m ae
#PBS -M petraskkar@natur.cuni.cz

# =============================================================================
# 0. KONTROLA VSTUPNÍCH PROMĚNNÝCH
# =============================================================================
set -euo pipefail
trap 'echo "[KRITICKÁ CHYBA] Skript selhal na řádku $LINENO. Spadlý příkaz: $BASH_COMMAND" >&2' ERR

if [ -z "${RUN_NUMBER:-}" ]; then
    echo "Chyba: Zadej RUN_NUMBER!" >&2
    echo "Spuštění: qsub -v RUN_NUMBER=\"run3\" HAC-6_0_0-master-script-all_in_one.sh" >&2
    exit 1
fi

# =============================================================================
# 1. NASTAVENÍ CEST A POČTU ČÁSTÍ
# =============================================================================
BASE_DIR="/storage/brno12-cerit/home/petraskkar"
TOTAL_PARTS=4

MAIN_SCRIPT="${BASE_DIR}/basecalling/HAC-6_0_0-all_in_one-demultiplex-BAM.sh"
SCRIPT_MERGE="${BASE_DIR}/basecalling/HAC-6_0_0-master-script-merge_parts.sh"
MASTER_LOG="${BASE_DIR}/HAC-6_0_0-master_parallel_history.txt"

# =============================================================================
# 2. PŘÍSNÁ KONTROLA VSTUPNÍCH SOUBORŮ A SLOŽEK
# =============================================================================
ENTER_ITEMS=(
    "$MAIN_SCRIPT"
    "$SCRIPT_MERGE"
    "${BASE_DIR}/basecalling/dorado-2.1.2-linux-x64/bin/dorado"
    "${BASE_DIR}/basecalling/dorado-2.1.2-linux-x64/models/dna_r10.4.1_e8.2_400bps_hac@v6.0.0"
    "${BASE_DIR}/${RUN_NUMBER}_pod5_pass"
)

MISSING_ITEMS=0
for ITEM in "${ENTER_ITEMS[@]}"; do
    if [ ! -e "$ITEM" ]; then
        echo "KRITICKÁ CHYBA: Chybí soubor nebo složka: $ITEM" >&2
        MISSING_ITEMS=1
    fi
done

if [ "$MISSING_ITEMS" -eq 1 ]; then
    echo "Pipeline zastavena: Před spuštěním prosím doplň chybějící soubory!" >&2
    exit 1
fi

# =============================================================================
# 3. SPOUŠTĚNÍ PARALELNÍCH ÚLOH A ZÁVISLÉHO SPOJENÍ
# =============================================================================
echo "=================================================================" | tee -a "$MASTER_LOG"
echo "Startuji paralelní basecalling (${TOTAL_PARTS} části) pro: ${RUN_NUMBER}" | tee -a "$MASTER_LOG"
echo "=================================================================" | tee -a "$MASTER_LOG"

JOB_IDS=()
for p in $(seq 1 "$TOTAL_PARTS"); do
    JOB_ID=$(qsub -N "${RUN_NUMBER}_p${p}" \
        -v RUN_NUMBER="${RUN_NUMBER}",PART="${p}",TOTAL_PARTS="${TOTAL_PARTS}" \
        "${MAIN_SCRIPT}")
    echo "[1.${p}] Část ${p}/${TOTAL_PARTS} zařazena: ${JOB_ID}" | tee -a "$MASTER_LOG"
    JOB_IDS+=("$JOB_ID")
done

# Sestavení závislosti: spojení počká na úspěšné dokončení všech 4 částí
DEPEND_STR=$(IFS=:; echo "afterok:${JOB_IDS[*]}")

JOB_MERGE=$(qsub -N "${RUN_NUMBER}_merge" \
    -W depend="${DEPEND_STR}" \
    -v RUN_NUMBER="${RUN_NUMBER}" \
    "${SCRIPT_MERGE}")
echo "[2] Spojování zařazeno:   ${JOB_MERGE} (čeká na dokončení všech ${TOTAL_PARTS} částí)" | tee -a "$MASTER_LOG"

# =============================================================================
# 4. ZÁPIS DO DENÍKU
# =============================================================================
{
    echo "DATUM SPUŠTĚNÍ : $(date)"
    echo "RUN            : ${RUN_NUMBER}"
    echo "GPU ÚLOHY      : ${JOB_IDS[*]}"
    echo "MERGE ÚLOHA    : ${JOB_MERGE}"
    echo "=================================================="
} >> "$MASTER_LOG"