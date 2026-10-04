#!/usr/bin/env bash
# Regression tests for the post-Whisper Python steps: bin/cleanup.py, bin/s2tw_lines.py, bin/proofread.py.
# No network, no model; s2tw cases are skipped when opencc is not installed.
set -uo pipefail
SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
B="$SKILL_DIR/bin"; T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0; SKIP=0
check() {  # name expected actual
  if [ "$2" = "$3" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); printf '✗ %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fi
}

# cleanup: hallucination lines (both scripts), CJK loop squeeze, ASCII repeats untouched, front matter kept
in=$'---\ntitle: x\n---\n正文\n字幕志愿者 杨茜茜\n優優獨播劇場——YoYo Television Series Exclusive\n请不吝点赞 订阅 转发 打赏支持明镜与点点栏目\n阿阿阿阿阿阿阿阿阿阿阿阿\nFairy33333333333333\n'
exp=$'---\ntitle: x\n---\n正文\n阿阿阿阿阿阿\nFairy33333333333333\n'
check "cleanup txt" "$exp" "$(printf '%s' "$in" | python3 "$B/cleanup.py" txt)"$'\n'
check "cleanup --drop" "保留" "$(printf '刪我\n保留' | python3 "$B/cleanup.py" txt --drop '^刪我$')"
srt=$'1\n00:00:00,000 --> 00:00:01,000\n正文\n\n2\n00:00:01,000 --> 00:00:02,000\n字幕志願者 某某\n'
check "cleanup srt drops cue" $'1\n00:00:00,000 --> 00:00:01,000\n正文' "$(printf '%s' "$srt" | python3 "$B/cleanup.py" srt)"

# s2tw_lines: converts Simplified lines only, keeps 台, leaves Traditional lines alone
if command -v opencc >/dev/null 2>&1; then
  check "s2tw simplified line" "我們這個台積電的帳戶" "$(printf '我们这个台积电的账户' | python3 "$B/s2tw_lines.py" 2>/dev/null)"
  check "s2tw traditional untouched" "台股只是了解" "$(printf '台股只是了解' | python3 "$B/s2tw_lines.py" 2>/dev/null)"
else SKIP=$((SKIP+2)); fi

# proofread: review extraction + apply (scope all / one / review-bad / ASCII substring guard / srt / log)
cd "$T"
printf -- '---\nvideo_id: abc\nchannel_id: UCtest\n---\n\n今天講回答的財報\n大家都在看回答\nAPPLE跟AP5不一樣\n福利效果很強\n' > t.txt
printf '1\n00:00:00,000 --> 00:00:01,000\n今天講回答的財報\n\n2\n00:00:01,000 --> 00:00:02,000\n大家都在看回答\n' > t.srt
printf 'grade\twrong\tright\tconfidence\tscope\tcontext\treason\nA\t回答\t輝達\thigh\tall\t今天講回答的財報\tNvidia\nA\tAP5\tAI5\tmed\tone\tAPPLE跟AP5不一樣\tchip\nB\t福利效果\t複利效果\thigh\tone\t福利效果很強\tcompounding\n' > t.proofread.tsv
check "review rows" "2 rows need review: t.review.tsv" "$(python3 "$B/proofread.py" review t.txt)"
check "apply refuses without review" "1" "$(python3 "$B/proofread.py" apply t.txt >/dev/null 2>&1; echo $?)"
printf 'id\tverdict\tbetter\tnote\n1\tok\t\t\n2\tbad\t\tinferred\n' > t.review_out.tsv
PROOFREAD_CORRECTIONS_LOG="$T/log" python3 "$B/proofread.py" apply t.txt >/dev/null
check "apply body" $'今天講輝達的財報\n大家都在看輝達\nAPPLE跟AP5不一樣\n複利效果很強' "$(sed -n '7,10p' t.txt)"
check "apply front matter" "proofread: 2 fixes applied (LLM proofread + review; see t.fixes.tsv)" "$(grep '^proofread:' t.txt)"
check "apply srt" "2" "$(grep -c 輝達 t.srt)"
check "intermediates removed" "t.fixes.tsv t.srt t.txt" "$(ls t.* | tr "\n" " " | sed "s/ $//")"
check "corrections logged" "2" "$(grep -c $'\tlogged\tabc\tUCtest\t' "$T/log")"
check "fixes status" "applied:2 skipped:review-bad applied:1" "$(cut -f8 t.fixes.tsv | tail -3 | tr '\n' ' ' | sed 's/ $//')"

echo "── $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" -eq 0 ]
