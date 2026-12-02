"""The node type, the props every node takes, and handlers attached to nodes."""

from __future__ import annotations

from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass, field
from typing import Any, Literal, TypeAlias, TypedDict

from ..wire import (
    ActionEvent,
    ActivateEvent,
    ChangeEvent,
    CommentEvent,
    EditEvent,
    EditingEvent,
    Event,
    FocusEvent,
    Json,
    RangeEvent,
    SelectEvent,
    SendEvent,
    ToggleEvent,
    UncommentEvent,
    UndoEvent,
)
from ._types import Actions, Bounds, Mark, Text, Tone, Transition

Handler: TypeAlias = Callable[[Any], object]
"""A function run on an event routed to its node."""


@dataclass
class Node:
    """A node of a view: kind, props, children and handlers. It has no id
    until it is reconciled; ids derive from its place in the view."""

    kind: str
    props: dict[str, Json] = field(default_factory=dict)
    children: list[Node] = field(default_factory=list)
    handlers: dict[str, Handler] = field(default_factory=dict)
    """Handlers by route: `action:<act>`, or an event name (`toggle`, `change`, …)."""
    slots: dict[str, str] = field(default_factory=dict)
    """Props naming a child by key (`{"end": "end"}`): when ids are assigned,
    each prop is sent as that child's id."""

    def to_json(self) -> dict[str, Json]:
        """The node as a wire node without ids: `{"k", "p"?, "c"?}`."""
        out: dict[str, Json] = {"k": self.kind}
        props = {**self.props, **self.slots} if self.slots else self.props
        if props:
            out["p"] = props
        if self.children:
            out["c"] = [c.to_json() for c in self.children]
        return out


class Handlers(TypedDict, total=False):
    """Event handlers any builder takes; each receives the typed event (`None` sets none)."""

    on_click: Callable[[ActionEvent], object] | None
    on_dblclick: Callable[[ActionEvent], object] | None
    on_menu: Mapping[str, Callable[[ActionEvent], object]] | None
    on_hold: Mapping[str, Callable[[ActionEvent], object]] | None
    on_action: Mapping[str, Callable[[ActionEvent], object]] | None
    on_toggle: Callable[[ToggleEvent], object] | None
    on_select: Callable[[SelectEvent], object] | None
    on_activate: Callable[[ActivateEvent], object] | None
    on_range: Callable[[RangeEvent], object] | None
    on_change: Callable[[ChangeEvent], object] | None
    on_comment: Callable[[CommentEvent], object] | None
    on_uncomment: Callable[[UncommentEvent], object] | None
    on_editing: Callable[[EditingEvent], object] | None
    on_focus: Callable[[FocusEvent], object] | None
    on_edit: Callable[[EditEvent], object] | None
    on_undo: Callable[[UndoEvent], object] | None
    on_send: Callable[[SendEvent], object] | None


class BaseProps(Handlers, total=False):
    """Props every node takes, minus the ones some kinds use for their own (`None` leaves a prop out)."""

    key: str | int | None
    role: str | None
    tone: Tone | None
    hidden: bool | None
    mark: Mark | None
    hovercard: Node | Mapping[str, Json] | None
    """A floating card shown while the pointer rests on the node, in place of
    `title`: an id-less node tree (ids, keys and handlers inside are ignored).
    An older Tern ignores it."""
    aria: str | None
    href: str | None
    grow: float | None
    shrink: float | None
    basis: float | Literal["content"] | None
    transition: Transition | str | None
    """Makes the node a layout-transition container: descendants with a
    `motion_key` glide to their new boxes when a later render moves them."""
    transition_ms: float | None
    """The `transition`'s duration in ms (default 200, at most 1000; 0 snaps)."""
    motion_key: str | None
    """The node's identity within its nearest `transition` container, kept
    across parents (unlike `key`), so it glides to a new parent."""
    drag: str | None
    """Lets the user drag the node's children to another index (a finger
    drags after a long press): the release sends `action` with this `act`,
    `item` the child's id and `value` its new 0-based index."""
    drop: str | None
    """Lets the user drop a `drag` container's child on the node: the release
    sends `action` with this `act`, `item` the child's id and `value`
    `"before"` or `"after"`."""
    props: Mapping[str, Json] | None
    """Extra props set untyped, merged last (an escape hatch for newer props)."""


class Common(BaseProps, total=False):
    """Every common prop: `BaseProps` plus `title`, `min`, `max` and `actions`."""

    title: str | None
    min: Bounds | None
    max: Bounds | None
    actions: Actions | None


class CommonNoTitle(BaseProps, total=False):
    """Common props for kinds whose `title` is their own."""

    min: Bounds | None
    max: Bounds | None
    actions: Actions | None


class CommonNoMax(BaseProps, total=False):
    """Common props for kinds whose `max` is their own."""

    title: str | None
    min: Bounds | None
    actions: Actions | None


