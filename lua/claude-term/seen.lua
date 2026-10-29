-- 会話を最後に見た時刻。一覧で未読の印を付けるのに使う(内部用)
-- 離れるたびに会話の id を調べると、毎回 `claude agents` を呼んで遅くなる
-- そのため、まずバッファごとに時刻を覚えておき、一覧を作るときと終了するときに id ごとにファイルへ書く
local M = {}

---@type table<integer, string> terminal バッファ -> 見た時刻
local by_buf = {}

---@type table<string, string>? 会話の id -> 見た時刻。初めて使うときにファイルから読む
local by_id

---@return string
local function file()
  return vim.fs.joinpath(vim.fn.stdpath("state"), "claude-term", "seen.json")
end

-- 今の時刻。transcript の timestamp と同じ形(ミリ秒まで、UTC)にして、文字列のまま比べられるようにする
---@return string
local function now()
  local t = vim.uv.clock_gettime("realtime")
  return os.date("!%Y-%m-%dT%H:%M:%S", t.sec) .. (".%03dZ"):format(math.floor(t.nsec / 1e6))
end

---@return table<string, string>
local function load()
  if not by_id then
    local ok, data = pcall(function() return vim.json.decode(table.concat(vim.fn.readfile(file()), "\n")) end)
    by_id = ok and type(data) == "table" and data or {}
  end
  return by_id
end

-- buf の claude を今見たことにする
---@param buf integer
function M.touch(buf)
  by_buf[buf] = now()
end

-- 会話を最後に見た時刻。見たことがなければ nil
---@param s ClaudeSession
---@return string?
function M.time(s)
  local a = s.id and load()[s.id]
  local b = s.buf and by_buf[s.buf]
  return (a and b) and (a > b and a or b) or a or b
end

-- 一覧を出すたびに呼ぶので、新しくなったものがなければ書かない
---@param id_of fun(buf: integer): string?
function M.save(id_of)
  local data = load()
  -- vim.iter に by_buf をそのまま渡すと、整数のキーの表は配列として扱われ、buf が渡らない
  local updates = vim.iter(pairs(by_buf))
    :map(function(buf, time) return id_of(buf), time end)
    :filter(function(id, time) return id ~= nil and (data[id] or "") < time end)
    :fold({}, function(acc, id, time)
      acc[id] = time
      return acc
    end)
  if next(updates) then
    by_id = vim.tbl_extend("force", data, updates)
    vim.fn.mkdir(vim.fs.dirname(file()), "p")
    vim.fn.writefile({ vim.json.encode(by_id) }, file())
  end
end

return M
