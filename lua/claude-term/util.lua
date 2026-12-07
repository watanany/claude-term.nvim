-- 一覧の表示に使う小さな関数。in_root・project_width・status_mark は公開 API(README を参照)。ほかは内部用
local M = {}

-- ✉ や ⏳ のほうが意味は伝わるが、ターミナルによっては絵文字として 2 文字幅で出て、列がずれるので使わない
local marks = {
  busy = { "⋯", "DiagnosticWarn" },
  unread = { "●", "DiagnosticInfo" },
  idle = { "❯", "Comment" },
}

-- 一覧の左端に出す印と、そのハイライト。止まっている(status が nil)なら空白
---@param status? ClaudeStatus
---@return string mark, string hl
function M.status_mark(status)
  local m = marks[status] or { " ", "Normal" }
  return m[1], m[2]
end

-- ISO 8601(UTC)をローカル時刻の「月/日 時:分」にする。読めなければ同じ幅の空白
---@param iso string
---@return string
function M.format_time(iso)
  local y, mo, d, h, mi, s = iso:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if y then
    local now = os.time()
    local offset = os.difftime(now, os.time(os.date("!*t", now) --[[@as osdateparam]]))
    local t = os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = s }) + offset
    return os.date("%m/%d %H:%M", t) --[[@as string]]
  else
    return "           "
  end
end

---@param s string
---@param width integer
---@return string
function M.pad(s, width)
  return s .. string.rep(" ", math.max(0, width - vim.fn.strdisplaywidth(s)))
end

-- root の中(サブディレクトリを含む)で動いた会話か。root が nil なら全部
-- root の末尾の / は除いて比べる("/" なら全部が当たる)
---@param root? string
---@return fun(s: ClaudeSession): boolean
function M.in_root(root)
  local base = root and (root:gsub("/+$", ""))
  return function(s) return base == nil or s.cwd == base or vim.startswith(s.cwd, base .. "/") end
end

-- 表示用の project(cwd の末尾)を並べるときの幅。max までにする
---@param sessions ClaudeSession[]
---@param max integer
---@return integer
function M.project_width(sessions, max)
  return vim.iter(sessions):fold(0, function(width, s) return math.min(max, math.max(width, vim.fn.strdisplaywidth(s.project))) end)
end

-- 引数をシェル用にクォートする。クォートが要らなければそのまま返し、バッファ名を読みやすくする
---@param s string
---@return string
function M.sh(s)
  return s:match("^[%w/._+=:@-]+$") and s or vim.fn.shellescape(s)
end

-- 16 文字の乱数の hex。新しいソケットやセッションの名前に使う
---@return string
function M.random_hex()
  return (vim.uv.random(8):gsub(".", function(c) return ("%02x"):format(c:byte()) end))
end

return M
