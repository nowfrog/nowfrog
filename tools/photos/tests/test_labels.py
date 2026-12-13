"""Per-photo labels computed on the PC: concept tags, dominant colours, flags."""
import numpy as np
import pytest
from PIL import Image

from nfphotos import labels
from nfphotos.labels import (PhotoFacts, TagParams, Visual, color_name, concept_tags, dominant_colors, parent_concepts, photo_flags,
                             visual_features)
from nfphotos.vocab import Concept


# ---- colours --------------------------------------------------------------------

@pytest.mark.parametrize("rgb,name", [
    ((205, 25, 30), "red"), ((150, 20, 25), "red"), ((245, 140, 25), "orange"), ((245, 225, 40), "yellow"),
    ((40, 150, 50), "green"), ((30, 90, 40), "green"), ((50, 190, 180), "turquoise"), ((130, 185, 235), "light blue"),
    ((25, 50, 160), "blue"), ((120, 50, 165), "purple"), ((245, 165, 190), "pink"), ((115, 70, 35), "brown"),
    ((225, 205, 165), "beige"), ((248, 248, 248), "white"), ((128, 128, 128), "gray"), ((12, 12, 14), "black"),
])
def test_color_names(rgb, name):
    assert color_name(rgb) == name


def halves(a, b, frac=0.5, size=(200, 100)):
    im = Image.new("RGB", size, a)
    im.paste(Image.new("RGB", (int(size[0] * (1 - frac)), size[1]), b), (int(size[0] * frac), 0))
    return im


def test_dominant_colors_by_share_with_minimum_share():
    im = halves((205, 25, 30), (25, 50, 160), frac=0.6)
    im.paste(Image.new("RGB", (10, 100), (245, 225, 40)), (0, 0))  # 5 % yellow: below 12 %
    got = dominant_colors(im)
    assert [n for n, _ in got] == ["red", "blue"]
    assert got[0][1] == pytest.approx(0.55, abs=0.03) and got[1][1] == pytest.approx(0.40, abs=0.03)


def test_neutral_colours_only_when_they_fill_much_of_the_photo():
    # grey sky and dark clothes are everywhere: white/gray/black need 40 % of the photo
    got = dominant_colors(halves((128, 128, 128), (205, 25, 30), frac=0.3))
    assert [n for n, _ in got] == ["red"]
    got = dominant_colors(halves((128, 128, 128), (205, 25, 30), frac=0.6))
    assert [n for n, _ in got] == ["gray", "red"]
    assert [n for n, _ in dominant_colors(Image.new("RGB", (50, 50), (8, 8, 8)))] == ["black"]


def test_dominant_colors_merge_shades_and_keep_at_most_three():
    im = Image.new("RGB", (400, 100))
    for i, c in enumerate([(205, 25, 30), (150, 20, 25), (40, 150, 50), (25, 50, 160), (245, 225, 40)]):
        im.paste(Image.new("RGB", (80, 100), c), (80 * i, 0))
    got = dominant_colors(im)
    assert len(got) == 3
    assert got[0] == ("red", pytest.approx(0.4, abs=0.03))
    assert {n for n, _ in got[1:]} <= {"green", "blue", "yellow"}


def test_visual_features_black_and_white_and_brightness():
    gray = Image.linear_gradient("L").convert("RGB")
    v = visual_features(gray)
    assert v.bw is True
    assert 0.4 < v.luma < 0.6
    col = halves((205, 25, 30), (25, 50, 160))
    assert visual_features(col).bw is False
    dark = Image.new("RGB", (50, 50), (10, 10, 20))
    assert visual_features(dark).luma < 0.1


def test_sepia_or_tinted_photo_is_not_black_and_white():
    im = Image.linear_gradient("L").convert("RGB")
    sepia = Image.merge("RGB", [c.point(lambda x, k=k: min(255, int(x * k))) for c, k in zip(im.split(), (1.0, 0.8, 0.55))])
    assert visual_features(sepia).bw is False


# ---- concept tags -----------------------------------------------------------------

DIM = 512


def unit(v):
    v = np.asarray(v, dtype=np.float32)
    return v / np.linalg.norm(v, axis=-1, keepdims=True)


