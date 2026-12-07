# claude-term.nvim

Claude Code を Neovim の terminal で動かすためのプラグイン。

## 機能

- **Neovim を閉じても claude を止めない**
  - zmx か dtach の中で claude を動かす
  - Neovim を閉じても、claude はそのまま動き続ける
  - あとでつなぎ直せる。zmx なら、前の出力も戻る
- **会話を選んで resume する**
  - `~/.claude/projects`(`CLAUDE_CONFIG_DIR` があればその下の `projects`)の会話を、全プロジェクトから新しい順に出す
  - 選ぶと次のように動く
    - この Neovim の中で動いていれば、そのウィンドウへ移る
    - 外の zmx や dtach の中で動いていれば、つなぎ直す
    - 止まっていれば `claude --resume` で再開する
  - 左端の印で、claude の状態がわかる
    - `⋯`: 返信中
    - `●`: 未読(返事が来たが、まだ見ていない)
    - `❯`: 入力待ち
    - 空白: 止まっている
  - 未読は、claude の terminal から離れた時刻と比べて決める
    - 時刻は `stdpath("state")/claude-term/seen.json` に書いておく
    - 一度も見ていない会話は、未読にしない
- **`:mksession` と連携する**(任意)
  - セッションを読み込むと、同じ zmx のセッションや dtach のソケットにつなぎ直す
  - claude が止まっていれば、元の会話を `--resume` で再開する

ウィンドウの管理はしない。次のどちらかで使う。

- `open()`: 今のウィンドウに terminal を出す
- `cmd()`: コマンドを返す。kocmd.nvim などのウィンドウ管理に渡して使う

会話の検索(live grep・AI 検索)は claude-history.nvim に分けている。

## 必要なもの

- Neovim 0.11 以降
- `claude`(Claude Code)、`rg`
- `zmx` か `dtach`(任意。macOS なら `brew install neurosnap/tap/zmx` か `brew install dtach`)

## セットアップ(lazy.nvim)

起動時にセッション(`:mksession`)を読み込むとき、claude の terminal をつなぎ直すため、遅延ロードしない。

```lua
{
  "watanany/claude-term.nvim",
  lazy = false,
  opts = {},
  keys = {
    { "<Leader>oC", function() require("claude-term").open() end, desc = "Claude Code" },
    { "<Leader>ab", function() require("claude-term").select({ open = true }) end, desc = "Claude (buffers)" },
    { "<Leader>aC", function() require("claude-term").select() end, desc = "Claude sessions" },
  },
}
```

### オプション

| キー              | 説明                                                                                       | 既定値                          |
| ----------------- | ------------------------------------------------------------------------------------------ | ------------------------------- |
| `claude_cmd`      | claude の実行ファイル(パスでもよい)。引数は含めない                                       | `"claude"`                      |
| `backend`         | `"auto"`: zmx、dtach の順に探し、あれば使う / `"zmx"` か `"dtach"`: なければエラーを通知して起動しない / `false`: 使わない | `"auto"` |
| `socket_dir`      | dtach のソケットを置く場所                                                                 | `stdpath("cache")/claude-term`  |
| `term_patterns`   | 既定のものに加えて、claude の terminal と見なすコマンドの Lua パターン                     | `nil`                           |
| `session`         | `:mksession` との連携                                                                      | `true`                          |
| `session_skip`    | `fun(buf): boolean`。true を返した terminal は、セッションファイルの書き換えから除く        | `nil`                           |
| `notify_detached` | 起動後、誰もつながっていない claude があれば知らせる                                       | `true`                          |

dtach を使うときは、`socket_dir` に空白を含まない短いパスを指定する。

- macOS では、ソケットのパスが 104 バイトまでに制限されている
- ソケットのパスは ps の出力から読み取るので、空白があると読み取れない
- 合わないときは、setup で警告を出す

## コマンド

| コマンド          | 説明                                                         |
| ----------------- | ------------------------------------------------------------ |
| `:ClaudeSessions` | 全プロジェクトの会話を出し、選んだものを resume する         |
| `:ClaudeAttach`   | zmx や dtach の中で動いていて、誰もつながっていない claude につなぐ |

## API

