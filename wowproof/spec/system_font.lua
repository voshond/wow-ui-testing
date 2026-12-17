-- A sans .ttf for the text specs: DejaVu Sans where Debian, Ubuntu (CI's
-- fonts-dejavu-core) and Arch put it, else nil and the text specs skip.
local CANDIDATES = {
	"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
	"/usr/share/fonts/TTF/DejaVuSans.ttf",
	"/usr/share/fonts/dejavu/DejaVuSans.ttf",
	"/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf",
}

return function()
	for _, file in ipairs(CANDIDATES) do
		local handle = io.open(file, "rb")
		if handle then
			handle:close()
			return file
		end
	end
	return nil
end
