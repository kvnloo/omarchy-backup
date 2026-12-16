# Headless cloud VM image setup. Runs only when /var/lib/omarchy/image/target
# declares profile=cloud; desktop and laptop installs skip it completely.
#
# Configures a generic, zero-credential Omarchy Tiny headless image ready for
# cloud-init provisioning and gliff remote desktop access on x86_64 and aarch64:
#   - Autoloads vkms so /dev/dri/card0 (Virtual-1) exists without a GPU
#   - Persists /etc/omarchy/profile=cloud past first-boot manifest retirement
#   - Ensures sshd runs PAM so non-interactive SSH (gliff user@host) inherits
#     PATH and OMARCHY_PATH from /etc/security/pam_env.conf and XDG_RUNTIME_DIR
#     from pam_systemd
#   - Globally enables omarchy-tiny-headless.service for non-system users
#   - Enables cloud-appropriate system services (including seatd for DRM access
#     under loginctl enable-linger)
#   - Records seat/video/render/input groups for deferred user provisioning
#   - Removes any baked SSH host keys so each instance generates its own
source "$OMARCHY_INSTALL/helpers/image-target.sh"
if ! omarchy_image_is_cloud; then
  return 0 2>/dev/null || exit 0
fi

root=$omarchy_image_root

# Load vkms at boot so Hyprland/Aquamarine has a virtual DRM KMS device
# (/dev/dri/card0, Virtual-1) on headless cloud VMs.
vkms_conf="$root/etc/modules-load.d/vkms.conf"
if [[ ! -e $vkms_conf && ! -L $vkms_conf ]]; then
  install -Dm644 /dev/stdin "$vkms_conf" <<<vkms
fi

# Persist the cloud profile marker across first-boot manifest retirement.
install -Dm644 /dev/stdin "$root/etc/omarchy/profile" <<<cloud

# Ensure sshd invokes PAM for non-interactive SSH commands (e.g. gliff user@host)
# so pam_systemd provides XDG_RUNTIME_DIR=/run/user/<uid> and pam_env applies
# PATH and OMARCHY_PATH from /etc/security/pam_env.conf.
sshd_dropin="$root/etc/ssh/sshd_config.d/20-omarchy-cloud.conf"
if [[ ! -e $sshd_dropin && ! -L $sshd_dropin ]]; then
  install -Dm644 /dev/stdin "$sshd_dropin" <<'EOF'
# Omarchy cloud image: run PAM on non-interactive SSH sessions so pam_systemd
# sets XDG_RUNTIME_DIR and pam_env sets PATH and OMARCHY_PATH.
UsePAM yes
EOF
fi

# Enable the persistent headless Tiny user service globally so any user created
# by cloud-init starts Hyprland automatically once lingering is enabled.
unit_name="omarchy-tiny-headless.service"
if [[ -f $root/usr/lib/systemd/user/$unit_name ]]; then
  unit_target="/usr/lib/systemd/user/$unit_name"
else
  install -Dm644 "$OMARCHY_PATH/default/systemd/user/$unit_name" "$root/etc/systemd/user/$unit_name"
  unit_target="/etc/systemd/user/$unit_name"
fi
install -d -m 0755 "$root/etc/systemd/user/default.target.wants"
ln -sfn "$unit_target" "$root/etc/systemd/user/default.target.wants/$unit_name"

# Enable cloud-appropriate system services that are installed in the image.
# Do not mask systemd-networkd-wait-online.service: cloud-init depends on
# network-online.target before querying instance metadata services.
cloud_units=(
  seatd.service
  sshd.service
  systemd-networkd.service
  systemd-resolved.service
  systemd-timesyncd.service
  systemd-oomd.service
  linux-modules-cleanup.service
  docker.socket
  tailscaled.service
  cloud-init-local.service
  cloud-init-main.service
  cloud-init-network.service
  cloud-init.service
  cloud-config.service
  cloud-final.service
)
to_enable=()
for unit in "${cloud_units[@]}"; do
  if [[ -e $root/usr/lib/systemd/system/$unit || -e $root/etc/systemd/system/$unit ]]; then
    to_enable+=("$unit")
  fi
done
if (( ${#to_enable[@]} > 0 )); then
  systemctl_args=()
  [[ -z $root ]] || systemctl_args=(--root="$root")
  systemctl "${systemctl_args[@]}" enable "${to_enable[@]}"
fi

# Grant DRM and seat access for headless Hyprland under loginctl enable-linger.
cloud_groups=(seat video render input)
if [[ -n ${OMARCHY_INSTALL_USER:-} ]]; then
  for group in "${cloud_groups[@]}"; do
    if getent group "$group" >/dev/null 2>&1; then
      usermod -aG "$group" "$OMARCHY_INSTALL_USER"
    fi
  done
else
  groups_file="$root/var/lib/omarchy/provisioning/groups"
  install -d -m 0755 "$(dirname "$groups_file")"
  for group in "${cloud_groups[@]}"; do
    grep -qxF "$group" "$groups_file" 2>/dev/null || printf '%s\n' "$group" >>"$groups_file"
  done
fi

# Never ship pre-baked SSH host keys in a reusable cloud image.
rm -f "$root"/etc/ssh/ssh_host_*_key "$root"/etc/ssh/ssh_host_*_key.pub