```lua
local ct = require("claude-term")

ct.cmd(args?, { attach? })   -- terminal で動かすコマンド(文字列)。attach({ backend, name })を渡すとそこにつなぐ。渡さなければ、backend を使うときは新しい名前で起動する
ct.open(args?, { cwd?, attach? }) -- 今のウィンドウに terminal を出して claude を動かす
ct.session_id(buf)           -- terminal の claude が話している会話の id
ct.restore_cmd(buf)          -- セッションを読み込んだときに動かすコマンド
ct.list(cb)                  -- 全プロジェクトの会話と、動いている claude を cb(sessions, agents) に渡す(非同期)
ct.select({ root?, detached?, open? }) -- vim.ui.select で一覧を出して resume する
ct.resume(session)
ct.claude_cmd()              -- setup で指定した claude のコマンド
```

`select` は `vim.ui.select` に `kind = "claude_session"` を渡す。Snacks などの ui_select で、kind ごとに見た目やプレビューを変えられる。

### ほかのプラグインから使う関数

claude-history.nvim のように一覧や会話を使うプラグインのために、次の関数も公開している。ここにない関数は内部用で、予告なく変わる。

```lua
local transcript = require("claude-term.transcript")
transcript.path(id)              -- 会話の transcript(jsonl)のパス
transcript.message_pattern       -- 発言の本文を含む行を rg で拾うパターン
transcript.parse_message(line)   -- transcript の 1 行を発言にする。発言でなければ nil

local util = require("claude-term.util")
util.in_root(root)                -- root の中で動いた会話かを返す関数
util.project_width(sessions, max) -- 表示用の project(cwd の末尾)を並べるときの幅
util.status_mark(session.status)  -- 一覧の左端に出す印と、そのハイライト
```

## kocmd.nvim と組み合わせる

`cmd` には関数を渡す。起動のたびに新しい名前で起動するため。

```lua
{
  "watanany/kocmd.nvim",
  lazy = false,
  opts = {
    commands = {
      claude = {
        cmd = function() return require("claude-term").cmd() end,
        position = "left",
        size = 60,
        session = true,
        restore_cmd = function(buf) return require("claude-term").restore_cmd(buf) end,
      },
    },
  },
}
```

kocmd も `restore_cmd` でセッションファイルを書き換える。二重に書き換えないように、`session_skip` で kocmd の terminal を claude-term の書き換えから外す。

```lua
{
  "watanany/claude-term.nvim",
  lazy = false,
  opts = {
    session_skip = function(buf) return vim.b[buf].kocmd_name ~= nil end,
  },
}
```

## zmx と dtach について

zmx も dtach も、Neovim を閉じても claude を動かし続けるために使う。`backend = "auto"` では、両方あれば zmx を使う。

| | zmx | dtach |
| --- | --- | --- |
| つなぎ直したときの画面 | 前の出力が戻る | 描き直した画面だけが出る |
| 切り離しのキー | `Ctrl+\`(変えられない) | なし(`-E` で無効にする) |
| 名前 | `claude-<16 桁の hex>` のセッション名 | `socket_dir` の中のソケット |

zmx では、claude を次のコマンドで動かす。セッションが生きていればつなぎ直し、なければ claude を起動する。

```sh
zmx attach claude-<hex> claude ...
```

dtach では、次のコマンドで動かす。

```sh
dtach -A <socket> -E -r ctrl_l claude ...
```

- `-A`: ソケットが生きていればつなぎ直し、なければ claude を起動する
- `-E`: 切り離しのキーを無効にする。全部のキーを claude に渡すため
- `-r ctrl_l`: つなぎ直したら Ctrl-L を送り、画面を描き直させる

`backend` を変えても、前の backend で起動した claude にはそのままつなぎ直せる。ps の引数を zmx と dtach の両方の形で読むため。

claude を止めるには、claude の中で終了する(`/exit` や Ctrl-C を 2 回)。terminal のバッファを消しても claude は止まらない。

## 制限

- 会話の特定には `claude agents --json` と、`~/.claude/projects`(または `$CLAUDE_CONFIG_DIR/projects`)の jsonl を使う
- jsonl は Claude Code の非公開の形式なので、Claude Code の更新で動かなくなることがある
- 読む処理は `lua/claude-term/transcript.lua` にまとめている
