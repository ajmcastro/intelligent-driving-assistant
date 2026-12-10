from ida_ml.arrows import parse_class, parse_names, size_bin


def test_atlas_classes_split_into_arrow_and_state() -> None:
    assert parse_class("circle_red") == ("circle", "red")
    assert parse_class("circle_red_yellow") == ("circle", "red_yellow")
    assert parse_class("arrow_left_green") == ("left", "green")
    assert parse_class("arrow_straight_left_red_yellow") == ("straight_left", "red_yellow")
    assert parse_class("off") is None


def test_names_file_and_size_bins() -> None:
    assert parse_names("names:\n    0: circle_green\n    24: arrow_straight_right_green") == {
        0: "circle_green",
        24: "arrow_straight_right_green",
    }
    assert [size_bin(h) for h in (20, 27, 28, 99, 250)] == [
        "20-27 px", "20-27 px", "28-39 px", "60-99 px", "100+ px",
    ]  # fmt: skip


def test_held_out_drives_do_not_train():
    from ida_ml.arrows import crop_split

    assert crop_split("train", "front_medium_1721666000-550284500") == "dev"
    assert crop_split("train", "front_medium_1722264920-547912251") == "train"
    assert crop_split("test", "front_medium_1724675246700005675_lat49.0_lon8.4") == "val"


def test_atlas_classes_map_to_light_states():
    from ida_ml.lights import atlas_state

    names = ["circle_red", "arrow_left_red_yellow", "arrow_straight_yellow", "arrow_right_green", "off"]
    assert [atlas_state(n) for n in names] == ["red", "red", "yellow", "green", "off"]
