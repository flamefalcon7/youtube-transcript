#!/usr/bin/env bash
# youtube-transcript — transcribe YouTube videos locally into agent-ready transcripts.
# Generic core: domain knowledge lives in profiles/ and memory/, not here.
# Usage: yt-transcribe.sh <youtube-url> [outdir]
# Deps:  yt-dlp, ffmpeg, whisper-cli (brew install yt-dlp ffmpeg whisper-cpp)
#        Whisper model (default ~/.whisper/ggml-large-v3-turbo.bin)
# Non-YouTube audio (podcast RSS enclosure, any direct media URL) works too, but yt-dlp
# cannot supply the metadata then — the caller must, via YT_CHANNEL_ID (required; it keys
# the profile and glossary layers) and optionally YT_CHANNEL_NAME / YT_UPLOAD_DATE / YT_TITLE.
set -euo pipefail

URL="${1:?usage: yt-transcribe.sh <youtube-url> [outdir]}"

# --- Config -----------------------------------------------------------
SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WHISPER_MODEL="${WHISPER_MODEL:-$HOME/.whisper/ggml-large-v3-turbo.bin}"
WHISPER_BIN="${WHISPER_BIN:-whisper-cli}"
# Output dir: arg > $YT_SYNC_OUTDIR > ./sources/_inbox (if present, for knowledge-base repos) > cwd
if [ -n "${2:-}" ]; then OUTDIR="$2"
elif [ -n "${YT_SYNC_OUTDIR:-}" ]; then OUTDIR="$YT_SYNC_OUTDIR"
elif [ -d "$PWD/sources/_inbox" ]; then OUTDIR="$PWD/sources/_inbox"
else OUTDIR="$PWD"
fi
# ----------------------------------------------------------------------

for bin in yt-dlp ffmpeg "$WHISPER_BIN"; do
  command -v "$bin" >/dev/null 2>&1 || { echo "missing $bin — see SKILL.md for install" >&2; exit 1; }
done
[ -f "$WHISPER_MODEL" ] || { echo "model not found: ${WHISPER_MODEL} (see SKILL.md for download)" >&2; exit 1; }

mkdir -p "$OUTDIR"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

echo "→ fetching video metadata…"
META="$(yt-dlp --no-warnings --print '%(id)s|%(channel_id)s|%(channel)s|%(upload_date)s|%(title)s' "$URL" | head -1)"
VID="${META%%|*}";        REST="${META#*|}"
CHANNEL_ID="${REST%%|*}"; REST="${REST#*|}"
CHANNEL="${REST%%|*}";    REST="${REST#*|}"
UPDATE="${REST%%|*}"
TITLE="${REST#*|}"

# --- Caller-supplied metadata override ---------------------------------------------
# yt-dlp only knows YouTube. Fed a direct audio URL it returns NA for channel_id/channel,
# and its upload_date is the CDN object's mtime rather than the publication date (measured
# 7 days off on a re-encoded podcast mp3) — so for those sources the caller is the only one
# who knows. Every variable unset => byte-identical to the previous behaviour.
CHANNEL_ID="${YT_CHANNEL_ID:-$CHANNEL_ID}"
CHANNEL="${YT_CHANNEL_NAME:-$CHANNEL}"
UPDATE="${YT_UPLOAD_DATE:-$UPDATE}"
TITLE="${YT_TITLE:-$TITLE}"
OVERRIDDEN=""
for v in YT_CHANNEL_ID YT_CHANNEL_NAME YT_UPLOAD_DATE YT_TITLE; do
  [ -n "${!v:-}" ] && OVERRIDDEN="$OVERRIDDEN${OVERRIDDEN:+, }$v"
done

# The channel key names files under profiles/ and memory/glossary/. It must never be the
# literal NA: that would file this source — and every future non-YouTube source — under one
# shared "NA" scope, so one podcast's rules would rewrite another's transcript. The layered
# glossary is only sound if the narrowest scope really is one source. Refuse instead.
if [ -z "$CHANNEL_ID" ] || [ "$CHANNEL_ID" = "NA" ]; then
  {
    echo "no channel key: yt-dlp returned NA (not a YouTube URL?) and YT_CHANNEL_ID is unset."
    echo "  Profile and glossary are keyed by channel; running without a key would pool every"
    echo "  non-YouTube source into one shared \"NA\" scope. Name the source explicitly:"
    echo "    YT_CHANNEL_ID=podcast-<name> YT_UPLOAD_DATE=YYYYMMDD \\"
    echo "      $0 \"<audio-url>\" [outdir]"
  } >&2
  exit 1
fi
case "$CHANNEL_ID" in
  *[!A-Za-z0-9._-]*|*..*)
    echo "invalid channel key \"$CHANNEL_ID\" — it becomes a filename; allowed: A-Za-z0-9 . _ -" >&2
    exit 1 ;;
