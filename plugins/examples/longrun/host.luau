--!strict
-- longrun, host half: a `command_finished` hook that toasts when a command
-- took longer than the threshold and keeps the last 50 such commands in
-- `tern.kv`, the "Slow Commands" block that lists them beside the
-- commands running right now, and a widget-bar widget counting the commands
-- running past the threshold on this host, in every window attached to it.

local common = require("./common")

local DEFAULT_THRESHOLD_MS = 15000
local STEP_MS = 5000
-- The scrubber's far end.
local MAX_THRESHOLD_MS = 600000
local KEEP = 50
local HOME = tern.getenv("HOME")

-- A finished slow command, as stored under kv `history` (newest first).
type Record = {
	line: string,
	cwd: string?,
	took_ms: number,
	status: number,
	at: number, -- os.time() when it finished
}

-- A command a shell is running now.
type Run = {
	line: string,
	cwd: string?,
	started: number, -- tern.now() when it started
}

-- An open Slow Commands block.
type Open = {
	cx: BlockCx,
}

type State = {
	selected: number,
}

local function threshold(): number
	local value = tern.kv.get("threshold_ms")
	return if type(value) == "number" and value > 0 then value else DEFAULT_THRESHOLD_MS
end

-- The history, read once; every change writes it back.
local slow: { Record } = tern.kv.get("history") or {}
-- Commands running now, by pane.
local running: { [number]: Run } = {}
-- Open blocks, by pane.
local blocks: { [number]: Open } = {}
-- The pending re-render tick, while one is scheduled.
local tick: TimerHandle? = nil

local function cwd_of(pane: number): string?
	for _, info in tern.pane.list() do
		if info.pane == pane then
			return info.cwd
		end
	end
	return nil
end

-- Unmount unregisters the exact pane before the service releases its context.
local function refresh()
	for _, open in blocks do
		open.cx:render()
	end
end

-- Ticks once a second while a block is open and a command runs, so the
-- elapsed times move; stops by itself when either is no longer true.
local function schedule()
	if next(running) == nil or next(blocks) == nil then
		if tick ~= nil then
			tick:cancel()
			tick = nil
		end
		return
	end
	if tick ~= nil then
		return
	end
	tick = tern.timer(1000, function()
		tick = nil
		refresh()
		schedule()
	end)
end

-- The widget: how many commands run past the threshold now, on any pane of
-- this host. It renders here, where the commands run, so a window on another
-- machine shows this host's count; `tern.chrome.refresh()` renders it again
-- (from a hook, or from the timer below when a command crosses the
-- threshold) and windows hear only a changed view.
tern.chrome.widget("slow", {
	name = "Slow commands",
	description = "Commands running past the threshold on this host",
	icon = "clock",
	render = function()
		local now, limit = tern.now(), threshold()
		local lines: { string } = {}
		for _, run in running do
			if now - run.started >= limit and not common.interactive(run.line) then
				table.insert(lines, common.clip(run.line, 60))
			end
		end
		if #lines == 0 then
			return nil
		end
		table.sort(lines)
		return {
			text = `{#lines} slow`,
			tone = "accent",
			title = table.concat(lines, "\n"),
			command = "plugin.longrun.show",
		}
	end,
})

-- Renders the widget again when the command `run` of `pane` reaches the
-- threshold, if it still runs then: from a timer, no `cx` needed.
local function watch(pane: number, run: Run)
	local left = math.max(0, threshold() - (tern.now() - run.started))
	tern.timer(left, function()
		if running[pane] == run then
			tern.chrome.refresh()
		end
	end)
end

local function remember(record: Record)
	table.insert(slow, 1, record)
	while #slow > KEEP do
		table.remove(slow)
	end
	tern.kv.set("history", slow)
end

tern.on("command_started", function(ev: CommandStartedEvent, _cx: EffectCx)
	local run = { line = ev.line, cwd = ev.cwd, started = tern.now() }
	running[ev.pane] = run
	watch(ev.pane, run)
	schedule()
end)

tern.on("command_finished", function(ev: CommandFinishedEvent, cx: EffectCx)
	local run = running[ev.pane]
	running[ev.pane] = nil
	if ev.took_ms >= threshold() and not common.interactive(ev.line) then
		local cwd = if run then run.cwd else cwd_of(ev.pane)
		remember({ line = ev.line, cwd = cwd, took_ms = ev.took_ms, status = ev.status, at = os.time() })
		local line = common.clip(ev.line, 60)
		local took = common.duration(ev.took_ms)
		local where = if cwd then common.tilde(cwd, HOME) else nil
		if ev.status == 0 then
			cx:toast("success", string.format("%s finished in %s", line, took), where)
		else
			local sub = string.format("exit %d", ev.status) .. (if where then " · " .. where else "")
			cx:toast("error", string.format("%s failed after %s", line, took), sub)
		end
	end
	refresh()
	tern.chrome.refresh()
	schedule()
end)

