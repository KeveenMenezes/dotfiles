-- Folders you open in yazi go into zoxide: `cd name` in the shell and `Z` here can then find them.
require("zoxide"):setup({ update_db = true })

-- git.yazi: the status sign beside each name (the fetchers are in yazi.toml)
require("git"):setup({ order = 1500 })
