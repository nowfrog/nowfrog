from datetime import datetime
from pathlib import Path

from nfphotos.naming import is_final_name, keeps_name, target_dir, target_name

DT = datetime(2019, 8, 14, 18, 32, 5)


def test_plain_name():
    assert target_name(DT, ".JPG", set()) == "2019-08-14_183205.jpg"


def test_clash_suffix():
    assert target_name(DT, ".JPG", {"2019-08-14_183205.jpg"}) == "2019-08-14_183205_2.jpg"


def test_second_clash_and_case_insensitive():
    taken = {"2019-08-14_183205.JPG", "2019-08-14_183205_2.jpg"}
    assert target_name(DT, ".jpg", taken) == "2019-08-14_183205_3.jpg"


def test_jpeg_ext_normalised_and_png_kept():
    assert target_name(DT, ".jpeg", set()) == "2019-08-14_183205.jpg"
    assert target_name(DT, ".PNG", set()) == "2019-08-14_183205.png"
    assert target_name(DT, ".MOV", set()) == "2019-08-14_183205.mov"


def test_final_name_pattern():
    assert is_final_name("2019-08-14_183205.jpg")
    assert is_final_name("2019-08-14_183205_12.mov")
    assert not is_final_name("IMG_0001.jpg")
    assert not is_final_name("2019-08-14_183205.JPG")
    assert not is_final_name("2019-08-14_183205.heic")


def test_keeps_name_only_for_own_date():
    assert keeps_name("2019-08-14_183205_2.jpg", DT)
    assert not keeps_name("2019-08-14_183206.jpg", DT)
    assert not keeps_name("IMG_1.jpg", DT)


def test_target_dir_is_year_folder(tmp_path: Path):
    assert target_dir(tmp_path, DT) == tmp_path / "2019"
