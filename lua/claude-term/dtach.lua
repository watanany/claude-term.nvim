-- dtach の中で claude を動かす。Neovim を閉じても claude は止まらず、同じソケットにつなぎ直せる
local config = require("claude-term.config")
local proc = require("claude-term.proc")
local util = require("claude-term.util")

local M = {}

-- dtach を使うか。dtach = true なのに見つからなければ nil
---@return boolean?
function M.enabled()
  local opt = config.options.dtach
  local found = vim.fn.executable("dtach") == 1
  if opt == false then
    return false
  elseif found then
    return true
  elseif opt == true then
    return nil
  else
    return false
  end
end

-- 新しいソケットのパス。macOS ではソケットのパスが 104 バイトまでなので、名前は短い乱数にする
---@return string
function M.new_socket()
  local hex = vim.uv.random(8):gsub(".", function(c) return ("%02x"):format(c:byte()) end)
  return vim.fs.joinpath(config.socket_dir(), hex .. ".sock")
end

-- socket_dir が使えない理由。使えれば nil
-- ソケットのパスは ps の引数から読み取るので、空白があると読み取れない。macOS ではソケットのパスが 103 バイト(終端を除く)まで
---@return string?
function M.socket_dir_problem()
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

-- 会話ごとに決まるソケットのパス。セッションを保存するたびに同じコマンドになるようにする
---@param id string
---@return string
function M.socket_for(id)
  return vim.fs.joinpath(config.socket_dir(), vim.fn.sha256(id):sub(1, 16) .. ".sock")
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

-- terminal の中の dtach のソケット
---@param buf integer
---@return string?
function M.socket_of_term(buf)
  local procs = proc.procs_now()
  return proc.socket_in(procs, proc.descendants(procs, vim.b[buf].terminal_job_pid))
end

-- 動いている claude が dtach の中にいれば、そのソケット
---@param agent ClaudeAgent
---@return string?
function M.socket_of_agent(agent)
  local procs = proc.procs_now()
  local p = agent.pid and procs[agent.pid]
  local parent = p and procs[p.ppid]
  return parent and proc.socket_of(parent.args) or nil
end

---@class ClaudeDetached
---@field socket string
---@field pid? integer dtach の中の claude

-- socket_dir のソケットのうち、master だけが生きていて、どの client もつながっていないもの
-- master が死んでいるソケットのファイルは消す
-- ファイルを先に集めてから ps を取る。master はソケットより先にできるので、ps に出ていなければ死んでいる
-- ps が失敗したときは、生きているソケットまで消さないように、何もせず空を返す
---@return ClaudeDetached[]
function M.detached()
  local files = vim.fn.glob(vim.fs.joinpath(config.socket_dir(), "*.sock"), true, true)
  local procs = proc.ps()
  if procs == nil then
    return {}
  else
    local users = vim.iter(pairs(procs)):fold({}, function(acc, pid, p)
      local sock = proc.socket_of(p.args)
      if sock then
        acc[sock] = vim.list_extend(acc[sock] or {}, { pid })
      end
      return acc
    end)
    vim.iter(files):filter(function(f) return users[f] == nil end):each(os.remove)
    return vim.iter(files)
      :filter(function(f) return users[f] ~= nil and #users[f] == 1 end)
      :map(function(f)
        local master = users[f][1]
        return { socket = f, pid = vim.iter(pairs(procs)):find(function(_, p) return p.ppid == master end) }
      end)
      :totable()
  end
end

-- detached のうち、この Neovim のどのバッファも使っていないもの
-- セッションから戻したまま一度も開いていない terminal は、開けばつながるので除く
---@return ClaudeDetached[]
function M.unclaimed()
  local names = vim.iter(vim.api.nvim_list_bufs()):map(vim.api.nvim_buf_get_name):join("\n")
  return vim.tbl_filter(function(d) return not names:find(d.socket, 1, true) end, M.detached())
end

return M
