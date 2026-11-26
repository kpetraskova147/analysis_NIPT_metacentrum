#!/bin/bash
#PBS -N HAC-6_0_0-FullRun_Parallel
#PBS -l select=1:ncpus=16:mem=150gb:ngpus=1:scratch_local=300gb
#PBS -l walltime=24:00:00
#PBS -q gpu
#PBS -j oe
#PBS -m ae
#PBS -M petraskkar@natur.cuni.cz

mkdir -p "pbs_outputs"
set -euo pipefail

trap 'clean_scratch' TERM EXIT
trap 'echo "[KRITICKÁ CHYBA] Skript selhal na řádku $LINENO. Spadlý příkaz: $BASH_COMMAND" >&2' ERR

if [ -z "${RUN_NUMBER:-}" ] || [ -z "${PART:-}" ] || [ -z "${TOTAL_PARTS:-}" ]; then
    echo "Chyba: Zadej RUN_NUMBER, PART a TOTAL_PARTS." >&2
    exit 1
fi

BASE_DIR="/storage/brno12-cerit/home/petraskkar"
WORK_DIR="$BASE_DIR/basecalling"
INPUT_DIR="$BASE_DIR/${RUN_NUMBER}_pod5_pass"
OUTPUT_ROOT="$BASE_DIR/RESULTS/HAC-6_0_0-basecall_results"
FINAL_OUTPUT_DIR="$OUTPUT_ROOT/HAC-6_0_0-basecall_output_${RUN_NUMBER}"

# Dorado 2.1.2 pro model v6.0.0
DORADO_DIR="$WORK_DIR/dorado-2.1.2-linux-x64"
LOCAL_DORADO_BIN="$SCRATCHDIR/dorado/bin/dorado"
LOCAL_MODEL="$SCRATCHDIR/dorado/models/dna_r10.4.1_e8.2_400bps_hac@v6.0.0"
KIT="SQK-NBD114-24"

# 2 soubory (~12-14 GB) najednou šetří čas startu Dorada a bezpečně se vejdou do RAM i scratche
BATCH_SIZE=2

if [ ! -d "$INPUT_DIR" ]; then
    echo "Chyba: Vstupní složka neexistuje: $INPUT_DIR" >&2
    exit 1
fi

mkdir -p "$FINAL_OUTPUT_DIR" "$WORK_DIR/run_logs"
cd "$SCRATCHDIR"
cp -r "$DORADO_DIR" "$SCRATCHDIR/dorado"

if [ ! -d "$LOCAL_MODEL" ]; then
    echo "Chyba: Chybí model ve složce $LOCAL_MODEL" >&2
    exit 1
fi

# Načtení a seřazení všech POD5 souborů
readarray -t POD5_ARRAY < <(find "$INPUT_DIR" -type f -name "*.pod5" | sort)
TOTAL_FILES=${#POD5_ARRAY[@]}

if [ "$TOTAL_FILES" -eq 0 ]; then
    echo "[CHYBA] Ve složce $INPUT_DIR nebyly nalezeny žádné .pod5 soubory." >&2
    exit 1
fi

# Výpočet rozsahu souborů pro tuto část (PART)
CHUNK_SIZE=$(( (TOTAL_FILES + TOTAL_PARTS - 1) / TOTAL_PARTS ))
START_IDX=$(( (PART - 1) * CHUNK_SIZE ))
END_IDX=$(( PART * CHUNK_SIZE ))
if [ "$END_IDX" -gt "$TOTAL_FILES" ]; then
    END_IDX=$TOTAL_FILES
fi

echo "--- PARALELNÍ ZPRACOVÁNÍ BEZ METYLACÍ ($RUN_NUMBER | Část $PART z $TOTAL_PARTS) ---"
echo "Celkem souborů v runu: $TOTAL_FILES"
echo "Tato úloha zpracuje indexy: $START_IDX až $((END_IDX - 1))"

LOCAL_OUT="$SCRATCHDIR/part_outputs"
mkdir -p "$LOCAL_OUT"

for (( i=START_IDX; i<END_IDX; i+=BATCH_SIZE )); do
    
    echo "=== Zpracovávám dávku od indexu $i (konec části: $END_IDX) ==="
    
    rm -rf "$SCRATCHDIR/pod5_batch" "$SCRATCHDIR/demuxed"
    mkdir -p "$SCRATCHDIR/pod5_batch" "$SCRATCHDIR/demuxed"
    
    for (( j=i; j<i+BATCH_SIZE && j<END_IDX; j++ )); do
        echo "Kopíruji: ${POD5_ARRAY[j]}"
        cp "${POD5_ARRAY[j]}" "$SCRATCHDIR/pod5_batch/"
    done
    
    "$LOCAL_DORADO_BIN" basecaller "$LOCAL_MODEL" "$SCRATCHDIR/pod5_batch" \
        --recursive \
        --min-qscore 9 \
        --device cuda:0 > "$SCRATCHDIR/batch.bam"
        
    "$LOCAL_DORADO_BIN" demux \
        --emit-fastq \
        --kit-name "$KIT" \
        --output-dir "$SCRATCHDIR/demuxed" \
        "$SCRATCHDIR/batch.bam"
        
    while read FILE; do
        if [[ "$FILE" =~ (barcode[0-9]{2}) ]]; then
            BARCODE_STR="${BASH_REMATCH[1]}"
        else
            BARCODE_STR="unclassified"
        fi
        
        PART_FASTQ="$LOCAL_OUT/${RUN_NUMBER}-HAC-6_0_0_${BARCODE_STR}_part${PART}.fastq.gz"
        
        awk 'BEGIN {OFS="\n"} \
            {header=$0; getline seq; getline qheader; getline qseq; \
            if (length(seq) >= 50) {print header, seq, qheader, qseq}}' "$FILE" | \
        gzip >> "$PART_FASTQ"
        
    done < <(find "$SCRATCHDIR/demuxed" -type f -name "*.fastq")
    
    rm -f "$SCRATCHDIR/batch.bam"
    
done

echo "--- KOPÍROVÁNÍ VÝSLEDKŮ ČÁSTI $PART NA STORAGE ---"
rm -f "$FINAL_OUTPUT_DIR/${RUN_NUMBER}-HAC-6_0_0_*_part${PART}.fastq.gz"
cp "$LOCAL_OUT/"* "$FINAL_OUTPUT_DIR/" || export CLEAN_SCRATCH=false

echo "Hotovo. Část $PART / $TOTAL_PARTS pro $RUN_NUMBER byla úspěšně zpracována."