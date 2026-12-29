#!/bin/bash
# Compatible with the Bash 3.2 shipped by macOS. Read prompts from the terminal, never the script pipe.
set -euo pipefail

fail() { printf 'GeminiRider: %s\n' "$*" >&2; exit 1; }

install_rider() {
    local version=0.1.2 asset=geminirider-macos-arm64
    local base="https://github.com/Drswith/gemini-rider/releases/download/v$version"
    local host=auto headless=no path_update=yes source_dir= file actual expected
    local dir="$HOME/.local/bin" rc= candidate code answer result
    while (( $# )); do
        case "$1" in
            --host) host=${2:?missing host}; shift ;;
            --headless) headless=yes ;;
            --no-path) path_update=no ;;
            --from-dir) source_dir=${2:?missing directory}; shift ;;
            --help|-h)
                echo 'install.sh [--host auto|none|claude|antigravity|cursor|codex|opencode|pi|dsh|all] [--headless] [--no-path] [--from-dir DIR]'
                return ;;
            *) fail "未知选项 $1" ;;
        esac
        shift
    done
    case "$host" in auto|none|claude|antigravity|cursor|codex|opencode|pi|dsh|all) ;; *) fail "未知宿主 $host" ;; esac
    [[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || fail '请在 Apple Silicon Mac 上使用原生 arm64 终端'
    local os
    os=$(sw_vers -productVersion)
    [[ ${os%%.*} -ge 15 ]] || fail '需要 macOS 15 或更高版本'
    [[ $HOME == /* && $HOME != / ]] || fail 'HOME 必须是用户目录的绝对路径'
    local target="$dir/geminirider"
    [[ ! -L "$target" && ! -d "$target" ]] || fail "$target 是链接或目录，未覆盖"

    mkdir -p "$dir"
    work=$(mktemp -d "$dir/.geminirider.XXXXXXXX")
    trap 'rm -rf -- "$work"' EXIT
    for file in SHA256SUMS "$asset"; do
        if [[ -n $source_dir ]]; then
            cp "$source_dir/$file" "$work/$file"
        else
            curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 --connect-timeout 15 \
                "$base/$file" -o "$work/$file"
        fi
    done
    expected=$(awk -v name="$asset" 'NF == 2 && $2 == name { print $1 }' "$work/SHA256SUMS")
    actual=$(shasum -a 256 < "$work/$asset" | awk '{print $1}')
    [[ $expected == "$actual" && ${#actual} == 64 ]] || fail 'SHA256 校验失败，原安装保持不变'
    chmod 755 "$work/$asset"
    codesign --verify --strict "$work/$asset"
    [[ $("$work/$asset" --version) == "$version" ]] || fail '二进制版本与安装脚本不匹配'
    if ! cmp -s "$work/$asset" "$target"; then
        mv -f "$work/$asset" "$target"
    fi
    echo "已安装 GeminiRider $version 到 $target"

    case ":$PATH:" in
        *":$dir:"*) ;;
        *)
            if [[ $path_update == yes ]]; then
                case "${SHELL:-/bin/zsh}" in
                    */zsh|zsh) rc="${ZDOTDIR:-$HOME}/.zshrc" ;;
                    */bash|bash)
                        rc="$HOME/.bash_profile"
                        for file in .bash_profile .bash_login .profile; do
                            if [[ -f $HOME/$file ]]; then rc="$HOME/$file"; break; fi
                        done ;;
                esac
                local line='export PATH="$HOME/.local/bin:$PATH"'
                if [[ -n $rc ]] && ! grep -Fqx "$line" "$rc" 2>/dev/null; then
                    printf '\n%s\n' "$line" >> "$rc"
                    echo "已更新 $rc"
                fi
            fi
            echo '当前终端执行 export PATH="$HOME/.local/bin:$PATH" 后即可直接使用 geminirider' ;;
    esac

    local failed=
    if [[ $host == auto ]]; then
        echo "正在检测 MCP 宿主。注册时会备份现有配置，并更新全局 Git 忽略规则。"
        for candidate in claude antigravity cursor codex opencode pi dsh; do
            case "$candidate" in
                claude) command -v claude >/dev/null || continue ;;
                antigravity) command -v agy >/dev/null || command -v antigravity >/dev/null ||
                    [[ -d /Applications/Antigravity.app || -d "$HOME/Applications/Antigravity.app" ]] || continue ;;
                opencode) command -v opencode >/dev/null || [[ -d /Applications/OpenCode.app || -d "$HOME/Applications/OpenCode.app" ]] || continue ;;
                pi) command -v pi >/dev/null || continue ;;
                dsh) command -v dsh >/dev/null || [[ -d "/Applications/DeepSeek Harness.app" || -d "$HOME/Applications/DeepSeek Harness.app" ]] || continue ;;
                cursor) command -v cursor >/dev/null || command -v cursor-agent >/dev/null ||
                    [[ -d /Applications/Cursor.app || -d "$HOME/Applications/Cursor.app" ]] || continue ;;
                codex) command -v codex >/dev/null || continue ;;
            esac
            "$target" setup --host "$candidate" >/dev/null && echo "已注册 MCP：$candidate" || failed="$failed $candidate"
        done
    elif [[ $host != none ]]; then
        "$target" setup --host "$host" >/dev/null && echo "已注册 MCP：$host" || failed="$host"
    fi
    [[ -z $failed ]] || fail "程序已安装，以下宿主配置失败：${failed}。请检查 Git 和宿主配置后重试 setup"

    [[ $headless == no ]] || { echo '已跳过桌面授权检查，调用时请指定 headless_only'; return; }
    code=0
    result=$("$target" doctor) || code=$?
    case $code in
        0) echo '辅助功能已授权' ;;
        10)
            echo "桌面派发需辅助功能权限。请检查系统设置中的宿主、终端或 $target，仅为可信应用授权。"
            if [[ -t 1 ]] && read -r -p '打开设置并在 Finder 中定位程序？[y/N] ' answer </dev/tty &&
                [[ $answer == [yY] ]]; then
                open -R "$target"
                open 'x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility'
                if read -r -p '完成授权后按回车复检。' answer </dev/tty; then
                    code=0
                    result=$("$target" doctor) || code=$?
                    if [[ $code == 0 ]]; then echo '辅助功能已授权'; else echo '请稍后运行 geminirider doctor 复检'; fi
                fi
            fi ;;
        11) echo '请解锁后运行 geminirider doctor 复检' ;;
        *) fail "程序已安装，doctor 检查失败（${code}）" ;;
    esac
    if [[ $code == 0 ]]; then
        if [[ $(printf '%s' "$result" | plutil -extract connected_folder_count raw -o - - 2>/dev/null || true) =~ ^[1-9][0-9]*$ ]]; then
            echo '已关联目录可直接派发，首次使用会自动准备会话。'
        else
            echo '请在 Gemini.app 登录，并在设置中关联项目文件夹。'
        fi
    fi
}

install_rider "$@"
