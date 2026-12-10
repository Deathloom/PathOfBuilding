-- cspell:ignore PKCE BCRYPT urandom
-- Fork change (security baseline 6 Dec 2026): random bytes from the operating
-- system's CSPRNG, for the PoE sign-in's PKCE code_verifier and state. These used
-- math.random seeded with os.time(), which can be guessed.
-- Windows: BCryptGenRandom (system preferred RNG). Elsewhere: /dev/urandom.
-- Never falls back to math.random: if no secure source exists it raises an error.
local M = { }

local ffiOk, ffi = pcall(require, "ffi")
local bcrypt
if ffiOk and ffi.os == "Windows" then
	pcall(ffi.cdef, [[
		int32_t BCryptGenRandom(void* hAlgorithm, uint8_t* pbBuffer, uint32_t cbBuffer, uint32_t dwFlags);
	]])
	local okLib, lib = pcall(ffi.load, "bcrypt")
	if okLib then bcrypt = lib end
end

--- @param n integer number of bytes
--- @return string
function M.bytes(n)
	if bcrypt then
		local buf = ffi.new("uint8_t[?]", n)
		-- BCRYPT_USE_SYSTEM_PREFERRED_RNG = 0x2; returns 0 (STATUS_SUCCESS) on success
		if bcrypt.BCryptGenRandom(nil, buf, n, 0x2) == 0 then
			return ffi.string(buf, n)
		end
	else
		local f = io.open("/dev/urandom", "rb")
		if f then
			local s = f:read(n)
			f:close()
			if s and #s == n then return s end
		end
	end
	error("no secure random source available")
end

--- @param n integer number of bytes (the string is twice as long)
--- @return string lower-case hex
function M.hex(n)
	return (M.bytes(n):gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

return M
