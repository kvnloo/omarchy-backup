# SSH commands (ssh host cmd) run without a login or interactive shell, so on
# Arch the PAM environment is the only place they can inherit PATH from. Add
# the user-level tool paths there so remote tools (gliff-server, herdr, editors,
# agent CLIs) find mise-managed installs, the user's own in ~/.local/bin, system
# binaries, and Omarchy commands, ahead of system binaries as in a desktop
# session and behind the account dispatchers so `ssh host codex` runs as the
# selected subscription account too. @{HOME} expands per-user from passwd. Keep
# the directories in sync with default/bash/env-bootstrap.
pam_env=/etc/security/pam_env.conf
if (( EUID != 0 )); then
  pam_env=${OMARCHY_PAM_ENV_CONF:-$pam_env}
fi

if ! grep -qE '^PATH[[:space:]]' "$pam_env" 2>/dev/null; then
  cat >>"$pam_env" <<'EOF'

# Omarchy: give SSH commands and other non-shell logins the user-level tool paths
PATH DEFAULT=@{HOME}/.local/state/omarchy/agent-accounts/bin:@{HOME}/.local/share/mise/shims:@{HOME}/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/share/omarchy/bin
EOF
fi

if ! grep -qE '^OMARCHY_PATH[[:space:]]' "$pam_env" 2>/dev/null; then
  cat >>"$pam_env" <<'EOF'
OMARCHY_PATH DEFAULT=/usr/share/omarchy
EOF
fi
