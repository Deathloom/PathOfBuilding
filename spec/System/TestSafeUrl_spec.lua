-- cspell:ignore msdt PCWDiagnostic xhttp
describe("SafeUrl", function()
	local safe = require("Modules.SafeUrl")

	it("only hands out http(s) links", function()
		assert.are.equals("https://pobb.in/abc", safe.pick("https://pobb.in/abc"))
		assert.are.equals("http://example.com/x?y=1", safe.pick("see http://example.com/x?y=1, ok"))
		assert.is_nil(safe.pick("file:///C:/Windows/System32/calc.exe"))
		assert.is_nil(safe.pick("ms-msdt://id PCWDiagnostic"))
		assert.is_nil(safe.pick("javascript://x"))
		assert.is_nil(safe.pick("xhttp://evil"))
	end)

	it("prefers the link under the caret, else the first", function()
		local t = "https://a.example/1 and https://b.example/2"
		assert.are.equals("https://b.example/2", safe.pick(t, 30))
		assert.are.equals("https://a.example/1", safe.pick(t, 3))
		assert.are.equals("https://a.example/1", safe.pick(t, 21))
	end)

	it("a file link next to a web link opens only the web link", function()
		assert.are.equals("https://ok.example/", safe.pick("file:///etc/passwd https://ok.example/"))
	end)
end)
