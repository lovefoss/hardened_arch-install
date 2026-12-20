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
- Installs KDE, configures as in secureblue do
- Automatically enrolls secure boot keys, if not, you can enroll it with secureboot-enroll

**This script installs and compiles apparmor.d, hardened_malloc from AUR with yay.**

## HOW TO USE THIS? 

Just boot into live Arch USB and run these commands:

$ curl -LO https://raw.githubusercontent.com/lovefoss/hardened_arch-install/main/hardened_arch-installv1.0.sh

$ bash hardened_arch-installv1.0.sh --dry-run

$ bash hardened_arch-installv1.0.sh

It will ask you some questions, when you answer them, it wil automatically install, compile two packages and harden your arch install. 




