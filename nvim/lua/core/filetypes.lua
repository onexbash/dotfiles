-- | CUSTOM FILETYPES |

-- git config & git ignore
filetype({
	pattern = {
		[".*/git/config"] = "gitconfig",
		[".*/git/gitignore"] = "gitignore",
	},
})

-- Azure CLI config
local azure_dir = vim.fs.normalize(vim.env.AZURE_CONFIG_DIR or "~/.azure")
filetype({
	filename = {
		[azure_dir .. "/config"] = "dosini",
		[azure_dir .. "/clouds.config"] = "dosini",
		[azure_dir .. "/azuredevops/config"] = "dosini",
	},
})

-- Ansible-yaml [yaml/yml]
filetype({
	pattern = {
		[".*%.ya?ml"] = function(path)
			if vim.fs.root(path, { "ansible.cfg", ".ansible-lint" }) then
				return "yaml.ansible"
			end
			return nil -- return nil to default to yaml
		end,
	},
})

-- Plaintext Secrets [secret]
filetype({ extension = { secret = "secret" } })

autocmd("FileType", {
	pattern = "secret",
	group = vim.api.nvim_create_augroup("ft_secret", { clear = true }),
	callback = function(args)
		-- env buffer settings (comments, commentstring, formatoptions)
		vim.cmd.runtime({ "ftplugin/env.{vim,lua}", bang = true })
		-- env highlighting; deferred because Neovim resets 'syntax' to the filetype right after this
		vim.schedule(function()
			if vim.api.nvim_buf_is_valid(args.buf) then
				vim.bo[args.buf].syntax = "env"
			end
		end)
	end,
})
