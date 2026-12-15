{ config, pkgs, lib, ... }:

# Plug-in-and-poke tooling for iPhones/iPads: inspect, debug, sideload, mount, recover. Every
# graphical host gets it (it lives in `graphical`), unlike modules/ios-backup.nix, which is the
# desktop-only nightly-backup SERVICE. The two overlap on usbmuxd + libimobiledevice on purpose:
# each stays self-contained, and identical definitions merge cleanly (same convention as the
# avahi block shared by printing.nix/ios-backup.nix).
#
# Two toolkits, because iOS 17 split the device's services in half:
#   libimobiledevice — everything still served over classic lockdown: pairing, ideviceinfo,
#                      idevicesyslog, idevicescreenshot, idevicecrashreport, idevicediagnostics.
#   go-ios (`ios`)   — the iOS 17+ developer services that moved behind a RemoteXPC/QUIC tunnel
#                      (dev mode, DDI mount, launch/kill apps, instruments, location spoofing).
#                      Start the tunnel first: `ios tunnel start --userspace` runs unprivileged;
#                      without --userspace it needs root to create a TUN device.
#
# NOT pymobiledevice3, the usual answer for the tunnel half: its pyimg4 dependency is marked
# broken at our nixpkgs pin (asn1 3.x), so it refuses to evaluate. See pkgs/idevice-wifi-sync.c
# for the same dead end. Revisit if nixpkgs unbreaks pyimg4.
{
  # USB transport for every tool below — without the daemon `idevice_id -l` is empty even with
  # the phone plugged in and trusted. Stock usbmuxd, not usbmuxd2: ios-backup.nix has the
  # history on why usbmuxd2 lost hotplugs.
  services.usbmuxd.enable = true;

  environment.systemPackages = with pkgs; [
    libimobiledevice  # idevice* CLI suite (see header)
    libplist          # plistutil — device logs, crash reports and backups are BINARY plists
    ideviceinstaller  # list / install / uninstall .ipa apps over lockdown
    ifuse             # mount the media partition or an app's Documents (`--documents <bundle-id>`)
    libirecovery      # irecovery — talk to a device stuck in recovery/DFU, where usbmuxd can't see it
    go-ios            # `ios` — iOS 17+ developer services, see header
  ];
}
