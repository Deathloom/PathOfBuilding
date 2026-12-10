-- cspell:ignore xhttp
-- Fork change (security baseline 6 Dec 2026): Ctrl+click in a text field used to hand
-- the whole text to OpenURL (the operating system's "open"), so a shared build's notes
-- could start a file:// path or any other protocol handler. Only http(s) links go out.
local M = { }

--- the http(s) link under character position `index` of `text`; if none is there,
--- the first http(s) link in the text; nil when there is none
--- @param text string
--- @param index integer? caret position (1-based, may be one past the end)
--- @return string?
function M.pick(text, index)
	local first
	local init = 1
	while true do
		local s, e = text:find("[Hh][Tt][Tt][Pp][Ss]?://[^%s<>\"',;]+", init)
		if not s then break end
		-- the match must not be the tail of a longer scheme, e.g. xhttp://
		local before = s > 1 and text:sub(s - 1, s - 1) or ""
		if not before:match("[%w+.%-]") then
			local url = text:sub(s, e)
			if index and index >= s and index <= e + 1 then return url end
			first = first or url
		end
		init = e + 1
	end
	return first
end

return M
