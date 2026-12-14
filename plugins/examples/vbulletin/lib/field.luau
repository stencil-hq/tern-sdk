-- The native input owns editing, IME, undo and selection. The service keeps
-- the committed text and UTF-8 caret for submissions and toolbar commands.

local Field = {}

export type F = { t: string, c: number }

function Field.new(text: string?): F
	local t = text or ""
	return { t = t, c = #t }
end

local function splice(f: F, from: number, to: number, text: string)
	f.t = string.sub(f.t, 1, from) .. text .. string.sub(f.t, to + 1)
	f.c = from + #text
end

-- Inserts `text` at the caret.
function Field.insert(f: F, text: string)
	splice(f, f.c, f.c, text)
end

-- Wraps the caret in `open` and `close` (a BBCode tag pair), caret between.
function Field.wrap(f: F, open: string, close: string)
	splice(f, f.c, f.c, open .. close)
	f.c -= #close
end

function Field.node(name: string, f: F, props: { [string]: any }?): Node
	local p: { [string]: any } = props or {}
	p.tag = if p.multiline then "textarea" else "input"
	p.multiline = nil
	p.key = "f_" .. name
	p.value = f.t
	p.caret = f.c
	p.role = "vb.field"
	return { k = "el", p = p }
end

-- The field name in node id `id` (`main.vb.….f_kw` → "kw").
function Field.name_of(id: string): string?
	return string.match(id, "%.f_([%w_]+)$")
end

return Field
