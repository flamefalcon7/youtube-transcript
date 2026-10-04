#!/usr/bin/env python3
"""LLM proofread plumbing for one transcript (agents write TSVs; this script is the only writer
of the transcript). Flow, for <base>.txt (+ <base>.srt):

  1. proofread agent (proofread/INSTRUCTIONS.md)  → <base>.proofread.tsv
  2. proofread.py review <base>.txt               → <base>.review.tsv  (only med or scope=all rows;
                                                     no file when there are none)
  3. review agent (proofread/REVIEW.md)            → <base>.review_out.tsv
  4. proofread.py apply <base>.txt                 → edits <base>.txt/.srt in place, writes
                                                     <base>.fixes.tsv (what was applied and why),
                                                     removes the three intermediate TSVs, adds a
                                                     `proofread:` front-matter line, and logs each
                                                     applied fix to memory/corrections.log
                                                     (event `logged`, so the promotion loop sees it)

Accepted rows: confidence=high and scope=one directly; med or scope=all only with review verdict
ok (or fix, using `better`). Anything else is kept in fixes.tsv with status `skipped:<why>`.
Options: apply --no-log (skip corrections.log, e.g. a corpus that keeps its own patch records).
"""
import csv
import datetime
import os
import re
import sys

SKILL_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
LOG = os.environ.get("PROOFREAD_CORRECTIONS_LOG") or os.path.join(SKILL_DIR, "memory", "corrections.log")
PF = ["grade", "wrong", "right", "confidence", "scope", "context", "reason"]


def rd(p):
    with open(p, encoding="utf-8") as fh:
        return list(csv.DictReader(fh, delimiter="\t", quoting=csv.QUOTE_NONE))


def wr(p, fields, rows):
    with open(p, "w", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=fields, delimiter="\t", lineterminator="\n",
                           quoting=csv.QUOTE_NONE, quotechar=None, escapechar="\\", extrasaction="ignore")
        w.writeheader(); w.writerows(rows)


def split_fm(text):
    """(front matter incl. closing ---\\n, body)"""
    if text.startswith("---\n"):
        k = text.find("\n---\n", 4)
        if k >= 0:
            return text[:k + 5], text[k + 5:]
    return "", text


def norm(r):
    r = {k: (v or "").strip() for k, v in r.items() if k}
    r["scope"] = r.get("scope") or "one"
    return r


def is_word(c):
    return c.isascii() and c.isalnum()


def occurrences(text, w):
    """Positions of w, skipping ASCII-substring hits (e.g. 'AP' inside 'APPLE')."""
    out = []
    for m in re.finditer(re.escape(w), text):
        s, e = m.start(), m.end()
        if is_word(w[0]) and s > 0 and is_word(text[s - 1]): continue
        if is_word(w[-1]) and e < len(text) and is_word(text[e]): continue
        out.append(s)
    return out


def replace_at(text, positions, w, rt):
    for s in sorted(positions, reverse=True):
        text = text[:s] + rt + text[s + len(w):]
    return text


def apply_row(body, r):
    """Return (new_body, n_changed)."""
    w, rt = r["wrong"], r["right"]
    if r["scope"] == "all":
        pos = occurrences(body, w)
        return replace_at(body, pos, w, rt), len(pos)
    ctx = r["context"]
    if ctx and w in ctx and body.count(ctx) >= 1:
        k = body.find(ctx)
        fixed = ctx.replace(w, rt)
        return body[:k] + fixed + body[k + len(ctx):], 1
    pos = occurrences(body, w)
    if len(pos) == 1:  # context drifted but the wrong form is unique
        return replace_at(body, pos, w, rt), 1
    return body, 0


def paths(txt):
    base = txt[:-4] if txt.endswith(".txt") else txt
    return base, {k: base + suf for k, suf in [("srt", ".srt"), ("pr", ".proofread.tsv"), ("rv", ".review.tsv"),
                                                ("ro", ".review_out.tsv"), ("fx", ".fixes.tsv")]}


