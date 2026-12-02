---
name: youtube-transcript
description: Transcribe YouTube videos locally with Whisper into agent-ready transcripts — no captions, no cloud. Per-channel/domain vocabulary memory makes it more accurate every time the user corrects a term. Use when given a YouTube URL to transcribe, process, summarize, or sync into a knowledge base.
---

# youtube-transcript — a local transcription layer that gets more accurate with use

## Why this exists (vs. off-the-shelf tools)

Off-the-shelf tools solve "video → text". This solves "**the most valuable tokens in the text are wrong, and wrong the same way every time**". A transcript's value concentrates in a few dozen rare tokens — tickers, names, prices, dates — which is exactly where ASR fails. Three differentiators (market gap verified 2026-07):

1. **Whisper is always the path** — existing tools are caption-first, and captions are empirically the inferior tier.
2. **Vocabulary memory loop** — per-channel/domain terms feed Whisper's initial_prompt; correction rules post-process the output. Correct a term once, it stays correct.
3. **Provenance** — every transcript header records the model and ruleset version that produced it; ambiguous tokens get flagged, never guessed.

The transcription mechanics themselves are commodity — **do not invest further engineering there**. If diarization or multi-platform support is ever needed, adopt an existing tool as the backend; the memory layer's interface doesn't change.

## Usage

```bash
bin/yt-transcribe.sh "<youtube-url>" [outdir]
# outdir defaults: ./sources/_inbox (if it exists) > cwd; or set YT_SYNC_OUTDIR
```

**Non-YouTube audio** (podcast RSS enclosure, any direct media URL) works — yt-dlp accepts it —
but it cannot supply the metadata, so the caller must:

```bash
YT_CHANNEL_ID=podcast-gooaye \
YT_CHANNEL_NAME="Gooaye 股癌" \
YT_UPLOAD_DATE=20260905 \
YT_TITLE="EP694 …" \
  bin/yt-transcribe.sh "<audio-url>" <outdir>
```

`YT_CHANNEL_ID` is **required** for these sources and the run is refused without it. It keys the
profile and glossary layers, and yt-dlp returns `NA` for them — so running without it would file
this source, and every future non-YouTube source, under one shared `NA` scope, making one
podcast's rules rewrite another's transcript. Pick a key that cannot collide with a YouTube
channel id (`UC…`); it becomes a filename, so `A-Za-z0-9 . _ -` only.

The other three are optional and each falls back to yt-dlp's value. `YT_UPLOAD_DATE` matters for
podcasts: yt-dlp reports the **CDN object's mtime**, not the publication date — measured 7 days
off on a re-encoded mp3 — so pass the RSS `<pubDate>`. When any override is used the header
records `metadata_source: caller-supplied (…)`, so a transcript never hides where its metadata
came from.

Outputs `<date>-<slug>.txt` (YAML header + corrected transcript) and a matching `.srt` (timestamps, for citing back to audio).
Pipeline: yt-dlp download → profile resolution (default → channel → domain) → Whisper (terms in prompt) → [`ZH_S2TW=1` channels: `bin/s2tw_lines.py`, Simplified lines → Taiwan Traditional glyphs] → layered glossary post-process → `bin/cleanup.py` (Whisper hallucination lines, CJK decoding loops) → output.

## LLM proofread (after transcription, before notes)

Whisper + glossary still leaves errors the rules cannot catch — measured on a 700-episode Mandarin
corpus: ~6–7 per 1,000 chars after rules only, ~3.6 after three agent proofread passes. Every
transcript that feeds notes gets one proofread pass:

```bash
# 1. one agent per transcript, instructions: proofread/INSTRUCTIONS.md  → <base>.proofread.tsv
bin/proofread.py review <base>.txt   # med / scope=all rows → <base>.review.tsv (none → skip step 2)
# 2. one review agent, instructions: proofread/REVIEW.md               → <base>.review_out.tsv
bin/proofread.py apply <base>.txt    # edits .txt/.srt, writes <base>.fixes.tsv, logs to corrections.log
```

Agents only write TSVs; `proofread.py` is the only writer of the transcript, and it records every
applied fix (`<base>.fixes.tsv`, a `proofread:` header line, `logged` rows in corrections.log so
repeat errors reach the promotion threshold). Channel-specific do's and don'ts (host name,
deliberate nicknames, script) live in `profiles/channels/<channel_id>.proofread.md` (gitignored).
Use Opus-class agents: the hard residue is real words that are wrong in context.

When the text alone can't settle a number, name, or homophone, don't guess from context. Run
`bin/relisten.py <preset> items.tsv` (preset = `profiles/channels/<preset>.relisten.json`, local): it cuts ±10 s of audio and re-transcribes it with
large-v3 and turbo. Fix the text when the two models agree, or when large-v3 fits the context and facts.
If both match the original, the speaker said it, so keep it. Anything else goes to a human to listen.
`proofread.py apply` can't be rerun, so apply relisten fixes by a direct edit and log them to fixes.tsv and corrections.log.

One-time install: `./install.sh` (or manually: `brew install yt-dlp ffmpeg whisper-cpp`, then download the model to `~/.whisper/ggml-large-v3-turbo.bin`).

## Memory architecture

