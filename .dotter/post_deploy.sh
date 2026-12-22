#!/usr/bin/env bash
set -euo pipefail

case "${DOTFILES_PROFILE:-}" in
    ai)
        if command -v codex >/dev/null 2>&1; then
            python3 "$DOTFILES_DIR/scripts/codex-keymap.py"
        fi
        ;;
    mac)
        bash "$DOTFILES_DIR/scripts/macos/finder-grid.sh"
        bash "$DOTFILES_DIR/scripts/macos/space-rabbit.sh"
        yazi_ya=/opt/homebrew/bin/ya
        if [[ -L "$yazi_ya" && "$(readlink "$yazi_ya")" == ../Cellar/yazi/*/bin/ya ]]; then
            rm "$yazi_ya"
            echo "Removed Homebrew Yazi's ya command: $yazi_ya"
        fi
        domain="gui/$(id -u)"
        if ! launchctl print "$domain" >/dev/null 2>&1; then
            echo 'LaunchAgents will load at the next graphical login.' >&2
            exit 0
        fi
        if [[ -d '/Applications/Space Rabbit.app' || -d "$HOME/Applications/Space Rabbit.app" ]]; then
            if ! launchctl print "$domain/com.lorut0.space-rabbit" >/dev/null 2>&1; then
                launchctl bootstrap "$domain" "$HOME/Library/LaunchAgents/com.lorut0.space-rabbit.plist"
            fi
        fi
        if [[ -d "$HOME/Applications/Alacritty.app" || -d /Applications/Alacritty.app ]]; then
            bash "$HOME/.local/share/ssh-alacritty-url-handler/install.sh"
        else
            echo 'Install Alacritty and redeploy the mac profile to register ssh:// links.' >&2
        fi
        for label in com.lorut0.arc-autostart com.lorut0.arc-trunk-update com.lorut0.zellij-restore; do
            if ! launchctl print "$domain/$label" >/dev/null 2>&1; then
                launchctl bootstrap "$domain" "$HOME/Library/LaunchAgents/$label.plist"
            fi
        done
        ;;
    linux-vm)
        zsh_path="$(command -v zsh)"
        current_shell="$(getent passwd "$(id -un)" | cut -d: -f7)"
        bash_fallback='$HOME/.config/bash/zsh-default.bash'
        bashrc_line='[[ -r "$HOME/.config/bash/zsh-default.bash" ]] && source "$HOME/.config/bash/zsh-default.bash" bashrc'
        bash_profile_line='[[ -r "$HOME/.config/bash/zsh-default.bash" ]] && source "$HOME/.config/bash/zsh-default.bash" login'
        if [[ "$(readlink -f -- "$current_shell")" != "$(readlink -f -- "$zsh_path")" ]]; then
            passwd_mount_options="$(findmnt -no OPTIONS -T /etc/passwd 2>/dev/null || true)"
            if grep -Fqx "$bashrc_line" "$HOME/.bashrc" 2>/dev/null &&
                grep -Fqx "$bash_profile_line" "$HOME/.bash_profile" 2>/dev/null; then
                echo "Using the existing Zsh startup fallback from $bash_fallback."
            elif [[ ",$passwd_mount_options," != *,ro,* && ",$passwd_mount_options," != *,nosuid,* ]] &&
                chsh -s "$zsh_path"; then
                echo "Default shell changed to $zsh_path; it will be used from the next login."
            else
                touch "$HOME/.bashrc" "$HOME/.bash_profile"
                grep -Fqx "$bashrc_line" "$HOME/.bashrc" || printf '\n%s\n' "$bashrc_line" >> "$HOME/.bashrc"
                grep -Fqx "$bash_profile_line" "$HOME/.bash_profile" || printf '\n%s\n' "$bash_profile_line" >> "$HOME/.bash_profile"
                echo "Could not update the login shell; installed the Zsh startup fallback from $bash_fallback."
            fi
        fi

        systemctl --user daemon-reload
        for slot in first second third fourth review; do
            systemctl --user enable --now "arc-autostart@$slot.service"
        done
        ;;
esac
