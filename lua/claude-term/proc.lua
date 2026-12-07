-- プロセスと、動いている claude(claude agents --json)の取得
local backend = require("claude-term.backend")
local config = require("claude-term.config")
local util = require("claude-term.util")

local M = {}

---@class ClaudeAgent
---@field kind "interactive"|"background"
---@field pid? integer
---@field sessionId? string
---@field cwd? string
---@field startedAt? integer 起動した時刻(ミリ秒)
---@field status? "busy"|"idle" interactive のみ。busy は返事を書いている途中

---@class ClaudeProc
---@field ppid integer
---@field args string

---@param stdout? string
---@return ClaudeAgent[]
function M.decode_agents(stdout)
  local ok, agents = pcall(vim.json.decode, stdout or "")
  return ok and type(agents) == "table" and agents or {}
end

-- fn の結果を、次にイベントループが回るまで使い回す。セッション保存 1 回の中で何度も呼ばれるため
---@generic T
---@param fn fun(): T
---@return fun(): T
function M.per_tick(fn)
  local cache
  return function()
    if cache == nil then
      cache = fn()
      vim.schedule(function()
        cache = nil
      end)
    end
    return cache
  end
end

-- コマンドの標準出力。失敗したら nil
---@param cmd string[]
---@return string?
function M.run(cmd)
  local ok, res = pcall(function()
    return vim.system(cmd, { text = true }):wait(2000)
  end)
  return ok and res.code == 0 and res.stdout or nil
end

-- コマンドを非同期で動かし、終わったらメインループで on_exit を呼ぶ
-- コマンドが見つからないときも、エラーで止めずに code = -1 で on_exit を呼ぶ
---@param cmd string[]
---@param on_exit fun(res: vim.SystemCompleted)
function M.spawn(cmd, on_exit)
  local ok, err = pcall(vim.system, cmd, { text = true }, vim.schedule_wrap(on_exit))
  if not ok then
    vim.schedule(function() on_exit({ code = -1, signal = 0, stdout = "", stderr = tostring(err) }) end)
  end
end

-- 動いている claude の一覧(同期)
---@type fun(): ClaudeAgent[]
M.agents_now = M.per_tick(function()
  return M.decode_agents(M.run({ config.options.claude_cmd, "agents", "--json" }))
end)

-- 全プロセスの親と引数。ps が失敗したら nil
---@return table<integer, ClaudeProc>?
function M.ps()
  local out = M.run({ "ps", "-axww", "-o", "pid=,ppid=,args=" })
  return out
    and vim.iter(vim.gsplit(out, "\n", { plain = true, trimempty = true })):fold({}, function(acc, line)
      local pid, ppid, args = line:match("^%s*(%d+)%s+(%d+)%s+(.*)$")
      if pid then
        acc[tonumber(pid)] = { ppid = tonumber(ppid), args = args }
      end
      return acc
    end)
end

-- 全プロセスの親と引数。ps が失敗したら空の表
---@type fun(): table<integer, ClaudeProc>
M.procs_now = M.per_tick(function() return M.ps() or {} end)

-- root とその子孫の pid。claude は &shell -c の子として動くため再帰的にたどる
---@param procs table<integer, ClaudeProc>
---@param root integer
---@return table<integer, boolean>
function M.descendants(procs, root)
  local function under(pid)
    return pid == root or (pid ~= nil and pid > 1 and under(procs[pid] and procs[pid].ppid))
  end
  -- pid がキーの表は、vim.iter にそのまま渡すと値だけの配列として扱われるので pairs を通す
  return vim.iter(pairs(procs)):filter(under):fold({ [root] = true }, function(acc, pid)
    acc[pid] = true
    return acc
  end)
end

-- pids の中の backend の名前。backend を通していなければ nil
---@param procs table<integer, ClaudeProc>
---@param pids table<integer, boolean>
---@return ClaudeAttach?
function M.attach_in(procs, pids)
  return vim.iter(pairs(pids)):map(function(pid)
    return procs[pid] and backend.attach_of(procs[pid].args)
  end):next()
end

-- terminal の中の backend の名前
---@param buf integer
---@return ClaudeAttach?
function M.attach_of_term(buf)
  local procs = M.procs_now()
  return M.attach_in(procs, M.descendants(procs, vim.b[buf].terminal_job_pid))
end

-- 動いている claude が backend の中にいれば、その名前
---@param agent ClaudeAgent
---@return ClaudeAttach?
function M.attach_of_agent(agent)
  local procs = M.procs_now()
  local p = agent.pid and procs[agent.pid]
  local parent = p and procs[p.ppid]
  return parent and backend.attach_of(parent.args) or nil
end

-- terminal のジョブとその子孫の pid
-- backend を通していれば claude は terminal の外(dtach の master や zmx の daemon)の子なので、同じ名前を使うプロセスの子孫も加える
---@param buf integer
---@return table<integer, boolean>
function M.job_pids(buf)
  local procs = M.procs_now()
  local own = M.descendants(procs, vim.b[buf].terminal_job_pid)
  local a = M.attach_in(procs, own)
  local key = a and backend.key(a)
  return key
      and vim.iter(pairs(procs))
        :filter(function(pid, p)
          local other = not own[pid] and backend.attach_of(p.args)
          return other and backend.key(other) == key
        end)
        :fold(own, function(acc, pid)
          return vim.tbl_extend("force", acc, M.descendants(procs, pid))
        end)
    or own
end

-- claude の terminal と見なすコマンドの Lua パターン。コマンドの後ろに空白を 1 つ足してから照らし合わせる
-- claude_cmd は、terminal のコマンドに埋め込んだときと同じようにクォートしてから照らし合わせる
---@return string[]
local function term_patterns()
  local claude = vim.pesc(util.sh(config.options.claude_cmd))
  local wrapped = vim.iter(pairs(backend.all)):map(function(_, b) return b.term_pattern(claude) end):totable()
  return vim.iter({ { "^" .. claude .. " " }, wrapped, config.options.term_patterns or {} }):flatten():totable()
end

-- terminal のバッファ名が claude を動かしているものか。ロードしていないバッファにも使える
---@param name string
---@return boolean
function M.is_claude_name(name)
  local cmd = name:match("^term://.-//%d+:(.*)$")
  return cmd ~= nil and vim.iter(term_patterns()):any(function(p) return (cmd .. " "):find(p) ~= nil end)
end

-- claude を動かしている、ロード済みの terminal か
---@param buf integer
---@return boolean
function M.is_claude_term(buf)
  return vim.api.nvim_buf_is_loaded(buf)
    and vim.bo[buf].buftype == "terminal"
    and M.is_claude_name(vim.api.nvim_buf_get_name(buf))
end

return M
