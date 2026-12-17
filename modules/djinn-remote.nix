{ pkgs, ... }:

# Djinn remote workspace: the in-cluster Djinn agents read, write and run commands on this box over
# plain SSH + SFTP (Djinn's `workspaces.remote.<name>`), so nothing Djinn-specific runs here — just
# an account for it to log into. Djinn pins this host's ed25519 host key, so a reinstall that
# regenerates /etc/ssh/ssh_host_ed25519_key must update the pin on the Djinn side.
#
# A DEDICATED account, not the login user:
# - Djinn needs a POSIX login shell: sshd runs each command as `$SHELL -c`, and Djinn reads that
#   shell's `$$` as the process group it kills on timeout. The login user's shell is fish.
# - Djinn's main agent is open to more than one person, so the account gets no wheel/docker
#   (sudo is passwordless here) — widen it per host only on purpose.
{
  users.users.djinn = {
    isNormalUser = true;
    description = "Djinn remote workspace";
    shell = pkgs.bashInteractive;
    # The key Djinn already uses for its other homelab SSH targets. A PUBLIC key is safe in this
    # public repo. No password is ever set: key-only.
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILPG7iudl5z0WHT8TLrIshyW8up3lb1vtWPxrKLCvqy7 djinn"
    ];
  };

  # The remote's `dir` on the Djinn side. Djinn refuses commands (exit 125) when it is missing.
  systemd.tmpfiles.rules = [ "d /home/djinn/work 0750 djinn users - -" ];
}
