-- setup のオプション
local M = {}

-- setup に渡すオプション。どれも省略でき、省いたものは既定値になる
---@class ClaudeTermSetupOptions
---@field claude_cmd? string claude の実行ファイル(パスでもよい)。引数は含めない
---@field backend? "auto"|"zmx"|"dtach"|false "auto": zmx、dtach の順に探し、あれば使う / "zmx" か "dtach": なければエラーを通知して起動しない / false: 使わない
---@field socket_dir? string dtach のソケットを置く場所。既定は stdpath("cache")/claude-term
---@field term_patterns? string[] 既定のものに加えて、claude の terminal と見なすコマンドの Lua パターン
---@field session? boolean :mksession で保存した claude を、読み込み時に元の会話・同じソケットで再開する
---@field session_skip? fun(buf: integer): boolean true を返した terminal は、セッションファイルの書き換えから除く
---@field notify_detached? boolean 起動後、誰もつながっていない claude があれば :ClaudeAttach を案内する

-- 既定値で埋めたあとのオプション
---@class ClaudeTermOptions : ClaudeTermSetupOptions
---@field claude_cmd string
---@field backend "auto"|"zmx"|"dtach"|false
---@field session boolean
---@field notify_detached boolean

---@type ClaudeTermOptions
M.defaults = {
  claude_cmd = "claude",
  backend = "auto",
  socket_dir = nil,
  term_patterns = nil,
  session = true,
  session_skip = nil,
  notify_detached = true,
}

---@type ClaudeTermOptions
M.options = vim.deepcopy(M.defaults)

---@return string
function M.socket_dir()
  return vim.fs.normalize(M.options.socket_dir or vim.fs.joinpath(vim.fn.stdpath("cache"), "claude-term"))
end

return M
