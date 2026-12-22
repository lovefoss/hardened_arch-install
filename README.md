# hardened_arch-install

- A script that configures Server and Desktop Arch Linux for security and privacy, installs it in automated way. 

- **THIS PROJECT IS FULLY AI-CODED.** I respect to one who doesn't want to use ai-coded softwares and i don't want to waste your time.

- Some hardening opinions comes from privsec https://privsec.dev/posts/linux/desktop-linux-hardening/ , most of it based on GrapheneOS's infrastructure repo and secureblue hardenings.

## WHAT DOES THESE SCRIPTS DO?

* The desktop linux script

- Asks user to install which graphics driver to install
- Installs and configures hardened_malloc from GrapheneOS
- Installs and configures apparmor.d
- Configures kernel parameters of linux-hardened as secureblue does.
- Configures NetworkManager as per-network MAC randomizaton.
- Configures and enables encrypted NTP, sets DNS as Quad9 on default.
- Installs KDE, configures as secureblue do, not installs unnecessary KDE bs.
- Automatically produces and enrolls secure boot keys, if it couldn't enroll the keys to bios, you can enroll it with $secureboot-enroll command.
- Starting with the v1.01 branch, it does flatpak hardening configurations as secureblue does. But the flatpak+bazaar installation option is on user, it asks before the installation.

---

* The server linux script

- Hardens your pre-installed arch linux server with doing:
- Checks the bootloader, KVM, disk space. If it's not appropriate, it stops.
- If it's appropriate, it installs linux-hardened, linux-lts, nftables, unbound, chrony, AppArmor and Podman from pacman. hardened_malloc from GrapheneOS is installed from AUR.
- The DNS is local with DNSSEC, with unbound.
- To be added... much more coming 

**This script installs and compiles apparmor.d, hardened_malloc from AUR with yay.** -- This may be changed in the future. 
---
## HOW TO USE THIS? 

Just boot into live Arch USB, curl it and start the script with these commands:

  curl -LO https://raw.githubusercontent.com/lovefoss/hardened_arch-install/main/hardened_arch-installv1.0.sh

  bash hardened_arch-installv1.0.sh --dry-run # This is a test that tests if any error will exist or not

  bash hardened_arch-installv1.0.sh # This is actual startup of the script. 

It will ask you some questions, when you answer them, it will automatically install, compile and configure two packages and which hardens your arch installation.

## KNOWN RESTRICTIONS 

- THIS SCRIPT IS FULLY AI-CODED. I just wanted some convenience when i was trying to harden my Arch.

- The two AUR packages used during the installation, which may be a problem. Since i don't want to maintain and give so much time; this is a script, not an linux distro as secureblue. 

- Arch does not have any read-only root file distribution on desktop linux, unlike fedora atomic or openSUSE Aeon do. So this project aims to make the security of Arch Linux Desktop closer to these linux desktops, while not restricting any convenience of sudo or traditional package managers' convenience. So the mandatory retardation is not having read-only root files. 

- For now, i didn't tested it yet. The idea came to my mind when i booted into arch live install and was about to install it manually (Just for fun). I didn't do it and started this project. I will test when i'm available.

- The script asks the questions to user in Turkish, which is my mother-tongue. Later on, it will be translated to english.

- It now does not give a DE choice to user. It will be added in the future.

## WHO IS THIS MODIFIED ARCH FOR? 

- This project's configured Arch Linux is for who want to have more security (and little more privacy because of NetworkManager configuration) on their systems but who does not want to give up on their superuser convenience. Closer to secureblue, but far away from regular arch or traditional linux desktops'.
  





