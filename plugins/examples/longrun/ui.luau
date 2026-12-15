-- The pane runs on the replica. No paths, clocks, processes or permissions are available here.
local previous = {}
local model = nil
-- The chart and the scrubber are drawn in CSS px at their stylesheet sizes (pane.css).
local CHART_W, CHART_H, SCRUB_W, SCRUB_H = 320, 48, 240, 20
local MIN_MS, MAX_MS = 5000, 600000
-- The scrubber's drag: the pointer holding it and the threshold it previews.
local drag = nil

-- Threshold ↔ scrubber position, on a log scale so seconds and minutes both get room.
local function to_ms(f) return MIN_MS*(MAX_MS/MIN_MS)^math.clamp(f,0,1) end
local function to_f(ms) return math.log(math.clamp(ms,MIN_MS,MAX_MS)/MIN_MS)/math.log(MAX_MS/MIN_MS) end
local function seconds(ms) return if ms >= 60000 then string.format("%dm %02ds",ms//60000,(ms%60000)//1000) else string.format("%ds",ms//1000) end

local function scrub(ui, ms)
	local x = to_f(ms)*(SCRUB_W-SCRUB_H)
	ui.canvas("scrub",{
		{"rect",0,SCRUB_H/2-2,SCRUB_W,4,radius=2,fill="--l2"},
		{"rect",0,SCRUB_H/2-2,x+SCRUB_H/2,4,radius=2,fill="--accent"},
		{"rect",x,0,SCRUB_H,SCRUB_H,radius=SCRUB_H/2,fill="--bg-4",stroke="--l2",width=1,hit="knob"},
	})
	ui.attr("scrub","aria-valuenow",tostring(math.round(ms/1000)))
	ui.attr("scrub","aria-valuetext",seconds(ms))
end

-- One bar per slow command (newest first), the selected one in the accent; each a hit region.
local function chart(ui, data)
	local items, n = {}, #data.took
	if n > 0 then
		local most = math.max(table.unpack(data.took))
		local w = CHART_W/math.max(n,12)
		for i, took in data.took do
			local h = math.max(2, CHART_H*took/most)
			table.insert(items,{"rect",(i-1)*w+1,CHART_H-h,w-2,h,radius=2,
				fill=if i==data.selected then "--accent" else "--t3",hit="h"..i})
		end
	end
	ui.canvas("chart",items)
end
local function update(ui, data)
	local function section(key, heading, headers, rows)
		local old = previous[key] or {}
		if #rows == 0 then
			if #old > 0 then ui.remove(key) end
		else
			if #old == 0 then
				ui.el(key,"lists","section")
				ui.el(key.."title",key,"h2");ui.text(key.."title",heading)
				ui.el(key.."table",key,"table")
				ui.el(key.."head",key.."table","tr")
				for j,h in headers do
					local cell=key.."h"..j; ui.el(cell,key.."head","th"); ui.text(cell,h)
				end
			end
			for i,row in rows do
				local r=key..i
				if not old[i] then ui.el(r,key.."table","tr") end
				for j,value in row do
					local cell=r..":"..j
					if not old[i] then ui.el(cell,r,"td") end
					if not old[i] or value~=old[i][j] then ui.text(cell,value) end
				end
				if key=="history" then
					ui.classes(r,if row[1]=="›" then "selected" else "")
					ui.classes(r..":5",if row[5]=="ok" then "ok" else "failed")
				end
			end
			for i=#rows+1,#old do ui.remove(key..i) end
		end
		previous[key]=rows
	end
	section("active","Running now",{"Command","Directory","Running"},data.active)
	section("history","Recent slow commands",{"","Command","Directory","Took","Status","When"},data.history)
	ui.text("empty",if #data.history==0 then "No command has taken "..data.threshold.." or longer yet." else "")
	local command = data.nativeLeaves.command ~= nil
	if command and not previous.command then
		ui.el("preview","detail","div")
		ui.embed("preview","native","command")
	elseif not command and previous.command then
		ui.remove("preview")
	end
	previous.command = command
	ui.text("hint","↑↓ select   ⏎ copy   c clear   + − threshold "..data.threshold)
	chart(ui,data)
	if not drag then scrub(ui,data.thresholdMs) end
	-- Keep the selected command in sight as ↑↓ or a bar moves it.
	if data.selected ~= previous.selected and #data.history > 0 then
		ui.scroll_into_view("history"..data.selected,"nearest")
	end
	previous.selected = data.selected
	model = data
end
return {
	mount=function(ui,data)
		ui.el("pane","","section");ui.classes("pane","longrun-pane");ui.attr("pane","tabindex","0")
		-- Claimed only while focus is in the pane; Tern's own keys stay Tern's.
		-- Labelled ones also list in the command palette and keyboard settings then.
		local named={enter={label="Copy",category="Long Runs"},c={label="Clear",category="Long Runs"}}
		for chord,action in {up="prev",k="prev",down="next",j="next",enter="copy",c="clear",plus="more",equal="more",minus="less"} do
			ui.shortcut("pane",chord,action,named[chord])
		end
		ui.el("tables","pane","div");ui.el("empty","tables","p")
		ui.el("chart","tables","div");ui.classes("chart","longrun-chart");ui.attr("chart","aria-hidden","true")
		ui.el("lists","tables","div");ui.el("detail","tables","section")
		ui.el("output","tables","section");ui.embed("output","native","output")
		ui.el("dock","pane","footer");ui.el("hint","dock","span")
		ui.el("scrub","dock","div");ui.classes("scrub","longrun-scrub")
		ui.attr("scrub","role","slider");ui.attr("scrub","aria-label","Threshold")
		ui.attr("scrub","aria-valuemin",tostring(MIN_MS//1000));ui.attr("scrub","aria-valuemax",tostring(MAX_MS//1000))
		for _,ev in {"pointerdown","pointermove","pointerup","pointercancel"} do ui.bind("scrub",ev) end
		for _,key in {"copy","clear"} do
			ui.el(key,"dock","button");ui.text(key,if key=="copy" then "Copy" else "Clear");ui.bind(key,"click")
		end
		update(ui,data)
	end,
	update=update,
	event=function(ui,ev)
		if ev.key=="scrub" then
			-- Drag the threshold: moves arrive at most once a frame, the release after the last one.
			if ev.ev=="pointerdown" and ev.button=="primary" then
				drag={pointer=ev.pointerId,ms=to_ms(ev.x/SCRUB_W)}
			elseif drag and ev.pointerId==drag.pointer then
				if ev.ev=="pointermove" then
					drag.ms=to_ms(ev.x/SCRUB_W)
				elseif ev.ev=="pointerup" then
					ui.send("scrub","threshold",tostring(math.round(drag.ms)))
					drag=nil
				elseif ev.ev=="pointercancel" then
					drag=nil
				end
			end
			local ms=if drag then drag.ms else model.thresholdMs
			scrub(ui,ms)
			ui.text("hint",if drag then "threshold "..seconds(ms) else "↑↓ select   ⏎ copy   c clear   + − threshold "..model.threshold)
		elseif ev.key=="chart" then
			local i=tonumber(string.match(ev.value,"^h(%d+)$") or "")
			if ev.ev=="hit" and i then
				ui.send("chart","select",tostring(i))
			elseif ev.ev=="hover" then
				-- The hovered bar's command and how long it took, in the footer.
				local row=i and model.history[i]
				ui.text("hint",if row then row[2].."  "..row[4] else "↑↓ select   ⏎ copy   c clear   + − threshold "..model.threshold)
			end
		else
			-- Clicks and shortcuts go to the service unchanged.
			ui.send(ev.key,ev.ev,ev.value)
		end
	end,
}
