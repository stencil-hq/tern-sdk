-- tern.kit: the keyed renderer every bundle draws with, and the Tier-B
-- helpers built on it.
--
-- A view (`tern.kit.view()`) owns the nodes one UI instance declares. Each
-- render pass declares the whole tree it wants under a host (the instance
-- root, or a virtual list's row); the view then sends only what changed:
-- props that differ, children that moved (the fewest inserts: the longest run
-- already in order stays), nodes that changed parent (one insert, the node,
-- its focus, draft and composition kept) and the removal of what the pass
-- didn't declare (once, at the topmost node it owned). Bindings retire with
-- their nodes. Nothing lives in this module: it is frozen, and each view
-- keeps its own state.
--
-- Keys are lexical. `kit.el(parent, key, …)` keys a child in its parent's
-- scope (`parent.key .. "/" .. key`); `kit.place(scope, key, parent, …)`
-- keys it in another scope, so siblings that move between parents (a card
-- between lanes) keep one identity. A key declared twice in one pass, by
-- another host, or after its view faulted is an error, never a guess.
local kit = {}

local MAX_NODES = 8192
local MAX_KEY = 128
-- A key part longer than this is shortened to a prefix and a stable hash.
local MAX_PART = 48

-- Props the view interprets; every other named prop is an attribute (a
-- string or number sets it, `true` sets "true", nil or `false` unsets it).
local RESERVED = {
	class = true,
	text = true,
	icon = true,
	svg = true,
	value = true,
	on = true,
	keys = true,
	debounce = true,
	drag = true,
	motion = true,
	swipe = true,
	layer = true,
	anchor = true,
	vlist = true,
	fragment = true,
	embed = true,
	follow = true,
	canvas = true,
	split = true,
	slider = true,
}
-- Events the host delivers without a binding: claimed chords, swipes, menu
-- and alert answers, a follow's pin, a split's release, a canvas's hit
-- regions and a slider's steps.
local UNBOUND = {
	shortcut = true,
	swipe = true,
	menu = true,
	confirm = true,
	follow = true,
	resize = true,
	hit = true,
	hover = true,
	step = true,
	change = true,
}
-- Events whose value is what the field now shows.
local HEARD = { input = true, submit = true, blur = true }
local ESCAPE = { ["/"] = "%2F", ["%"] = "%25" }

-- FNV-1a, exact in doubles: the prime is 2^24 + 403.
local function hash(s: string): string
	local h = 2166136261
	for i = 1, #s do
		h = bit32.bxor(h, string.byte(s, i))
		h = (bit32.lshift(h, 24) + h * 403) % 4294967296
	end
	return string.format("%08x", h)
end

-- One key part: `/` and `%` escaped (a part never splits into two scopes),
-- long data-derived parts bounded.
local function part(k: any): string
	local t = type(k)
	if t == "number" then
		if k ~= math.floor(k) then
			error("UI key must be an integer or a string", 3)
		end
		k = tostring(k)
	elseif t ~= "string" or k == "" then
		error("UI key must be a non-empty string or an integer", 3)
	end
	if string.find(k, "[/%%]") then
		k = (string.gsub(k, "[/%%]", ESCAPE))
	end
	if #k > MAX_PART then
		k = string.sub(k, 1, 32) .. "~" .. hash(k)
	end
	return k
end

-- Option tables compare by their fields (one nested level: a swipe's
-- `reveal`), so a fresh literal with the same options sends nothing.
local function flat(a, b): boolean
	for k, v in pairs(a) do
		if b[k] ~= v then
			return false
		end
	end
	for k in pairs(b) do
		if a[k] == nil then
			return false
		end
	end
	return true
end

local function same(a, b): boolean
	if a == b then
		return true
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end
	for k, v in pairs(a) do
		local w = b[k]
		if v ~= w and not (type(v) == "table" and type(w) == "table" and flat(v, w)) then
			return false
		end
	end
	for k in pairs(b) do
		if a[k] == nil then
			return false
		end
	end
	return true
end

-- Deepest nesting a canvas's items compare through: the host nests 8 groups,
-- each an item holding its item list.
local MAX_DEPTH = 24

-- Whether `a` and `b` are equal all the way down (a canvas's items, `clip`
-- and `transform` groups included), so a fresh drawing of the same scene
-- sends nothing.
local function deep(a, b, depth: number): boolean
	if a == b then
		return true
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end
	if depth > MAX_DEPTH then
		error("UI canvas items nest too deep", 0)
	end
	for k, v in pairs(a) do
		if not deep(v, b[k], depth + 1) then
			return false
		end
	end
	for k in pairs(b) do
		if a[k] == nil then
			return false
		end
	end
	return true
end

-- What a node was drawn with, kept apart from the caller's tables (which a
-- later pass may reuse and change in place).
local function copy(a, depth: number)
	if type(a) ~= "table" then
		return a
	end
	if depth > MAX_DEPTH then
		error("UI canvas items nest too deep", 0)
	end
	local t = table.clone(a)
	for k, v in pairs(t) do
		if type(v) == "table" then
			t[k] = copy(v, depth + 1)
		end
	end
	return t
end

-- A split's basis (its first pane's fraction, as `resize` reports it) in the
-- basis points the host takes.
local function points(f: number): number
	return math.clamp(math.round(f * 10000), 0, 10000)
end

