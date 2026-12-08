"""Asset identifiers, default colors and on-disk locations for this batch."""

from pathlib import Path

BASE = Path(__file__).resolve().parents[3] / "native/ios-app/Poki/Bear"
MODEL = BASE / "Model"
OUTFITS = MODEL / "Outfits"
ART = BASE / "OutfitArt"
SETS = [
    (13, "Astronaut", "astronaut_helmet", "space_suit", "F4F6FA", "FF8450"),
    (14, "Detective", "deerstalker", "trench_cape", "CFA67A", "5C8A6E"),
    (15, "Pirate", "pirate_hat", "captain_coat", "334E7B", "F5C156"),
    (16, "Samurai", "kabuto", "haori", "2C6E6B", "F7CA63"),
    (17, "Barista", "barista_cap", "coffee_apron", "4E8C6F", "F6E7CE"),
]
