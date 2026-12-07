-- Claude Code を Neovim の terminal で動かす
-- zmx か dtach の中で動かし、Neovim を閉じても claude を止めない。あとでつなぎ直せる。全プロジェクトの会話から選んで resume する
local backend = require("claude-term.backend")
local config = require("claude-term.config")
local proc = require("claude-term.proc")
local seen = require("claude-term.seen")
local transcript = require("claude-term.transcript")
local util = require("claude-term.util")

local M = {}

----------------------------------------------------------------------
-- 起動
----------------------------------------------------------------------

-- backend を通さずに claude を動かすコマンド
---@param args string[]
---@return string
local function plain(args)
  return table.concat(vim.tbl_map(util.sh, vim.list_extend({ config.options.claude_cmd }, args)), " ")
end

-- setup で指定した claude のコマンド。ほかのプラグインが claude -p などを動かすときに使う
---@return string
function M.claude_cmd()
  return config.options.claude_cmd
end

---@param exe string
local function notify_missing(exe)
  vim.notify("claude-term: " .. exe .. " が見つかりません", vim.log.levels.ERROR)
end

-- backend が見つからないときに返す、何もしないコマンド
local NOOP = "false"

-- terminal で claude を動かすコマンド
-- opts.attach を渡すと、setup の backend によらず、そこにつなぐ(:ClaudeAttach などのつなぎ直し)
-- 渡さなければ、backend を使うときは新しい名前で起動する
-- kocmd などに渡す前提なので文字列にする。リストで渡すとバッファ名がフルパスになり、claude の terminal だと分からなくなる
-- 要る backend が見つからなければ、エラーを通知して何もしないコマンドを返す
---@param args? string[] claude に渡す引数
---@param opts? { attach?: ClaudeAttach }
---@return string
function M.cmd(args, opts)
  local a = opts and opts.attach
  local kind = backend.kind()
  local existing = a and backend.command(a, args)
  if existing then
    return existing
  elseif a then
    notify_missing(a.backend)
    return NOOP
  elseif kind then
    return backend.all[kind].command(backend.all[kind].new_name(), args)
  elseif kind == nil then
    notify_missing(tostring(config.options.backend))
    return NOOP
  else
    return plain(args or {})
  end
end

-- 今のウィンドウに新しい terminal を出して claude を動かす。Neovim の cwd は変えず、claude だけを cwd で動かす
---@param args? string[] claude に渡す引数
---@param opts? { cwd?: string, attach?: ClaudeAttach }
function M.open(args, opts)
  opts = opts or {}
  local cmd = M.cmd(args, { attach = opts.attach })
  if cmd ~= NOOP then
    vim.api.nvim_win_set_buf(0, vim.api.nvim_create_buf(true, false))
    vim.fn.jobstart(cmd, { term = true, cwd = opts.cwd })
  end
end

----------------------------------------------------------------------
-- 会話の特定
----------------------------------------------------------------------

-- terminal の claude が話している会話。まだ話していなければ nil
---@param buf integer
---@return string? sessionId
function M.session_id(buf)
  local pids = proc.is_claude_term(buf) and proc.job_pids(buf) or {}
  local agent = vim.iter(proc.agents_now()):find(function(a)
    return a.kind == "interactive" and a.pid ~= nil and pids[a.pid] ~= nil and a.sessionId ~= nil
  end)
  local path = agent and transcript.path(agent.sessionId)
  return path and transcript.has_conversation(path) and agent.sessionId or nil
end

-- セッションを読み込んだときに terminal で動かすコマンド。backend の名前も会話も分からなければ nil を返し、元のコマンドのままにする
-- backend の中なら同じ名前につなぎ直す。claude が止まっていれば --resume で会話を再開する
---@param buf integer
---@return string?
function M.restore_cmd(buf)
  local id = M.session_id(buf)
  local a = proc.is_claude_term(buf) and proc.attach_of_term(buf) or nil
  local kind = backend.kind()
  local args = id and { "--resume", id } or {}
  if a then
    return backend.command(a, args)
  elseif id and kind then
    return backend.all[kind].command(backend.all[kind].name_for(id), args)
  elseif id then
    return plain(args)
  else
    return nil
  end