esac
case "$UPDATE" in
  [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;;
  *) echo "unusable upload date \"$UPDATE\" (want YYYYMMDD — set YT_UPLOAD_DATE; for podcasts" >&2
     echo "  take the RSS <pubDate>, never yt-dlp's upload_date)" >&2
     exit 1 ;;
esac
# -----------------------------------------------------------------------------------

ISO="${UPDATE:0:4}-${UPDATE:4:2}-${UPDATE:6:2}"
SLUG="$(echo "$TITLE" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed 's/^-//;s/-$//' | cut -c1-50)"
OUT="$OUTDIR/${ISO}-${SLUG:-$VID}.txt"

# --- Profile resolution: default → channel (may declare DOMAIN) → domain ---
BASE_PROMPT="Transcript of a spoken-word video."
DOMAIN=""; DOMAIN_TERMS=""; CHANNEL_TERMS=""; CARRY_INITIAL_PROMPT=""; ZH_S2TW=""
# shellcheck source=/dev/null
[ -f "$SKILL_DIR/profiles/default.conf" ] && . "$SKILL_DIR/profiles/default.conf"
CHAN_CONF="$SKILL_DIR/profiles/channels/$CHANNEL_ID.conf"
if [ -f "$CHAN_CONF" ]; then
  . "$CHAN_CONF"
else
  # New channel: auto-create a stub (zero questions asked); terms accrue via sync corrections.
  { echo "# ${CHANNEL} (auto-created $(date +%F))"
    echo "# DOMAIN=<domain>  # maps to profiles/domains/<domain>.conf — uncomment once known"
    echo "CHANNEL_TERMS=\"\""
  } > "$CHAN_CONF"
  echo "→ new channel — created profile stub: profiles/channels/$CHANNEL_ID.conf"
fi
[ -n "$DOMAIN" ] && [ -f "$SKILL_DIR/profiles/domains/$DOMAIN.conf" ] && . "$SKILL_DIR/profiles/domains/$DOMAIN.conf"

PROMPT="$BASE_PROMPT"
TERMS="$(echo "$DOMAIN_TERMS $CHANNEL_TERMS" | xargs || true)"
[ -n "$TERMS" ] && PROMPT="$BASE_PROMPT Terms: $TERMS."
if [ "${#PROMPT}" -gt 900 ]; then
  echo "⚠ prompt is ${#PROMPT} chars (Whisper initial_prompt caps at ~224 tokens) — trim profile terms or the tail gets silently truncated" >&2
fi

# Opt-in per profile: re-prepend the initial prompt to every decoding window. Whisper feeds
# --prompt to the first window only and then uses the previous text as context, so a prompt
# that steers script or vocabulary decays over a long recording. Measured on a 51-minute
# Mandarin podcast: without it the transcript drifted from Traditional to Simplified about
# halfway through (1110 Simplified chars); with it, 0 — same runtime. It changes decoding, so
# channels that do not need it must stay untouched: unset => the flag is never passed.
WHISPER_OPTS=()
[ -n "$CARRY_INITIAL_PROMPT" ] && WHISPER_OPTS+=(--carry-initial-prompt)

echo "→ downloading audio…"
# YouTube 403 對策 (2026-08-16):yt-dlp 預設挑到 android_vr client,其 googlevideo
# URL 有約半數機率在「第一個」請求就被回 403 Forbidden(同一支影片實測 6 次 3 敗,
# 且 metadata 一律正常 → 不是刪片/會員限定,也不是版本過舊)。改用 web_embedded /
# tv_embedded client 取 URL:同片 6/6 成功,10 支樣本(7 支原本會 403 + 3 支對照組)
# 全數成功。第 3 次退回 yt-dlp 預設 client,以防 embedded client 對某些影片不可用。
YT_PLAYER_CLIENTS="${YT_PLAYER_CLIENTS:-web_embedded,tv_embedded}"
DL_OK=0
for attempt in 1 2 3; do
  rm -f "$TMP"/audio.*
  if [ "$attempt" -lt 3 ]; then CLIENTS="$YT_PLAYER_CLIENTS"; else CLIENTS="default"; fi
  if yt-dlp --no-warnings --extractor-args "youtube:player_client=$CLIENTS" \
       -f bestaudio -x --audio-format wav \
       --postprocessor-args "-ar 16000 -ac 1" -o "$TMP/audio.%(ext)s" "$URL" >/dev/null; then
    DL_OK=1; break
  fi
  echo "  ⚠ audio download attempt $attempt/3 failed (client=$CLIENTS) — retrying in 5s" >&2
  sleep 5
done
[ "$DL_OK" = 1 ] || { echo "audio download failed after 3 attempts" >&2; exit 1; }

echo "→ transcribing ($(basename "$WHISPER_MODEL" .bin))…"
# ${arr[@]+…} guard: with set -u, bash 3.2 (macOS system bash) errors on an empty array.
"$WHISPER_BIN" -m "$WHISPER_MODEL" -f "$TMP/audio.wav" -l auto \
  ${WHISPER_OPTS[@]+"${WHISPER_OPTS[@]}"} \
  --prompt "$PROMPT" -otxt -osrt -of "$TMP/tx" >/dev/null 2>&1

