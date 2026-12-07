-- claude を動かす backend(zmx か dtach)。Neovim を閉じても claude は止まらず、同じ名前でつなぎ直せる
-- 名前は、dtach ならソケットのパス、zmx ならセッション名
local config = require("claude-term.config")

local M = {}

---@alias ClaudeBackendKind "zmx"|"dtach"

---@class ClaudeAttach
---@field backend ClaudeBackendKind
---@field name string

---@class ClaudeDetached : ClaudeAttach
---@field pid? integer backend の中の claude

M.all = {
  zmx = require("claude-term.backend.zmx"),
  dtach = require("claude-term.backend.dtach"),
}

-- backend = "auto" で探す順
local ORDER = { "zmx", "dtach" }

---@param kind string
---@return boolean
local function found(kind)
  return M.all[kind] ~= nil and vim.fn.executable(M.all[kind].exe) == 1
end

-- setup で選んだ backend。使わないなら false、指定したものが見つからなければ nil
---@return ClaudeBackendKind|false|nil
function M.kind()
  local opt = config.options.backend
  if opt == false then
    return false
  elseif opt == "auto" then
    return vim.iter(ORDER):find(found) or false
  elseif found(opt) then
    return opt
  else
    return nil
  end
end

-- ps の引数が、どれかの backend の中で claude を動かすプロセスなら、その backend と名前
-- setup で選んだものに限らず両方を見る。backend を変える前に起動した claude にも、そのままつなぎ直せるようにするため
---@param args string
---@return ClaudeAttach?
function M.attach_of(args)
  return vim.iter(ORDER)
    :map(function(kind)
      local name = M.all[kind].name_of(args)
      return name and { backend = kind, name = name } or nil
    end)
    :next()
end

---@param a ClaudeAttach
---@return string
function M.key(a)
  return a.backend .. ":" .. a.name
end

-- a につなぐコマンド。a の backend が見つからなければ nil
---@param a ClaudeAttach
---@param args? string[] claude に渡す引数。つなぎ直したときは使われない
---@return string?
function M.command(a, args)
  return found(a.backend) and M.all[a.backend].command(a.name, args) or nil
end

-- backend の名前ごとの、それを使っているプロセス
---@param procs table<integer, ClaudeProc>
---@return table<string, { attach: ClaudeAttach, pids: integer[] }>
local function users(procs)
  return vim.iter(pairs(procs)):fold({}, function(acc, pid, p)
    local a = M.attach_of(p.args)
    local key = a and M.key(a)
    if key then
      acc[key] = { attach = a, pids = vim.list_extend(acc[key] and acc[key].pids or {}, { pid }) }
    end
    return acc
  end)
end

-- どの client もつながっていない、このプラグインが作った claude
-- 名前ごとに、それを使っているプロセスを数える。dtach の master か zmx の daemon の 1 つだけなら、誰もつながっていない
-- ついでに、master が死んでいる dtach のソケットのファイルを消す
-- ps が失敗したときは、生きているソケットまで消さないように、何もせず空を返す
---@return ClaudeDetached[]
function M.detached()
  local files = M.all.dtach.sockets()
  -- proc はこのモジュールを読み込むので、循環しないようにここで読み込む
  local procs = require("claude-term.proc").ps()
  if procs == nil then
    return {}
  else
    local used = users(procs)
    M.all.dtach.cleanup(files, function(f) return used[M.key({ backend = "dtach", name = f })] ~= nil end)
    local list = vim.iter(pairs(used))
      :filter(function(_, u) return #u.pids == 1 and M.all[u.attach.backend].owns(u.attach.name) end)
      :map(function(_, u)
        local daemon = u.pids[1]
        return vim.tbl_extend("force", u.attach, { pid = vim.iter(pairs(procs)):find(function(_, p) return p.ppid == daemon end) })
      end)
      :totable()
    -- pairs の順は決まらないので、一覧の並びが毎回変わらないように名前で並べる
    table.sort(list, function(a, b) return M.key(a) < M.key(b) end)
    return list
  end
end

return M