tern.on("pane_exited", function(ev: PaneExitedEvent, _cx: EffectCx)
	running[ev.pane] = nil
	refresh()
	tern.chrome.refresh()
	schedule()
end)

-- Display strings requiring the host's local clock and filesystem conventions.
local function when(at: number): string
	if os.date("%Y-%m-%d", at) == os.date("%Y-%m-%d") then
		return os.date("%H:%M", at)
	end
	return os.date("%b %d %H:%M", at)
end

local function model(state: State)
	local now = tern.now()
	local runs = {}
	for _, run in running do
		if now - run.started >= 1000 and not common.interactive(run.line) then
			table.insert(runs, run)
		end
	end
	table.sort(runs, function(a: Run, b: Run) return a.started < b.started end)
	local active = {}
	for _, run in runs do
		table.insert(active, {run.line, if run.cwd then common.tilde(run.cwd, HOME) else "", common.duration(now-run.started)})
	end
	state.selected = math.clamp(state.selected, 1, math.max(1,#slow))
	local history, took = {}, {}
	for i, record in slow do
		table.insert(took, record.took_ms)
		table.insert(history, {
			if i == state.selected then "›" else "",
			record.line,
			if record.cwd then common.tilde(record.cwd, HOME) else "",
			common.duration(record.took_ms),
			if record.status == 0 then "ok" else string.format("exit %d", record.status),
			when(record.at),
		})
	end
	local selected = slow[state.selected]
	return {
		active = active, history = history, threshold = common.duration(threshold()),
		-- The chart's bars and the scrubber's position.
		took = took, selected = state.selected, thresholdMs = threshold(),
		nativeLeaves = {
			command = if selected and #selected.line <= 262144 then { kind = "code", lang = "sh", text = selected.line } else nil,
			-- No pane id or shell access. Tern's picker grants exactly the terminal the user shares.
			output = { kind = "terminal" },
		},
	}
end

local function copy(state: State, cx: BlockCx)
	local record = slow[state.selected]
	if record then
		cx:copy(record.line)
		cx:toast("info", "Copied", common.clip(record.line, 60))
	end
end

local function clear(state: State)
	table.clear(slow)
	tern.kv.set("history", nil)
	state.selected = 1
	refresh()
end

local function set_threshold(value: number)
	tern.kv.set("threshold_ms", math.clamp(math.round(value), STEP_MS, MAX_THRESHOLD_MS))
	refresh()
	-- The widget counts against the new threshold, now and as runs reach it.
	for pane, run in running do
		watch(pane, run)
	end
	tern.chrome.refresh()
end

local function nudge(delta: number)
	set_threshold(threshold() + delta)
end

tern.block.define("slow", {
	init = function(cx: BlockCx, _args: { string }, _saved: any): State
		blocks[cx.pane] = { cx = cx }
		schedule()
		return { selected = 1 }
	end,
	title = function(_state: State): string?
		return if #slow > 0 then string.format("Slow Commands (%d)", #slow) else "Slow Commands"
	end,
	model = model,
	unmount = function(_state: State, cx: BlockCx)
		blocks[cx.pane] = nil
	end,
	key = function(state: State, key: Key, cx: BlockCx): boolean?
		local press = key.text or key.name
		if key.name == "up" or press == "k" then
			state.selected = math.max(1, state.selected - 1)
		elseif key.name == "down" or press == "j" then
			state.selected = math.min(math.max(1, #slow), state.selected + 1)
		elseif key.name == "enter" then
			copy(state, cx)
		elseif press == "c" then
			clear(state)
		elseif press == "+" or press == "=" then
			nudge(STEP_MS)
		elseif press == "-" then
			nudge(-STEP_MS)
		else
			return false
		end
		return true
	end,
	event = function(state: State, ev: UiEvent, cx: BlockCx)
		if ev.ev == "click" then
			if ev.key == "copy" then copy(state,cx) elseif ev.key == "clear" then clear(state) end
		elseif ev.ev == "select" then
			-- A bar of the chart, by history index.
			local i = tonumber(ev.value)
			if i and slow[i] then
				state.selected = i
			end
		elseif ev.ev == "threshold" then
			local ms = tonumber(ev.value)
			if ms then set_threshold(ms) end
		elseif ev.ev == "shortcut" then
			local action = ev.value
			if action == "prev" then state.selected = math.max(1,state.selected-1)
			elseif action == "next" then state.selected = math.min(math.max(1,#slow),state.selected+1)
			elseif action == "copy" then copy(state,cx)
			elseif action == "clear" then clear(state)
			elseif action == "more" then nudge(STEP_MS)
			elseif action == "less" then nudge(-STEP_MS) end
		end
	end,
})
