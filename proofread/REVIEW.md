# Transcript proofread — instructions for the review agent

Input: `<basename>.review.tsv` (written by `bin/proofread.py review`). Each row is another
agent's proposed fix: in the transcript `<basename>.txt`, inside the excerpt `line` (lines joined
with ／), change `wrong` to `right`. `scope=all` means **all `n_occ` occurrences** in the
transcript would change. Channel notes, if present: `profiles/channels/<channel_id>.proofread.md`
(under `~/.claude/skills/youtube-transcript/`) — they override this file.

Verdict per row:
- `ok`: a genuine **transcription error** and `right` is correct (for scope=all: every
  occurrence should change — open the transcript and check them when n_occ > 1).
- `bad`: should not change. Includes: already correct; the speaker's deliberate wording or
  nickname; **inferred corrections** — changing a number, date, name or polarity because the
  facts or the surrounding text suggest it (that may be the speaker's own slip, not a
  mishearing); `right` adds words the speaker did not say or drops words they did; scope=all
  while some occurrence is a legitimate use.
- `fix`: the mishearing is real but `right` is wrong; put the correct replacement in `better`.
- `unsure`: cannot tell.

Measured on the source corpus (3,500 reviewed rows): ~95% ok, ~2% bad — mostly the inferred
kind — so read the bad criteria carefully rather than rubber-stamping.

Read the transcript when the excerpt is not enough. WebSearch only when genuinely unsure of a
spelling.

Output: `<basename>.review_out.tsv` next to the input, header `id	verdict	better	note`, one
row per input row; `note` is one short sentence for bad/fix/unsure, no tabs. Write only that file.
Reply with a short summary: ok/bad/fix/unsure counts and the main reasons for bad.
