#!/usr/bin/env bash
# Script-level regression tests for bin/yt-transcribe.sh.
#
# golden.tsv covers the sed layer; this covers the script around it — metadata resolution,
# profile/glossary layering, the header, and the channel-key guard. It stubs yt-dlp, ffmpeg
# and whisper-cli on PATH, so it needs no network, no audio and no model, and runs instantly.
#
#   tests/run_script_tests.sh            # check current script against recorded fixtures
#   SCRIPT_UNDER_TEST=bin/x.sh \
#     tests/run_script_tests.sh --record # re-record fixtures from a known-good script
#
# Fixtures are recorded from the real local profiles/ and memory/, so a scenario whose
# channel profile does not exist on this machine is skipped, not failed.
set -uo pipefail
SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${SCRIPT_UNDER_TEST:-$SKILL_DIR/bin/yt-transcribe.sh}"
FIXDIR="$SKILL_DIR/tests/fixtures/script"
RECORD=0; [ "${1:-}" = "--record" ] && RECORD=1
PASS=0; FAIL=0; SKIP=0

# The one line that legitimately moves between runs (it records the engine's git HEAD).
normalize() { sed 's/^glossary_version: [0-9a-f]*/glossary_version: <HASH>/'; }

# Transcript the stubbed whisper "produces" — seeded with forms the real channel
# glossaries are known to rewrite, so a broken glossary layer shows up as a diff.
STUB_TEXT='美头军今天聊 Astropic 和 Sailor 的事情。
大飞农数据出来了,詹姆奈也发布了。
Nothing else here.'

make_stubs() {
  local dir="$1"; mkdir -p "$dir"
  cat > "$dir/yt-dlp" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do [ "$a" = "--print" ] && { printf '%s\n' "$STUB_META"; exit 0; }; done
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && : > "${out/\%(ext)s/wav}"
exit 0
EOF
  cat > "$dir/ffmpeg" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  cat > "$dir/whisper-cli" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$WHISPER_ARGV_LOG"
of=""; prev=""
for a in "$@"; do [ "$prev" = "-of" ] && of="$a"; prev="$a"; done
printf '%s\n' "$STUB_TEXT" > "$of.txt"
printf '1\n00:00:00,000 --> 00:00:05,000\n%s\n' "$STUB_TEXT" > "$of.srt"
exit 0
EOF
  chmod +x "$dir"/yt-dlp "$dir"/ffmpeg "$dir"/whisper-cli
}

# run_case <name> <meta> <url> [env assignments…]
run_case() {
  local name="$1" meta="$2" url="$3"; shift 3
  local work; work="$(mktemp -d)"
  make_stubs "$work/bin"
  : > "$work/model.bin"   # the script checks the model exists before doing anything
  local out rc
  out="$(cd "$work" && env PATH="$work/bin:$PATH" STUB_META="$meta" STUB_TEXT="$STUB_TEXT" \
          WHISPER_MODEL="$work/model.bin" WHISPER_ARGV_LOG="$work/argv" "$@" \
          bash "$SCRIPT" "$url" "$work/out" 2>&1)"; rc=$?
  LAST_ARGV="$(cat "$work/argv" 2>/dev/null)"
  LAST_RC=$rc; LAST_OUT="$out"; LAST_WORK="$work"
  LAST_TXT="$(ls "$work/out"/*.txt 2>/dev/null | head -1)"
}