end

----------------------------------------------------------------------
-- 一覧と resume
----------------------------------------------------------------------

-- 一度も見ていない会話は、未読にしない。そうしないと、この Neovim の外で始めた会話がすべて未読になる
---@param s ClaudeSession
---@return ClaudeStatus?
local function status_of(s)
  local seen_at = seen.time(s)
  if not s.agent then
    return nil
  elseif s.agent.status == "busy" then
    return "busy"
  elseif seen_at and s.time > seen_at then
    return "unread"
  else
    return "idle"
  end
end

---@param sessions ClaudeSession[]
---@param agents ClaudeAgent[]
local function mark_running(sessions, agents)
  local by_id = vim.iter(agents):fold({}, function(acc, agent)
    if agent.sessionId then
      acc[agent.sessionId] = agent
    end
    return acc
  end)
  local term_bufs = vim.tbl_filter(proc.is_claude_term, vim.api.nvim_list_bufs())
  vim.iter(sessions):each(function(s)
    s.agent = by_id[s.id]
    s.buf = s.agent and s.agent.kind == "interactive" and s.agent.pid
        and vim.iter(term_bufs):find(function(buf) return proc.job_pids(buf)[s.agent.pid] end)
      or nil
  end)
  -- 見た時刻は terminal から離れたときにしか覚えないので、今のタブに出ている claude はここで見たことにする
  -- そうしないと、画面に出したまま一覧を開いたとき、見ている会話が未読になる
  vim.iter(vim.api.nvim_tabpage_list_wins(0))
    :map(vim.api.nvim_win_get_buf)
    :filter(function(buf) return vim.list_contains(term_bufs, buf) end)
    :each(seen.touch)
  local id_of = vim.iter(sessions)
    :filter(function(s) return s.buf ~= nil end)
    :fold({}, function(acc, s)
      acc[s.buf] = s.id
      return acc
    end)
  seen.save(function(buf) return id_of[buf] end)
  vim.iter(sessions):each(function(s) s.status = status_of(s) end)
end

-- 全プロジェクトの会話を新しい順に並べて cb に渡す(非同期)。動いている claude の一覧も渡す
---@param cb fun(sessions: ClaudeSession[], agents: ClaudeAgent[])
function M.list(cb)
  local sessions, agents
  local function done()
    if sessions and agents then
      mark_running(sessions, agents)
      cb(sessions, agents)
    end
  end
  transcript.sessions(function(result)
    sessions = result
    done()
  end)
  proc.spawn({ config.options.claude_cmd, "agents", "--json" }, function(res)
    agents = proc.decode_agents(res.code == 0 and res.stdout or nil)
    done()
  end)
end

-- まだ話していない claude には transcript がないので、時刻には claude を起動した時刻を入れる
---@param agent? ClaudeAgent
---@return ClaudeSession
local function new_session(agent)
  local cwd = agent and agent.cwd or ""
  local time = agent and agent.startedAt and os.date("!%Y-%m-%dT%H:%M:%S", math.floor(agent.startedAt / 1000)) or ""
  local s = { title = "新しい会話", cwd = cwd, time = time --[[@as string]], project = vim.fn.fnamemodify(cwd, ":t"), agent = agent }
  return vim.tbl_extend("force", s, { status = status_of(s) })
end

-- 誰もつながっておらず、この Neovim のどのバッファも使っていない claude
-- セッションから戻したまま一度も開いていない terminal は、開けばつながるので除く
---@return ClaudeDetached[]
local function unclaimed()
  local names = vim.iter(vim.api.nvim_list_bufs()):map(vim.api.nvim_buf_get_name):join("\n")
  return vim.tbl_filter(function(d) return not names:find(d.name, 1, true) end, backend.detached())
end

