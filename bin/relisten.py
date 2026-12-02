#!/usr/bin/env python3
"""relisten.py <preset> <items.tsv> [--audio-dir DIR]

Re-transcribe suspicious transcript spots with two independent models.
items.tsv rows: tag<TAB>ep<TAB>search_phrase   (# = comment)
Presets are local JSON files (gitignored): profiles/channels/<preset>.relisten.json
  {"srt_globs": ["/path/to/corpus/*-ep{ep}.srt", ...],   # {ep} = the ep column
   "audio": "ep{ep}.wav",                                # file name under --audio-dir
   "prompt": "optional whisper prompt"}
See profiles/channels/_example.relisten.json.
Audio: <audio-dir>/<audio>. The default audio-dir is <items dir>/audio. Download the audio first.
For each item: find the phrase in the srt, cut the audio from 10 s before to 10 s after,
then run whisper-cli with large-v3 and turbo. Writes <items>_results.tsv.
Decision rule:
  - both models agree, or large-v3 fits the context/facts -> fix
  - both match the original -> the speaker's own words, keep
  - otherwise -> list it for a human to listen to.
Env: ONLY=large-v3 (single model); the prompt is off by default (PROMPT=1 turns it on; the prompt biases the result).
"""
import sys, os, re, glob, json, subprocess, argparse

HOME = os.path.expanduser('~')
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def load_preset(name):
    p = os.path.join(ROOT, 'profiles', 'channels', f'{name}.relisten.json')
    if not os.path.exists(p):
        sys.exit(f'no preset: {p} (copy _example.relisten.json)')
    d = json.load(open(p, encoding='utf-8'))
    d['srt_globs'] = [os.path.expanduser(g) for g in d['srt_globs']]
    d.setdefault('prompt', '')
    return d


MODELS0 = {'large-v3': f'{HOME}/.whisper/ggml-large-v3.bin',
           'turbo': f'{HOME}/.whisper/ggml-large-v3-turbo.bin'}
MODELS = {k: v for k, v in MODELS0.items() if k in os.environ.get('ONLY', 'large-v3,turbo').split(',')}


def ts(s):
    h, m, rest = s.split(':'); sec, ms = rest.split(',')
    return int(h) * 3600 + int(m) * 60 + int(sec) + int(ms) / 1000


def find(preset, ep, phrase):
    srts = [p for g in preset['srt_globs'] for p in glob.glob(g.format(ep=ep)) if p.endswith('.srt')]
    if not srts:
        return None
    blocks = open(srts[0], encoding='utf-8').read().split('\n\n')
    for b in blocks:
        lines = b.strip().split('\n')
        if len(lines) >= 3 and phrase in ''.join(lines[2:]):
            a, z = lines[1].split(' --> ')
            return ts(a), ts(z), ''.join(lines[2:])
    for i in range(len(blocks) - 1):  # phrase spanning two blocks
        l1 = blocks[i].strip().split('\n'); l2 = blocks[i + 1].strip().split('\n')
        if len(l1) >= 3 and len(l2) >= 3 and phrase in ''.join(l1[2:]) + ''.join(l2[2:]):
            return (ts(l1[1].split(' --> ')[0]), ts(l2[1].split(' --> ')[1]),
                    ''.join(l1[2:]) + '／' + ''.join(l2[2:]))
    return None


def run(preset, items_path, audio_dir):
    base = os.path.dirname(os.path.abspath(items_path))
    audio_dir = audio_dir or os.path.join(base, 'audio')
    clips = os.path.join(base, 'clips'); os.makedirs(clips, exist_ok=True)
    have_opencc = subprocess.run(['which', 'opencc'], capture_output=True).returncode == 0
    use_prompt = os.environ.get('PROMPT') and preset['prompt']
    out = []
    for line in open(items_path, encoding='utf-8'):
        line = line.rstrip('\n')
        if not line or line.startswith('#'):
            continue
        tag, ep, phrase = line.split('\t')[:3]
        hit = find(preset, ep, phrase)
        if not hit:
            out.append([tag, ep, phrase, 'NOT_FOUND', '', '', '']); print(tag, 'NOT_FOUND'); continue
        a, z, orig = hit
        start = max(0, a - 10); dur = (z - a) + 20
        clip = f'{clips}/{tag}.wav'
        subprocess.run(['ffmpeg', '-y', '-loglevel', 'error', '-ss', f'{start:.2f}', '-t', f'{dur:.2f}',
                        '-i', os.path.join(audio_dir, preset['audio'].format(ep=ep)),
                        '-ar', '16000', '-ac', '1', clip], check=True)
        res = {}
        for name, m in MODELS.items():
            r = subprocess.run(['whisper-cli', '-m', m, '-f', clip, '-l', 'zh',
                                *(['--prompt', preset['prompt']] if use_prompt else []), '-nt', '-np'],
                               capture_output=True, text=True)
            txt = re.sub(r'\s+', ' ', r.stdout).strip()
            if have_opencc:
                txt = subprocess.run(['opencc', '-c', 's2tw'], input=txt, capture_output=True, text=True).stdout.strip()
            res[name] = txt
        mm, ss = divmod(int(a), 60); hh, mm = divmod(mm, 60)
        stamp = f'{hh:d}:{mm:02d}:{ss:02d}'
        out.append([tag, ep, phrase, stamp, orig, res.get('large-v3', ''), res.get('turbo', '')])
        print(f'== {tag} {ep} @{stamp}\n  orig : {orig}\n  lv3  : {res.get("large-v3")}\n  turbo: {res.get("turbo")}', flush=True)
    with open(os.path.splitext(items_path)[0] + '_results.tsv', 'w', encoding='utf-8') as f:
        f.write('tag\tep\tphrase\tat\torig\tlarge_v3\tturbo\n')
        for r in out:
            f.write('\t'.join(x.replace('\t', ' ') for x in r) + '\n')


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('preset')
    ap.add_argument('items')
    ap.add_argument('--audio-dir')
    a = ap.parse_args()
    run(load_preset(a.preset), a.items, a.audio_dir)