```
profiles/                 # vocabulary memory (feeds Whisper initial_prompt, ~224-token cap)
  default.conf            # BASE_PROMPT
  domains/<d>.conf        # DOMAIN_TERMS
  channels/<id>.conf      # CHANNEL_TERMS + DOMAIN declaration; auto-stubbed for new channels
                          #   also CARRY_INITIAL_PROMPT=1 — re-prepend the prompt to every
                          #   window. Whisper feeds --prompt to the first one only and then
                          #   uses previous text as context, so a prompt that steers script or
                          #   vocabulary decays over a long recording (measured: a 51-min
                          #   Mandarin podcast drifted Traditional→Simplified halfway through;
                          #   with the flag, zero drift, same runtime). Off unless asked for.
memory/
  corrections.log         # append-only event log (RECORD layer: write freely, errors are harmless)
  glossary/global.sed     # correction rules (BEHAVIOR layer: changes all future output — gated)
  glossary/global.local.sed        # your overlay (gitignored), applied after the public file
  glossary/domains/<d>.sed
  glossary/domains/<d>.local.sed   # your overlay (gitignored)
  glossary/channels/<id>.sed       # channel scope is local-only by nature
tests/golden.tsv          # promotion = test: every rule ships with its evidence sentence
tests/golden.local.tsv    # same, for local-overlay and channel rules (gitignored)
tests/run_script_tests.sh # script-level regression: stubs yt-dlp/ffmpeg/whisper, diffs whole
tests/fixtures/script/    #   outputs against recorded fixtures. Run it before AND after
                          #   touching bin/; `--record` re-bases from a known-good script.
tests/run_proofread_tests.sh # cleanup.py / s2tw_lines.py / proofread.py regression (no network)
```

Channel profiles, channel glossaries, corrections.log, and all `.local.sed` overlays are **gitignored** — they stay on your machine, and `git pull` never conflicts. Public domain glossaries are a shared seed; **nothing about your setup depends on upstream accepting anything**.

**Scope principle: promote to the narrowest scope where the fix is unambiguous.** The narrower the scope, the more aggressive you may be — `musk→Musk` is dangerous globally (the fragrance) but safe on a channel that covers Tesla weekly. Global should be almost permanently empty.

## Agent duties at sync time (the core of the engineering loop)

When processing a transcript into notes:

1. **Contextual correction**: fix mishearings the glossary can't safely catch (`sequel→SQL`-type real-word collisions) in the notes; annotate inferred fixes (e.g. tickers) with the basis of inference.
2. **Log it**: append every correction to `memory/corrections.log` (TSV format in file header). The user's natural corrections in conversation ("that's X, not Y") count too — **correction is training**.
3. **Check promotion**: the same `wrong→right` in **≥2 distinct videos**, unambiguous at some scope → add the sed rule at that scope's **`.local.sed` overlay** (immediate effect, clean `git pull`) + add the evidence sentence to `tests/golden.local.tsv` + run `tests/run_tests.sh` all-green. New proper nouns promote into profile terms the same way. **Optionally** upstream domain/global rules: open a PR moving the rule + its golden tests into the public files; once merged, delete the local copy. Contribution is purely optional — local overlays are fully functional forever.
4. **Never-promote list**: mishearings that are high-frequency normal words (having, like, …) get logged as `context-only` and stay in the contextual layer forever.

Rule: **an LLM's single guess never writes to the behavior layer.** Promotion = evidence (≥2 videos) + test + git commit, all three.

## Quality discipline (for downstream notes)

- Transcripts are AI-transcribed; notes must state "original audio is authoritative". Ambiguous tickers/names/prices get `[UNSOURCED]`, never a plausible guess.
- Summaries must paraphrase and condense — no bulk copying (copyright).
- Transcript file = Whisper output + mechanical fixes + recorded proofread fixes (`<base>.fixes.tsv`); notes = fully corrected canon. When in doubt, use the .srt timestamps to check the original audio.
- Knowledge-base-specific rules (note formats, prediction ledgers, …) belong to each repo's own instructions, not here.

## Health check (monthly, or on request)

1. **KPI — corrections per video at sync time** (count from the log): falling = memory is learning; flat = mostly one-off noise, fine; rising = a rule may have gone bad, check git history.
2. Log entries stuck >3 months below the promotion threshold → archive with a note.
3. Spot-check recent transcript headers: does glossary_version match git?
4. Prompt length: any profile combination over 900 chars needs trimming (Whisper truncates silently).

## Known limits

- Audio only, no frames (theses and numbers live in the audio track). If visuals are ever needed, adopt a multimodal tool — don't build.
- Quality verified on English single-speaker content (2026-07: 32-min video in ~3 min on an M3 Pro). Other languages/multi-speaker untested; `-l auto` should handle language detection.
- BSD sed (macOS): word boundaries are `[[:<:]]`/`[[:>:]]`, not `\b`.
- yt-dlp blocked → `yt-dlp -U`; if needed `--cookies-from-browser chrome`.
- whisper-cli not found → override with `WHISPER_BIN=`; model path with `WHISPER_MODEL=`.

## Maintainer notes

- Upstream PRs are reviewed best-effort; nothing blocks on review (contributors' rules already work from their local overlays).
- Trigger: when the first external PR arrives, add CI that machine-checks it — touches only `memory/glossary/{global,domains/*}.sed` + `tests/golden.tsv`, every new rule has ≥1 positive and ≥1 negative golden test, BSD sed syntax valid, full test suite green. Review then reduces to a 30-second malicious-pattern skim.
