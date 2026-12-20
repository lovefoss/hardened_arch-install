# hardened_arch-install

A script that configures arch for security and installs it in automated way. 

Hardens based on this site https://privsec.dev/posts/linux/desktop-linux-hardening/ and secureblue.

## WHAT DOES THIS SCRIPT DO?

- Asks user to install which graphics driver to install
- Installs and configures hardened_malloc from GrapheneOS
- Installs and configures apparmor.d
- Configures kernel parameters of linux-hardened as secureblue does.
- Configures NetworkManager as per-network MAC randomizaton.
- Configures and enables encrypted NTP, sets DNS as Quad9 on default.
- Installs KDE, configures as secureblue do, not installs unnecessary KDE bs.
- Automatically produces and enrolls secure boot keys, if it couldn't enroll the keys to bios, you can enroll it with $secureboot-enroll command.

**This script installs and compiles apparmor.d, hardened_malloc from AUR with yay.**

## HOW TO USE THIS? 

Just boot into live Arch USB and run these commands:

$ curl -LO https://raw.githubusercontent.com/lovefoss/hardened_arch-install/main/hardened_arch-installv1.0.sh

$ bash hardened_arch-installv1.0.sh --dry-run

$ bash hardened_arch-installv1.0.sh

It will ask you some questions, when you answer them, it wil automatically install, compile two packages and harden your arch install. 

## KNOWN RESTRICTIONS 

- This script is fully AI-CODED. I just wanted some convenience when i was hardening my arch. 

- Arch does not have any read-only root file distribution on desktop linux, unlike fedora atomic or openSUSE Aeon do. So this project aims to make the security of arch little closer to these linux desktops, while not restricting any convenience of sudo or traditional package managers' convenience.

## WHO IS THIS MODIFIED ARCH FOR? 

- This project's modified Arch Linux is for who want to have more security on their systems but who does not want to give up on their superuser convenience. Closer to secureblue, but far away from regular arch or traditional desktop linux's.



