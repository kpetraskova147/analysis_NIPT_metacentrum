#!/bin/bash
#PBS -N HAC-5_0_0-Rescue_Split_Mod
#PBS -l select=1:ncpus=16:mem=200gb:ngpus=1:scratch_local=1000gb
#PBS -l walltime=24:00:00
#PBS -q gpu
#PBS -j oe
#PBS -m ae
#PBS -M petraskkar@natur.cuni.cz

mkdir -p "pbs_outputs"
set -euo pipefail

trap 'clean_scratch' TERM EXIT
trap 'echo "[KRITICKÁ CHYBA] Skript selhal na řádku $LINENO. Spadlý příkaz: $BASH_COMMAND" >&2' ERR

if [ -z "${RUN_NUMBER:-}" ] || [ -z "${RESCUE_TYPE:-}" ]; then
    echo "Chyba: RUN_NUMBER nebo RESCUE_TYPE není nastaven." >&2
    exit 1
fi

BASE_DIR="/storage/brno12-cerit/home/petraskkar"
WORK_DIR="$BASE_DIR/basecalling"
OUTPUT_ROOT="$BASE_DIR/RESULTS/HAC-5_0_0-basecall_results"
FINAL_OUTPUT_DIR="$OUTPUT_ROOT/HAC-5_0_0-basecall_output_${RUN_NUMBER}"

if [ "$RESCUE_TYPE" == "mixed" ]; then
    INPUT_DIR="$BASE_DIR/${RUN_NUMBER}_pod5_rescue/mixed"
elif [ "$RESCUE_TYPE" == "unclassified" ]; then
    INPUT_DIR="$BASE_DIR/${RUN_NUMBER}_pod5_rescue/unclassified"
else
    echo "Neznámý typ: $RESCUE_TYPE" >&2
    exit 1
fi

DORADO_DIR="$WORK_DIR/dorado-2.0.0-linux-x64"
LOCAL_DORADO_BIN="$SCRATCHDIR/dorado/bin/dorado"
LOCAL_MODEL="$SCRATCHDIR/dorado/models/dna_r10.4.1_e8.2_400bps_hac@v5.0.0"
# Cesta k metylačnímu modelu (zkontroluj přesný název verze ve složce models!)
LOCAL_MOD_MODEL="$SCRATCHDIR/dorado/models/dna_r10.4.1_e8.2_400bps_hac@v5.0.0_5mCG_5hmCG@v3"
KIT="SQK-NBD114-24"

mkdir -p "$FINAL_OUTPUT_DIR" "$WORK_DIR/run_logs"
cd "$SCRATCHDIR"
cp -r "$DORADO_DIR" "$SCRATCHDIR/dorado"
mkdir -p "$SCRATCHDIR/pod5_rescue"

echo "--- KOPÍROVÁNÍ POD5 ($RESCUE_TYPE) ---"
find "$INPUT_DIR" -name "*.pod5" -exec cp {} "$SCRATCHDIR/pod5_rescue/" \;

echo "--- BASECALLING + METYLACE (5mCG_5hmCG) ---"
"$LOCAL_DORADO_BIN" basecaller "$LOCAL_MODEL" "$SCRATCHDIR/pod5_rescue" \
    --modified-bases-models "$LOCAL_MOD_MODEL" \
    --recursive \
    --min-qscore 9 \
    --device cuda:0 > "$SCRATCHDIR/rescue_bulk.bam"

echo "--- DEMULTIPLEXING ---"
# Demux automaticky zachová metylační tagy (MM/ML) v každém výstupním BAMu
"$LOCAL_DORADO_BIN" demux \
    --kit-name "$KIT" \
    --output-dir "$SCRATCHDIR/demuxed" \
    "$SCRATCHDIR/rescue_bulk.bam"

echo "--- FILTRACE A UKLÁDÁNÍ ---"
module add samtools/1.14-gcc-10.2.1-oyuzddu
PROCESSED=0

# Pojistka proti duplikaci dat při opakovaném spuštění
rm -f "$FINAL_OUTPUT_DIR/${RUN_NUMBER}-HAC-5_0_0_*_rescued_${RESCUE_TYPE}.fastq.gz"
rm -f "$FINAL_OUTPUT_DIR/${RUN_NUMBER}-HAC-5_0_0_*_rescued_${RESCUE_TYPE}.bam"

while read DEMUX_BAM; do
    if [[ "$DEMUX_BAM" =~ (barcode[0-9]{2}) ]]; then
        BARCODE_STR="${BASH_REMATCH[1]}"
    else
        BARCODE_STR="unclassified_reads"
    fi
    
    echo "Zpracovávám: $DEMUX_BAM -> přiřazeno k: $BARCODE_STR"
    
    RESCUE_FASTQ="$FINAL_OUTPUT_DIR/${RUN_NUMBER}-HAC-5_0_0_${BARCODE_STR}_rescued_${RESCUE_TYPE}.fastq.gz"
    RESCUE_BAM="$FINAL_OUTPUT_DIR/${RUN_NUMBER}-HAC-5_0_0_${BARCODE_STR}_rescued_${RESCUE_TYPE}.bam"
    
    # Bezpečné slučování BAMů (zachovává MM/ML tagy pro modkit)
    if [ -f "$RESCUE_BAM" ]; then
        samtools cat -o "$SCRATCHDIR/temp.bam" "$RESCUE_BAM" "$DEMUX_BAM"
        mv "$SCRATCHDIR/temp.bam" "$RESCUE_BAM" || export CLEAN_SCRATCH=false
    else
        cp "$DEMUX_BAM" "$RESCUE_BAM" || export CLEAN_SCRATCH=false
    fi
    
    # Filtrace a komprese do FASTQ (>= 50 bp)
    samtools fastq "$DEMUX_BAM" | \
    awk 'BEGIN {OFS="\n"} \
        {header=$0; getline seq; getline qheader; getline qseq; \
        if (length(seq) >= 50) \
        {print header, seq, qheader, qseq}}' | \
    gzip >> "$RESCUE_FASTQ" || export CLEAN_SCRATCH=false
    
    PROCESSED=$((PROCESSED + 1))
done < <(find "$SCRATCHDIR/demuxed" -type f -name "*.bam")

echo "Hotovo. Zpracováno $PROCESSED BAM souborů. Výsledky uloženy do $FINAL_OUTPUT_DIR."