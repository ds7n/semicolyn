#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 True Positive LLC
# SPDX-License-Identifier: GPL-3.0-only
#
# Build the shipped English trigram table (english_trigrams_v1.bin, GTRI) from Google Books
# Ngram v3 eng 3-grams.
#
#   1. 3-grams (min count, years >= min year) streamed through scripts/dict/fetch-google-ngrams.sh,
#      keeping only n-grams whose three tokens are in the english_v2 vocabulary (<work>/vocab.txt,
#      written by scripts/build-english-dict.sh)
#   2. semicolyn-dictbuild trigrams -> <out>, plus <name>.provenance.txt and REUSE sidecars
#
# The full 3-gram export is ~6900 shards (~3 TB compressed, streamed, never stored): expect
# many hours. Resumable (finished shards are skipped), so an interrupted run continues by
# rerunning the same command. Run inside the dev container or any shell with the Swift
# toolchain on PATH:
#
#   docker compose run --rm dev scripts/build-english-trigrams.sh -j 6
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck source=scripts/dict/common.sh
source scripts/dict/common.sh

usage() {
  cat << EOF
usage: scripts/build-english-trigrams.sh [options]

  -w, --work <dir>             work tree holding vocab.txt (default $DICT_WORK_DEFAULT)
  -g, --trigrams-dir <dir>     filtered shard output (default <work>/trigrams/3)
  -o, --out <file>             output blob (default App/Resources/predictor/english_trigrams_v1.bin)
  -j, --jobs <n>               parallel shard streams (default 4)
  -c, --min-count <n>          3-gram min summed count (default 200)
  -y, --min-year <year>        first year summed (default 1990)
  -b, --blocklist <file>       folded blocklist (default App/Resources/predictor/profanity_blocklist.txt)
  -l, --limit-shards <n>       debug/partial: only n evenly spaced shards (use a separate --trigrams-dir
                               and --out; the provenance is stamped PARTIAL BUILD)
  -n, --max-pairs <n>          (first, second) pairs kept (default 60000)
  -k, --successors-per-pair <n> third words kept per pair (default 8)
  -h, --help                   show this help

Prints "BUILD OK trigrams pairs=<n> bytes=<n> gzip=<n>" on success.
EOF
}

work="$DICT_WORK_DEFAULT" tri="" out="App/Resources/predictor/english_trigrams_v1.bin" jobs=4
min_count=200 min_year=1990 blocklist="App/Resources/predictor/profanity_blocklist.txt" limit=0
max_pairs=60000 per_pair=8
while [ $# -gt 0 ]; do
  case "$1" in
    -w | --work) work="${2:?}"; shift 2 ;;
    -g | --trigrams-dir) tri="${2:?}"; shift 2 ;;
    -o | --out) out="${2:?}"; shift 2 ;;
    -j | --jobs) jobs="${2:?}"; shift 2 ;;
    -c | --min-count) min_count="${2:?}"; shift 2 ;;
    -y | --min-year) min_year="${2:?}"; shift 2 ;;
    -b | --blocklist) blocklist="${2:?}"; shift 2 ;;
    -l | --limit-shards) limit="${2:?}"; shift 2 ;;
    -n | --max-pairs) max_pairs="${2:?}"; shift 2 ;;
    -k | --successors-per-pair) per_pair="${2:?}"; shift 2 ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
done
[ -n "$tri" ] || tri="$work/trigrams/3"
[ -s "$work/vocab.txt" ] || die "missing $work/vocab.txt; run scripts/build-english-dict.sh first"
[ -s "$blocklist" ] || die "missing blocklist: $blocklist"
case "$out" in *.bin) ;; *) die "--out must end in .bin: $out" ;; esac
need gzip sha256sum
mkdir -p "$work/logs" "$(dirname "$out")"

tool="$(dictbuild_bin)"

log "trigrams: step 1/2 fetch and filter 3-grams"
scripts/dict/fetch-google-ngrams.sh -t "$tool" -j "$jobs" -c "$min_count" -y "$min_year" -l "$limit" \
  -n 3 -o "$tri" -v "$work/vocab.txt" | tee "$work/logs/fetch-3.summary"

log "trigrams: step 2/2 build"
"$tool" trigrams -v "$work/vocab.txt" -g "$tri" -l "$blocklist" -o "$out" -n "$max_pairs" -k "$per_pair" \
  2>&1 | tee "$work/logs/trigrams-build.log"

pairs="$(sed -n 's/^pairs: //p' "$work/logs/trigrams-build.log")"
bytes="$(file_bytes "$out")"
gz="$(gzip_bytes "$out")"
base="${out%.bin}"
shards="$(sed -n 's/.*FETCH OK order=3 shards=\([0-9]*\).*/\1/p' "$work/logs/fetch-3.summary")"
listed="$(wc -l < "$tri/shards.txt" | tr -d ' ')"
{
  echo "english_trigrams_v1 provenance (GTRI v1, built by scripts/build-english-trigrams.sh)"
  echo "built from semicolyn: $(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
  echo "built at: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "sources:"
  echo "  google books ngram v3 eng 20200217 (CC BY 3.0), https://storage.googleapis.com/books/ngrams/books/20200217/eng/"
  echo "    3-grams: $shards of $listed shards ($(cat "$tri/filter.conf"))"
  if [ "$limit" -gt 0 ]; then
    echo "    PARTIAL BUILD: --limit-shards $limit (evenly spaced shards of the sorted 3-gram index);"
    echo "    pair coverage and successor counts are incomplete. Rebuild without --limit-shards for the full table."
  fi
  echo "  blocklist: $blocklist (sha256 $(sha256sum "$blocklist" | cut -d' ' -f1))"
  echo "config: min_year=$min_year min_count=$min_count max_pairs=$max_pairs successors_per_pair=$per_pair"
  echo "vocabulary: $(wc -l < "$work/vocab.txt" | tr -d ' ') folded words (sha256 $(sha256sum "$work/vocab.txt" | cut -d' ' -f1)), the english_v2 vocabulary"
  echo "build output:"
  grep -E '^(side files|trigrams|triples|pairs):' "$work/logs/trigrams-build.log" | sed 's/^/  /'
  echo "changes: reduced to folded word-pair to next-word frequency scores"
  echo "size: $bytes bytes raw, $gz bytes gzip -9"
} > "$base.provenance.txt"

cat > "$out.license" << 'EOF'
SPDX-FileCopyrightText: 2026 True Positive LLC
SPDX-FileCopyrightText: Google Books Ngram Viewer data (Google LLC), CC BY 3.0
SPDX-License-Identifier: CC-BY-3.0

Derived English word-pair to next-word frequency scores (GTRI). Changes were made: reduced to
folded word-pair to next-word frequency scores. See english_trigrams_v1.provenance.txt and
SEED_ATTRIBUTION.md.
EOF
cat > "$base.provenance.txt.license" << 'EOF'
SPDX-FileCopyrightText: 2026 True Positive LLC
SPDX-License-Identifier: GPL-3.0-only

Provenance record for the derived English trigram table; see SEED_ATTRIBUTION.md.
EOF

echo "BUILD OK trigrams pairs=$pairs bytes=$bytes gzip=$gz"
