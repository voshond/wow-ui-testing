-- Glyph metrics and bitmaps from the real .ttf files, through FreeType (LuaJIT ffi).
local ffi = require("ffi")

ffi.cdef([[
typedef long FT_Long;
typedef long FT_Pos;
typedef long FT_Fixed;
typedef int FT_Error;
typedef struct { FT_Pos x, y; } FT_Vector;
typedef struct { void *data; void (*finalizer)(void *); } FT_Generic;
typedef struct { FT_Pos xMin, yMin, xMax, yMax; } FT_BBox;
typedef struct {
	unsigned int rows, width;
	int pitch;
	unsigned char *buffer;
	unsigned short num_grays;
	unsigned char pixel_mode, palette_mode;
	void *palette;
} FT_Bitmap;
typedef struct {
	FT_Pos width, height, horiBearingX, horiBearingY, horiAdvance, vertBearingX, vertBearingY, vertAdvance;
} FT_Glyph_Metrics;
typedef struct FT_GlyphSlotRec_ {
	void *library;
	void *face;
	struct FT_GlyphSlotRec_ *next;
	unsigned int glyph_index;
	FT_Generic generic;
	FT_Glyph_Metrics metrics;
	FT_Fixed linearHoriAdvance, linearVertAdvance;
	FT_Vector advance;
	unsigned int format;
	FT_Bitmap bitmap;
	int bitmap_left, bitmap_top;
} FT_GlyphSlotRec;
typedef struct {
	unsigned short x_ppem, y_ppem;
	FT_Fixed x_scale, y_scale;
	FT_Pos ascender, descender, height, max_advance;
} FT_Size_Metrics;
typedef struct { void *face; FT_Generic generic; FT_Size_Metrics metrics; void *internal; } FT_SizeRec;
typedef struct {
	FT_Long num_faces, face_index, face_flags, style_flags, num_glyphs;
	char *family_name, *style_name;
	int num_fixed_sizes;
	void *available_sizes;
	int num_charmaps;
	void *charmaps;
	FT_Generic generic;
	FT_BBox bbox;
	unsigned short units_per_EM;
	short ascender, descender, height, max_advance_width, max_advance_height, underline_position, underline_thickness;
	FT_GlyphSlotRec *glyph;
	FT_SizeRec *size;
	void *charmap;
} FT_FaceRec;
FT_Error FT_Init_FreeType(void **library);
FT_Error FT_New_Face(void *library, const char *path, FT_Long index, FT_FaceRec **face);
FT_Error FT_Set_Pixel_Sizes(FT_FaceRec *face, unsigned int width, unsigned int height);
unsigned int FT_Get_Char_Index(FT_FaceRec *face, unsigned long code);
FT_Error FT_Load_Glyph(FT_FaceRec *face, unsigned int index, int flags);
FT_Error FT_Get_Kerning(FT_FaceRec *face, unsigned int left, unsigned int right, unsigned int mode, FT_Vector *kerning);
]])

-- Debian and Ubuntu ship only the versioned name without libfreetype-dev.
local ok, FT = pcall(ffi.load, "freetype")
if not ok then FT = ffi.load("libfreetype.so.6") end
local LOAD_RENDER = 4
local KERNING_DEFAULT = 0

local Glyphs = {}

local library
local faces = {}

local function Face(path)
	local face = faces[path]
	if face ~= nil then return face or nil end
	if not library then
		local handle = ffi.new("void*[1]")
		assert(FT.FT_Init_FreeType(handle) == 0, "wowproof: FreeType failed to start")
		library = handle[0]
	end
	local out = ffi.new("FT_FaceRec*[1]")
	if FT.FT_New_Face(library, path, 0, out) ~= 0 then
		faces[path] = false
		return nil
	end
	face = { ptr = out[0], sizes = {} }
	faces[path] = face
	return face
end

-- A face at one pixel size: metrics in pixels and a cache of rendered glyphs.
local function Sized(path, pixels)
	local face = Face(path)
	if not face then return nil end
	pixels = math.max(1, math.floor(pixels + 0.5))
	local sized = face.sizes[pixels]
	if sized then return sized end
	FT.FT_Set_Pixel_Sizes(face.ptr, 0, pixels)
	local metrics = face.ptr.size.metrics
	sized = {
		face = face,
		pixels = pixels,
		ascender = tonumber(metrics.ascender) / 64,
		descender = tonumber(metrics.descender) / 64,
		height = tonumber(metrics.height) / 64,
		glyphs = {},
	}
	face.sizes[pixels] = sized
	return sized
end
Glyphs.Sized = Sized

local function Select(sized)
	if sized.face.current ~= sized.pixels then
		FT.FT_Set_Pixel_Sizes(sized.face.ptr, 0, sized.pixels)
		sized.face.current = sized.pixels
	end
end

-- { index, advance, left, top, width, height, alpha = uint8[width * height] }
function Glyphs.Glyph(sized, code)
	local glyph = sized.glyphs[code]
	if glyph then return glyph end
	Select(sized)
	local face = sized.face.ptr
	local index = FT.FT_Get_Char_Index(face, code)
	if FT.FT_Load_Glyph(face, index, LOAD_RENDER) ~= 0 then index = 0 end
	local slot = face.glyph
	local bitmap = slot.bitmap
	local width, height = tonumber(bitmap.width), tonumber(bitmap.rows)
	local alpha = ffi.new("uint8_t[?]", math.max(width * height, 1))
	for y = 0, height - 1 do
		ffi.copy(alpha + y * width, bitmap.buffer + y * bitmap.pitch, width)
	end
	glyph = {
		index = index,
		advance = tonumber(slot.advance.x) / 64,
		left = slot.bitmap_left,
		top = slot.bitmap_top,
		width = width,
		height = height,
		alpha = alpha,
	}
	sized.glyphs[code] = glyph
	return glyph
end

local kerning = ffi.new("FT_Vector")
function Glyphs.Kerning(sized, left, right)
	if not left or left == 0 or right == 0 then return 0 end
	Select(sized)
	FT.FT_Get_Kerning(sized.face.ptr, left, right, KERNING_DEFAULT, kerning)
	return tonumber(kerning.x) / 64
end

function Glyphs.Codes(text)
	local codes = {}
	for char in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
		local byte = char:byte(1)
		local code = byte
		if byte >= 0xF0 then
			code = (byte % 8) * 262144 + (char:byte(2) % 64) * 4096 + (char:byte(3) % 64) * 64 + (char:byte(4) or 128) % 64
		elseif byte >= 0xE0 then
			code = (byte % 16) * 4096 + (char:byte(2) % 64) * 64 + (char:byte(3) or 128) % 64
		elseif byte >= 0xC0 then
			code = (byte % 32) * 64 + (char:byte(2) or 128) % 64
		end
		codes[#codes + 1] = code
	end
	return codes
end

-- Width in pixels of a run of text, with kerning.
function Glyphs.Width(sized, text)
	local width, previous = 0, nil
	for _, code in ipairs(Glyphs.Codes(text)) do
		local glyph = Glyphs.Glyph(sized, code)
		width = width + Glyphs.Kerning(sized, previous, glyph.index) + glyph.advance
		previous = glyph.index
	end
	return width
end

return Glyphs
