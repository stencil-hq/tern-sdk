"""Wire messages and decoding beyond the corpus."""

from __future__ import annotations

import pytest

from tern_sdk import wire
from tern_sdk.input import DA1, InputParser


def test_absent_fields_are_omitted_and_null_kept_where_it_means_something() -> None:
    assert wire.open_surface("s1").payload == {"id": "s1"}
    assert wire.stylesheet("s1", "main", None).payload == {"sf": "s1", "name": "main"}
    assert wire.Ops.focus(None) == ["focus", None]
    assert wire.dumps(wire.frame("s1", 1, [wire.Ops.add("a", "main", None, {"id": "a", "k": "rule"})]).payload) == (
        '{"sf":"s1","s":1,"ops":[["add","a","main",null,{"id":"a","k":"rule"}]]}'
    )
    assert wire.close_surface("s1", keep=False).body() == b'{"id":"s1","keep":false}'


def test_json_is_compact_utf8_with_escaped_controls() -> None:
    assert wire.dumps({"t": "é\x1b\n"}) == '{"t":"é\\u001b\\n"}'


def test_twelve_ops() -> None:
    ops = [
        wire.Ops.set("a", {"x": None}), wire.Ops.text("a", "append", "b"), wire.Ops.splice("a", 1, 2, "c"),
        wire.Ops.move("a", "p", None), wire.Ops.delete("a"), wire.Ops.settle("a"), wire.Ops.reveal("a"),
        wire.Ops.scroll("a", "page-down"), wire.Ops.suspend(), wire.Ops.resume(),
    ]  # fmt: skip
    assert [op[0] for op in ops] == [
        "set", "text", "splice", "move", "del", "settle", "reveal", "scroll", "suspend", "resume",
    ]  # fmt: skip
    assert ops[6] == ["reveal", "a", "nearest"]


def test_chunk_ids_are_base36_and_drawn_only_when_chunking() -> None:
    ids = wire.ChunkIds()
    assert [ids() for _ in range(37)][-2:] == ["10", "11"]
    calls: list[int] = []

    def chunk() -> str:
        calls.append(1)
        return "z"

    wire.encode("f", b"{}", limit=10, chunk=chunk)
    assert calls == []
    assert wire.encode("f", b"0123456789ab", limit=10, chunk=chunk).count(b"c=z;") == 2


def test_oversized_blob_is_refused() -> None:
    with pytest.raises(ValueError):
        wire.blob(bytes(wire.MAX_BLOB + 1))
    assert wire.blob(b"", None).params == ()
    assert wire.blob_id(b"") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"


def test_events_are_typed_and_tolerate_bad_fields() -> None:
    e = wire.decode_event(
        {"ev": "action", "sf": "s1", "id": "go", "act": "sort", "value": "name", "mods": ["shift", 3]}
    )
    assert isinstance(e, wire.ActionEvent)
    assert (e.act, e.value, e.mods, e.values) == ("sort", "name", ("shift",), None)
    edit = wire.decode_event({"ev": "edit", "id": "ed", "from": 1, "to": 3.0, "text": "x", "cursor": "?", "len": 9})
    assert isinstance(edit, wire.EditEvent) and (edit.from_, edit.to, edit.cursor) == (1, 3, None)
    ack = wire.decode_event({"ev": "ack", "s": True})
    assert isinstance(ack, wire.AckEvent) and ack.s is None
    change = wire.decode_event({"ev": "change", "id": "p", "item": "row", "value": [1]})
    assert isinstance(change, wire.ChangeEvent) and change.value == [1] and change.item == "row"
    unknown = wire.decode_event({"ev": "future", "x": 1})
    assert isinstance(unknown, wire.UnknownEvent) and unknown.raw == {"ev": "future", "x": 1}
    hello = wire.decode_reply({"r": "hello", "cell": {"w": "x"}, "reduceMotion": True})
    assert isinstance(hello, wire.HelloReply) and hello.cell is None and hello.reduce_motion is True