class CommonNoMin(BaseProps, total=False):
    """Common props for kinds whose `min` is their own (`split`)."""

    title: str | None
    max: Bounds | None
    actions: Actions | None


class CommonNoBounds(BaseProps, total=False):
    """Common props for kinds whose `min` and `max` are their own (`chart`)."""

    title: str | None
    actions: Actions | None


class PickerCommon(BaseProps, total=False):
    """Common props for `picker`, whose `title` and `actions` are its own."""

    min: Bounds | None
    max: Bounds | None


class CommonNoActions(BaseProps, total=False):
    """Common props for kinds whose `actions` are their own buttons
    (`attachment`, `message`)."""

    title: str | None
    min: Bounds | None
    max: Bounds | None


_EVENT_HANDLERS = (
    ("on_toggle", "toggle"),
    ("on_select", "select"),
    ("on_activate", "activate"),
    ("on_range", "range"),
    ("on_change", "change"),
    ("on_comment", "comment"),
    ("on_uncomment", "uncomment"),
    ("on_editing", "editing"),
    ("on_focus", "focus"),
    ("on_edit", "edit"),
    ("on_undo", "undo"),
    ("on_send", "send"),
)
_EVENT_ROUTES = frozenset(r for _, r in _EVENT_HANDLERS)
_COMMON = (
    "key", "role", "tone", "hidden", "mark", "title", "hovercard", "aria", "href", "grow",
    "shrink", "basis", "min", "max", "actions", "transition", "drag", "drop",
)  # fmt: skip
_COMMON_RENAMED = (("transition_ms", "transitionMs"), ("motion_key", "motionKey"))
"""Common props whose keyword differs from the wire name."""


def text_props(text: Text | None) -> dict[str, Json]:
    """`{"text": s}` for a string, `{"spans": [...]}` for spans, `{}` for None."""
    if text is None:
        return {}
    if isinstance(text, str):
        return {"text": text}
    return {"spans": text}


def jsonify(value: Any) -> Json:
    """A prop value as plain JSON data: mappings to dicts, sequences to lists,
    a node to its id-less wire form."""
    if isinstance(value, (str, int, float, bool)) or value is None:
        return value
    if isinstance(value, Node):
        return value.to_json()
    if isinstance(value, Mapping):
        return {str(k): jsonify(v) for k, v in value.items()}
    if isinstance(value, (list, tuple)):
        return [jsonify(v) for v in value]
    raise TypeError(f"not a JSON value: {value!r}")


def make(
    kind: str,
    own: Mapping[str, Json],
    children: Iterable[Node | None] = (),
    common: Mapping[str, Any] | None = None,
) -> Node:
    """A node of `kind` from its own props (`None` values dropped), its
    children (`None` skipped) and the common props and handlers."""
    props: dict[str, Json] = {k: jsonify(v) for k, v in own.items() if v is not None}
    handlers: dict[str, Handler] = {}
    common = common or {}
    for name in _COMMON:
        value = common.get(name)
        if value is not None:
            props[name] = jsonify(value)
    for kw, name in _COMMON_RENAMED:
        value = common.get(kw)
        if value is not None:
            props[name] = jsonify(value)
    actions: dict[str, Json] | None = None

    def ensure_actions() -> dict[str, Json]:
        nonlocal actions
        if actions is None:
            existing = props.get("actions")
            actions = dict(existing) if isinstance(existing, dict) else {}
            props["actions"] = actions
        return actions

    for gesture in ("click", "dblclick"):
        fn = common.get(f"on_{gesture}")
        if fn is not None:
            acts = ensure_actions()
            name = acts.setdefault(gesture, gesture)
            handlers[f"action:{name}"] = fn
    for key in ("menu", "hold"):
        entries = common.get(f"on_{key}")
        if entries:
            acts = ensure_actions()
            names = list(acts.get(key) or [])
            ids = {e if isinstance(e, str) else e.get("id") for e in names if isinstance(e, (str, dict))}
            for name, fn in entries.items():
                if name not in ids:
                    names.append(name)
                handlers[f"action:{name}"] = fn
            acts[key] = names
    for name, fn in (common.get("on_action") or {}).items():
        handlers[f"action:{name}"] = fn
    for py, route in _EVENT_HANDLERS:
        fn = common.get(py)
        if fn is not None:
            handlers[route] = fn
    extra = common.get("props")
    if extra:
        props.update(jsonify(extra))
    return Node(kind, props, [c for c in children if c is not None], handlers)


def route(handlers: Mapping[str, Handler], event: Event) -> Handler | None:
    """The handler among a node's `handlers` that `event` runs, if any."""
    if isinstance(event, ActionEvent):
        if event.act is None:
            return None
        if isinstance(event.value, str):
            fn = handlers.get(f"action:{event.act}={event.value}")
            if fn is not None:
                return fn
        return handlers.get(f"action:{event.act}")
    if event.ev is not None and event.ev in _EVENT_ROUTES:
        return handlers.get(event.ev)
    return None
