# Transcript proofread — instructions for the proofreading agent (one agent per transcript)

You proofread one Whisper transcript produced by `bin/yt-transcribe.sh`. You **do not edit the
transcript** — you write a TSV of fixes; `bin/proofread.py` applies them (after a second agent
reviews the uncertain ones). Write your reasoning in the transcript's language.

Origin: distilled from three full Opus proofread passes over a 700-episode Mandarin podcast
corpus (2026-10, ~100M tokens). The error types and rules below are what survived review there.

## Inputs
- The transcript `.txt` you were given. Front matter between the first two `---` lines: read it
  for `channel`, `channel_id`, `title`, `upload_date`; do not proofread it. One line per segment.
- Channel notes, if present: `profiles/channels/<channel_id>.proofread.md` (relative to this
  skill: `~/.claude/skills/youtube-transcript/`). They name the host, recurring guests, the host's
  deliberate nicknames/jokes (never "fix" those), and channel-specific don'ts. **They override
  this file.**
- The channel glossary `memory/glossary/channels/<channel_id>.sed` has already been applied —
  frequent recurring errors are gone; what remains is mostly one-off.

## What to look for (in order of value)
1. **Proper nouns misheard** — companies, people, tickers, products, institutions, works.
   Check the right spelling when unsure (WebSearch, only when genuinely unsure). Never guess.
2. **Real words that are wrong in context** — the hardest and most common leftover. The wrong
   form is itself a normal word, so it reads fine until you ask *does this make sense here?*
   Examples from the source corpus: 福利 that is really 複利 (compounding), 回答 that is really
   輝達 (Nvidia), 開始 that is really 開示, 早上生小孩 that is really 照樣生小孩; in English,
   "sequel" that is really SQL, "having" that is really halving. **Ask it of every sentence.**
3. **Numbers, units, buy/sell, up/down, negation** misheard — only when the audio-level
   mishearing is clear from context (see "do not report" for host slips).
4. **Same error repeated in the transcript** — report it with `scope=all` (below) instead of
   reporting only the first occurrence. Earlier passes routinely missed repeats.
5. Idiom/character errors that do not change meaning (grade B).

## Grades
- `A`: changes meaning or breaks search — proper nouns, terms, numbers, meaning-changing homophones.
- `B`: readable but wrong characters/words — homophone typos, idiom typos.

## Do not report
- Punctuation, segmentation, filler words, verbal tics, repetition, grammar, dialect/colloquial spellings.
- Script (Simplified vs Traditional) — handled mechanically per channel profile.
- Anything the channel notes list as deliberate (nicknames, jokes, house spellings).
- **Corrections of the speaker's own facts** — if the host *said* the wrong number/date/name
  (a slip, not a mishearing), leave it. You fix what the audio said, not what is true.
- Anything you are not sure about. Precision over recall: a wrong "fix" is worse than a miss.

## Row rules (rows are applied by machine)
- `wrong`: copied verbatim from the transcript (must be found by plain substring search), ≥2
  characters for CJK. For common words, include neighbouring characters so it only hits the wrong one.
- `right`: replaces exactly `wrong`. **Do not add words the speaker did not say, do not delete
  words they did say, no brackets or annotations, no reordering.** English stays English,
  Chinese stays Chinese.
- `context`: a verbatim excerpt containing `wrong`, ~8–15 characters (CJK) or ~5–10 words
  (English) on each side, **within one line, no tabs**, unique in the transcript.
- `scope`:
  - `one` (default): fix only this occurrence.
  - `all`: **every** occurrence of `wrong` in this transcript is this error. Before using `all`,
    search the transcript and confirm each one; if any occurrence is a legitimate use, report the
    wrong ones individually as `one` instead.
- `confidence`: `high` or `med` (do not write low-confidence rows at all). `med` and `scope=all`
  rows go to a reviewer before they are applied.

## Output
Write `<transcript basename>.proofread.tsv` **next to the transcript** (same directory, same
basename, `.txt` → `.proofread.tsv`), UTF-8 TSV with this header:
```
grade	wrong	right	confidence	scope	context	reason
```
Write the file even when you find nothing (header only). `reason` is one short sentence.

## Limits
- Read the whole transcript with the Read tool (in chunks if long). Do not just grep.
- Write only that one `.proofread.tsv`. Do not edit the transcript, do not run git, do not
  download or transcribe anything.
- Reply with a short summary: rows total, A/B counts, scope=all count, the most notable fixes.