def test_new_kinds_events_keep_their_payloads() -> None:
    menu = wire.decode_event({"ev": "toggle", "id": "main.bar", "item": "file", "open": True})
    assert isinstance(menu, wire.ToggleEvent) and (menu.open, menu.item, menu.collapsed) == (True, "file", None)
    date = wire.decode_event({"ev": "toggle", "id": "main.d", "collapsed": False})
    assert isinstance(date, wire.ToggleEvent) and (date.collapsed, date.open) == (False, None)
    row = wire.decode_event({"ev": "action", "id": "m", "act": "follow", "item": "view", "checked": False})
    assert isinstance(row, wire.ActionEvent)
    assert (row.act, row.item, row.checked, row.value) == ("follow", "view", False, None)
    for value in ({"col": "age", "dir": "asc"}, ["r1", "r2"], {"size": "m"}, 2, "session"):
        ev = wire.decode_event({"ev": "action", "id": "t", "act": "x", "value": value})
        assert isinstance(ev, wire.ActionEvent) and ev.value == value
    for changed in (True, 0.6, [200, 1200], [0.3, 0.7], "2026-10-30", ["s", "m"]):
        change = wire.decode_event({"ev": "change", "id": "c", "value": changed})
        assert isinstance(change, wire.ChangeEvent) and change.value == changed
    react = wire.decode_event({"ev": "change", "id": "msg", "value": "👍", "on": True})
    assert isinstance(react, wire.ChangeEvent) and (react.value, react.on) == ("👍", True)
    answer = wire.decode_event({"ev": "change", "id": "q", "item": "size", "value": ["s", "m"]})
    assert isinstance(answer, wire.ChangeEvent) and answer.item == "size" and answer.on is None
    frame = wire.decode_event({"ev": "select", "id": "st", "item": 3})
    assert isinstance(frame, wire.SelectEvent) and frame.item == "3"
    opened = wire.decode_event({"ev": "activate", "id": "st", "item": 0.0})
    assert isinstance(opened, wire.ActivateEvent) and opened.item == "0"
    asked = wire.decode_event({"ev": "range", "sf": "s1", "id": "p", "from": 1200, "to": 1236})
    assert isinstance(asked, wire.RangeEvent) and (asked.id, asked.from_, asked.to) == ("p", 1200, 1236)
    crumb = wire.decode_event({"ev": "select", "id": "bc", "item": "src", "values": None})
    assert isinstance(crumb, wire.SelectEvent) and crumb.item == "src"


def test_doc_events_are_typed() -> None:
    change = wire.decode_event({"ev": "change", "sf": "s1", "id": "d", "text": "# A"})
    assert isinstance(change, wire.ChangeEvent) and (change.text, change.value) == ("# A", None)
    added = wire.decode_event({"ev": "comment", "sf": "s1", "id": "d", "quote": "A", "at": 2, "note": "why?"})
    assert isinstance(added, wire.CommentEvent)
    assert (added.quote, added.at, added.note, added.comment) == ("A", 2, "why?", None)
    edited = wire.decode_event({"ev": "comment", "sf": "s1", "id": "d", "comment": "c1", "note": "ok"})
    assert isinstance(edited, wire.CommentEvent) and (edited.comment, edited.quote) == ("c1", None)
    gone = wire.decode_event({"ev": "uncomment", "sf": "s1", "id": "d", "comment": "c1"})
    assert isinstance(gone, wire.UncommentEvent) and gone.comment == "c1"
    editing = wire.decode_event({"ev": "editing", "sf": "s1", "id": "d", "on": True})
    assert isinstance(editing, wire.EditingEvent) and editing.on is True


def test_split_keeps_body_with_semicolons_and_equals() -> None:
    m = wire.split(b'f;c=k7;m=1;{"a":"x=1;"}')
    assert m is not None and m.params == (("c", "k7"), ("m", "1")) and m.body == b'{"a":"x=1;"}'
    assert wire.split(b"") is None and wire.split(b";x") is None


def test_parser_drops_an_oversized_message_and_recovers(monkeypatch: pytest.MonkeyPatch) -> None:
    import tern_sdk.input as input_mod

    monkeypatch.setattr(input_mod, "MAX_MESSAGE", 64)
    parser = InputParser()
    items = parser.feed(b"\x1b_tsp;e;" + b"x" * 100)
    items += parser.feed(b"y" * 10 + b"\x1b\\ok\x1b[?1c")
    assert items == [b"ok", DA1]


def test_parser_holds_partial_paste_end() -> None:
    parser = InputParser()
    first = parser.feed(b"\x1b[200~ab\x1b_tsp;e;{}\x1b\\\x1b[20")
    assert b"".join(i for i in first if isinstance(i, bytes)) == b"\x1b[200~ab\x1b_tsp;e;{}\x1b\\"
    assert parser.feed(b'1~\x1b_tsp;e;{"ev":"ack"}\x1b\\')[0] == b"\x1b[201~"