def cmd_review(txt):
    base, P = paths(txt)
    if not os.path.exists(P["pr"]): sys.exit(f"missing {P['pr']} — run the proofread agent first")
    _, body = split_fm(open(txt, encoding="utf-8").read())
    lines = body.split("\n")
    out = []
    for i, r in enumerate(map(norm, rd(P["pr"])), 1):
        if not (r.get("confidence") == "med" or r["scope"] == "all"): continue
        k = next((j for j, l in enumerate(lines) if r["context"] and r["context"] in l),
                 next((j for j, l in enumerate(lines) if r["wrong"] and r["wrong"] in l), None))
        ex = "／".join(lines[max(0, k - 4):k + 5]) if k is not None else r["context"]
        out.append(dict(id=str(i), grade=r.get("grade", ""), conf=r.get("confidence", ""), scope=r["scope"],
                        n_occ=str(len(occurrences(body, r["wrong"]))) if r["wrong"] else "0",
                        wrong=r["wrong"], right=r["right"], line=ex.replace("\t", " "),
                        reason=r.get("reason", "").replace("\t", " ")))
    if not out:
        print("no rows need review"); return
    wr(P["rv"], ["id", "grade", "conf", "scope", "n_occ", "wrong", "right", "line", "reason"], out)
    print(f"{len(out)} rows need review: {P['rv']}")


def meta(fm, key):
    m = re.search(rf"^{key}: (.*)$", fm, re.M)
    return m.group(1).strip() if m else "-"


def cmd_apply(txt, log=True):
    base, P = paths(txt)
    if not os.path.exists(P["pr"]): sys.exit(f"missing {P['pr']}")
    if os.path.exists(P["rv"]) and not os.path.exists(P["ro"]):
        sys.exit(f"missing {P['ro']} — run the review agent on {P['rv']} first")
    verdict = {}
    if os.path.exists(P["ro"]):
        verdict = {v["id"]: norm(v) for v in rd(P["ro"])}
    fm, body = split_fm(open(txt, encoding="utf-8").read())
    srt = open(P["srt"], encoding="utf-8").read() if os.path.exists(P["srt"]) else None
    rows, n_ok = [], 0
    for i, r in enumerate(map(norm, rd(P["pr"])), 1):
        r["status"] = ""
        if not r["wrong"] or r["wrong"] == r["right"]:
            r["status"] = "skipped:empty"; rows.append(r); continue
        if r.get("confidence") == "med" or r["scope"] == "all":
            v = verdict.get(str(i))
            if not v: r["status"] = "skipped:not-reviewed"
            elif v["verdict"] == "fix" and v.get("better"): r["right"] = v["better"]; r["reason"] += f" [review fix: {v.get('note', '')}]"
            elif v["verdict"] != "ok": r["status"] = f"skipped:review-{v['verdict']}"
        if r["status"]:
            rows.append(r); continue
        body, n = apply_row(body, r)
        if srt is not None:
            srt, _ = apply_row(srt, r)
        r["status"] = f"applied:{n}" if n else "skipped:not-found"
        n_ok += bool(n)
        rows.append(r)
    if fm:
        fm = re.sub(r"^proofread: .*\n", "", fm, flags=re.M)
        fm = fm[:-4] + f"proofread: {n_ok} fixes applied (LLM proofread + review; see {os.path.basename(P['fx'])})\n---\n"
    with open(txt, "w", encoding="utf-8") as fh: fh.write(fm + body)
    if srt is not None:
        with open(P["srt"], "w", encoding="utf-8") as fh: fh.write(srt)
    wr(P["fx"], PF + ["status"], rows)
    for k in ("pr", "rv", "ro"):
        if os.path.exists(P[k]): os.remove(P[k])
    if log and n_ok:
        vid, ch, today = meta(fm, "video_id"), meta(fm, "channel_id"), datetime.date.today().isoformat()
        with open(LOG, "a", encoding="utf-8") as fh:
            for r in rows:
                if r["status"].startswith("applied"):
                    note = f"proofread {r.get('grade', '')}/{r.get('confidence', '')}/{r['scope']}: {r.get('reason', '')}"
                    fh.write("\t".join([today, "logged", vid, ch, "channel", r["wrong"], r["right"],
                                        note.replace("\t", " ").replace("\n", " ")]) + "\n")
    skipped = sum(1 for r in rows if not r["status"].startswith("applied"))
    print(f"applied {n_ok}, skipped {skipped} → {P['fx']}")


def main():
    a = sys.argv[1:]
    if len(a) >= 2 and a[0] == "review": return cmd_review(a[1])
    if len(a) >= 2 and a[0] == "apply": return cmd_apply(a[1], log="--no-log" not in a)
    sys.exit(__doc__)


if __name__ == "__main__":
    main()
