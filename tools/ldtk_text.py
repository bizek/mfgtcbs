"""Write LDtk JSON the way LDtk itself writes it.

The parent project is a 4.5 MB file and every level is another 0.2-1 MB. Dumping either with
Python's own `indent=` reformats every line, so adding one level used to show up in git as the
whole project changing, and one number per line would make a large map many times its size.

    level_text(level)            -> the text of a .ldtkl file
    splice_levels(text, project) -> the project's own text with only the level entries that
                                    changed (and nextUid) replaced; everything else is the
                                    same bytes LDtk wrote
"""
import json
import re

INTS_PER_LINE = 35      # how LDtk wraps intGridCsv


def _scalar(v):
    if isinstance(v, float) and v.is_integer():
        v = int(v)      # LDtk writes 300, not 300.0
    return json.dumps(v, ensure_ascii=False)


def _is_number(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def _array(v, compact_strings=False):
    """[1,2] for numbers, [ "a", "b" ] for text (params keep theirs tight)."""
    if not v:
        return "[]"
    if all(_is_number(x) for x in v):
        return "[" + ",".join(_scalar(x) for x in v) + "]"
    inner = ", ".join(_inline(x) for x in v)
    return f"[{inner}]" if compact_strings else f"[ {inner} ]"


def _inline(v, key=None):
    if isinstance(v, dict):
        if not v:
            return "{}"
        return "{ " + ", ".join(f'"{k}": {_inline(x, k)}' for k, x in v.items()) + " }"
    if isinstance(v, list):
        return _array(v, compact_strings=key == "params")
    return _scalar(v)


def _field_instance(fi, tabs):
    """One line, except that a text value in realEditorValues opens onto its own lines."""
    parts = []
    for k, v in fi.items():
        if k == "realEditorValues" and v:
            vals = []
            for ev in v:
                if ev and any(isinstance(p, str) for p in ev.get("params", [])):
                    pad = "\t" * (tabs + 1)
                    vals.append("{\n" + ",\n".join(f'{pad}"{ek}": {_inline(ex, ek)}'
                                                   for ek, ex in ev.items())
                                + "\n" + "\t" * tabs + "}")
                else:
                    vals.append(_inline(ev))
            parts.append(f'"{k}": [' + ",".join(vals) + "]")
        else:
            parts.append(f'"{k}": {_inline(v, k)}')
    return "{ " + ", ".join(parts) + " }"


def _block(obj, tabs):
    """A dict with one key per line, at `tabs` indentation (the opening brace is not indented)."""
    pad = "\t" * (tabs + 1)
    lines = []
    for k, v in obj.items():
        if isinstance(v, dict) and k == "__header__":
            text = _block(v, tabs + 1)
        elif isinstance(v, list) and v and k == "intGridCsv":
            rows = [",".join(map(str, v[i:i + INTS_PER_LINE]))
                    for i in range(0, len(v), INTS_PER_LINE)]
            text = "[\n" + ",\n".join(pad + "\t" + r for r in rows) + "\n" + pad + "]"
        elif isinstance(v, list) and v and isinstance(v[0], dict):
            if k in ("layerInstances", "entityInstances"):
                items = [_block(x, tabs + 2) for x in v]
            elif k == "fieldInstances":
                items = [_field_instance(x, tabs + 2) for x in v]
            else:
                items = [_inline(x) for x in v]
            if k == "__neighbours":
                text = f"[{items[0]}]" if len(items) == 1 else "[ " + ", ".join(items) + " ]"
            else:
                text = "[\n" + ",\n".join(pad + "\t" + it for it in items) + "\n" + pad + "]"
        else:
            text = _inline(v, k)
        lines.append(f'{pad}"{k}": {text}')
    return "{\n" + ",\n".join(lines) + "\n" + "\t" * tabs + "}"


def level_text(level):
    return _block(level, 0)


def splice_levels(text, project):
    """`text` is the project file as it stands, `project` the parsed copy with levels added,
    replaced or removed. Raises instead of returning anything that would not parse back to
    exactly `project`."""
    head = re.search(r'\n\t"levels": \[', text)
    if head is None:
        raise ValueError("project file has no top-level levels array in LDtk's layout")
    decoder = json.JSONDecoder()
    old = {}                        # identifier -> (entry, its original text)
    i = head.end()
    while True:
        while text[i] in " \t\r\n,":
            i += 1
        if text[i] == "]":
            break
        entry, end = decoder.raw_decode(text, i)
        old[entry["identifier"]] = (entry, text[i:end])
        i = end

    parts = []
    for lv in project["levels"]:
        was = old.get(lv["identifier"])
        parts.append(was[1] if was and was[0] == lv else _block(lv, 2))
    body = "\n\t\t" + ",\n\t\t".join(parts) + "\n\t" if parts else ""
    out = text[:head.end()] + body + text[i:]
    out, n = re.subn(r'(\n\t"nextUid": )\d+', lambda m: m.group(1) + str(project["nextUid"]), out)
    if n != 1:
        raise ValueError(f"expected one top-level nextUid, found {n}")
    if json.loads(out) != project:
        raise ValueError("spliced project text does not match the project; nothing written")
    return out
