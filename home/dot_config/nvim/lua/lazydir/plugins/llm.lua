local spec = {
  {
    "github/copilot.vim",
    config = function()
      vim.cmd [[
        let g:copilot_filetypes = {
          \ '*': v:true,
          \ }
      ]]
    end,
  },
  {
    "olimorris/codecompanion.nvim",
    dependencies = {
      "nvim-lua/plenary.nvim",
    },
    cmd = {
      "CodeCompanion",
      "CodeCompanionChat",
      "CodeCompanionActions",
      "CodeCompanionCmd",
    },
    keys = {
      { "<leader>cc", "<cmd>CodeCompanionChat Toggle<CR>", mode = { "n", "v" }, desc = "CodeCompanion Chat" },
      { "<leader>ca", "<cmd>CodeCompanionActions<CR>",     mode = { "n", "v" }, desc = "CodeCompanion Actions" },
      { "<leader>ci", "<cmd>CodeCompanion<CR>",            mode = { "n", "v" }, desc = "CodeCompanion Inline" },
    },
    opts = {
      adapters = {
        acp = {
          pi = function()
            local helpers = require("codecompanion.adapters.acp.helpers")
            return {
              name = "pi",
              formatted_name = "Pi",
              type = "acp",
              roles = {
                llm = "assistant",
                user = "user",
              },
              commands = {
                default = { "pi-acp" },
              },
              defaults = {
                mcpServers = {},
                timeout = 20000,
              },
              parameters = {
                protocolVersion = 1,
                clientCapabilities = {
                  fs = { readTextFile = true, writeTextFile = true },
                },
                clientInfo = {
                  name = "CodeCompanion.nvim",
                  version = "1.0.0",
                },
              },
              handlers = {
                lifecycle = {
                  setup = function()
                    return true
                  end,
                  auth = function()
                    return true
                  end,
                },
                request = {
                  build_messages = helpers.build_messages,
                },
              },
            }
          end,
        },
      },
      interactions = {
        chat = {
          adapter = "pi",
        },
        inline = {
          adapter = "copilot",
        },
      },
    },
  },
}

return spec
