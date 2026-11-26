#!/bin/bash
#PBS -N HAC-6_0_0-Merge_Parts
#PBS -l select=1:ncpus=1:mem=4gb:scratch_local=10gb
#PBS -l walltime=02:00:00
#PBS -q default
#PBS -j oe
#PBS -m ae
#PBS -M petraskkar@natur.cuni.cz

set -euo pipefail
trap 'clean_scratch' TERM EXIT
trap 'echo "[KRITICKÁ CHYBA] Skript selhal na řádku $LINENO. Spadlý příkaz: $BASH_COMMAND" >&2' ERR

if [ -z "${RUN_NUMBER:-}" ]; then
    echo "Chyba: RUN_NUMBER není nastaven." >&2
    exit 1
fi

OUTPUT_DIR="/storage/brno12-cerit/home/petraskkar/RESULTS/HAC-6_0_0-basecall_results/HAC-6_0_0-basecall_output_${RUN_NUMBER}"

if [ ! -d "$OUTPUT_DIR" ]; then
    echo "Chyba: Výstupní složka neexistuje: $OUTPUT_DIR" >&2
    exit 1
fi

cd "$OUTPUT_DIR"
echo "--- SPOJOVÁNÍ FASTQ VÝSLEDKŮ PRO $RUN_NUMBER ---"

# Spojí part1..part4 pro každý barcode (01 až 24)
for i in $(seq -w 1 24); do
    if ls ${RUN_NUMBER}-HAC-6_0_0_barcode${i}_part*.fastq.gz 1> /dev/null 2>&1; then
        echo "Spojuji barcode${i}..."
        cat ${RUN_NUMBER}-HAC-6_0_0_barcode${i}_part*.fastq.gz > ${RUN_NUMBER}-HAC-6_0_0_barcode${i}.fastq.gz \
            && rm -f ${RUN_NUMBER}-HAC-6_0_0_barcode${i}_part*.fastq.gz
    fi
done

# Spojí unclassified
if ls ${RUN_NUMBER}-HAC-6_0_0_unclassified_part*.fastq.gz 1> /dev/null 2>&1; then
    echo "Spojuji unclassified..."
    cat ${RUN_NUMBER}-HAC-6_0_0_unclassified_part*.fastq.gz > ${RUN_NUMBER}-HAC-6_0_0_unclassified.fastq.gz \
        && rm -f ${RUN_NUMBER}-HAC-6_0_0_unclassified_part*.fastq.gz
fi

echo "Hotovo! Všechny části pro $RUN_NUMBER byly úspěšně spojeny a dílčí soubory uklizeny."