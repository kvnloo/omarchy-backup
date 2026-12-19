# Install the msi-ec modules on MSI laptops so fan mode, Cooler Boost and shift
# mode can be switched. The in-tree msi-ec only exposes charge thresholds.

if omarchy-hw-msi; then
  # --ask 4 lets pacman replace a hand-installed msi-ec-dkms, which conflicts.
  if omarchy-pkg-present msi-ec-dkms || omarchy-pkg-present msi-ec-dkms-git; then
    pacman -S --noconfirm --needed --ask 4 linux-omarchy-msi-ec
  else
    OMARCHY_PKG_DEFER=1 omarchy-pkg-add linux-omarchy-msi-ec
  fi

  # msi-ec has no hardware aliases, so nothing loads it unless asked to.
  echo msi-ec >/etc/modules-load.d/msi-ec.conf

  # Only the msi-ec group may write the fan and shift controls.
  groupadd -rf msi-ec
  install -Dm644 "$OMARCHY_PATH/default/udev/msi-ec.rules" /etc/udev/rules.d/71-msi-ec.rules
  if [[ -n ${OMARCHY_INSTALL_USER:-} ]]; then
    usermod -aG msi-ec "$OMARCHY_INSTALL_USER"
  else
    mkdir -p /var/lib/omarchy/provisioning
    grep -qxF msi-ec /var/lib/omarchy/provisioning/groups 2>/dev/null || echo msi-ec >>/var/lib/omarchy/provisioning/groups
  fi
fi