-- 誰もつながっていない backend の中の claude。まだ話していないものも出す。出さないと、つなぎ直す手段がなくなる
---@param all ClaudeSession[]
---@param running ClaudeAgent[]
---@return ClaudeSession[]
local function detached_sessions(all, running)
  local found = unclaimed()
  local by_pid = vim.iter(found):fold({}, function(acc, d)
    if d.pid then
      acc[d.pid] = d
    end
    return acc
  end)
  local known = vim.iter(all)
    :filter(function(s) return s.agent ~= nil and s.agent.pid ~= nil and by_pid[s.agent.pid] ~= nil end)
    :map(function(s)
      local d = by_pid[s.agent.pid]
      return vim.tbl_extend("force", s, { attach = { backend = d.backend, name = d.name } })
    end)
    :totable()
  local agents = vim.iter(running):fold({}, function(acc, a)
    if a.pid then
      acc[a.pid] = a
    end
    return acc
  end)
  local rest = vim.iter(found)
    :filter(function(d) return not vim.iter(known):any(function(s) return backend.key(s.attach) == backend.key(d) end) end)
    :map(function(d)
      return vim.tbl_extend("force", new_session(d.pid and agents[d.pid] or nil), { attach = { backend = d.backend, name = d.name } })
    end)
    :totable()
  return vim.list_extend(known, rest)
end

-- この Neovim のバッファで動いている claude。開いたばかりでまだ話していないものにも移れるように、それも出す
---@param all ClaudeSession[] mark_running で buf を付けたもの
---@param running ClaudeAgent[]
---@return ClaudeSession[]
local function open_sessions(all, running)
  local known = vim.tbl_filter(function(s) return s.buf ~= nil end, all)
  local rest = vim.iter(vim.api.nvim_list_bufs())
    :filter(proc.is_claude_term)
    :filter(function(buf) return not vim.iter(known):any(function(s) return s.buf == buf end) end)
    :map(function(buf)
      local pids = proc.job_pids(buf)
      local agent = vim.iter(running):find(function(a) return a.kind == "interactive" and a.pid ~= nil and pids[a.pid] ~= nil end)
      return vim.tbl_extend("force", new_session(agent), { buf = buf })
    end)
    :totable()
  return vim.list_extend(known, rest)
end

---@param opts { root?: string, detached?: boolean, open?: boolean }
---@param all ClaudeSession[]
---@param running ClaudeAgent[]
---@return ClaudeSession[] sessions, string prompt, string empty
local function select_target(opts, all, running)
  local scope = opts.root and (" (" .. vim.fs.basename(vim.fs.normalize(opts.root)) .. ")") or ""
  if opts.detached then
    return detached_sessions(all, running), "Claude (detached)", "claude: 誰もつながっていない claude はありません"
  elseif opts.open then
    return open_sessions(all, running), "Claude (buffers)", "claude: バッファで開いている claude はありません"
  else
    return vim.tbl_filter(util.in_root(opts.root), all), "Claude sessions" .. scope, "claude: 会話がありません" .. scope
  end
end

---@param s ClaudeSession
function M.resume(s)
  local running_here = s.buf ~= nil and vim.api.nvim_buf_is_valid(s.buf)
  local win = running_here and vim.fn.win_findbuf(s.buf)[1]
  -- background の claude も、同じ会話に書き込むので外で動いているものとして扱う
  local outside = not running_here and s.agent ~= nil
  local a = s.attach or (outside and proc.attach_of_agent(s.agent)) or nil
  local cwd = vim.fn.isdirectory(s.cwd) == 1 and s.cwd or nil
  if win then
    -- この Neovim の中で表示中なら、そのウィンドウへ移動する
    vim.api.nvim_set_current_win(win)
  elseif running_here then
    -- この Neovim の中で隠れていれば、今のウィンドウに出す
    vim.api.nvim_win_set_buf(0, s.buf)
  elseif a then
    -- 外の backend の中で動いていれば、同じ名前につなぐ(閉じた Neovim に残っていたものなど)
    M.open(s.id and { "--resume", s.id } or {}, { cwd = cwd, attach = a })
  elseif outside then
    -- 外で動いているものを resume すると、同じ会話に 2 つのプロセスが書き込むことになるので、resume せずに知らせる
    vim.notify("claude: この会話は別の場所で動いています(pid " .. tostring(s.agent.pid) .. ")", vim.log.levels.WARN)
  elseif not cwd then
    vim.notify("claude: ディレクトリがありません: " .. s.cwd, vim.log.levels.WARN)
  else
    M.open({ "--resume", s.id }, { cwd = cwd })
  end
