--!strict

local crypto = require "@lute/crypto"

return function(bytes: string): string
	local v = crypto.digest(crypto.hash.sha256, bytes)
	return string.format(
		"%08x%08x%08x%08x%08x%08x%08x%08x",
		bit32.byteswap(buffer.readu32(v, 0)),
		bit32.byteswap(buffer.readu32(v, 4)),
		bit32.byteswap(buffer.readu32(v, 8)),
		bit32.byteswap(buffer.readu32(v, 12)),
		bit32.byteswap(buffer.readu32(v, 16)),
		bit32.byteswap(buffer.readu32(v, 20)),
		bit32.byteswap(buffer.readu32(v, 24)),
		bit32.byteswap(buffer.readu32(v, 28))
	)
end
