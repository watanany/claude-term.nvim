-- ~/.claude/projects の transcript(jsonl)を読む
-- jsonl は Claude Code の非公開の内部形式なので、読む処理をここだけに集める。形式が変わったらここを直す
-- path・message_pattern・parse_message は公開 API(README を参照)。ほかは内部用
local proc = require("claude-term.proc")

local M = {}

-- CLAUDE_CONFIG_DIR があれば、Claude Code と同じくその下を読む
M.projects_dir = vim.fs.joinpath(vim.env.CLAUDE_CONFIG_DIR or vim.fn.expand("~/.claude"), "projects")

-- 発言の本文を含む行を rg で拾うパターン。transcript は数十 MB になるので、本文を含む行だけを読む
M.message_pattern = '"role":"user","content":"|"type":"text","text":'

---@param id string
---@return string?
function M.path(id)
  return vim.fn.glob(M.projects_dir .. "/*/" .. id .. ".jsonl", true, true)[1]
end

-- 発言が 1 つもない会話は --resume が失敗するので、user/assistant のレコードがあるかを見る
---@param path string
---@return boolean
function M.has_conversation(path)
  local f = io.open(path, "r")
  local found = f ~= nil and vim.iter(f:lines()):any(function(line)
    return line:find('"type":"user"', 1, true) ~= nil or line:find('"type":"assistant"', 1, true) ~= nil
  end)
  if f then
    f:close()
  end
  return found
end

----------------------------------------------------------------------
-- 一覧
----------------------------------------------------------------------

-- 一覧の印に使う状態。busy: 返信中 / unread: 返事をまだ見ていない / idle: 入力待ち
---@alias ClaudeStatus "busy"|"unread"|"idle"

---@class ClaudeSession
---@field id? string 会話がまだない(backend の中で動いているだけの)ものは nil
---@field path? string transcript
---@field title string
---@field named? boolean タイトルを /rename などで付けた(custom-title がある)
---@field cwd string claude を起動した場所(会話の途中で cd した先ではない)
---@field branch? string
---@field time string ISO 8601(UTC)
---@field project string cwd の末尾。表示用
---@field agent? ClaudeAgent 動いている場合
---@field buf? integer この Neovim の中で動いている場合の terminal バッファ
---@field attach? ClaudeAttach 誰もつながっていない backend の名前(:ClaudeAttach のみ)
---@field status? ClaudeStatus 動いている場合

local title_types = { "custom-title", "agent-name", "ai-title", "last-prompt" }
local title_keys = {
  ["custom-title"] = "customTitle",
  ["agent-name"] = "agentName",
  ["ai-title"] = "aiTitle",
  ["last-prompt"] = "lastPrompt",
}

-- ファイル末尾から、最後に記録された cwd・gitBranch・timestamp・entrypoint を取る
---@param path string
---@return table<string, string>
local function read_tail(path)
  local f = io.open(path, "rb")
  local tail = f and f:seek("set", math.max(0, f:seek("end") - 65536)) and f:read("*a") or ""
  if f then
    f:close()
  end
  return vim.iter({ "cwd", "gitBranch", "timestamp", "entrypoint" }):fold({}, function(acc, key)
    acc[key] = vim.iter(tail:gmatch('"' .. key .. '":"([^"]*)"')):last()
    return acc
  end)
end

-- ファイル先頭から、最初に記録された cwd を取る
---@param path string
---@return string?
local function read_head_cwd(path)
  local f = io.open(path, "rb")
  local head = f and f:read(65536) or ""
  if f then
    f:close()
  end
  return head:match('"cwd":"([^"]*)"')
end

-- claude が transcript のディレクトリ名に使う形。英数字以外の 1 文字を - にする
---@param dir string
---@return string
local function encode_dir(dir)
  return (dir:gsub("[%z\1-\127\194-\244][\128-\191]*", function(c) return c:match("^%w$") and c or "-" end))
end

