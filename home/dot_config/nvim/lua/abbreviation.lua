-- apply to all file
local function all_abbreviations(list)
	for lch, rch in pairs(list) do
		vim.keymap.set("ia", lch, rch, { remap = true })
	end
end

local abbr_group = vim.api.nvim_create_augroup("UserAbbreviations", { clear = true })

local function ft_abbreviation(ft, lch, rch)
	vim.api.nvim_create_autocmd("FileType", {
		group = abbr_group,
		pattern = ft,
		callback = function(ev)
			vim.keymap.set("ia", lch, rch, { buffer = ev.buf, remap = true })
		end,
	})
end

-- apply to specific file type
local function all_ft_abbreviations(ft, list)
	for lch, rch in pairs(list) do
		ft_abbreviation(ft, lch, rch)
	end
end

--------------------
-- typo
--------------------
local list = {
	retrun = "return",
	reutrn = "return",
	improt = "import",
	ture = "true",
}

all_abbreviations(list)

--------------------
-- short cut
--------------------

-- sql
local list = {
	from = "FROM",
	where = "WHERE",
	order = "ORDER",
	by = "BY",
}

all_ft_abbreviations("sql", list)
