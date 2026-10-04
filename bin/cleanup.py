#!/usr/bin/env python3
"""Whisper hallucination / loop cleanup (stdin → stdout). Last step of yt-transcribe.sh, every channel.

1. Drop known hallucination lines — Whisper training-data credits that it emits over silence
   (verified on the 股癌 corpus: they only ever appear at episode ends, never as real speech).
   Matched on the whole line with spaces removed, Traditional and Simplified forms.
2. Squeeze a CJK unit (1–12 chars) repeated more than 8 times in a row down to 6 — laughter or
   filler stretched into a decoding loop (measured: 202 「阿」 on one line). Units without any
   CJK character are left alone (digits, English listener IDs like Fairy33333333333).
txt: line by line, front matter (first --- block) untouched.
srt: per cue; a cue whose every text line matches rule 1 is dropped (no renumbering —
players don't care).

Usage:  cleanup.py <txt|srt> [--drop REGEX ...] < in > out
        --drop adds caller-specific whole-line patterns (e.g. one episode's loop).
Importable: clean(text, ext, extra_drop=()) -> str
"""
import re
import sys

DROP_LINE = re.compile(
    r"^(字幕志[願愿]者.*"
    r"|[優优][優优][獨独]播[劇剧][場场].*"
    r"|[請请]不吝[點点][贊赞讚].*[點点][點点][欄栏]目)$"
)
LOOP = re.compile(r"(.{1,12}?)\1{8,}")
CJK = re.compile(r"[぀-鿿]")


def _dropper(extra_drop):
    extra = [re.compile(p) for p in extra_drop]

    def drop(line):
        t = line.strip()
        return bool(DROP_LINE.match(t.replace(" ", ""))) or any(p.match(t) for p in extra)

    return drop


def squeeze(line):
    return LOOP.sub(lambda m: m.group(1) * 6 if CJK.search(m.group(1)) else m.group(0), line)


def clean(src, ext, extra_drop=()):
    drop = _dropper(extra_drop)
    if ext == "srt":
        out = []
        for c in re.split(r"\n\s*\n", src.strip("\n")):
            parts = c.split("\n")
            body = parts[2:] if len(parts) >= 3 else []
            if body and all(drop(b) for b in body):
                continue
            out.append("\n".join(parts[:2] + [squeeze(b) for b in body]))
        return "\n\n".join(out) + "\n"
    lines = src.split("\n")
    end = 0
    if lines and lines[0] == "---":
        end = next((i for i in range(1, len(lines)) if lines[i] == "---"), 0) + 1
    return "\n".join(lines[:end] + [squeeze(l) for l in lines[end:] if not drop(l)])


def main():
    args = sys.argv[1:]
    if not args or args[0] not in ("txt", "srt"):
        sys.exit("usage: cleanup.py <txt|srt> [--drop REGEX ...] < in > out")
    ext, extra = args[0], []
    rest = args[1:]
    while rest:
        if rest[0] != "--drop" or len(rest) < 2:
            sys.exit("usage: cleanup.py <txt|srt> [--drop REGEX ...] < in > out")
        extra.append(rest[1]); rest = rest[2:]
    sys.stdout.write(clean(sys.stdin.read(), ext, extra))


if __name__ == "__main__":
    main()
