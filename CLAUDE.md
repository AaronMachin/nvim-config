# Rules for this repo

## Works on macOS and Linux

Everything in this config has to work on both macOS and Linux (A uses it on a Mac with Warp, and on a Bazzite Linux machine).

- Keys: no Cmd-only shortcuts. A key has to reach nvim on both, so use Ctrl, Ctrl+Shift or Ctrl+Opt (Ctrl+Alt on Linux) combinations. Terminal apps keep many Cmd keys for themselves (Warp's own palette is Cmd+Shift+P).
- Commands: no macOS-only flags or tools (`sed -i ''`, `pbcopy`, `open`, BSD `stat` or `date` flags) without a Linux branch, and the other way round. Prefer doing it in Lua (`vim.uv`, `vim.fn`) over shelling out.
- Paths: build them from `vim.fn.stdpath`, `vim.fn.expand "~"` or `$HOME`, never `/Users/…` or `/home/…`.
- When something can only work on one, say so in the README next to the feature, with what to do on the other.