def texts(rng, n, u):
    """Text vectors like CLIP's: a shared component u (cos ~0.3) plus their own direction."""
    return unit(0.3 * u + 0.95 * unit(rng.standard_normal((n, DIM))))


@pytest.fixture
def space():
    rng = np.random.default_rng(7)
    u = unit(rng.standard_normal(DIM))
    return rng, texts(rng, 6, u), texts(rng, 4, u), u


def library(rng, concepts, u, plan):
    """plan: one tuple of present concept indices per photo. Image vectors like CLIP's: cos ~0.09 with any
    prompt, ~0.2 more with the prompts of what is in the photo, noise."""
    rows = []
    for present in plan:
        v = 0.3 * u + 0.3 * unit(rng.standard_normal(DIM))
        for c in present:
            v = v + 0.2 * concepts[c]
        rows.append(v)
    return unit(np.stack(rows))


def test_tags_follow_the_concepts_present(space):
    rng, concepts, background, u = space
    plan = [(0,), (1,), (0, 2), (), (3,), (1, 2)] * 8
    E = library(rng, concepts, u, plan)
    tags = concept_tags(E, concepts, background)
    assert len(tags) == len(plan)
    found = 0
    for present, got in zip(plan, tags):
        assert {c for c, _ in got} <= set(present), (present, got)  # no false tag
        found += len({c for c, _ in got})
        assert all(0 < s <= 1 and s == round(s, 2) for _, s in got)
        assert [s for _, s in got] == sorted((s for _, s in got), reverse=True)
    assert found >= 0.9 * sum(len(p) for p in plan)


def test_at_most_max_tags_per_photo(space):
    rng, concepts, background, u = space
    plan = [(0, 1, 2)] + [(), (3,), (4,), (5,)] * 10
    E = library(rng, concepts, u, plan)
    assert {c for c, _ in concept_tags(E, concepts, background, TagParams(window=0.1))[0]} == {0, 1, 2}
    tags = concept_tags(E, concepts, background, TagParams(window=0.1, max_tags=2))
    assert len(tags[0]) == 2


def test_a_concept_present_in_most_photos_is_still_tagged(space):
    rng, concepts, background, u = space
    plan = [(0,)] * 40 + [()] * 20
    E = library(rng, concepts, u, plan)
    tags = concept_tags(E, concepts, background)
    assert sum(1 for t in tags[:40] if 0 in {c for c, _ in t}) >= 36
    assert not any(tags[40:])


def test_tiny_library_uses_the_prior(space):
    rng, concepts, background, u = space
    E = library(rng, concepts, u, [(2,), ()])
    tags = concept_tags(E, concepts, background)
    assert {c for c, _ in tags[0]} == {2}
    assert tags[1] == []


def test_parent_concepts_are_named_inside_the_label():
    cs = [Concept(["spiaggia", "spiagge"], ["beach"], "a photo of a beach"),
          Concept(["bambini in spiaggia"], ["kids on the beach"], "a photo of kids on a beach"),
          Concept(["bambino", "bambini"], ["child"], "a photo of a child"),
          Concept(["spiaggia nera"], ["black sand beach"], "a photo of a black sand beach"),
          Concept(["guardare il mare"], ["looking at the sea"], "a photo of someone looking at the sea"),
          Concept(["mare"], ["sea"], "a photo of the sea"),
          Concept(["marea"], ["tide"], "a photo of the tide"),
          Concept(["re"], ["king"], "a photo of a king")]
    assert parent_concepts(cs) == [[], [0, 2], [], [0], [5], [], [], []]


def test_a_tag_brings_its_parent_concept_when_the_parent_is_likely(space):
    rng, concepts, background, u = space
    # concept 1 ("bambini in spiaggia") names concept 0 ("spiaggia"); photos with 1 also look a little like 0
    plan = [(1,), (), (3,), (4,)] * 10
    rows = []
    for present in plan:
        v = 0.3 * u + 0.3 * unit(rng.standard_normal(DIM))
        for c in present:
            v = v + 0.2 * concepts[c] + (0.08 * concepts[0] if c == 1 else 0)
        rows.append(v)
    E = unit(np.stack(rows))
    parents = [[], [0], [], [], [], []]
    plain = concept_tags(E, concepts, background)
    tags = concept_tags(E, concepts, background, parents=parents)
    with_parent = [t for t in tags[0::4] if {c for c, _ in t} >= {0, 1}]
    assert len(with_parent) >= 8
    for t in tags[0::4]:
        got = dict(t)
        if 0 in got:
            assert got[0] <= got[1]
    # the parent never appears without the child, nor on unrelated photos
    assert all(0 not in {c for c, _ in t} for i, t in enumerate(tags) if i % 4)
    assert sum(len(t) for t in tags) >= sum(len(t) for t in plain)