-- claude を起動した場所。resume はここで行う
-- 会話の途中で cd すると記録される cwd が変わるので、記録された cwd とその親から、変換すると transcript のディレクトリ名になるものを探す
---@param path string transcript
---@param cwds string[] 記録された cwd。先にあるものを優先する
---@return string?
local function start_dir(path, cwds)
  local name = vim.fs.basename(vim.fs.dirname(path))
  return vim.iter(cwds)
    :map(function(cwd) return vim.list_extend({ cwd }, vim.iter(vim.fs.parents(cwd)):totable()) end)
    :flatten()
    :find(function(dir) return encode_dir(dir) == name end) or cwds[1]
end

---@param title string
---@return string
local function clean_title(title)
  local s = vim.trim((title:gsub("%s+", " ")))
  return vim.fn.strchars(s) > 80 and (vim.fn.strcharpart(s, 0, 79) .. "…") or s
end

-- rg の出力(path\0json の行)からタイトル候補を集め、会話の一覧を作る
---@param stdout string
---@return ClaudeSession[]
local function read_sessions(stdout)
  ---@type table<string, table<string, string>>
  local titles_by_path = vim.iter(stdout:gmatch("[^\n]+")):fold({}, function(acc, line)
    local path, json = line:match("^(.-)%z(.*)$")
    local ok, rec = pcall(vim.json.decode, json or "")
    local value = path and ok and type(rec) == "table" and rec[title_keys[rec.type] or ""]
    if type(value) == "string" and value ~= "" then
      acc[path] = vim.tbl_extend("force", acc[path] or {}, { [rec.type] = value })
    end
    return acc
  end)

  ---@type ClaudeSession[]
  local sessions = vim.iter(titles_by_path)
    :map(function(path, titles)
      local tail = read_tail(path)
      local cwd = tail.cwd and start_dir(path, vim.list_extend({ tail.cwd }, { read_head_cwd(path) }))
      -- SDK や claude -p から使われたものは除く
      return tail.entrypoint == "cli" and cwd and {
        id = vim.fn.fnamemodify(path, ":t:r"),
        path = path,
        title = clean_title(vim.iter(title_types):map(function(t) return titles[t] end):next()),
        named = titles["custom-title"] ~= nil,
        cwd = cwd,
        branch = tail.gitBranch,
        time = tail.timestamp or "",
        project = vim.fn.fnamemodify(cwd, ":t"),
      } or nil
    end)
    :totable()
  table.sort(sessions, function(a, b) return a.time > b.time end)
  return sessions
end

-- 全プロジェクトの会話を新しい順に並べて cb に渡す(非同期)
---@param cb fun(sessions: ClaudeSession[])
function M.sessions(cb)
  proc.spawn({
    "rg",
    "--no-heading",
    "--with-filename",
    "--null",
    "--max-depth=2",
    "--glob=*.jsonl",
    '^\\{"type":"(custom-title|agent-name|ai-title|last-prompt)"',
    M.projects_dir,
  }, function(res)
    cb(read_sessions(res.stdout or ""))
  end)
end

----------------------------------------------------------------------
-- 発言
----------------------------------------------------------------------

---@class ClaudeMessage
---@field role "user"|"assistant"
---@field time string
---@field text string
---@field uuids string[] 元になった transcript のレコード。まとめた発言は複数になる

-- 発言の本文。ツールの結果・コマンドの出力・通知などは nil
---@param rec table
---@return string?
local function message_text(rec)
  local content = type(rec.message) == "table" and rec.message.content
  if rec.isMeta or rec.isSidechain or rec.isCompactSummary then
    return nil
  elseif type(content) == "string" then
    return not vim.startswith(content, "<") and content or nil
  elseif type(content) == "table" then
    local texts = vim.iter(content)
      :filter(function(part)
        return type(part) == "table" and part.type == "text" and type(part.text) == "string" and not vim.startswith(part.text, "[Request interrupted")
      end)
      :map(function(part)
        return part.text
      end)
      :totable()
    return #texts > 0 and table.concat(texts, "\n\n") or nil
  end
end

-- transcript の 1 行を発言にする。発言でない行は nil
---@param line string
---@return ClaudeMessage?
function M.parse_message(line)
  local ok, rec = pcall(vim.json.decode, line)
  local text = ok and type(rec) == "table" and (rec.type == "user" or rec.type == "assistant") and message_text(rec)
  return text and { role = rec.type, time = rec.timestamp or "", text = text, uuids = { rec.uuid } } or nil
end

return M