# --- Scenarios that MUST NOT change: every channel this machine has a profile for ---
# Discovered, not hardcoded: the tracked test must not encode anyone's viewing history
# (that is why profiles/channels/ is gitignored), and discovery covers new channels for free.
shopt -s nullglob
for conf in "$SKILL_DIR"/profiles/channels/*.conf; do
  chan="$(basename "$conf" .conf)"
  [ "$chan" = "_example" ] && continue
  name="$chan"; vid="vid-$chan"
  run_case "$name" "$vid|$chan|Channel Under Test|20260913|Title Under Test" \
           "https://www.youtube.com/watch?v=$vid"
  if [ "$LAST_RC" != 0 ] || [ -z "$LAST_TXT" ]; then
    echo "✗ $name — exit $LAST_RC, no transcript produced"; echo "$LAST_OUT" | sed 's/^/    /'
    FAIL=$((FAIL+1)); rm -rf "$LAST_WORK"; continue
  fi
  fix="$FIXDIR/$name.txt"
  if [ "$RECORD" = 1 ]; then
    mkdir -p "$FIXDIR"; normalize < "$LAST_TXT" > "$fix"; echo "● recorded $name"
  elif [ ! -f "$fix" ]; then
    echo "⊘ $name — no fixture recorded, skipped"; SKIP=$((SKIP+1))
  elif normalize < "$LAST_TXT" | diff -q - "$fix" >/dev/null; then
    echo "✓ $name — output identical to fixture"; PASS=$((PASS+1))
  else
    echo "✗ $name — output differs from fixture:"
    normalize < "$LAST_TXT" | diff - "$fix" | sed 's/^/    /'
    FAIL=$((FAIL+1))
  fi
  rm -rf "$LAST_WORK"
done

[ "$RECORD" = 1 ] && { echo "── fixtures recorded"; exit 0; }

# --- Guard: no channel key must refuse, and must not create an NA scope -------------
run_case "na" "vidNA|NA|NA|20260905|EP694" "https://cdn.example.com/ep694.mp3"
if [ "$LAST_RC" = 0 ]; then
  echo "✗ na-guard — script accepted a run with no channel key (exit 0)"; FAIL=$((FAIL+1))
elif ! grep -q "YT_CHANNEL_ID" <<< "$LAST_OUT"; then
  echo "✗ na-guard — refused but the message does not name YT_CHANNEL_ID"; FAIL=$((FAIL+1))
elif [ -e "$SKILL_DIR/profiles/channels/NA.conf" ]; then
  echo "✗ na-guard — refused but still created profiles/channels/NA.conf"; FAIL=$((FAIL+1))
else
  echo "✓ na-guard — refused, named the fix, created no NA scope"; PASS=$((PASS+1))
fi
rm -rf "$LAST_WORK"

# --- Override: caller-supplied key/date/title are honoured and recorded -------------
KEY="_script_test_channel"
rm -f "$SKILL_DIR/profiles/channels/$KEY.conf"
run_case "override" "vidNA|NA|NA|20260912|NA" "https://cdn.example.com/ep694.mp3" \
  YT_CHANNEL_ID="$KEY" YT_CHANNEL_NAME="Test Podcast" YT_UPLOAD_DATE=20260905 YT_TITLE="EP694 Test"
errs=""
[ "$LAST_RC" = 0 ] || errs="$errs exit=$LAST_RC"
[ -n "$LAST_TXT" ] || errs="$errs no-output"
if [ -n "$LAST_TXT" ]; then
  [ "$(basename "$LAST_TXT")" = "2026-09-05-ep694-test.txt" ] || errs="$errs filename=$(basename "$LAST_TXT")"
  grep -q "^channel_id: $KEY$"                  "$LAST_TXT" || errs="$errs channel_id"
  grep -q "^upload_date: 2026-09-05$"           "$LAST_TXT" || errs="$errs upload_date"
  grep -q "^channel: Test Podcast$"             "$LAST_TXT" || errs="$errs channel"
  grep -q "^metadata_source: caller-supplied "  "$LAST_TXT" || errs="$errs metadata_source"
fi
[ -f "$SKILL_DIR/profiles/channels/$KEY.conf" ] || errs="$errs no-stub-conf"
if [ -z "$errs" ]; then
  echo "✓ override — key/date/title honoured, provenance recorded, stub filed under the key"
  PASS=$((PASS+1))
else
  echo "✗ override —$errs"; echo "$LAST_OUT" | sed 's/^/    /'; FAIL=$((FAIL+1))
fi
rm -f "$SKILL_DIR/profiles/channels/$KEY.conf"; rm -rf "$LAST_WORK"

# --- Guard: a key with path syntax must be refused ----------------------------------
run_case "traversal" "vidNA|NA|NA|20260905|EP694" "https://cdn.example.com/ep694.mp3" \
  YT_CHANNEL_ID="../../etc/evil"
if [ "$LAST_RC" != 0 ] && grep -qi "invalid channel key" <<< "$LAST_OUT"; then
  echo "✓ key-validation — refused a key containing path syntax"; PASS=$((PASS+1))
else
  echo "✗ key-validation — accepted '../../etc/evil' (exit $LAST_RC)"; FAIL=$((FAIL+1))
fi
rm -rf "$LAST_WORK"

# --- CARRY_INITIAL_PROMPT reaches whisper only when a profile asks for it ---------
# It changes decoding, so "off by default" has to be enforced, not assumed.
KEY2="_script_test_carry"
CONF="$SKILL_DIR/profiles/channels/$KEY2.conf"
printf 'CHANNEL_TERMS=""\n' > "$CONF"
run_case "carry-off" "v|$KEY2|C|20260101|T" "https://www.youtube.com/watch?v=v"
OFF="$LAST_ARGV"; OFF_TXT="$LAST_TXT"; OFF_HDR=0
[ -n "$OFF_TXT" ] && grep -q "^whisper_opts:" "$OFF_TXT" && OFF_HDR=1
rm -rf "$LAST_WORK"
printf 'CHANNEL_TERMS=""\nCARRY_INITIAL_PROMPT=1\n' > "$CONF"
run_case "carry-on" "v|$KEY2|C|20260101|T" "https://www.youtube.com/watch?v=v"
ON="$LAST_ARGV"; ON_HDR=0
[ -n "$LAST_TXT" ] && grep -q "^whisper_opts: --carry-initial-prompt$" "$LAST_TXT" && ON_HDR=1
rm -rf "$LAST_WORK"; rm -f "$CONF"
if grep -q -- "--carry-initial-prompt" <<< "$OFF"; then
  echo "✗ carry-flag — passed to whisper although no profile asked for it"; FAIL=$((FAIL+1))
elif ! grep -q -- "--carry-initial-prompt" <<< "$ON"; then
  echo "✗ carry-flag — profile set it but whisper never received it"; FAIL=$((FAIL+1))
elif [ "$OFF_HDR" != 0 ] || [ "$ON_HDR" != 1 ]; then
  echo "✗ carry-flag — header does not record it honestly (off=$OFF_HDR on=$ON_HDR)"; FAIL=$((FAIL+1))
else
  echo "✓ carry-flag — off by default, on when the profile asks, recorded in the header"
  PASS=$((PASS+1))
fi

echo "── $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" -eq 0 ]