def test_empty_inputs():
    assert concept_tags(np.zeros((0, DIM), np.float32), np.zeros((3, DIM), np.float32), np.zeros((2, DIM), np.float32)) == []
    assert concept_tags(np.ones((2, DIM), np.float32), np.zeros((0, DIM), np.float32), np.zeros((2, DIM), np.float32)) == [[], []]


# ---- flags -------------------------------------------------------------------------

CONCEPTS = [Concept(["pizza"], ["pizza"], "a photo of a pizza", "food"),
            Concept(["cane"], ["dog"], "a photo of a dog", "animals"),
            Concept(["scontrino"], ["receipt"], "a photo of a receipt", "types"),
            Concept(["carta d'identità"], ["id card"], "a photo of an id card", "types"),
            Concept(["menu"], ["menu"], "a photo of a menu", "types", "document"),
            Concept(["selfie"], ["selfie"], "a photo of a selfie", "types"),
            Concept(["montagna"], ["mountain"], "a photo of mountains", "nature", "landscape"),
            Concept(["fiore"], ["flower"], "a photo of a flower", "nature"),
            Concept(["schermata", "screenshot"], ["screenshot"], "a photo of a screenshot", "types"),
            Concept(["notte"], ["night"], "a photo at night", "nature")]
IDX = {c.label: i for i, c in enumerate(CONCEPTS)}


def facts(**kw):
    base = dict(kind="photo", path="2020/2020-01-01_120000.jpg", cam="Apple iPhone 12", lens=None, text="", faces=[],
                taken="2020-01-01T12:00:00", concepts=[], visual=Visual([("green", 0.6)], False, 0.5), duration=None)
    base.update(kw)
    return PhotoFacts(**base)


def flags_of(**kw):
    return photo_flags(facts(**kw), CONCEPTS)


def test_no_flags_for_an_ordinary_photo():
    assert flags_of() == []


def test_selfie_from_front_camera_or_concept():
    assert "selfie" in flags_of(lens="iPhone 12 front camera 2.71mm f/2.2")
    assert "selfie" in flags_of(concepts=[IDX["selfie"]])


def test_screenshot_from_png_without_camera_or_concept():
    assert "screenshot" in flags_of(path="Senza data/IMG_1.png", cam=None)
    assert "screenshot" not in flags_of(path="2020/2020-01-01_120000.png")  # a camera wrote it
    assert "screenshot" in flags_of(concepts=[IDX["screenshot"]], cam=None)


def test_document_and_receipt():
    assert "document" in flags_of(concepts=[IDX["id card"]])
    assert "document" in flags_of(concepts=[IDX["menu"]])  # flag from the concepts.tsv directive
    assert "receipt" in flags_of(concepts=[IDX["receipt"]])
    got = flags_of(text="SUPERMERCATO DOCUMENTO COMMERCIALE TOTALE COMPLESSIVO 12,50 CONTANTI RESTO")
    assert "receipt" in got and "text" in got
    got = flags_of(text="CORNER SHOP SUBTOTAL 4.20 VAT 0.84 TOTAL 5.04 CASH")
    assert "receipt" in got


def test_flag_concepts_match_terms_in_either_language():
    cs = [Concept(["passaporto"], ["passport"], "a photo of a passport", "types"),
          Concept(["autoscatto di gruppo"], ["group selfie"], "a photo of a group selfie", "types")]
    assert "document" in photo_flags(facts(concepts=[0]), cs)
    assert "selfie" in photo_flags(facts(concepts=[1]), cs)


def test_text_needs_some_real_words():
    assert "text" in flags_of(text="Benvenuti a Taormina")
    assert "text" not in flags_of(text="A 1 .")


