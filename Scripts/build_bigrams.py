"""Builds Keyboard/Resources/bigrams.bin: how often each dictionary word follows
the one or two words before it, so autocorrect can use the surrounding words.

Sources:
  * Peter Norvig's count_2w.txt (https://norvig.com/ngrams/), word pairs from the
    Google Web Trillion Word Corpus. Broad, but it has no contractions.
  * Tatoeba English sentences (https://tatoeba.org, CC BY 2.0 FR). Everyday
    sentences: supplies contractions and the three-word sequences.

Run after build_wordlist.py; the table refers to words by line number in words.txt.

Format (little endian): "LKB2", u32 word count, u32 pair count, u32 triple count;
pairs sorted by key: u32 keys (previous << 16 | next), then one u8 each holding
round(ln(count) * 8); triples sorted by (context, next): u32 contexts
(two-back << 16 | previous), u16 next words, then one u8 each as above.
0xFFFF stands for the start of a sentence.
"""
import bz2
import io
import math
import re
import struct
import sys
import urllib.request

NORVIG = "https://norvig.com/ngrams/count_2w.txt"
TATOEBA = "https://downloads.tatoeba.org/exports/per_language/eng/eng_sentences.tsv.bz2"
START = 0xFFFF
TOKEN = re.compile(r"[a-z]+(?:'[a-z]+)?|[.!?;:,()\"0-9]")
MIN_TRIPLE = 3
# Tatoeba's example sentences star the same few people over and over.
STOCK_NAMES = {
    "tom", "tom's", "mary", "mary's", "john", "john's", "alice", "boston", "sami", "sami's",
    "layla", "layla's", "ziri", "yanni", "fadil", "dan", "linda", "skura", "rima", "mennad",
    "baya", "algeria", "algerian", "kabylie", "berber", "ken", "emily", "jim", "bob",
}


def fetch(url, path):
    if path:
        return open(path, "rb").read()
    return urllib.request.urlopen(url, timeout=300).read()


def sentences(raw):
    """Yields each Tatoeba sentence as dictionary indexes (None for unknown words)."""
    for line in io.TextIOWrapper(bz2.BZ2File(io.BytesIO(raw)), encoding="utf-8"):
        parts = line.rstrip("\n").split("\t")
        if len(parts) == 3:
            yield parts[2].lower().replace("\u2019", "'")


def count(words_path, norvig_path=None, tatoeba_path=None, holdout=0):
    words = [line.split()[0] for line in open(words_path, encoding="utf-8")]
    assert len(words) < START
    index = {w: i for i, w in enumerate(words)}

    web = {}
    for line in fetch(NORVIG, norvig_path).decode("latin-1").splitlines():
        try:
            both, n = line.split("\t")
            first, second = both.split(" ")
        except ValueError:
            continue
        a = START if first == "<S>" else index.get(first.lower())
        b = index.get(second.lower())
        if a is None or b is None:
            continue
        key = (a << 16) | b
        web[key] = web.get(key, 0) + int(n)

    spoken = {}
    triples = {}
    held = []
    for number, text in enumerate(sentences(fetch(TATOEBA, tatoeba_path))):
        if holdout and number % holdout == 0:
            held.append(text)
            continue
        two_back, previous = None, START
        for token in TOKEN.findall(text):
            word = None if token in STOCK_NAMES else index.get(token)
            if word is None:
                # Punctuation or an unknown word: the chain of context breaks.
                two_back, previous = None, (START if token in ".!?" else None)
                continue
            if previous is not None:
                key = (previous << 16) | word
                spoken[key] = spoken.get(key, 0) + 1
                if two_back is not None:
                    t = (((two_back << 16) | previous) << 16) | word
                    triples[t] = triples.get(t, 0) + 1
            two_back, previous = previous, word

    # Put the two sources on one scale using the pairs they share.
    shared = [k for k in spoken if k in web and spoken[k] >= 20]
    scale = sum(web[k] for k in shared) / max(1, sum(spoken[k] for k in shared))
    pairs = dict(web)
    for key, n in spoken.items():
        if n >= 2 or key in web:
            pairs[key] = pairs.get(key, 0) + n * scale
    triples = {k: n for k, n in triples.items() if n >= MIN_TRIPLE}
    return words, pairs, triples, held


def quantize(n):
    return max(0, min(255, round(math.log(n) * 8)))


def main(words_path, out_path, norvig_path=None, tatoeba_path=None):
    words, pairs, triples, _ = count(words_path, norvig_path, tatoeba_path)
    pair_keys = sorted(pairs)
    triple_keys = sorted(triples)
    with open(out_path, "wb") as f:
        f.write(b"LKB2")
        f.write(struct.pack("<III", len(words), len(pair_keys), len(triple_keys)))
        f.write(struct.pack(f"<{len(pair_keys)}I", *pair_keys))
        f.write(bytes(quantize(pairs[k]) for k in pair_keys))
        f.write(struct.pack(f"<{len(triple_keys)}I", *(k >> 16 for k in triple_keys)))
        f.write(struct.pack(f"<{len(triple_keys)}H", *(k & 0xFFFF for k in triple_keys)))
        f.write(bytes(quantize(triples[k]) for k in triple_keys))
    print(f"{len(pair_keys)} pairs, {len(triple_keys)} triples -> {out_path}")


if __name__ == "__main__":
    main(*sys.argv[1:5])
