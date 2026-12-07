-- zmx の中で claude を動かす。名前は zmx のセッション名
-- zmx はつなぎ直すと画面を自分で戻すので、dtach の -r ctrl_l にあたるものは要らない
local config = require("claude-term.config")
local util = require("claude-term.util")

local M = {}

M.exe = "zmx"

-- このプラグインが作るセッション名の頭。:ClaudeAttach には、これで始まるものだけを出す
local PREFIX = "claude-"

-- 引数が zmx attach <name> … のプロセスなら <name> を返す
-- zmx の daemon と client は、どちらもこの引数で ps に出る
---@param args string
---@return string?
function M.name_of(args)
  return args:match("^%S*zmx attach (%S+)")
end

-- claude の terminal と見なすコマンドの Lua パターン
---@param claude string パターン用にエスケープした claude_cmd
---@return string
function M.term_pattern(claude)
  return "^%S*zmx attach %S+ " .. claude .. " "
end

---@return string
function M.new_name()
  return PREFIX .. util.random_hex()
end

-- 会話ごとに決まるセッション名。セッションを保存するたびに同じコマンドになるようにする
---@param id string
---@return string
function M.name_for(id)
  return PREFIX .. vim.fn.sha256(id):sub(1, 16)
end

---@param name string
---@return boolean
function M.owns(name)
  return vim.startswith(name, PREFIX)
end

-- name で claude を動かすコマンド。name のセッションが生きていればつなぎ直し(args は使われない)、なければ起動する
---@param name string
---@param args? string[] claude に渡す引数
---@return string
function M.command(name, args)
  return table.concat(
    vim.list_extend({ "zmx", "attach", util.sh(name), util.sh(config.options.claude_cmd) }, vim.tbl_map(util.sh, args or {})),
    " "
  )
end

---@return string?
function M.problem()
  return nil
end

return M