def test_portrait_from_a_large_face():
    assert "portrait" in flags_of(faces=[(0.3, 0.2, 0.35, 0.4)])
    assert "portrait" not in flags_of(faces=[(0.3, 0.2, 0.05, 0.06)])
    assert "portrait" not in flags_of(faces=[(0.1, 0.1, 0.3, 0.3)] * 4)  # a group


def test_landscape_from_nature_without_people():
    assert "landscape" in flags_of(concepts=[IDX["mountain"]])
    assert "landscape" not in flags_of(concepts=[IDX["mountain"]], faces=[(0.3, 0.2, 0.2, 0.2)])
    assert "landscape" not in flags_of(concepts=[IDX["flower"]])


def test_night_from_concept_or_dark_late_photo():
    assert "night" in flags_of(concepts=[IDX["night"]])
    assert "night" in flags_of(taken="2020-01-01T23:10:00", visual=Visual([("black", 0.8)], False, 0.08))
    assert "night" not in flags_of(taken="2020-01-01T13:10:00", visual=Visual([("black", 0.8)], False, 0.08))


def test_black_and_white_food_animal_short_video():
    assert "black and white" in flags_of(visual=Visual([("gray", 0.7)], True, 0.5))
    assert "food" in flags_of(concepts=[IDX["pizza"]])
    assert "animal" in flags_of(concepts=[IDX["dog"]])
    assert "short video" in flags_of(kind="video", duration=6.0)
    assert "short video" not in flags_of(kind="video", duration=95.0)
    assert "short video" not in flags_of(kind="video", duration=None)


def test_flags_come_in_a_fixed_order():
    got = flags_of(lens="front camera", concepts=[IDX["pizza"], IDX["dog"]], text="Menu del giorno")
    assert got == [f for f in labels.FLAGS if f in got]


# ---- English names ------------------------------------------------------------------

def test_labels_are_english():
    assert labels.FLAGS == ("selfie", "screenshot", "document", "receipt", "portrait", "landscape", "night",
                            "black and white", "food", "animal", "text", "short video")
    assert set(labels.COLOR_NAMES) == {"red", "orange", "yellow", "green", "turquoise", "light blue", "blue", "purple",
                                       "pink", "brown", "beige", "white", "gray", "black"}
    assert labels.FLAG_GROUPS["food"] == "food" and labels.FLAG_GROUPS["animal"] == "animals"
    assert labels.FLAG_GROUPS["landscape"] == labels.FLAG_GROUPS["night"] == "nature"
    assert labels.FLAG_GROUPS["receipt"] == "types"


def test_italian_colour_names_of_earlier_runs_read_as_english():
    assert labels.english_color("rosso") == "red" and labels.english_color("azzurro") == "light blue"
    assert labels.english_color("grigio") == "gray" and labels.english_color("red") == "red"
    assert labels.pick_colors([("grigio", 0.5), ("rosso", 0.3), ("blu", 0.05)]) == [("gray", 0.5), ("red", 0.3)]


def test_italian_flag_names_of_earlier_runs_read_as_english():
    assert labels.english_flag("bianco e nero") == "black and white"
    assert labels.english_flag("video breve") == "short video" and labels.english_flag("selfie") == "selfie"


def test_named_places_are_not_labels():
    from nfphotos.labels import is_named_place
    from nfphotos.vocab import Concept
    assert is_named_place(Concept(["empire state building"], ["Empire State Building"], "a photo of x", "places"))
    assert is_named_place(Concept(["teatro greco di taormina"], ["Taormina Greek theatre"], "a photo of x", "places"))
    assert is_named_place(Concept(["bronzi di riace"], ["Riace Bronzes"], "a photo of x", "types"))
    assert not is_named_place(Concept(["tempio greco"], ["Greek temple"], "a photo of x", "places"))
    assert not is_named_place(Concept(["bagno turco"], ["Turkish bath"], "a photo of x", "places"))
    assert not is_named_place(Concept(["grattacielo"], ["skyscraper"], "a photo of x", "places"))
    assert is_named_place(Concept(["manhattan"], ["Manhattan skyline"], "a photo of x", "places"))
    assert not is_named_place(Concept(["natale"], ["Christmas"], "a photo of x", "events"))
