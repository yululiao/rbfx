"""Regenerate FishingGuy's font from the shared full Noto Sans SC backup.

Run with a Python environment containing fontTools:
    python Tools/make_font_subset.py
Use --font PATH to supply a full font when this project is checked out alone.
"""

import argparse
import html
import shutil
from pathlib import Path
import tempfile

from fontTools import subset
from fontTools.ttLib import TTFont


def main():
    project = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--font", type=Path,
        default=project.parent / "FireGame/_font_backup/NotoSansSC-Regular.FULL.otf",
    )
    args = parser.parse_args()
    data = project / "Data"
    target = data / "Fonts/NotoSansSC-Regular.otf"
    sources = sorted(
        p for p in data.rglob("*")
        if p.suffix.lower() in {".lua", ".rml", ".rcss", ".xml", ".json", ".txt"}
        and not p.name.endswith(".user.json")
    )
    # Include comments conservatively, printable ASCII for dynamic numbers, and
    # decoded RML entities. Keep NBSP, which Python classifies as whitespace.
    chars = set(map(chr, range(0x20, 0x7F)))
    for source in sources:
        text = source.read_text(encoding="utf-8-sig")
        chars.update(text)
        if source.suffix.lower() in {".rml", ".xml"}:
            chars.update(html.unescape(text))
    chars = {c for c in chars if c in {" ", "\u00a0"} or (c.isprintable() and not c.isspace())}
    required = {ord(c) for c in chars}
    with TTFont(target) as old:
        missing_before = required - old.getBestCmap().keys()

    options = subset.Options()
    options.name_IDs = ["*"]
    options.name_languages = ["*"]
    options.name_legacy = True
    options.glyph_names = False
    options.recalc_bounds = True
    options.drop_tables = []
    font = subset.load_font(str(args.font), options)
    try:
        unsupported = required - font.getBestCmap().keys()
        if unsupported:
            raise RuntimeError(f"Full font lacks: {sorted(unsupported)}")
        subsetter = subset.Subsetter(options=options)
        subsetter.populate(unicodes=required)
        subsetter.subset(font)
        # Verify a temporary font before replacing the shipped asset.
        with tempfile.TemporaryDirectory(dir=target.parent) as temp:
            candidate = Path(temp) / target.name
            subset.save_font(font, str(candidate), options)
            with TTFont(candidate) as result:
                missing = required - result.getBestCmap().keys()
                if missing:
                    raise RuntimeError(f"Subset lacks: {sorted(missing)}")
                if result["name"].getDebugName(1) != "Noto Sans SC":
                    raise RuntimeError("Unexpected font family; check --font")
            # Preserve the existing asset's ACL. Renaming from a private Windows
            # temp directory would carry its restrictive permissions into Data.
            shutil.copyfile(candidate, target)
    finally:
        font.close()
    print(f"Scanned {len(sources)} files; {len(required)} characters")
    print(f"Restored {len(missing_before)} previously missing characters; missing after: 0")
    print(f"Font size: {target.stat().st_size} bytes")


if __name__ == "__main__":
    main()
