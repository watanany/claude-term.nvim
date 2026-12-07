-- :mksession との連携。読み込んだときに、claude を同じ backend の名前・元の会話で再開する
-- Neovim 本体のイベント(SessionWritePost / SessionLoadPost)だけを使うので、どのセッション管理のプラグインでも動く
local config = require("claude-term.config")
local proc = require("claude-term.proc")

local M = {}

-- セッションファイルの中身のうち、claude の terminal を restore_cmd のコマンドに書き換えたもの
-- session_skip が true を返す terminal は扱わない。自分でセッションに保存するプラグインの terminal などに使う
---@param content string
---@return string
local function rewritten(content)
  local skip = config.options.session_skip or function() return false end
  local terms = vim.iter(vim.api.nvim_list_bufs())
    :filter(function(buf) return proc.is_claude_name(vim.api.nvim_buf_get_name(buf)) and not skip(buf) end)
    :totable()
  local replaced = vim.iter(terms):filter(vim.api.nvim_buf_is_loaded):fold(content, function(acc, buf)
    local name = vim.api.nvim_buf_get_name(buf)
    local cmd = require("claude-term").restore_cmd(buf)
    local prefix = name:match("^term://.-//%d+:")
    return cmd and prefix
        and (acc:gsub(vim.pesc(vim.fn.fnameescape(name)), (vim.fn.fnameescape(prefix .. cmd):gsub("%%", "%%%%"))))
      or acc
  end)
  -- 一度も開かれずに残っていた terminal は、保存のたびに書き戻されて溜まり続けるのでセッションファイルから消す
  -- zmx や dtach の中で動いていれば :ClaudeAttach でつなげる
  ---@type table<string, boolean>
  local drop = vim.iter(terms)
    :filter(function(buf) return not vim.api.nvim_buf_is_loaded(buf) end)
    :fold({}, function(acc, buf)
      acc[vim.fn.fnameescape(vim.api.nvim_buf_get_name(buf))] = true
      return acc
    end)
  return vim.iter(vim.split(replaced, "\n", { plain = true }))
    :filter(function(line)
      local arg = line:match("^badd %+%d+ (.*)$") or line:match("^balt (.*)$")
      return not (arg and drop[arg])
    end)
    :join("\n")
end

-- セッションファイルの claude の terminal を、restore_cmd のコマンドに書き換える
---@param file string v:this_session
function M.rewrite(file)
  local content = vim.fn.filereadable(file) == 1 and table.concat(vim.fn.readfile(file, "b"), "\n") or nil
  local new = content and rewritten(content)
  if new and new ~= content then
    vim.fn.writefile(vim.split(new, "\n", { plain = true }), file, "b")
  end
end

-- mksession は terminal の復元時に「未ロード・unlisted」の term:// バッファを 1 つずつ残す
-- そこに入ると同じコマンドがもう 1 本起動するため消しておく
function M.wipe_restore_leftovers()
  vim.iter(vim.api.nvim_list_bufs())
    :filter(function(buf)
      return not vim.api.nvim_buf_is_loaded(buf) and not vim.bo[buf].buflisted and proc.is_claude_name(vim.api.nvim_buf_get_name(buf))
    end)
    :each(function(buf) pcall(vim.api.nvim_buf_delete, buf, { force = true }) end)
end

---@param group integer
function M.setup(group)
  vim.api.nvim_create_autocmd("SessionWritePost", {
    group = group,
    callback = function()
      M.rewrite(vim.v.this_session)
    end,
  })
  vim.api.nvim_create_autocmd("SessionLoadPost", {
    group = group,
    callback = function()
      vim.schedule(M.wipe_restore_leftovers)
    end,
  })
end

return M
