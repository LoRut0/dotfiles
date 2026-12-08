#!/usr/bin/env bash
set -euo pipefail

domain=app.spacerabbit
defaults write "$domain" spacerabbit.enabled -bool true
defaults write "$domain" spacerabbit.instantSwitch -bool true
defaults write "$domain" spacerabbit.threeFingerSwipe -bool true
defaults write "$domain" spacerabbit.instantMissionControl -bool true
defaults write "$domain" spacerabbit.switchSpeed -float 1.0
