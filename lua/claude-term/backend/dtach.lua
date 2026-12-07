-- dtach の中で claude を動かす。名前はソケットのパス
local config = require("claude-term.config")
local util = require("claude-term.util")

local M = {}

M.exe = "dtach"

-- 引数が dtach -A <sock> … のプロセスなら <sock> を返す
-- ディレクトリでは絞らない。前の場所や別の名前で作ったソケットも、つなぎ直しに使えるようにするため
---@param args string
---@return string?
function M.name_of(args)
  return args:match("^%S*dtach %-A (%S+)")
end

-- claude の terminal と見なすコマンドの Lua パターン
---@param claude string パターン用にエスケープした claude_cmd
---@return string
function M.term_pattern(claude)
  return "^%S*dtach %-A %S+ .- " .. claude .. " "
end

-- 新しいソケットのパス。macOS ではソケットのパスが 104 バイトまでなので、名前は短い乱数にする
---@return string
function M.new_name()
  return vim.fs.joinpath(config.socket_dir(), util.random_hex() .. ".sock")
end

-- 会話ごとに決まるソケットのパス。セッションを保存するたびに同じコマンドになるようにする
---@param id string
---@return string
function M.name_for(id)
  return vim.fs.joinpath(config.socket_dir(), vim.fn.sha256(id):sub(1, 16) .. ".sock")
end

-- :ClaudeAttach に出すソケットか。socket_dir の中のものだけを出す
---@param sock string
---@return boolean
function M.owns(sock)
  return vim.fs.dirname(sock) == config.socket_dir()
end

-- sock で claude を動かすコマンド。sock が生きていればつなぎ直し(args は使われない)、なければ起動する
-- -E: 切り離しのキーを無効にする(claude に全部のキーを渡す)
-- -r ctrl_l: つなぎ直したら Ctrl-L を送って描き直させる。既定の winch では、端末の大きさが前と同じだと描き直されない
---@param sock string
---@param args? string[] claude に渡す引数
---@return string
function M.command(sock, args)
  vim.fn.mkdir(vim.fs.dirname(sock), "p")
  return table.concat(
    vim.list_extend({ "dtach", "-A", util.sh(sock), "-E", "-r", "ctrl_l", util.sh(config.options.claude_cmd) }, vim.tbl_map(util.sh, args or {})),
    " "
  )
end

-- socket_dir が使えない理由。使えれば nil
-- ソケットのパスは ps の引数から読み取るので、空白があると読み取れない。macOS ではソケットのパスが 103 バイト(終端を除く)まで
---@return string?
function M.problem()
  local dir = config.socket_dir()
  local len = #vim.fs.joinpath(dir, ("0"):rep(16) .. ".sock")
  if dir:find("%s") then
    return "socket_dir に空白があります: " .. dir
  elseif len > 103 then
    return ("socket_dir が長すぎます(ソケットのパスが %d バイトになる。103 バイトまで): %s"):format(len, dir)
  else
    return nil
  end
end

-- socket_dir にあるソケットのファイル
-- ps より先に集める。master はソケットより先にできるので、ps に出ていなければ死んでいる
---@return string[]
function M.sockets()
  return vim.fn.glob(vim.fs.joinpath(config.socket_dir(), "*.sock"), true, true)
end

-- master が死んでいるソケットのファイルを消す
---@param files string[] ps より先に sockets() で集めたもの
---@param in_use fun(sock: string): boolean
function M.cleanup(files, in_use)
  vim.iter(files):filter(function(f) return not in_use(f) end):each(os.remove)
end

return M
