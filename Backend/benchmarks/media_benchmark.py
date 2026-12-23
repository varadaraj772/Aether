"""Cross-modal retrieval benchmark (images, speech audio, video, OCR).

Fixtures are generated at run time (PIL shapes, macOS `say` speech, ffmpeg
colour/pattern video) with deliberately meaningless file names, so a hit must
come from the content, not the name. Everything is indexed with the real
embedding model into one shared index and queried through search.search().

Requires: the cached google/embeddinggemma-2 snapshot, macOS `say`, ffmpeg.
The corpus is small and synthetic (flat shapes, TTS voice, plain video). It
measures whether cross-modal retrieval works at all, not accuracy on photos.

  python benchmarks/media_benchmark.py --write-baseline benchmarks/baseline-media.json
  python benchmarks/media_benchmark.py --check benchmarks/baseline-media.json
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

BACKEND = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BACKEND))

TOLERANCE = 0.1  # small corpus: allow noise before flagging a regression


def make_images(root):
    from PIL import Image, ImageDraw

    def canvas(bg="white"):
        image = Image.new("RGB", (384, 384), bg)
        return image, ImageDraw.Draw(image)

    specs = {}

    image, d = canvas(); d.ellipse((92, 92, 292, 292), fill="red"); specs["red_circle"] = image
    image, d = canvas(); d.rectangle((92, 92, 292, 292), fill="blue"); specs["blue_square"] = image
    # Confusable pairs: shape AND colour must both match.
    image, d = canvas(); d.rectangle((92, 92, 292, 292), fill="red"); specs["red_square"] = image
    image, d = canvas(); d.ellipse((92, 92, 292, 292), fill="blue"); specs["blue_circle"] = image
    image, d = canvas(); d.polygon([(192, 72), (72, 312), (312, 312)], fill="green"); specs["green_triangle"] = image
    image, d = canvas()
    for x in range(0, 384, 48):
        d.rectangle((x, 0, x + 24, 384), fill="black")
    specs["stripes"] = image
    image, d = canvas()
    for row in range(8):
        for col in range(8):
            if (row + col) % 2 == 0:
                d.rectangle((col * 48, row * 48, col * 48 + 48, row * 48 + 48), fill="black")
    specs["checkerboard"] = image
    image, d = canvas("#101030")
    import random

    rng = random.Random(3)
    for _ in range(80):
        x, y, r = rng.randrange(384), rng.randrange(384), rng.choice([1, 2, 2, 3])
        d.ellipse((x - r, y - r, x + r, y + r), fill="white")
    specs["night_stars"] = image
    image, d = canvas()
    for y in range(384):
        t = y / 383
        d.line((0, y, 384, y), fill=(int(255 - 100 * t), int(140 - 90 * t), int(40 + 140 * t)))
    specs["sunset_gradient"] = image
    image, d = canvas("#87ceeb"); d.rectangle((0, 220, 384, 384), fill="#1560bd"); d.ellipse((150, 150, 230, 230), fill="#ffd60a")
    specs["sea_sun"] = image
    for name, text in {
        "ocr_invoice": "Invoice total 4200 dollars",
        "ocr_wifi": "WiFi password sunflower42",
    }.items():
        image, d = canvas(); d.text((20, 170), text, fill="black", font_size=28); specs[name] = image

    names = {}
    for index, (key, image) in enumerate(specs.items(), 1):
        path = root / f"img_{index:02d}.png"
        image.save(path)
        names[key] = str(path)
    return names


SPEECH = {
    "meeting": "The quarterly budget meeting has been moved to Thursday afternoon.",
    "baking": "To bake the bread, preheat the oven and let the dough rest overnight.",
    "passport": "Please remember to renew your passport before the trip abroad.",
    "outage": "The server went down because an expired certificate was never renewed.",
    "budget_review": "The annual budget review is scheduled for Monday morning in the main hall.",
    "weather": "Tomorrow will be sunny with a light breeze and no rain at all.",
}


def make_audio(root):
    names = {}
    for index, (key, sentence) in enumerate(SPEECH.items(), 1):
        aiff = root / f"snd_{index:02d}.aiff"
        wav = root / f"snd_{index:02d}.wav"
        subprocess.run(["say", "-o", str(aiff), sentence], check=True)
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(aiff), "-ar", "16000", "-ac", "1", str(wav)], check=True)
        aiff.unlink()
        names[key] = str(wav)
    return names


def make_video(root):
    sources = {
        "red_screen": "color=c=red:s=320x240:d=3",
        "blue_screen": "color=c=blue:s=320x240:d=3",
        "green_screen": "color=c=green:s=320x240:d=3",
        "fractal": "mandelbrot=s=320x240:r=10",
    }
    names = {}
    for index, (key, source) in enumerate(sources.items(), 1):
        path = root / f"vid_{index:02d}.mp4"
        extra = ["-t", "3"] if key == "fractal" else []
        subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-f", "lavfi", "-i", source, *extra, "-pix_fmt", "yuv420p", str(path)],
            check=True,
        )
        names[key] = str(path)
    return names


QUERIES = [
    # (modality, query, fixture key)
    ("image", "a red circle", "red_circle"),
    ("image", "a blue square", "blue_square"),
    ("image", "a red square", "red_square"),
    ("image", "a blue circle", "blue_circle"),
    ("image", "a green triangle", "green_triangle"),
    ("image", "black and white vertical stripes", "stripes"),
    ("image", "a checkerboard pattern", "checkerboard"),
    ("image", "stars in a night sky", "night_stars"),
    ("image", "a sunset gradient", "sunset_gradient"),
    ("image", "sun over the ocean horizon", "sea_sun"),
    ("ocr", "invoice total 4200 dollars", "ocr_invoice"),
    ("ocr", "wifi password sunflower42", "ocr_wifi"),
    ("audio", "meeting rescheduled to thursday", "meeting"),
    ("audio", "budget review on monday morning", "budget_review"),
    ("audio", "instructions for baking bread", "baking"),
    ("audio", "renew travel document", "passport"),
    ("audio", "outage caused by an expired certificate", "outage"),
    ("audio", "forecast of sunny weather", "weather"),
    ("video", "a plain red screen", "red_screen"),
    ("video", "a plain blue screen", "blue_screen"),
    ("video", "a plain green screen", "green_screen"),
    ("video", "colourful fractal pattern", "fractal"),
]


def run():
    tmp = tempfile.TemporaryDirectory(prefix="aether-media-bench-")
    root = Path(tmp.name).resolve()
    os.environ["AETHER_DIR"] = str(root / "state")
    os.environ.pop("AETHER_TEST_FAKE_MODEL", None)
    corpus = root / "corpus"
    corpus.mkdir()
    fixtures = {}
    fixtures.update(make_images(corpus))
    fixtures.update(make_audio(corpus))
    fixtures.update(make_video(corpus))

    import indexer
    import search as search_module

    indexer.build_index(str(corpus), force=True)

    per = {}
    for modality, query, key in QUERIES:
        target = fixtures[key]
        results = search_module.search(query)
        ranked = []
        for item in results:
            if item["path"] not in ranked:
                ranked.append(item["path"])
        rank = ranked.index(target) + 1 if target in ranked else None
        per.setdefault(modality, []).append(rank)
    tmp.cleanup()

    def summarize(ranks):
        n = len(ranks)
        return {
            "queries": n,
            "recall@1": round(sum(1 for r in ranks if r == 1) / n, 3),
            "recall@3": round(sum(1 for r in ranks if r and r <= 3) / n, 3),
            "mrr": round(sum(1 / r for r in ranks if r) / n, 3),
        }

    allranks = [r for ranks in per.values() for r in ranks]
    return {
        "corpus_files": len(fixtures),
        "overall": summarize(allranks),
        "modalities": {m: summarize(r) for m, r in sorted(per.items())},
        "ranks": per,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write-baseline")
    parser.add_argument("--check")
    args = parser.parse_args()
    if shutil.which("say") is None or shutil.which("ffmpeg") is None:
        sys.exit("media benchmark needs macOS `say` and ffmpeg")
    result = run()
    print(json.dumps(result, indent=2, sort_keys=True))
    if args.write_baseline:
        Path(args.write_baseline).write_text(json.dumps(result, indent=2, sort_keys=True) + "\n")
    if args.check:
        base = json.loads(Path(args.check).read_text())
        problems = []
        for name, current in [("overall", result["overall"]), *result["modalities"].items()]:
            ref = base["overall"] if name == "overall" else base["modalities"].get(name)
            if ref and current["mrr"] < ref["mrr"] - TOLERANCE:
                problems.append(f"{name}.mrr {current['mrr']} < baseline {ref['mrr']}")
        if problems:
            sys.exit("REGRESSION:\n  " + "\n  ".join(problems))
        print("No regression against baseline.", file=sys.stderr)


if __name__ == "__main__":
    main()
