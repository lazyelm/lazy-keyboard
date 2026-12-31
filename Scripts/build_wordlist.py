"""Builds Keyboard/Resources/words.txt (one "word count" per line, byte-sorted).

Source: hermitdave/FrequencyWords en_50k (OpenSubtitles 2018 counts, CC BY-SA 4.0).
Usage: python Scripts/build_wordlist.py <output path>
"""
import re
import sys
import urllib.request

SOURCE = "https://raw.githubusercontent.com/hermitdave/FrequencyWords/master/content/2018/en/en_50k.txt"
VALID = re.compile(r"^[a-z]+('[a-z]+)?$")
SINGLE = {"a", "i"}
NEGATIONS = [
    "don", "didn", "doesn", "isn", "wasn", "aren", "couldn", "wouldn", "shouldn",
    "hasn", "haven", "hadn", "weren", "ain", "mustn", "needn",
]
FRAGMENTS = ["ll", "ve", "re"]
# Real words that happen to look like a contraction without its apostrophe.
KEEP_BARE = {"its", "well", "were", "hell", "shell", "lets", "wed", "won", "she'd"}
MISSPELLINGS = [
    "alot", "wich", "seperate", "tommorow", "ur", "definately", "recieve", "untill",
    "occured", "wierd", "thier", "beleive", "freind", "truely", "arguement", "goverment",
    "begining", "tomorow", "writting", "comming", "realy", "probly", "prolly", "cuz",
    "tho", "thru", "nite", "lite", "luv", "plz", "kinda", "sorta", "dunno", "lemme", "gimme",
]
CONTRACTIONS = {
    "i'm": 3500000, "i'll": 1200000, "i've": 900000, "i'd": 600000,
    "you're": 2000000, "you'll": 500000, "you've": 500000, "you'd": 300000,
    "he's": 1200000, "she's": 800000, "it's": 4000000, "that's": 2500000,
    "there's": 900000, "what's": 1200000, "who's": 300000, "where's": 200000,
    "how's": 150000, "here's": 400000, "let's": 800000,
    "we're": 900000, "we'll": 500000, "we've": 400000, "we'd": 150000,
    "they're": 700000, "they'll": 150000, "they've": 150000, "they'd": 80000,
    "can't": 1200000, "won't": 500000,
    "could've": 50000, "would've": 50000, "should've": 50000,
    "y'all": 30000, "o'clock": 40000, "ma'am": 60000, "c'mon": 60000,
}


def main(out_path: str) -> None:
    raw = urllib.request.urlopen(SOURCE, timeout=60).read().decode("utf-8")
    words = {}
    for line in raw.splitlines():
        parts = line.split()
        if len(parts) != 2 or not parts[1].isdigit():
            continue
        word, count = parts[0].lower(), int(parts[1])
        if not VALID.match(word) or len(word) > 24:
            continue
        if len(word) == 1 and word not in SINGLE:
            continue
        words[word] = words.get(word, 0) + count
    # The source tokenises contractions into fragments ("don" + "t"), so rebuild them.
    for fragment in NEGATIONS:
        count = words.pop(fragment, 0)
        if count:
            words[fragment + "'t"] = count
    for fragment in FRAGMENTS:
        words.pop(fragment, None)
    words["don"] = 20000
    for word, count in CONTRACTIONS.items():
        words[word] = count
    # Subtitles are full of apostrophe-less contractions ("dont", "im", "thats").
    # Drop each one that is much rarer than its proper form so it gets corrected.
    for word in [w for w in words if "'" in w]:
        bare = word.replace("'", "")
        if bare in words and bare not in KEEP_BARE and words[bare] * 5 < words[word]:
            del words[bare]
    for junk in MISSPELLINGS:
        words.pop(junk, None)
    ordered = sorted(words.items(), key=lambda kv: kv[0].encode("utf-8"))
    with open(out_path, "w", encoding="utf-8", newline="\n") as f:
        for word, count in ordered:
            f.write(f"{word} {count}\n")
    print(f"{len(ordered)} words -> {out_path}")


if __name__ == "__main__":
    main(sys.argv[1])
