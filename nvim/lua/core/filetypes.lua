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