end

-- vim.ui.select で一覧を出し、選んだものを resume する。Snacks・Telescope・fzf-lua のどの ui_select 実装でも動く
-- root を渡すと、その中(サブディレクトリを含む)で動いた会話だけを出す
-- detached = true なら、backend の中で動いていて誰もつながっていないものだけを出す
-- open = true なら、この Neovim のバッファで動いているものだけを出す
-- root で絞ったときはどれも同じプロジェクトなので、プロジェクト名の列を出さない
---@param opts? { root?: string, detached?: boolean, open?: boolean }
function M.select(opts)
  opts = opts or {}
  M.list(function(all, running)
    local sessions, prompt, empty = select_target(opts, all, running)
    local width = opts.root and 0 or util.project_width(sessions, 24)
    if #sessions == 0 then
      vim.notify(empty, vim.log.levels.INFO)
    else
      vim.ui.select(sessions, {
        prompt = prompt,
        kind = "claude_session",
        format_item = function(s)
          local branch = s.branch and s.branch ~= "" and ("  [" .. s.branch .. "]") or ""
          -- 長いプロジェクト名で列がずれないように、幅を超えた分は切る
          local project = width > 0 and (util.pad(vim.fn.strcharpart(s.project, 0, width), width) .. "  ") or ""
          -- 自分で付けたタイトルか、自動で付いたタイトルかを見分けられるように、前者に印を付ける
          local named = s.named and "✎ " or "  "
          return ("%s %s  %s%s%s%s"):format(util.status_mark(s.status), util.format_time(s.time), project, named, s.title, branch)
        end,
      }, function(s)
        if s then
          M.resume(s)
        end
      end)
    end
  end)
end

----------------------------------------------------------------------
-- setup
----------------------------------------------------------------------

-- 起動してセッションを読み込んだ後に、誰もつながっていない claude があれば知らせる
-- セッションの読み込みでつなぎ直される分を数えないよう、少し待ってから確かめる
---@param group integer
local function notify_detached(group)
  local function check()
    local n = #unclaimed()
    if n > 0 then
      vim.notify(("claude: 誰もつながっていない claude が %d 個あります(:ClaudeAttach でつなぐ)"):format(n), vim.log.levels.INFO)
    end
  end
  local function later()
    vim.defer_fn(check, 3000)
  end
  if vim.v.vim_did_enter == 1 then
    later()
  else
    vim.api.nvim_create_autocmd("VimEnter", { group = group, once = true, callback = later })
  end
end

---@param opts? ClaudeTermSetupOptions
function M.setup(opts)
  config.options = vim.tbl_deep_extend("force", vim.deepcopy(config.defaults), opts or {})
  local group = vim.api.nvim_create_augroup("ClaudeTerm", { clear = true })
  vim.api.nvim_create_user_command("ClaudeSessions", function() M.select() end, { desc = "Claude Code の会話を選んで resume する" })
  vim.api.nvim_create_user_command("ClaudeAttach", function() M.select({ detached = true }) end, { desc = "誰もつながっていない claude につなぐ" })
  if config.options.session then
    require("claude-term.session").setup(group)
  end
  -- 見た時刻は、terminal に入ったときではなく離れたときに覚える。入ったときだと、見ている間に来た返事が未読になる
  vim.api.nvim_create_autocmd("BufLeave", {
    group = group,
    callback = function(ev)
      if proc.is_claude_term(ev.buf) then
        seen.touch(ev.buf)
      end
    end,
  })
  -- バッファの番号は次の起動で変わるので、終了する前に会話の id ごとにファイルへ書いておく
  vim.api.nvim_create_autocmd("VimLeavePre", { group = group, callback = function() seen.save(M.session_id) end })
  local kind = backend.kind()
  local problem = kind and backend.all[kind].problem()
  if problem then
    vim.notify("claude-term: " .. problem, vim.log.levels.WARN)
  end
  if config.options.notify_detached and kind then
    notify_detached(group)
  end
end

return M
