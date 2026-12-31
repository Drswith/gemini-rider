#!/bin/bash
# Run after scripts/package.sh. No network, real host configuration or GUI prompts.
set -euo pipefail
cd "$(dirname "$0")/.."
sandbox=$(mktemp -d)
trap 'rm -rf -- "$sandbox"' EXIT
export HOME="$sandbox/test home" SHELL=/bin/zsh PATH="$sandbox/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export XDG_CONFIG_HOME="$HOME/.config" CODEX_HOME="$HOME/.codex" ZDOTDIR="$HOME"
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig" GEMINIRIDER_STATE_DIR="$HOME/state"
export ASSETS="$sandbox/assets"
mkdir -p "$HOME" "$sandbox/bin"
cp -R .build/dist "$ASSETS"
asset=geminirider-macos-arm64
target="$HOME/.local/bin/geminirider"
cat > "$sandbox/bin/curl" <<'MOCK'
#!/bin/bash
set -eu
while [[ $1 != https://* ]]; do shift; done
[[ $1 == https://github.com/Drswith/gemini-rider/releases/download/v0.1.4/* && $2 == -o ]]
cp "$ASSETS/${1##*/}" "$3"
MOCK
chmod +x "$sandbox/bin/curl"
for tool in claude agy cursor opencode pi dsh; do ln -s /usr/bin/true "$sandbox/bin/$tool"; done
printf '{"mcpServers":{"existing":{"command":"preserve"}}}' > "$HOME/.claude.json"
for pass in 1 2; do
    /bin/bash -s -- --skip-doctor < install.sh > "$sandbox/out"
    grep -q '跳过桌面授权' "$sandbox/out"
    cmp "$target" "$ASSETS/$asset"
done
[[ $("$target" --version) == 0.1.4 ]]
unset GEMINIRIDER_DEFAULT_MODEL
[[ $("$target" default-model Neon) == Neon ]]
[[ $("$target" default-model) == Neon ]]
[[ $(GEMINIRIDER_DEFAULT_MODEL=Carbon "$target" default-model) == Carbon ]]
[[ -z $("$target" default-model --clear) ]]
[[ -z $("$target" default-model --clear) ]]
setting="$HOME/Library/Application Support/GeminiRider/default-model"
mkdir "$setting"
if "$target" default-model --clear >/dev/null 2>&1; then exit 1; fi
[[ -d $setting ]]
rmdir "$setting"
[[ $(grep -c '.local/bin' "$HOME/.zshrc") == 1 ]]
[[ $(grep -c '^\.gemini-task/$' "$XDG_CONFIG_HOME/git/ignore") == 1 ]]
[[ $(plutil -extract mcpServers.existing.command raw -o - "$HOME/.claude.json") == preserve ]]
[[ $(plutil -extract mcpServers.geminirider.command raw -o - "$HOME/.claude.json") == "$(cd "$HOME/.local/bin" && pwd -P)/geminirider" ]]
for config in .cursor/mcp.json .gemini/config/mcp_config.json .config/opencode/opencode.json .pi/agent/mcp.json .dsh/cordis.patch.yml; do
    grep -q geminirider "$HOME/$config"
done
[[ $(grep -c 'id: mcp-geminirider' "$HOME/.dsh/cordis.patch.yml") == 1 ]]
if "$target" --help | grep -q 'hide-on-close'; then exit 1; fi
printf '{' > "$HOME/.claude.json"
if /bin/bash install.sh --host claude --skip-doctor >"$sandbox/out" 2>&1; then exit 1; fi
grep -q '配置失败：claude。' "$sandbox/out"
[[ $(cat "$HOME/.claude.json") == '{' ]]
printf 'old version' > "$target"
printf 'damage' >> "$ASSETS/$asset"
if /bin/bash install.sh --skip-doctor >"$sandbox/out" 2>&1; then exit 1; fi
grep -q SHA256 "$sandbox/out"
[[ $(cat "$target") == 'old version' ]]
rm "$ASSETS/$asset"
if /bin/bash install.sh --skip-doctor >"$sandbox/out" 2>&1; then exit 1; fi
[[ $(cat "$target") == 'old version' ]]
[[ -z $(find "$HOME/.local/bin" -name '.geminirider.*') ]]
/bin/bash install.sh --from-dir .build/dist --no-path --host none > "$sandbox/out"
cmp "$target" ".build/dist/$asset"
echo 'Installer smoke checks passed'
