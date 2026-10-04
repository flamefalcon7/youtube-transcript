#!/usr/bin/env python3
"""只轉「真的含簡體字」的行：stdin → stdout（zh-TW 頻道用，profile 設 ZH_S2TW=1 才會被 yt-transcribe.sh 呼叫）。
只換字形（s2tw），不改用語（不用 s2twp：视频→影片 等於改內容）。

為什麼不整檔丟 opencc s2tw：它假設輸入全是簡體，對已是繁體的字會過度轉換
（2026-09-25 抽查 4 集純繁體稿：台→臺 11~77 處/集、只→隻、了→瞭、念→唸、娘→孃）。
判定簡體行：含至少一個無法用 Big5 編碼的漢字（们/这/说 等簡化字不在 Big5）。
被轉的行內，原本就是「台」的位置保留「台」（台積電、台股是台灣慣用字）。
"""
import re
import subprocess
import sys

PROTECT = {"台"}
# 在 Big5 裡但台灣繁體實際上不用的簡化字（么＝幺的異體；「什么/怎么」是簡體寫法）
SIMPLIFIED_IN_BIG5 = {"么"}
# 在 Big5 裡、台灣繁體也不用的簡化字：整行判定時抓不到（行被當成繁體），
# 第二輪只在這些字的位置採用 opencc 結果（靠 opencc 詞組判斷 并且→並且、合并→合併）。
# 后、杠靠 opencc 詞組（皇后、王后、天后保留）。刻意不收：台里干岳游占准杰伙划于岩斗云污征余凶采恒厘樑辟范丑郁佣雇泄霉咸晒仆熏涌怜朴痒尸洒虱肴淀栖吁蝎腌涂祕夸
# （台灣繁體本來就合法、或另有本義）。2026-10-02 全語料殘留約 2,500 處。
SIMP_ONLY = set("后杠种听几价万体机确气儿挂坏赶并厂极愿荐复网适苹离怀优胜丰惊据构异与扰宁圣触洁虫蚕筑吨羡党庄柜扑篱")

PHRASES = [("里面", "裡面"), ("哪里", "哪裡"), ("這里", "這裡"), ("那里", "那裡"), ("家里", "家裡"),
           ("心里", "心裡"), ("干嘛", "幹嘛"), ("干脆", "乾脆"), ("槓杆", "槓桿"),
           ("手游", "手遊"), ("游戲", "遊戲")]


def is_cjk(c):
    return "一" <= c <= "鿿"


def has_simplified(line):
    for c in line:
        if c in SIMPLIFIED_IN_BIG5:
            return True
        if is_cjk(c):
            try:
                c.encode("big5")
            except UnicodeEncodeError:
                return True
    return False


def main():
    lines = sys.stdin.read().split("\n")
    idx = [i for i, l in enumerate(lines) if has_simplified(l)]
    if idx:
        src = "\n".join(lines[i] for i in idx)
        out = subprocess.run(
            ["opencc", "-c", "s2tw.json"], input=src, capture_output=True, text=True, check=True
        ).stdout.rstrip("\n").split("\n")
        assert len(out) == len(idx), "opencc 行數不一致"
        for i, conv in zip(idx, out):
            orig = lines[i]
            if len(conv) == len(orig):
                conv = "".join(o if o in PROTECT else n for o, n in zip(orig, conv))
            lines[i] = conv
    idx2 = [i for i, l in enumerate(lines) if i not in set(idx) and any(c in SIMP_ONLY for c in l)]
    if idx2:
        out = subprocess.run(
            ["opencc", "-c", "s2tw.json"], input="\n".join(lines[i] for i in idx2),
            capture_output=True, text=True, check=True
        ).stdout.rstrip("\n").split("\n")
        assert len(out) == len(idx2), "opencc 行數不一致"
        for i, conv in zip(idx2, out):
            orig = lines[i]
            if len(conv) == len(orig):
                lines[i] = "".join(n if o in SIMP_ONLY else o for o, n in zip(orig, conv))
    # 里／干 太多合法用法（峇里島、萬里通、干涉），只換固定詞組
    for i, l in enumerate(lines):
        for a, b in PHRASES:
            if a in l:
                l = l.replace(a, b)
        # opencc 把「只」過度轉成「隻」：隻＋有/是/要… 且前面不是數量詞／指示詞 → 只
        l = re.sub(r"(?<![一兩二三四五六七八九十幾多這那某每哪大小])隻(?=[有是要能會好剩想在])", "只", l)
        l = l.replace("不隻", "不只")
        # opencc s2tw 把「账」轉成「賬」；台灣用字是「帳」（帳戶、結帳、對帳單）
        l = l.replace("賬", "帳")
        lines[i] = l
    sys.stdout.write("\n".join(lines))
    print(f"{len(idx)}", file=sys.stderr)


if __name__ == "__main__":
    main()