# whisper.cpp occasionally splits a multibyte char across tokens and emits invalid UTF-8;
# macOS sed then dies with "illegal byte sequence" and set -e fails the whole episode.
# Drop only the broken bytes (they were garbage anyway); keep sed in the UTF-8 locale so
# the CJK glossary rules still match as characters.
for f in tx.txt tx.srt; do
  iconv -f UTF-8 -t UTF-8 -c "$TMP/$f" > "$TMP/$f.clean"
  mv "$TMP/$f.clean" "$TMP/$f"
done

# --- Opt-in per profile (ZH_S2TW=1): Simplified → Taiwan Traditional glyphs, line by line ---
# Whisper's Chinese has no script preference; even with a Traditional prompt some episodes come
# out partly Simplified. bin/s2tw_lines.py converts only lines that really contain Simplified
# characters (whole-file opencc over-converts Traditional text: 台→臺, 只→隻) and swaps glyphs only,
# never vocabulary. Runs before the glossary so the channel's (Traditional) rules can match.
if [ -n "$ZH_S2TW" ]; then
  if command -v opencc >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    for f in tx.txt tx.srt; do
      python3 "$SKILL_DIR/bin/s2tw_lines.py" < "$TMP/$f" > "$TMP/$f.new" 2>/dev/null && mv "$TMP/$f.new" "$TMP/$f"
    done
  else
    echo "⚠ ZH_S2TW is set but opencc/python3 is missing — script conversion skipped (brew install opencc)" >&2
  fi
fi

# --- Post-process: layered glossaries (global → domain → channel; narrow last, may override) ---
# Each public scope has a gitignored .local.sed overlay: promotions land there first so the
# clone stays clean against origin; contributing upstream via PR is optional.
NCORR=0
GLOSSARIES=("$SKILL_DIR/memory/glossary/global.sed" "$SKILL_DIR/memory/glossary/global.local.sed")
[ -n "$DOMAIN" ] && GLOSSARIES+=("$SKILL_DIR/memory/glossary/domains/$DOMAIN.sed" "$SKILL_DIR/memory/glossary/domains/$DOMAIN.local.sed")
GLOSSARIES+=("$SKILL_DIR/memory/glossary/channels/$CHANNEL_ID.sed")
for g in "${GLOSSARIES[@]}"; do
  [ -f "$g" ] || continue
  for f in tx.txt tx.srt; do
    sed -f "$g" "$TMP/$f" > "$TMP/$f.new"
    if [ "$f" = "tx.txt" ]; then
      n="$(diff "$TMP/$f" "$TMP/$f.new" | grep -c '^<' || true)"
      NCORR=$((NCORR + n))
    fi
    mv "$TMP/$f.new" "$TMP/$f"
  done
done
echo "→ glossary post-process: $NCORR lines corrected (scope: global$( [ -n "$DOMAIN" ] && echo "+$DOMAIN")+channel)"

# --- Hallucination / loop cleanup (every channel; see bin/cleanup.py) ---
if command -v python3 >/dev/null 2>&1; then
  for ext in txt srt; do
    python3 "$SKILL_DIR/bin/cleanup.py" "$ext" < "$TMP/tx.$ext" > "$TMP/tx.$ext.new" && mv "$TMP/tx.$ext.new" "$TMP/tx.$ext"
  done
else
  echo "⚠ python3 missing — hallucination cleanup skipped" >&2
fi

GLOSSARY_VER="$(git -C "$SKILL_DIR" rev-parse --short HEAD 2>/dev/null || echo uncommitted)"

{
  echo "---"
  echo "url: $URL"
  echo "video_id: $VID"
  echo "channel: $CHANNEL"
  echo "channel_id: $CHANNEL_ID"
  echo "title: $TITLE"
  echo "upload_date: $ISO"
  if [ -n "$OVERRIDDEN" ]; then echo "metadata_source: caller-supplied ($OVERRIDDEN)"; fi
  echo "transcript_source: whisper $(basename "$WHISPER_MODEL" .bin) (AI transcription — original audio is authoritative)"
  echo "profile: default$( [ -n "$DOMAIN" ] && echo "+$DOMAIN")+channel"
  if [ -n "$CARRY_INITIAL_PROMPT" ]; then echo "whisper_opts: --carry-initial-prompt"; fi
  echo "glossary_version: ${GLOSSARY_VER} (${NCORR} lines corrected)"
  echo "---"
  echo
  cat "$TMP/tx.txt"
} > "$OUT"
cp "$TMP/tx.srt" "${OUT%.txt}.srt"

echo "✓ done: $OUT"
echo "  timestamped: ${OUT%.txt}.srt (for citing back to audio positions)"
echo "  next: have your agent process it; log corrections per SKILL.md into memory/corrections.log."
