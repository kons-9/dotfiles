local function i_abbreviation_str(lch, rch)
	return "iab " .. lch .. " " .. rch
end

-- apply to all file
local function all_abbreviations(list)
	for lch, rch in pairs(list) do
		vim.cmd(i_abbreviation_str(lch, rch))
	end
end

local abbr_group = vim.api.nvim_create_augroup("UserAbbreviations", { clear = true })

local function ft_abbreviation(ft, lch, rch)
	vim.api.nvim_create_autocmd("FileType", {
		group = abbr_group,
		pattern = ft,
		callback = function()
			vim.cmd("iab <buffer> " .. lch .. " " .. rch)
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