-- Most steps a slider takes (the host's bound).
local MAX_STEPS = 1001

-- A number's shortest text that reads back as the same number.
local function exact(x: number): string
	local s = string.format("%.15g", x)
	if tonumber(s) ~= x then
		s = string.format("%.17g", x)
	end
	return s
end

-- A slider step's text: `format(value)`, else the value itself.
local function stepText(x: number, format): string
	if format then
		return tostring(format(x))
	end
	return string.format("%.10g", x)
end

-- What a node keeps of how it was drawn; a remount forgets it.
local DRAWN = table.freeze({
	"class",
	"text",
	"icon",
	"svg",
	"value",
	"field",
	"debounce",
	"keys",
	"drag",
	"motion",
	"swipe",
	"layer",
	"anchor",
	"vlist",
	"fragment",
	"embed",
	"follow",
	"canvas",
	"split",
	"slider",
	"kids",
	"dep",
})

-- A split slot: a child node, its full key, or its key part in `n`'s scope.
local function slotKey(n, ref): string
	if type(ref) == "table" and type(ref.key) == "string" then
		return ref.key
	end
	if type(ref) == "string" and n.prefix ~= "" and string.sub(ref, 1, #n.prefix) == n.prefix then
		return ref
	end
	return n.prefix .. part(ref)
end

-- A split's resolved slots (`first`/`left`/`[1]`, `grip`/`[2]`,
-- `second`/`right`/`[3]`), axis (`column`, or `dir` "col"/"column") and basis
-- points (`bp`/`basisPoints`, or a `ratio` 0–1; default even).
local function splitOf(n, s)
	if type(s) ~= "table" then
		error("split takes { first, grip, second, bp, column }", 5)
	end
	local first = s.first or s.left or s[1]
	local grip = s.grip or s[2]
	local second = s.second or s.right or s[3]
	if first == nil or grip == nil or second == nil then
		error("split requires first, grip, and second child keys", 5)
	end
	local bp = s.bp or s.basisPoints
	if bp == nil then
		bp = if s.ratio ~= nil then points(s.ratio) else 5000
	end
	if type(bp) ~= "number" or not (bp >= 0 and bp <= 10000) or bp ~= math.floor(bp) then
		error("split bp is a whole number of basis points from 0 to 10000", 5)
	end
	first, grip, second = slotKey(n, first), slotKey(n, grip), slotKey(n, second)
	if first == grip or first == second or grip == second then
		error("split slots must be distinct", 5)
	end
	local column = if s.column ~= nil then s.column == true else (s.dir == "col" or s.dir == "column")
	return { first = first, grip = grip, second = second, column = column, bp = bp }
end

-- ----------------------------------------------------------------- the view

function kit.view()
	local v = {}
	-- Owned nodes by key, and each host's root record by host key.
	local nodes = {}
	local roots = {}
	local count = 0
	local pass = 0
	-- The pass under way: its host root and the instance's UI.
	local cur = nil
	local ui = nil
	-- Set while a pass runs; a pass that raised leaves the view faulted.
	local busy = false

	local function forget(n)
		nodes[n.key] = nil
		local root = roots[n.host]
		if root then
			root.set[n.key] = nil
		end
		count -= 1
	end

	local function forgetHost(host: string)
		local root = roots[host]
		if root == nil then
			return
		end
		for k in pairs(root.set) do
			nodes[k] = nil
			count -= 1
		end
		roots[host] = nil
	end

	-- The rows of a virtual list (`list#<id>`) retire with it.
	local function forgetRows(list: string)
		local prefix = list .. "#"
		for host in pairs(roots) do
			if string.sub(host, 1, #prefix) == prefix then
				forgetHost(host)
			end
		end
	end

	-- Forget `n` and the descendants this pass hasn't claimed: the host
	-- removed them with it.
	local function drop(n)
		forget(n)
		if n.vlist then
			forgetRows(n.key)
		end
		local kids = n.kids
		if kids then
			for _, k in ipairs(kids) do
				local m = nodes[k]
				if m and m.parent == n.key and m.pass ~= pass then
					drop(m)
				end
			end
		end
	end

	-- A canvas or a slider can't turn back into a plain node in place, nor a
	-- split change its slots or axis: the host draws the node again, empty,
	-- and this pass declares its children anew.
	local function remount(n)
		local k = n.key
		if n.root then
			error("UI row " .. k .. " cannot drop its canvas, slider or split", 5)
		end
		ui.remove(k)
		local kids = n.kids
		if kids then
			for _, c in ipairs(kids) do
				local m = nodes[c]
				if m and m.parent == k and m.pass ~= pass then
					drop(m)
				end
			end
		end
		if n.vlist then
			forgetRows(k)
		end
		for _, f in ipairs(DRAWN) do
			n[f] = nil
		end
		n.attrs = {}
		n.binds = {}
		n.born = pass
		n.came = pass
		ui.el(k, n.parent, n.tag)
	end

	local function apply(n, p)
		-- `false` drops a native prop as nil does.
		local sp = if p.split then splitOf(n, p.split) else nil
		local was = n.split
		if
			(n.canvas ~= nil and not p.canvas)
			or (n.slider ~= nil and not p.slider)
			or (
				was ~= nil
				and (
					sp == nil
					or sp.first ~= was.first
					or sp.grip ~= was.grip
					or sp.second ~= was.second
					or sp.column ~= was.column
				)
			)
		then
			remount(n)
		end
		local k = n.key
		local attrs = n.attrs
		for name, x in pairs(p) do
			if not RESERVED[name] then
				if type(name) ~= "string" then
					error("UI props are named fields", 4)
				end
				local tx = type(x)
				if x == true then
					x = "true"
				elseif x == false then
					x = nil
				elseif tx == "number" then
					x = tostring(x)
				elseif tx ~= "string" then
					error("attribute " .. name .. " takes a string", 4)
				end
				local was = attrs[name]
				if x == nil then
					if was ~= nil then
						attrs[name] = nil
						ui.unset(k, name)
					end
				elseif was ~= x then
					attrs[name] = x
					ui.attr(k, name, x)
				end
			end
		end
		for name in pairs(attrs) do
			if p[name] == nil then
				attrs[name] = nil
				ui.unset(k, name)
			end
		end
		local c = p.class
		if c ~= n.class then
			n.class = c
			ui.classes(k, c or "")
		end
		local t = p.text
		if type(t) == "number" then
			t = tostring(t)
		end
		if t ~= nil and n.kids then
			-- Text replaces the children an earlier pass declared.
			for _, c in ipairs(n.kids) do
				local m = nodes[c]
				if m and m.parent == k and m.pass ~= pass then
					ui.remove(c)
					drop(m)
				end
			end
			n.kids = nil
		end
		if t ~= n.text then
			n.text = t
			ui.text(k, t or "")
		end
		if p.icon ~= nil and p.icon ~= n.icon then
			n.icon = p.icon
			ui.icon(k, p.icon)
		end
		if p.svg ~= nil and p.svg ~= n.svg then
			n.svg = p.svg
			ui.svg(k, p.svg)
		end
		-- A field's value goes out only when it differs from what the field
		-- shows (what it was sent or last heard typing): an echo of the
		-- user's own typing never moves the caret or ends a composition.
		if p.value ~= nil then
			n.field = true
			if p.value ~= n.value then
				n.value = p.value
				ui.field(k, p.value)
			end
		end
		if p.debounce ~= nil and p.debounce ~= n.debounce then
			n.debounce = p.debounce
			ui.debounce(k, p.debounce)
		end
		local on = p.on
		if on then
			local binds = n.binds
			for ev in pairs(on) do
				if not binds[ev] and not UNBOUND[ev] then
					binds[ev] = true
					ui.bind(k, ev)
				end
			end
		end
		n.on = on
		-- `keys` maps a chord to its action, or to `{action, label,
		-- category}` naming it in the palette and keyboard settings.
		local keys, had = p.keys, n.keys
		if keys or had then
			if keys then
				for chord, claim in pairs(keys) do
					if had == nil or not same(had[chord], claim) then
						if type(claim) == "table" then
							ui.shortcut(k, chord, claim.action, claim)
						else
							ui.shortcut(k, chord, claim)
						end
					end
				end
			end
			if had then
				for chord in pairs(had) do
					if keys == nil or keys[chord] == nil then
						ui.shortcut(k, chord, "")
					end
				end
			end
			n.keys = keys
		end
		if not same(p.drag, n.drag) then
			n.drag = p.drag
			if p.drag then
				ui.drag(k, p.drag.payload, p.drag)
			end
		end
		if not same(p.motion, n.motion) then
			n.motion = p.motion
			ui.motion(k, p.motion)
		end
		if not same(p.swipe, n.swipe) then
			n.swipe = p.swipe
			ui.swipe(k, p.swipe)
		end
		if p.layer ~= nil and not same(p.layer, n.layer) then
			n.layer = p.layer
			if type(p.layer) == "string" then
				ui.layer(k, p.layer)
			else
				ui.layer(k, p.layer.tier, p.layer)
			end
		end
		if p.anchor ~= nil and not same(p.anchor, n.anchor) then
			n.anchor = p.anchor
			ui.anchor(k, p.anchor.target, p.anchor)
		end
		local list = p.vlist
		if not same(list, n.vlist) then
			if n.vlist and (list == nil or list.handle ~= n.vlist.handle) then
				forgetRows(k)
			end
			n.vlist = list
			if list == nil then
				ui.vlist(k, nil, 0)
			elseif list.columns then
				ui.vgrid(k, list.handle, list.stride, list.columns)
			else
				ui.vlist(k, list.handle, list.stride)
			end
		end
		if p.fragment and not n.fragment then
			n.fragment = true
			ui.fragment(k)
		end
		if p.embed ~= nil and not same(p.embed, n.embed) then
			n.embed = p.embed
			ui.embed(k, p.embed.kind, p.embed.value)
		end
		-- A scroller kept at its end as content grows; `false` or nil lets go.
		local follow = if p.follow then true else nil
		if follow ~= n.follow then
			n.follow = follow
			ui.follow(k, follow == true)
		end
		local items = p.canvas
		if items and not deep(items, n.canvas, 0) then
			n.canvas = copy(items, 0)
			ui.canvas(k, items)
		end
		local sl = p.slider
		if sl then
			if type(sl) ~= "table" then
				error("slider takes { label, min, max, step, unit, format, value, disabled }", 4)
			end
			local r = n.slider
			local lo, hi, by, fmt, unit = sl.min or 0, sl.max, sl.step or 1, sl.format, sl.unit or ""
			if r == nil or r.min ~= lo or r.max ~= hi or r.step ~= by or r.format ~= fmt or r.unit ~= unit then
				if
					type(lo) ~= "number"
					or type(hi) ~= "number"
					or type(by) ~= "number"
					or type(unit) ~= "string"
					or not (by > 0 and by < math.huge)
					or not (hi >= lo and hi - lo < math.huge)
				then
					error("slider takes min <= max, a positive step and a unit string", 4)
				end
				-- Steps from `min` by `step`; a range the step doesn't divide
				-- still ends at `max` itself, and both ends stay exact.
				local count = math.floor((hi - lo) / by + 1e-9) + 1
				if (count == 1 and hi > lo) or hi - (lo + (count - 1) * by) > by * 1e-9 then
					count += 1
				end
				if count > MAX_STEPS then
					error("slider takes at most " .. MAX_STEPS .. " steps", 4)
				end
				local nums, steps, values = table.create(count), table.create(count), table.create(count)
				for i = 1, count do
					local x = if i == count
						then hi
						elseif i == 1 then lo
						else tonumber(string.format("%.10g", lo + (i - 1) * by)) :: number
					nums[i] = x
					values[i] = exact(x)
					steps[i] = stepText(x, fmt) .. unit
				end
				r = {
					min = lo,
					max = hi,
					step = by,
					format = fmt,
					unit = unit,
					nums = nums,
					steps = steps,
					values = values,
					count = count,
				}
			end
			local label, disabled, at = sl.label or "", sl.disabled == true, sl.value or lo
			if type(label) ~= "string" or type(at) ~= "number" or at ~= at then
				error("slider takes a label and a number value", 4)
			end
			-- The step nearest the value (the last two may lie closer than a step).
			local count = r.count
			local i = math.clamp(math.round((at - lo) / by), 0, count - 1)
			if count >= 2 and i >= count - 2 then
				local nums = r.nums
				i = if math.abs(at - nums[count]) < math.abs(at - nums[count - 1]) then count - 1 else count - 2
			end
			if r ~= n.slider or r.label ~= label or r.disabled ~= disabled or r.value ~= i then
				r.label, r.disabled, r.value = label, disabled, i
				n.slider = r
				ui.slider(k, { label = label, steps = r.steps, values = r.values, value = i, disabled = disabled })
			end
		end
		-- A split goes out once its slots are declared, as the pass settles.
		if sp ~= nil then
			n.splitNext = sp
			table.insert(cur.splits, n)
		end
	end

	local function declare(scope, key, parent, tag: string, props)
		if cur == nil then
			error("UI nodes are declared inside a render pass", 3)
		end
		if scope.v ~= v or parent.v ~= v then
			error("UI scope belongs to another view", 3)
		end
		local host = cur.host
		if scope.host ~= host or parent.host ~= host then
			error("UI scope belongs to another host", 3)
		end
		if parent.pass ~= pass then
			error("UI parent " .. parent.key .. " is not declared in this pass", 3)
		end
		if parent.kept == pass then
			error("UI parent " .. parent.key .. " is a kept memo", 3)
		end
		local k = scope.prefix .. part(key)
		if #k > MAX_KEY then
			error("UI key exceeds " .. MAX_KEY .. " bytes: " .. k, 3)
		end
		local n = nodes[k]
		if n then
			if n.host ~= host then
				error("UI key " .. k .. " belongs to another host", 3)
			end
			if n.pass == pass then
				error("duplicate UI key " .. k, 3)
			end
			if n.tag ~= tag then
				ui.remove(k)
				drop(n)
				n = nil
			end
		end
		local p = parent.key
		if n == nil then
			if count >= MAX_NODES then
				error("UI node budget exceeded", 3)
			end
			count += 1
			ui.el(k, p, tag)
			n = { v = v, key = k, prefix = k .. "/", tag = tag, host = host, parent = p, attrs = {}, binds = {} }
			nodes[k] = n
			cur.set[k] = true
			n.born = pass
			n.came = pass
		elseif n.parent ~= p then
			ui.insert(k, p, nil)
			n.parent = p
			n.came = pass
		end
		n.pass = pass
		n.owner = scope
		n.ctx = nil
		if parent.npass ~= pass then
			parent.npass = pass
			parent.next = {}
			table.insert(cur.touched, parent)
		end
		table.insert(parent.next, k)
		if props then
			apply(n, props)
		end
		return n
	end

	-- Puts `parent`'s children in the declared order with the fewest moves.
	local function order(parent)
		local want = parent.next
		local have = parent.kids
		local now = {}
		local size = 0
		if have then
			for _, k in ipairs(have) do
				local m = nodes[k]
				if m and m.pass == pass and m.parent == parent.key and m.came ~= pass then
					size += 1
					now[size] = k
				end
			end
		end
		for _, k in ipairs(want) do
			if nodes[k].came == pass then
				size += 1
				now[size] = k
			end
		end
		local moved = false
		for i, k in ipairs(want) do
			if now[i] ~= k then
				moved = true
				break
			end
		end
		if not moved then
			return
		end
		local at = {}
		for i, k in ipairs(now) do
			at[k] = i
		end
		-- The longest run already in order stays; the rest move before
		-- their next sibling, last first.
		local tails, prev, len = {}, {}, 0
		for i, k in ipairs(want) do
			local x = at[k]
			local lo, hi = 1, len
			while lo <= hi do
				local mid = (lo + hi) // 2
				if at[want[tails[mid]]] < x then
					lo = mid + 1
				else
					hi = mid - 1
				end
			end
			tails[lo] = i
			prev[i] = if lo > 1 then tails[lo - 1] else 0
			if lo > len then
				len = lo
			end
		end
		local stays = {}
		local i = tails[len]
		while i ~= nil and i > 0 do
			stays[i] = true
			i = prev[i]
		end
		for j = #want, 1, -1 do
			if not stays[j] then
				ui.insert(want[j], parent.key, want[j + 1])
			end
		end
	end

	local function settle(root)
		for _, parent in ipairs(root.touched) do
			order(parent)
			parent.kids = parent.next
			parent.next = nil
		end
		table.clear(root.touched)
		local gone = nil
		for k in pairs(root.set) do
			local n = nodes[k]
			if n.pass ~= pass then
				gone = gone or {}
				table.insert(gone, n)
			elseif n.npass ~= pass then
				n.kids = nil
			end
		end
		if gone ~= nil then
			-- One removal at the topmost node: its subtree goes with it.
			for _, n in ipairs(gone) do
				local p = n.parent
				local up = nodes[p]
				if p == root.key or (up and up.pass == pass) then
					ui.remove(n.key)
				end
			end
			for _, n in ipairs(gone) do
				forget(n)
				if n.vlist then
					forgetRows(n.key)
				end
			end
		end
		local splits = root.splits
		if #splits > 0 then
			-- A split's slots are children it declared this pass; once it is
			-- bound they keep their elements (the host binds them once).
			for _, n in ipairs(splits) do
				local sp, was = n.splitNext, n.split
				n.splitNext = nil
				for _, slot in ipairs({ sp.first, sp.grip, sp.second }) do
					local m = nodes[slot]
					if m == nil or m.pass ~= pass or m.parent ~= n.key then
						error("UI split slot " .. slot .. " is not a child of " .. n.key .. " in this pass", 0)
					end
					if was and m.born == pass then
						error("UI split slot " .. slot .. " was drawn again under its bound split", 0)
					end
				end
				if was == nil or was.bp ~= sp.bp then
					ui.split(n.key, sp.first, sp.grip, sp.second, sp.bp, sp.column)
				end
				n.split = sp
			end
			table.clear(splits)
		end
	end

	-- Marks a kept subtree as declared, children in their places.
	local function keep(n)
		n.kept = pass
		n.npass = pass
		n.next = n.kids
		local kids = n.kids
		if kids then
			for _, k in ipairs(kids) do
				local m = nodes[k]
				if m and m.parent == n.key and m.pass ~= pass then
					m.pass = pass
					keep(m)
				end
			end
		end
	end

	-- Renders `body(root, ...)` under `host` ("" is the instance root, else a
	-- virtual list's row, which `props` patch like any node), then settles.
	function v.render(u, host: string, props, body, ...)
		if busy then
			error("UI view faulted in an earlier pass", 2)
		end
		if type(host) ~= "string" then
			error("UI host must be a key", 2)
		end
		local root = roots[host]
		if root == nil then
			root = {
				v = v,
				key = host,
				prefix = if host == "" then "" else host .. "/",
				host = host,
				root = true,
				set = {},
				touched = {},
				splits = {},
				attrs = {},
				binds = {},
			}
			roots[host] = root
		end
		busy = true
		pass += 1
		cur, ui = root, u
		root.pass = pass
		root.ctx = nil
		table.clear(root.splits)
		if props then
			if host == "" then
				error("the instance root takes no props", 2)
			end
			apply(root, props)
		end
		body(root, ...)
		settle(root)
		cur, ui = nil, nil
		busy = false
	end

	-- Delivers `ev` to the handler its node declared (`on[ev.ev]`) as
	-- `handler(ui, ev, node)`; false when no live node handles it.
	function v.event(u, ev): boolean
		local n = nodes[ev.key] or roots[ev.key]
		if n == nil then
			return false
		end
		local e = ev.ev
		if n.field and HEARD[e] then
			n.value = ev.value
		elseif e == "resize" then
			-- The user dragged the split: restating that basis is an echo,
			-- restating the old one moves it back.
			local s, f = n.split, tonumber(ev.value)
			if s and f then
				s.bp = points(f)
			end
		elseif e == "step" or e == "change" then
			local s, i = n.slider, tonumber(ev.value)
			if s and i then
				s.value = i
			end
		end
		local f = n.on and n.on[e]
		if f == nil then
			return false
		end
		f(u, ev, n)
		return true
	end

	-- Sets a field's text from a handler (clearing a submitted entry); the
	-- next pass compares against it.
	function v.field(u, key: string, value: string)
		local n = nodes[key]
		if n then
			n.field = true
			n.value = value
		end
		u.field(key, value)
	end

	-- Presents or hides live node `key` in a layer tier from a handler or a
	-- timer (a tooltip on hover); the next pass compares against it.
	function v.layer(u, key: string, tier: string)
		local n = nodes[key]
		if n and n.layer ~= tier then
			n.layer = tier
			u.layer(key, tier)
		end
	end

	-- Adds `f` to node `n`'s `ev` handlers for this pass, after the one its
	-- props gave (whose table stays the caller's).
	function v.on(n, ev: string, f)
		if n.v ~= v or n.pass ~= pass or cur == nil then
			error("kit.on takes a node declared in this pass", 3)
		end
		local on = if n.on then table.clone(n.on) else {}
		local was = on[ev]
		on[ev] = if was
			then function(u, e, node)
				was(u, e, node)
				f(u, e, node)
			end
			else f
		n.on = on
		if not n.binds[ev] and not UNBOUND[ev] then
			n.binds[ev] = true
			ui.bind(n.key, ev)
		end
	end

	-- Whether `key` is a live node or host of this view.
	function v.has(key: string): boolean
		return nodes[key] ~= nil or roots[key] ~= nil
	end

	-- The retained slot of live node or host `key`, if it has one.
	function v.slot(key: string)
		local n = nodes[key] or roots[key]
		return n and n.slot
	end

	-- A host retired by its owner (a virtual list's `retire` hook): its
	-- nodes are gone, so the view only forgets them.
	function v.forget(host: string)
		forgetHost(host)
	end

	-- After an unmount: everything is gone.
	function v.reset()
		table.clear(nodes)
		table.clear(roots)
		count = 0
		cur, ui, busy = nil, nil, false
	end

	function v.memo(n, dep): boolean
		if n.v ~= v or n.pass ~= pass or cur == nil then
			error("memo takes a node declared in this pass", 3)
		end
		if n.npass == pass then
			error("memo must come before the node's children", 3)
		end
		if dep ~= nil and n.dep == dep and n.born ~= pass then
			keep(n)
			return true
		end
		n.dep = dep
		return false
	end

	v.declare = declare
	return table.freeze(v)
end

-- `parent`'s child `key`, keyed in `parent`'s scope.
function kit.el(parent, key, tag: string, props)
	return parent.v.declare(parent, key, parent, tag, props)
end

-- A child of `parent` keyed in `scope`: it keeps its identity (node, focus,
-- state) when a later pass places it under another parent of that scope.
function kit.place(scope, key, parent, tag: string, props)
	return scope.v.declare(scope, key, parent, tag, props)
end

-- The key `key` gets in `scope`.
function kit.key(scope, key): string
	return scope.prefix .. part(key)
end

-- True when `dep` equals the one this node was last rendered with: its
-- subtree stays as it is and the caller skips declaring it. The dependency
-- must cover every input to the subtree.
function kit.memo(node, dep): boolean
	return node.v.memo(node, dep)
end

-- Context: a value every scope declared under `scope` in this pass reads.
function kit.provide(scope, name: string, value)
	local ctx = scope.ctx
	if ctx == nil then
		ctx = {}
		scope.ctx = ctx
	end
	ctx[name] = value
end

function kit.use(scope, name: string)
	local s = scope
	while s do
		local ctx = s.ctx
		if ctx then
			local x = ctx[name]
			if x ~= nil then
				return x
			end
		end
		s = s.owner
	end
	return nil
end

-- Adds `handler(ui, ev, node)` for `ev` on `node` (declared in this pass),
-- after the one its props gave: a helper composes behaviour onto a node the
-- caller drew (a tooltip onto its trigger). Call it each pass, like props.
function kit.on(node, ev: string, handler)
	node.v.on(node, ev, handler)
end

-- A table that lives as long as the node: view state that isn't the model's.
function kit.slot(node)
	local s = node.slot
	if s == nil then
		s = {}
		node.slot = s
	end
	return s
end

-- ---------------------------------------------------------------- Tier B

-- The class names helpers give their parts. A product provides its own once
-- at its root (`kit.style(root, {...})`) to keep its sheet.
local STYLE = table.freeze({
	-- A glyph's box.
	icon = "ico",
	-- A button's caption beside its glyph.
	caption = "lbl",
	-- A button with only a caption holds its text itself.
	inline = true,
	-- A segmented control's segment.
	seg = "seg-btn",
	-- A tab.
	tab = "kit-tab",
	-- A chip's remove button.
	chipX = "chip-x",
})

function kit.style(scope, style)
	kit.provide(scope, "kit.style", style)
end

local function style(scope)
	return kit.use(scope, "kit.style") or STYLE
end

local function with(base: string?, on: boolean, flag: string): string
	if not on then
		return base or ""
	end
	if base == nil or base == "" then
		return flag
	end
	return base .. " " .. flag
end

-- A host glyph in its box, hidden from assistive technology.
function kit.glyph(parent, key, name: string, class: string?)
	return kit.el(parent, key, "span", { class = class or style(parent).icon, ["aria-hidden"] = "true", icon = name })
end

-- A button: `props` (filled with `type`), an optional glyph and caption.
-- Helpers fill defaults into the props table they are given.
function kit.button(parent, key, props, icon: string?, caption: string?, look)
	local s = look or style(parent)
	if props.type == nil then
		props.type = "button"
	end
	if caption ~= nil and icon == nil and s.inline then
		props.text = caption
		caption = nil
	end
	local b = kit.el(parent, key, "button", props)
	if icon then
		kit.glyph(b, "i", icon, s.icon)
	end
	if caption ~= nil then
		kit.el(b, "l", "span", { class = s.caption, text = caption })
	end
	return b
end

-- A button that stays pressed (`aria-pressed`, the `on` class).
function kit.toggle(parent, key, props, on: boolean, icon: string?, caption: string?, look)
	props["aria-pressed"] = if on then "true" else "false"
	props.class = with(props.class, on, "on")
	return kit.button(parent, key, props, icon, caption, look)
end

-- A checkbox drawn as a button (`role=checkbox`), its mark a glyph.
function kit.checkbox(parent, key, props, checked: boolean, mark: string?)
	props.role = "checkbox"
	props["aria-checked"] = if checked then "true" else "false"
	local b = kit.button(parent, key, props)
	if mark then
		kit.glyph(b, "i", mark)
	end
	return b
end

-- One choice of a few (`role=radiogroup`): `options` are `{id, label}`,
-- `pick(ui, id)` hears a press.
function kit.segmented(parent, key, props, options, value, pick, tag: string?)
	local s = style(parent)
	props.role = "radiogroup"
	local group = kit.el(parent, key, tag or "div", props)
	for _, o in ipairs(options) do
		local on = o.id == value
		local id = o.id
		kit.button(group, id, {
			class = with(s.seg, on, "on"),
			role = "radio",
			["aria-checked"] = if on then "true" else "false",
			on = {
				click = function(u)
					pick(u, id)
				end,
			},
		}, nil, o.label)
	end
	return group
end

local MOTION = table.freeze({ flip = 280, bounce = 0, exit = 160 })

-- A tab list: `items` are `{id, label}`, `active` the selected id,
-- `pick(ui, id)` hears a press. `fill(tab, item)` draws a tab's content
-- instead of its label. Tabs glide to new places and fade out.
function kit.tabs(parent, key, props, items, active, pick, fill)
	local s = style(parent)
	props.role = "tablist"
	if props.class == nil then
		props.class = "kit-tabs kit-tabs-underline"
	end
	local list = kit.el(parent, key, "div", props)
	for _, item in ipairs(items) do
		local on = item.id == active
		local id = item.id
		local tab = kit.button(list, id, {
			class = with(item.class or s.tab, on, "on"),
			role = "tab",
			["aria-selected"] = if on then "true" else "false",
			motion = MOTION,
			on = pick and {
				click = function(u)
					pick(u, id)
				end,
			},
		}, nil, if fill then nil else item.label)
		if fill then
			fill(tab, item)
		end
	end
	return list
end

function kit.breadcrumbs(parent, key, label: string, path, pick)
	local nav = kit.el(parent, key, "nav", { class = "kit-breadcrumbs", ["aria-label"] = label })
	for i, crumb in ipairs(path) do
		local current = i == #path
		local id = crumb.id
		kit.button(nav, id, {
			class = if current then "kit-crumb kit-crumb-current" else "kit-crumb",
			["aria-current"] = current and "page",
			motion = MOTION,
			on = pick and {
				click = function(u)
					pick(u, id)
				end,
			},
		}, nil, crumb.label)
	end
	return nav
end

-- Rows to choose one from (`role=listbox`).
function kit.picker(parent, key, label: string, options, selected, pick)
	local box = kit.el(parent, key, "div", { class = "kit-rows", role = "listbox", ["aria-label"] = label })
	for _, item in ipairs(options) do
		local on = item.id == selected
		local id = item.id
		kit.button(box, id, {
			class = if on then "nav-row on" else "nav-row",
			role = "option",
			["aria-selected"] = if on then "true" else "false",
			motion = MOTION,
			on = pick and {
				click = function(u)
					pick(u, id)
				end,
			},
		}, nil, item.label)
	end
	return box
end

-- A text field whose value the caller's model owns (`props.value`): input,
-- or a textarea when `multiline`. `scope` keys it elsewhere than `parent`
-- (a field whose identity is the model's, not its place's).
function kit.field(parent, key, props, multiline: boolean?, scope)
	if props.autocomplete == nil then
		props.autocomplete = "off"
	end
	if not multiline and props.type == nil then
		props.type = "text"
	end
	return kit.place(scope or parent, key, parent, if multiline then "textarea" else "input", props)
end

-- A search field in its well: a glyph, then the field. The field is keyed in
-- `scope` (default `parent`'s) beside the well, so handlers and focus
-- requests name it the same however the well is styled. Returns the well
-- and the field.
function kit.search(parent, key, props, fieldKey, field, icon: string?, scope)
	local well = kit.el(parent, key, "div", props)
	kit.glyph(well, "i", icon or "search")
	if field.type == nil then
		field.type = "search"
	end
	return well, kit.field(well, fieldKey, field, false, scope or parent)
end

-- A labelled group of controls (`role=toolbar`).
function kit.toolbar(parent, key, props, tag: string?)
	if props.role == nil then
		props.role = "toolbar"
	end
	return kit.el(parent, key, tag or "div", props)
end

-- A chip: an optional glyph, its text, and a remove button when
-- `remove(ui)` is given.
function kit.chip(parent, key, props, icon: string?, text: string, remove, removeLabel: string?)
	local s = style(parent)
	if props.class == nil then
		props.class = "chip"
	end
	local chip = kit.el(parent, key, "span", props)
	if icon then
		kit.glyph(chip, "i", icon, s.icon)
	end
	if text ~= "" then
		kit.el(chip, "t", "span", { class = "lbl", text = text })
	end
	if remove then
		kit.button(chip, "x", {
			class = s.chipX,
			["aria-label"] = removeLabel,
			title = removeLabel,
			on = { click = remove },
		}, "x")
	end
	return chip
end

-- An empty or failed state: an optional ringed glyph, a title, a
-- description, and the actions row it returns. `look` names the parts'
-- classes (`ring`, `title`, `body`, `actions`).
local EMPTY = table.freeze({ title = "kit-empty-title", body = "kit-empty-body", actions = "kit-empty-actions" })

function kit.empty(parent, key, props, title: string, body: string, icon: string?, look)
	look = look or EMPTY
	if props.class == nil then
		props.class = "kit-empty standard"
	end
	if props.role == nil then
		props.role = "status"
	end
	local box = kit.el(parent, key, "div", props)
	if icon then
		kit.glyph(kit.el(box, "ring", "span", { class = look.ring }), "i", icon)
	end
	kit.el(box, "t", "div", { class = look.title, text = title })
	kit.el(box, "b", "div", { class = look.body, text = body })
	return kit.el(box, "a", "div", { class = look.actions })
end

-- A modal sheet on the host's layer (`props.layer`, default `sheet`):
-- `dismiss(ui)` hears Esc, a press outside and the system's back.
function kit.dialog(parent, key, props, dismiss)
	if props.role == nil then
		props.role = "dialog"
	end
	if props.layer == nil then
		props.layer = "sheet"
	end
	if dismiss then
		props.on = props.on or {}
		props.on.dismiss = dismiss
	end
	return kit.el(parent, key, "div", props)
end

-- The actions a swipe reveals under a row's edge: `actions` are
-- `{id, class, label, icon, press}`; their row's menu is their twin, so
-- they take no tab stop. Frozen `actions` (and `look`) are a constant: the
-- panel's content is drawn once per row.
function kit.swipeActions(row, key, props, actions, look)
	local panel = kit.el(row, key, "div", props)
	if table.isfrozen(actions) and kit.memo(panel, actions) then
		return panel
	end
	local s = look or style(row)
	look = { icon = s.icon, caption = s.caption }
	for _, a in ipairs(actions) do
		local press = a.press
		kit.button(panel, a.id, {
			class = a.class,
			["aria-label"] = a.label,
			title = a.label,
			tabindex = "-1",
			on = press and { click = press },
		}, a.icon, a.label, look)
	end
	return panel
end

-- Keycaps; frozen `keys` are drawn once.
function kit.kbds(parent, key, keys)
	local box = kit.el(parent, key, "span", { class = "kbds" })
	if table.isfrozen(keys) and kit.memo(box, keys) then
		return box
	end
	for i, k in ipairs(keys) do
		kit.el(box, i, "span", { class = "kbd", text = k })
	end
	return box
end

-- Labelled values in rows (`items` are `{id, label, value}`).
function kit.facts(parent, key, props, items, look)
	local group = kit.el(parent, key, "div", props)
	for _, item in ipairs(items) do
		local row = kit.el(group, item.id, "div", { class = look.row })
		kit.el(row, "l", "span", { class = look.label, text = item.label })
		kit.el(row, "v", "span", { class = look.value, text = item.value })
	end
	return group
end

-- A selection's primary name, short facts beside it and the full detail
-- below. Class names adopt the product's own (`look`).
function kit.detail(parent, key, model, look)
	local row = kit.el(parent, key, "div", { class = look.row })
	kit.el(row, "name", "span", { class = look.name, text = model.name })
	kit.el(row, "facts", "span", { class = look.facts, text = model.facts })
	kit.place(row, "detail", parent, "div", { class = look.detail, text = model.detail, title = model.detail })
	return row
end

function kit.badge(parent, key, label: string, tone: string?)
	local badge = kit.el(parent, key, "span", { class = "badge", ["data-tone"] = tone })
	kit.el(badge, "label", "span", { text = label })
	return badge
end

function kit.card(parent, key, title: string, caption: string?)
	local card = kit.el(parent, key, "section", { class = "sf-card noic" })
	local head = kit.el(card, "head", "div", { class = "sf-card-head meta" })
	kit.el(head, "title", "span", { class = "sf-head", text = title })
	kit.el(head, "caption", "span", { class = "sf-card-meta", text = caption or "" })
	return kit.el(card, "body", "div", { class = "sf-card-body" })
end

function kit.kv(parent, key, name: string, value: string)
	local item = kit.el(parent, key, "div", { class = "sf-kv-item" })
	kit.el(item, "key", "div", { class = "sf-kv-k", text = name })
	kit.el(item, "value", "div", { class = "sf-kv-v", text = value })
	return item
end

function kit.keyValues(parent, key, items)
	local list = kit.el(parent, key, "div", { class = "sf-kv" })
	for _, item in ipairs(items) do
		kit.kv(list, item.id, item.label, item.value)
	end
	return list
end

function kit.stat(parent, key, name: string, value: string, hint: string?)
	local stat = kit.el(parent, key, "div", { class = "sf-stat", role = "listitem" })
	kit.el(stat, "label", "div", { class = "sf-stat-label", text = name })
	kit.el(stat, "value", "div", { class = "sf-stat-value", text = value })
	kit.el(stat, "hint", "div", { class = "sf-stat-sub", text = hint or "" })
	return stat
end

function kit.stats(parent, key, items)
	local list = kit.el(parent, key, "div", { class = "sf-stats", role = "list" })
	for _, item in ipairs(items) do
		kit.stat(list, item.id, item.label, item.value, item.hint)
	end
	return list
end

-- A bounded column of placeholder rows. The surface stylesheet owns the
-- pulse (including reduced motion); Lua does no frame work.
function kit.skeleton(parent, key, label: string, count: number?)
	local box = kit.el(parent, key, "div", {
		class = "sf-skeleton",
		role = "status",
		["aria-label"] = label,
		["aria-busy"] = "true",
		["data-variant"] = "pulse",
		["data-shape"] = "rows",
	})
	local body = kit.el(box, "body", "div", { class = "sk-in", ["aria-hidden"] = "true" })
	local n = math.clamp(math.floor(count or 4), 1, 50)
	for i = 1, n do
		local row = kit.el(body, i, "div", { class = "sk-row" })
		kit.el(row, "dot", "i", { class = "sk-b sk-dot" })
		-- A typed custom property, never inline CSS: the sheet sizes the bar.
		kit.el(row, "bar", "i", { class = "sk-b sk-bar", ["--sk-w"] = (36 + (i * 11) % 29) .. "%" })
	end
	return box
end

function kit.pref(parent, key, name: string, hint: string?)
	local row = kit.el(parent, key, "div", { class = "pf-row" })
	local label = kit.el(row, "label", "div", { class = "pf-label" })
	kit.el(label, "name", "div", { class = "pf-name", text = name })
	kit.el(label, "hint", "div", { class = "pf-sub", text = hint or "" })
	return kit.el(row, "control", "div", { class = "pf-control" })
end

-- The drawing's width; the box stretches it (`preserveAspectRatio`).
local CHART_W = 240
-- At most this many samples are drawn.
local CHART_MAX = 1024

-- A trace of normalized samples (0–1, oldest first): a line over a faint
-- area, stretched to its box, its stroke 1.3px however it stretches.
-- `capacity` (default: the samples) is a full trace's length: a shorter one
-- is right-aligned, the newest at the right edge. `height` is the box's
-- height in px (default 100), which keeps the line 1px clear of its edges.
-- Nonfinite or missing readings break the trace instead of bridging a gap.
-- Native SVG owns the raster and the resize path. A labelled chart
-- (`props["aria-label"]`) is an image to assistive technology.
function kit.chart(parent, key, props, samples, height: number?, capacity: number?, tag: string?)
	local h = height or 100
	local n = #samples
	local cap = math.clamp(math.floor(capacity or n), 1, CHART_MAX)
	local first = math.max(1, n - cap + 1)
	local count = n - first + 1
	local line, area, run = {}, {}, {}
	local function flush()
		local m = #run // 2
		if m == 0 then
			return
		end
		local x0, y0 = run[1], run[2]
		table.insert(line, string.format("M%.1f %.1f", x0, y0))
		if m == 1 then
			table.insert(line, "h0.01")
		else
			table.insert(area, string.format("M%.1f %.1fL%.1f %.1f", x0, h, x0, y0))
			for j = 2, m do
				local step = string.format("L%.1f %.1f", run[2 * j - 1], run[2 * j])
				table.insert(line, step)
				table.insert(area, step)
			end
			table.insert(area, string.format("L%.1f %.1fZ", run[2 * m - 1], h))
		end
		table.clear(run)
	end
	for i = first, n do
		local s = samples[i]
		if type(s) == "number" and s == s and math.abs(s) < math.huge then
			local slot = math.max(0, cap + (i - first) - count)
			local x = if cap < 2 then 0.5 else slot / (cap - 1)
			local y = (1 + math.clamp(s, 0, 1) * (h - 2)) / h
			table.insert(run, x * CHART_W)
			table.insert(run, (1 - y) * h)
		else
			flush()
		end
	end
	flush()
	if props.class == nil then
		props.class = "kit-meter-trace"
	end
	if props.role == nil and props["aria-label"] ~= nil then
		props.role = "img"
	end
	-- A live SVG is a replaced box: without a size of its own it lays out
	-- empty, so it fills the chart's box.
	props.svg = string.format(
		'<svg xmlns="http://www.w3.org/2000/svg" width="100%%" height="100%%" viewBox="0 0 %d %g" preserveAspectRatio="none">',
		CHART_W,
		h
	)
		.. '<path d="' .. table.concat(area) .. '" fill="currentColor" fill-opacity="0.14" stroke="none"/>'
		.. '<path d="' .. table.concat(line) .. '" fill="none" stroke="currentColor" stroke-width="1.3" '
		.. 'stroke-linecap="round" stroke-linejoin="round" vector-effect="non-scaling-stroke"/></svg>'
	return kit.el(parent, key, tag or "div", props)
end

-- The chords a closed select claims: ↑/↓ step to the neighbouring option.
local SELECT_KEYS = table.freeze({ up = "kit.select.prev", down = "kit.select.next" })

-- A select trigger (`role=combobox`) that opens a host menu of `options`
-- (`{id, label, icon?, keys?, disabled?, destructive?}` or `"-"`), calling
-- `pick(ui, id, ev)` on a new choice. A press, Space or Return opens the menu
-- on the current option (↑↓ Home End move, Return chooses, Escape cancels);
-- ↑/↓ on the closed trigger step to the previous/next enabled option.
-- `props.disabled` silences it; `placeholder` shows while nothing is chosen.
function kit.select(parent, key, props, options, value, pick, placeholder: string?)
	props = if props then table.clone(props) else {}
	local disabled = props.disabled ~= nil and props.disabled ~= false
	local current = nil
	local rows = {}
	for _, o in ipairs(options) do
		if o == "-" then
			table.insert(rows, "-")
		else
			if o.id == value then
				current = o
			end
			table.insert(rows, {
				id = o.id,
				label = o.label,
				keys = o.keys,
				disabled = o.disabled,
				destructive = o.destructive,
			})
		end
	end
	if props.type == nil then
		props.type = "button"
	end
	if props.role == nil then
		props.role = "combobox"
	end
	props["aria-haspopup"] = "listbox"
	props["aria-expanded"] = "false"
	props["aria-disabled"] = if disabled then "true" else nil
	props.class = with(props.class or "sf-select-btn sel-btn", disabled, "disabled")
	if not disabled then
		local prevOn = props.on
		local btnKey = kit.key(parent, key)
		local handlers = if prevOn then table.clone(prevOn) else {}
		handlers.click = function(u, ev, n)
			if prevOn and prevOn.click then
				prevOn.click(u, ev, n)
			end
			u.menu(btnKey, rows, { select = value })
		end
		handlers.menu = function(u, ev, n)
			if prevOn and prevOn.menu then
				prevOn.menu(u, ev, n)
			end
			if ev.value ~= "" and ev.value ~= value and pick then
				pick(u, ev.value, ev)
			end
		end
		if pick then
			local keys = props.keys
			if keys == nil then
				props.keys = SELECT_KEYS
			else
				keys = table.clone(keys)
				for chord, action in pairs(SELECT_KEYS) do
					if keys[chord] == nil then
						keys[chord] = action
					end
				end
				props.keys = keys
			end
			handlers.shortcut = function(u, ev, n)
				local by = if ev.value == "kit.select.prev"
					then -1
					elseif ev.value == "kit.select.next" then 1
					else 0
				if by == 0 then
					if prevOn and prevOn.shortcut then
						prevOn.shortcut(u, ev, n)
					end
					return
				end
				local at = 0
				for i, o in ipairs(options) do
					if o ~= "-" and o.id == value then
						at = i
						break
					end
				end
				-- From nothing chosen, ↓ takes the first option and ↑ the last.
				local i = if at == 0 then (if by > 0 then 0 else #options + 1) else at
				repeat
					i += by
					local o = options[i]
					if o and o ~= "-" and not o.disabled then
						pick(u, o.id, ev)
						return
					end
				until o == nil
			end
		end
		props.on = handlers
	end
	local btn = kit.el(parent, key, "button", props)
	if current and current.icon then
		kit.glyph(btn, "i", current.icon, "sf-select-ic")
	end
	kit.el(btn, "v", "span", {
		class = if current then "sf-select-v v" else "sf-select-v v ph",
		text = if current then current.label else (placeholder or ""),
	})
	kit.glyph(btn, "c", "chev", "sf-select-chev")
	return btn
end

-- A switch (`role=switch`, `aria-checked`): `change(ui, nextOn, ev)` hears a
-- press, Space or Return asking for the other state; `props.disabled`
-- silences it.
function kit.switch(parent, key, props, on: boolean, change, label: string?, hint: string?)
	props = if props then table.clone(props) else {}
	local checked = on == true
	local disabled = props.disabled ~= nil and props.disabled ~= false
	if props.type == nil then
		props.type = "button"
	end
	props.role = "switch"
	props["aria-checked"] = if checked then "true" else "false"
	props["aria-disabled"] = if disabled then "true" else nil
	local hasLabel = label ~= nil and label ~= ""
	local hasHint = hint ~= nil and hint ~= ""
	local cls = props.class or "sf-switch"
	cls = with(cls, checked, "on")
	cls = with(cls, disabled, "disabled")
	cls = with(cls, hasLabel, "row")
	props.class = cls
	if not disabled and change then
		local prevOn = props.on
		local handlers = if prevOn then table.clone(prevOn) else {}
		handlers.click = function(u, ev, n)
			if prevOn and prevOn.click then
				prevOn.click(u, ev, n)
			end
			change(u, not checked, ev)
		end
		props.on = handlers
	end
	local sw = kit.el(parent, key, "button", props)
	if hasLabel or hasHint then
		local txt = kit.el(sw, "text", "span", { class = "sf-switch-text" })
		if hasLabel then
			kit.el(txt, "l", "span", { class = "sf-switch-label", text = label })
		end
		if hasHint then
			kit.el(txt, "h", "span", { class = "sf-switch-hint", text = hint })
		end
	end
	local track = kit.el(sw, "track", "span", { class = "sf-switch-track", ["aria-hidden"] = "true" })
	kit.el(track, "knob", "span", { class = "sf-switch-knob" })
	return sw
end

-- A slider over `opts.min`..`opts.max` (default 0–100) in `opts.step`s
-- (default 1; a range the step doesn't divide still ends at `max`), drawn by
-- the host's native slider: a press or drag on its track and ←/→, Home and
-- End move it, and its track speaks the values (`aria-valuemin`, `-max`,
-- `-now`, the text as `aria-valuetext`). `change(ui, value, ev)` hears each
-- new value, in the model's units, as it moves and where it ends; the
-- model's own writes are never echoed. `opts.label` shows beside it and
-- names it (`props["aria-label"]` wins), `opts.unit` follows each value's
-- text, `opts.width`/`opts.height` size the track in CSS px, and
-- `props.disabled` greys it out and silences it. Returns the box.
function kit.slider(parent, key, props, value: number?, opts, change)
	props = if props then table.clone(props) else {}
	opts = opts or {}
	local label = opts.label
	local name = props["aria-label"] or label or ""
	local disabled = props.disabled ~= nil and props.disabled ~= false
	-- The native track carries the name and the disabled state.
	props["aria-label"] = nil
	props.disabled = nil
	props.class = with(props.class or "sf-slider", disabled, "disabled")
	local box = kit.el(parent, key, "div", props)
	if label ~= nil and label ~= "" then
		kit.el(box, "label", "span", { class = "sf-slider-label", text = label })
	end
	local on = nil
	if change and not disabled then
		-- A key sends its step and then the same step as where it ended; a
		-- drag ends where it last moved: each value is heard once.
		local function heard(u, ev, n)
			local s, i = n.slider, tonumber(ev.value)
			local seen = kit.slot(n)
			if s and i and i ~= seen.said then
				seen.said = i
				change(u, s.nums[i + 1], ev)
			end
		end
		on = { step = heard, change = heard }
	end
	local w, h = opts.width, opts.height
	local track = kit.el(box, "track", "div", {
		class = "sf-slider-track",
		-- Typed custom properties the slider sheet sizes its track by.
		["--sld-w"] = if w then w .. "px" else nil,
		["--sld-h"] = if h then h .. "px" else nil,
		slider = {
			label = name,
			min = opts.min or 0,
			max = opts.max or 100,
			step = opts.step or 1,
			unit = opts.unit,
			value = value,
			disabled = disabled,
		},
		on = on,
	})
	kit.slot(track).said = track.slider.value
	return box
end

-- Hover delay before a `hover` tooltip shows; keyboard focus shows it at once.
local TIP_MS = 500

-- An anchored tooltip (`role=tooltip`, `layer="tooltip"`) positioned next to
-- `target` (a node or key); `opts` are `{side?, gap?, margin?, keys?, open?,
-- class?, hover?, delay?}`. `open` shows or hides it as the caller's model
-- says. With `hover` (and `target` a node declared in this pass), the
-- tooltip follows the trigger instead: a pointer resting on it `delay` ms
-- (default 500) or keyboard focus shows it; leaving, blur, a press or Escape
-- hides it.
function kit.tooltip(parent, key, target, text: string, opts)
	opts = opts or {}
	local targetKey = if type(target) == "table" then target.key else target
	local side = opts.side or "below"
	local open = opts.open ~= false
	local state = nil
	if opts.hover then
		if type(target) ~= "table" then
			error("a hover tooltip takes its trigger node", 2)
		end
		state = kit.slot(target)
		open = state.tip == true
	end
	local tip = kit.el(parent, key, "div", {
		class = with(opts.class or "tooltip", side == "above", "above"),
		role = "tooltip",
		layer = if open then "tooltip" else "hidden",
		anchor = {
			target = targetKey,
			side = side,
			gap = opts.gap or 6,
			margin = opts.margin or 8,
			dismiss = false,
		},
	})
	kit.el(tip, "l", "span", { class = "tt-lbl", text = text })
	if opts.keys then
		kit.kbds(tip, "k", opts.keys)
	end
	if state then
		local view, tipKey, delay = tip.v, tip.key, opts.delay or TIP_MS
		local function show(u)
			if state.timer then
				u.cancel(state.timer)
				state.timer = nil
			end
			if not state.tip then
				state.tip = true
				view.layer(u, tipKey, "tooltip")
			end
		end
		local function hide(u)
			if state.timer then
				u.cancel(state.timer)
				state.timer = nil
			end
			if state.tip then
				state.tip = false
				view.layer(u, tipKey, "hidden")
			end
		end
		kit.on(target, "pointerenter", function(u)
			if not state.tip and state.timer == nil then
				state.timer = u.after(delay, function(w)
					state.timer = nil
					show(w)
				end, targetKey)
			end
		end)
		kit.on(target, "pointerleave", function(u)
			state.press = false
			hide(u)
		end)
		-- A press hides it, and the focus that press gives isn't keyboard focus.
		kit.on(target, "pointerdown", function(u)
			state.press = true
			hide(u)
		end)
		kit.on(target, "pointerup", function()
			state.press = false
		end)
		kit.on(target, "focus", function(u)
			if not state.press then
				show(u)
			end
		end)
		kit.on(target, "blur", hide)
		kit.on(target, "keydown", function(u, ev)
			if ev.value == "Escape" then
				hide(u)
			end
		end)
	end
	return tip
end

-- The chords a table with selection claims while focus is inside it.
local TABLE_KEYS = table.freeze({
	up = "kit.table.prev",
	down = "kit.table.next",
	home = "kit.table.first",
	["end"] = "kit.table.last",
	enter = "kit.table.open",
})

-- A data table (`sf-table` / `role=table`): `columns` are
-- `{id, head, align?, mono?, sortable?}`, `rows` are `{id, cells, disabled?}`
-- keyed by `id` (a reorder moves rows, a removal removes one), and `opts` are
-- `{selected?, selectable?, sort?, onSort?, onSelect?, onActivate?, empty?, cell?}`.
-- `onSort(ui, column, "asc"|"desc", ev)` hears a sortable header's click,
-- `onSelect(ui, id, ev)` a row's click and ↑↓ Home End while focus is in the
-- table, `onActivate(ui, id, ev)` a double click or Return; disabled rows
-- take neither.
function kit.table(parent, key, props, columns, rows, opts)
	props = if props then table.clone(props) else {}
	opts = opts or {}
	local sort = opts.sort
	local selectable = opts.selectable == true or opts.onSelect ~= nil or opts.onActivate ~= nil
	props.class = with(props.class or "sf-table", selectable, "selectable")
	local body = nil
	if opts.onSelect or opts.onActivate then
		-- Focus in the table: ↑↓ Home End move the selection over enabled
		-- rows (bringing the row into sight), Return activates it.
		if props.tabindex == nil then
			props.tabindex = "0"
		end
		local keys = if props.keys then table.clone(props.keys) else {}
		for chord, action in pairs(TABLE_KEYS) do
			if keys[chord] == nil then
				keys[chord] = action
			end
		end
		props.keys = keys
		local prevOn = props.on
		local handlers = if prevOn then table.clone(prevOn) else {}
		local onSelect, onActivate, selected = opts.onSelect, opts.onActivate, opts.selected
		handlers.shortcut = function(u, ev, n)
			local action = ev.value
			if string.sub(action, 1, 10) ~= "kit.table." then
				if prevOn and prevOn.shortcut then
					prevOn.shortcut(u, ev, n)
				end
				return
			end
			local at = 0
			for i, row in ipairs(rows) do
				if row.id == selected then
					at = i
					break
				end
			end
			if action == "kit.table.open" then
				local row = rows[at]
				if row and onActivate and not row.disabled then
					onActivate(u, row.id, ev)
				end
				return
			end
			if onSelect == nil then
				return
			end
			local i, by
			if action == "kit.table.first" then
				i, by = 0, 1
			elseif action == "kit.table.last" then
				i, by = #rows + 1, -1
			elseif action == "kit.table.next" then
				i, by = at, 1
			else
				i, by = if at == 0 then #rows + 1 else at, -1
			end
			repeat
				i += by
				local row = rows[i]
				if row and not row.disabled then
					if row.id ~= selected then
						u.scroll_into_view(kit.key(body, row.id), "nearest")
						onSelect(u, row.id, ev)
					end
					return
				end
			until row == nil
		end
		props.on = handlers
	end
	local box = kit.el(parent, key, "div", props)
	local tbl = kit.el(box, "tbl", "div", { class = "sf-tbl", role = "table" })
	local head = kit.el(tbl, "head", "div", { class = "sf-tbl-row head", role = "row" })
	for _, col in ipairs(columns) do
		local colId = col.id or col.key
		local sorted = sort ~= nil and sort.col == colId
		local asc = sorted and sort.dir == "asc"
		local hClass = "sf-tbl-h"
		if col.align == "center" then
			hClass ..= " ta-center"
		elseif col.align == "end" then
			hClass ..= " ta-end"
		end
		if col.sortable then
			hClass ..= " sortable"
		end
		if sorted then
			hClass ..= if asc then " sorted asc" else " sorted"
		end
		local hProps = {
			class = hClass,
			role = "columnheader",
			["aria-sort"] = if sorted then (if asc then "ascending" else "descending") else nil,
		}
		if col.sortable and opts.onSort then
			local onSort = opts.onSort
			hProps.on = {
				click = function(u, ev)
					onSort(u, colId, if sorted and asc then "desc" else "asc", ev)
				end,
			}
		end
		if col.sortable then
			local h = kit.el(head, colId, "div", hProps)
			local hw = kit.el(h, "w", "span", { class = "sf-tbl-hw" })
			kit.el(hw, "l", "span", { class = "sf-tbl-hl", text = col.head or col.label or colId })
			kit.el(hw, "s", "span", { class = "sf-tbl-sort", ["aria-hidden"] = "true" })
		else
			hProps.text = col.head or col.label or colId
			kit.el(head, colId, "div", hProps)
		end
	end
	body = kit.el(tbl, "body", "div", { class = "sf-tbl-body", role = "rowgroup" })
	local nRows = #rows
	if nRows == 0 then
		if opts.empty ~= nil and opts.empty ~= "" then
			kit.el(body, "empty", "div", { class = "sf-tbl-empty", text = opts.empty })
		end
		return box
	end
	for ri, row in ipairs(rows) do
		local rid = row.id
		local sel = opts.selected == rid
		local dis = row.disabled ~= nil and row.disabled ~= false
		local rClass = "sf-tbl-row"
		if sel then
			rClass ..= " sel"
		end
		if dis then
			rClass ..= " dis"
		end
		if ri == nRows then
			rClass ..= " last"
		end
		local rProps = {
			class = rClass,
			role = "row",
			["aria-selected"] = if sel then "true" else nil,
			["aria-disabled"] = if dis then "true" else nil,
		}
		if not dis and (opts.onSelect or opts.onActivate) then
			local on = {}
			if opts.onSelect then
				local onSelect = opts.onSelect
				on.click = function(u, ev)
					onSelect(u, rid, ev)
				end
			end
			if opts.onActivate then
				local onActivate = opts.onActivate
				on.dblclick = function(u, ev)
					onActivate(u, rid, ev)
				end
			end
			rProps.on = on
		end
		local r = kit.el(body, rid, "div", rProps)
		for ci, col in ipairs(columns) do
			local colId = col.id or col.key
			local sorted = sort ~= nil and sort.col == colId
			local val = if row.cells then (if row.cells[colId] ~= nil then row.cells[colId] else row.cells[ci]) else row[colId]
			local cClass = "sf-tbl-c"
			if col.align == "center" then
				cClass ..= " ta-center"
			elseif col.align == "end" then
				cClass ..= " ta-end"
			end
			if col.mono then
				cClass ..= " mono"
			end
			if sorted then
				cClass ..= " sorted"
			end
			if opts.cell then
				local cellEl = kit.el(r, colId, "div", { class = cClass, role = "cell" })
				opts.cell(cellEl, row, col, val)
			elseif type(val) == "table" and val.badge then
				local cellEl = kit.el(r, colId, "div", { class = cClass .. " c-badge", role = "cell" })
				kit.badge(cellEl, "b", val.badge.text, val.badge.tone)
			else
				kit.el(r, colId, "div", {
					class = cClass,
					role = "cell",
					text = if val == nil then "" else tostring(val),
				})
			end
		end
	end
	return box
end

return table.freeze(kit)
