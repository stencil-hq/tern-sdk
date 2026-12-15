--!strict
-- `tern` is a global in every plugin context; no require is needed.
-- Translations in `locales/*.toml` load automatically for `tern.i18n.t(...)`.

local t = tern.i18n.t

-- Past this size the count would cost more than a hover is worth.
local MAX_BYTES = 1024 * 1024
-- Line numbers listed before "and N more".
local MAX_LINES = 5

-- The 1-based lines that use `word` as a whole word, and how many uses there are.
local function uses(text: string, word: string): ({ number }, number)
	-- A word holds only letters, digits and `_`, none of them pattern magic.
	local pattern = "%f[%w_]" .. word .. "%f[^%w_]"
	local lines: { number } = {}
	local count = 0
	local n = 0
	for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
		n += 1
		local _, found = string.gsub(line, pattern, "")
		if found > 0 then
			count += found
			table.insert(lines, n)
		end
	end
	return lines, count
end

tern.on("editor_hover", function(ev: EditorHover, _cx: WindowCx)
	-- A language server covers this language: leave the card to it.
	if ev.language ~= nil then
		return
	end
	local text = ev:read()
	if text == nil or #text > MAX_BYTES then
		return
	end
	local lines, count = uses(text, ev.word)
	if count < 2 then
		return
	end
	local shown: { string } = {}
	for i = 1, math.min(#lines, MAX_LINES) do
		table.insert(shown, tern.i18n.number(lines[i]))
	end
	local body = t("hover.lines", { count = #lines, lines = table.concat(shown, ", ") })
	if #lines > MAX_LINES then
		body ..= " " .. t("hover.more", { count = #lines - MAX_LINES })
	end
	ev:reply(string.format("**%s** · %s\n\n%s", ev.word, t("hover.uses", { count = count }), body))
end)
