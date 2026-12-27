local _, ns = ...

-- The bundled data is stored compressed. Each part is opened the first time
-- something asks for it, so parts you do not use never take up the room.
ns.PACKED = {}

local opened = {}

function ns.GetData(name)
	if not opened[name] then
		local packed = ns.PACKED[name]
		local ok, text = pcall(function()
			return C_EncodingUtil.DecompressString(C_EncodingUtil.DecodeBase64(packed.data), Enum.CompressionMethod.Deflate)
		end)
		if not ok or type(text) ~= "string" or #text ~= packed.size then
			ns.Print(("The bundled %s data could not be opened. Try installing the addon again."):format(name))
			text = "" -- everything else keeps working without it
		end
		opened[name] = text
		ns.PACKED[name] = nil
	end
	return opened[name]
end
