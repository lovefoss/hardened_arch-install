#!/usr/bin/env bash
# =============================================================================
#  arch-hardened-install.sh  -  surum 1.0 (2026-12-20)
#
#  Tam disk sifreli, sertlestirilmis Arch Linux + KDE Plasma kurulumu.
#  Islemci mikrokodu otomatik secilir; ekran karti suruculeri (AMD / Intel /
#  NVIDIA) kurulumda sorulur.
#
#    Temel kurulum : Arch Wiki "Installation guide"
#    Sertlestirme  : secureblue (atomic/Fedora'ya ozgu kisimlar haric) + privsec.dev
#
#  Kullanim (Arch ISO canli ortaminda, root olarak):
#    bash arch-hardened-install.sh --dry-run   # hicbir seyi degistirmez: kontrol + rapor
#    bash arch-hardened-install.sh             # kurulum: SECILEN DISKI TAMAMEN SILER
#    bash arch-hardened-install.sh --resume    # yarida kaldiysa: diski silmeden devam
#
#  Gomulu ayar dosyalarinin kaynaklari:
#    sysctl, modul listesi, cekirdek parametreleri, chrony.conf, faillock,
#    pwquality, KDE, NVIDIA, NetworkManager/polkit/bluetooth ayarlari,
#    with-standard-malloc:
#                    github.com/secureblue/secureblue (Apache-2.0), commit 06cb4c4 (2026-12-19)
#  Kurulum sirasinda bu bilgisayarda yay ile AUR'dan derlenenler:
#    hardened_malloc (GrapheneOS kaynagi, etiket + sha256 sabit), apparmor.d (yazarin imzali surumu)
#    no_rlimit_as   : secureblue'daki ayni adli kutuphanenin bu betik icin yazilmis karsiligi
#                     (AUR'da yok; kucuk yerel paket olarak derlenir)
#
#  Mesajlar bilerek Turkce karakter icermiyor (konsol fontu bozuk gosterebilir).
# =============================================================================

set -Eeuo pipefail
shopt -s inherit_errexit 2>/dev/null || true

# ------------------------------- Sabitler ------------------------------------
readonly SCRIPT_VERSION="1.1 (2026-12-20)"
readonly TARGET=/mnt
readonly MAPPER=cryptroot
readonly ESP_SIZE=+1G
readonly NEW_HOSTNAME=localhost
readonly NEW_USER=user
readonly ADMIN_USER=admin
readonly TIMEZONE=Europe/Istanbul
readonly CONSOLE_KEYMAP=trq
readonly XKB_LAYOUT=tr
readonly MAIN_LANG=en_US.UTF-8
readonly LOCALES=("en_US.UTF-8 UTF-8" "tr_TR.UTF-8 UTF-8")
readonly EFI_GUID=8be4df61-93ca-11d2-aa0d-00e098032b8c
# Whonix/Kicksecure'in herkeste ayni olan machine-id'si (privsec: "generic machine ID")
readonly GENERIC_MACHINE_ID=b08dfa6083e7567a1921a715000001fb
readonly LIVE_LOG=/root/arch-install.log
readonly CHOICES_FILE=/root/arch-install.choices
readonly SCRIPT_IN_TARGET=/root/arch-hardened-install.sh
readonly ENV_IN_TARGET=/root/arch-install.env
readonly RESULT_IN_TARGET=/root/arch-install.result
readonly WARN_NAME=arch-install.warnings
readonly BUILD_ROOT=/var/tmp/arch-hardened-build

# Kurulacak temel paketler (tarayici bilerek yok; Discover, KDE Connect, krfb vb. secureblue gibi yok).
# Mikrokod ve ekran karti paketleri build_pkg_list ile secimlere gore eklenir.
readonly BASE_PKGS=(
  base linux-hardened linux-hardened-headers linux-firmware sof-firmware
  cryptsetup e2fsprogs dosfstools tpm2-tss pciutils
  sbctl systemd-ukify apparmor firewalld
  networkmanager chrony libpwquality
  zram-generator sudo nano man-db man-pages fwupd
  bluez bluez-utils
  mesa
  pipewire pipewire-pulse pipewire-alsa pipewire-jack wireplumber
  plasma-desktop plasma-login-manager plasma-nm plasma-pa bluedevil powerdevil
  power-profiles-daemon kscreen kde-gtk-config breeze-gtk xdg-desktop-portal-kde
  plasma-firewall plasma-systemmonitor kwallet-pam
  konsole dolphin kate ark spectacle gwenview okular
  noto-fonts noto-fonts-emoji
)
PKGS=()
PKGS_32BIT=()
# secureblue'nun KDE imajindan kaldirdigi paketler (bagimlilikla gelirse kaldirilir)
readonly SB_REMOVE_PKGS=(discover kdeconnect krfb plasma-browser-integration kaccounts-providers kio-gdrive)

# Normal UKI'nin cekirdek parametreleri: secureblue'nun varsayilan listesi (10-secureblue.toml), su farklarla:
#   mitigations=auto,nosmt -> mitigations=auto  (nosmt istenmedi)
#   lockdown=confidentiality, module.sig_enforce=1 yok: imzasiz DKMS modulleri (NVIDIA) yuklenemezdi
#   rd.emergency=halt, rd.shell=0 yok: sadece dracut'ta calisir (mkinitcpio'nun systemd initramfs'inde
#   root kilitli oldugu icin parolasiz kabuk zaten yok)
#   loglevel=0 en sona "quiet" ile eklenir
# shellcheck disable=SC2054  # l1tf=full,force: virgul parametrenin parcasi
readonly KARGS_STABLE=(
  hash_pointers=always init_on_alloc=1 init_on_free=1 intel_iommu=on
  iommu.passthrough=0 iommu.strict=1 iommu=force
  kvm_amd.sev=1 kvm_amd.sev_es=1 kvm_amd.sev_snp=1 kvm-amd.nested=0 kvm-intel.nested=0
  kvm-intel.vmentry_l1d_flush=always kvm.mitigate_smt_rsb=1 l1d_flush=on l1tf=full,force
  mitigations=auto page_alloc.shuffle=1 proc_mem.force_override=ptrace pti=on
  random.trust_bootloader=off random.trust_cpu=off randomize_kstack_offset=on
  slab_debug=FZ slab_nomerge spec_store_bypass_disable=on spectre_v2=on ssbd=force-on
  systemd.ssh_auto=no vdso32=0 vsyscall=none
)
# secureblue'nun "kararsiz" listesi (UNSTABLE_KARGS): bazi cihazlarda acilisi bozabilir (kullaniciya sorulur)
readonly KARGS_UNSTABLE=(
  amd_iommu=force_isolation bdev_allow_write_mounted=0 debugfs=off efi=disable_early_pci_dma
  gather_data_sampling=force mem_encrypt=on oops=panic
)


# secureblue modul kara listesi (install <modul> /bin/false)
readonly SB_BLACKLIST_MODULES=(
  dccp xt_dccp sctp xt_sctp sctp_diag rds rds_rdma rds_tcp tipc tipc_diag n-hdlc hdlcdrv ax25
  netrom x25 rose decnet econet af_802154 ipx appletalk psnap p8023 p8022 atm usbatm xusbatm
  pppoatm atmtcp mctp-serial mctp-usb mctp-i3c batman-adv firewire-core firewire_core
  firewire-ohci firewire_ohci firewire_sbp2 firewire-sbp2 firewire-net thunderbolt
  thunderbolt_net thunderbolt_stream ohci1394 sbp2 dv1394 raw1394 video1394 nosy firedtv cramfs
  freevxfs jffs2 hfs hfsplus squashfs udf cifs cifs_md4 nfs nfsv3 nfsv4 rpcsec_gss_krb5
  auth_rpcgss nfs_acl nfsd nfs_layout_flexfiles nfs_layout_nfsv41_files nfs_localio grace lockd
  ksmbd gfs2 reiserfs kafs orangefs 9p 9pnet 9pnet_fd 9pnet_rdma 9pnet_usbg 9pnet_virtio
  9pnet_xen adfs affs afs befs ceph coda ecryptfs jfs minix nilfs2 ocfs2 romfs ubifs zonefs sysv
  ufs dlm ocfs2_dlm ocfs2_dlmfs ocfs2_nodemanager ocfs2_stackglue ocfs2_stack_o2cb
  ocfs2_stack_user gnss gnss-mtk gnss-serial gnss-sirf gnss-usb gnss-ubx bluetooth btusb ath_pci
  x86-android-tablets cdrom sr_mod rxrpc esp4 esp4_offload esp6 esp6_offload ip_vti ip6_vti
  nft_xfrm xfrm4_tunnel xfrm6_tunnel xfrm_algo xfrm_interface xfrm_ipcomp xfrm_iptfs xfrm_user
  ah4 ah6 ipcomp ipcomp6 af_key l2tp_core l2tp_debugfs l2tp_eth l2tp_ip l2tp_ip6 l2tp_netlink
  l2tp_ppp xt_l2tp sunrpc parport parport_cs parport_pc parport_serial pps_parport i2c-parport
  ppdev lp gameport floppy mce-inject hwpoison-inject aer_inject scsi_debug usb_debug
  ring_buffer_benchmark vkms vsock_diag xsk_diag visl vim2m vimc vivid dummy_hcd nandsim mtdram
  netconsole dp83tg720 marvell-88q2xxx marvell-88x2222 microchip_t1s max9271 can can327 can-bcm
  can-gw can-isotp can-j1939 can-raw ctucanfd ctucanfd_pci ifi_canfd m_can m_can_pci slcan vcan
  vxcan peak_usb peak_pciefd kvaser_usb gs_usb 6lowpan bluetooth_6lowpan ieee802154_6lowpan smc
  smc_diag erdma ionic_rdma irdma nvme-rdma nvmet-rdma ocrdma rdma_cm rdma_rxe rdma_ucm rdmavt
  rpcrdma vmw_pvrdma gpib_common agilent_82350b agilent_82357a cb7210 cec_gpib ines_gpib
  lpvo_usb_gpib nec7210 ni_usb_gpib tms9914 tnt4882 dvb-as102 dvb-bt8xx dst_ca dst dvb-core
  dvb-pll dvb-ttusb-budget dvb-usb dvb-usb-a800 dvb-usb-af9005 dvb-usb-af9005-remote
  dvb-usb-af9015 dvb-usb-af9035 dvb-usb-anysee dvb-usb-au6610 dvb-usb-az6007 dvb-usb-az6027
  dvb-usb-ce6230 dvb-usb-cinergyT2 dvb-usb-cxusb dvb-usb-dib0700 dvb-usb-dibusb-common
  dvb-usb-dibusb-mb dvb-usb-dibusb-mc dvb-usb-dibusb-mc-common dvb-usb-digitv dvb-usb-dtt200u
  dvb-usb-dtv5100 dvb-usb-dvbsky dvb-usb-dw2102 dvb-usb-ec168 dvb-usb-gl861 dvb-usb-gp8psk
  dvb-usb-lmedm04 dvb-usb-m920x dvb-usb-mxl111sf dvb-usb-nova-t-usb2 dvb-usb-opera
  dvb-usb-pctv452e dvb-usb-rtl28xxu dvb-usb-technisat-usb2 dvb-usb-ttusb2 dvb-usb-umt-010
  dvb_usb_v2 dvb-usb-vp702x dvb-usb-vp7045 ttusb_dec ttusbdecfe smsusb smsdvb smsmdtv smssdio
  b2c2-flexcop b2c2-flexcop-pci b2c2-flexcop-usb au0828 mxb saa7164 saa6588 smipcie pluto2 ngene
  mantis mantis_core hopper ivtv ivtvfb a8293 af9013 af9033 as102_fe ascot2e atbm8830
  au8522_common au8522_decoder au8522_dig bcm3510 cx22700 cx22702 cx24110 cx24113 cx24116
  cx24117 cx24120 cx24123 cxd2099 cxd2820r cxd2841er cxd2880-spi dib0070 dib0090 dib3000mb
  dib3000mc dib7000m dib7000p dib8000 dibx000_common drx39xyj drxd drxk ds3000 ec100 gp8psk-fe
  helene horus3a isl6405 isl6421 isl6423 itd1000 ix2505v l64781 lg2160 lgdt3305 lgdt3306a
  lgdt330x lgs8gxx lnbh25 lnbp21 lnbp22 m88ds3103 m88rs2000 mb86a16 mb86a20s mn88472 mn88473
  mt312 mt352 mxl5xx mxl692 nxt200x nxt6000 or51132 or51211 rtl2830 rtl2832 s5h1409 s5h1411
  s5h1420 s921 si2165 si2168 si21xx sp2 sp887x stb0899 stb6000 stb6100 stv0288 stv0297 stv0299
  stv0367 stv0900 stv090x stv0910 stv6110 stv6110x stv6111 tc90522 tda10021 tda10023 tda10048
  tda1004x tda10071 tda10086 tda18271c2dd tda665x tda8083 tda8261 tda826x ts2020 tua6100 ves1820
  ves1x93 zd1301_demod zl10036 zl10039 zl10353 e4000 fc0011 fc0012 fc0013 fc2580 it913x
  m88rs6000t max2165 mc44s803 mt2060 mt2063 mt20xx mt2131 mt2266 mxl301rf mxl5005s mxl5007t
  qm1d1b0004 qm1d1c0042 qt1010 r820t si2157 tda18212 tda18218 tda18250 tda18271 tda827x tda8290
  tda9887 tea5761 tea5767 tua9001 tuner tuner-simple tuner-types xc2028 xc4000 xc5000
  mxl111sf-demod mxl111sf-tuner zd1301 saa7134 saa7134-alsa saa7134-dvb saa7134-empress
  saa7134-go7007 cx231xx cx231xx-alsa cx231xx-dvb cx88-alsa cx88-blackbird cx88-dvb
  cx88-vp3054-i2c cx88xx cx8800 cx8802 em28xx em28xx-alsa em28xx-dvb em28xx-rc em28xx-v4l
  netup-unidvb bttv bt819 bt856 bt866 bt878 snd-bt87x hdpvr pvrusb2 saa7146 saa7146_vv
  hexium_gemini hexium_orion go7007 go7007-loader go7007-usb earth-pt1 earth-pt3 ddbridge
  ddbridge-dummy-fe cx23885 altera-ci cx18 cx18-alsa budget budget-av budget-ci budget-core a3d
  adc-joystick adi analog cobra db9 gamecon gf2k grip grip_mp guillemot iforce iforce-serio
  iforce-usb interact joydev joydump magellan psxpad-spi pxrc hid-pxrc qwiic-joystick sidewinder
  spaceball spaceorb stinger tmdc trancedriver turbografx twidjoy walkera0701 warrior zhenhua
  rc-adstech-dvb-t-pci rc-alink-dtu-m rc-anysee rc-apac-viewcomp rc-astrometa-t2hybrid
  rc-asus-pc39 rc-asus-ps3-100 rc-ati-tv-wonder-hd-600 rc-ati-x10 rc-avermedia rc-avermedia-a16d
  rc-avermedia-cardbus rc-avermedia-dvbt rc-avermedia-m135a rc-avermedia-m733a-rm-k6
  rc-avermedia-rm-ks rc-avertv-303 rc-azurewave-ad-tu700 rc-beelink-gs1 rc-beelink-mxiii
  rc-behold rc-behold-columbus rc-budget-ci-old rc-cinergy rc-cinergy-1400 rc-ct-90405
  rc-d680-dmb rc-delock-61959 rc-dib0700-nec rc-dib0700-rc5 rc-digitalnow-tinytwin rc-digittrade
  rc-dm1105-nec dm1105 rc-dntv-live-dvb-t rc-dntv-live-dvbt-pro rc-dreambox rc-dtt200u rc-dvbsky
  rc-dvico-mce rc-dvico-portable rc-em-terratec rc-encore-enltv rc-encore-enltv2
  rc-encore-enltv-fm53 rc-evga-indtube rc-eztv rc-flydvb rc-flyvideo rc-fusionhdtv-mce
  rc-gadmei-rm008z rc-geekbox rc-genius-tvgo-a11mce rc-gotview7135 rc-hauppauge rc-hisi-poplar
  rc-hisi-tv-demo rc-imon-mce rc-imon-pad rc-imon-rsc rc-iodata-bctv7e rc-it913x-v1 rc-it913x-v2
  rc-kaiomy rc-khadas rc-khamsin rc-kworld-315u rc-kworld-pc150u rc-kworld-plus-tv-analog
  rc-leadtek-y04g0051 rc-lme2510 rc-loopback rc-manli rc-mecool-kiii-pro rc-mecool-kii-pro
  rc-medion-x10 rc-medion-x10-digitainer rc-medion-x10-or2x rc-minix-neo rc-msi-digivox-ii
  rc-msi-digivox-iii rc-msi-tvanywhere rc-msi-tvanywhere-plus rc-mygica-utv3 rc-nebula
  rc-nec-terratec-cinergy-xs rc-norwood rc-npgtech rc-odroid rc-pctv-sedna rc-pine64
  rc-pinnacle-color rc-pinnacle-grey rc-pinnacle-pctv-hd rc-pixelview rc-pixelview-002t
  rc-pixelview-mk12 rc-pixelview-new rc-powercolor-real-angel rc-proteus-2309 rc-purpletv
  rc-pv951 rc-rc6-mce rc-real-audio-220-32-keys rc-reddo rc-siemens-gigaset-rc20
  rc-snapstream-firefly rc-streamzap rc-su3000 rc-tanix-tx3mini rc-tanix-tx5max rc-tbs-nec
  rc-technisat-ts35 rc-technisat-usb2 rc-terratec-cinergy-c-pci rc-terratec-cinergy-s2-hd
  rc-terratec-cinergy-xs rc-terratec-slim rc-terratec-slim-2 rc-tevii-nec rc-tivo
  rc-total-media-in-hand rc-total-media-in-hand-02 rc-trekstor rc-tt-1500 rc-twinhan1027
  rc-twinhan-dtv-cab-ci rc-vega-s9x rc-videomate-m1f rc-videomate-s350 rc-videomate-tv-pvr
  rc-videostrong-kii-pro rc-wetek-hub rc-wetek-play2 rc-winfast rc-winfast-usbii-deluxe
  rc-x96max rc-xbox-360 rc-xbox-dvd rc-zx-irdec ati_remote ati_remote2 ene_ir fintek-cir
  igorplugusb iguanair imon imon_raw ir-imon-decoder ir-jvc-decoder ir-kbd-i2c
  ir-mce_kbd-decoder ir-nec-decoder ir-rc5-decoder ir-rc6-decoder ir-rcmm-decoder
  ir-sanyo-decoder ir-sharp-decoder ir-sony-decoder ir-usb ir_toy ir-xmp-decoder ite-cir mceusb
  nuvoton-cir serial_ir streamzap ttusbir winbond-cir xbox_remote gspca_benq gspca_conex
  gspca_cpia1 gspca_dtcs033 gspca_etoms gspca_finepix gspca_gl860 gspca_jeilinj gspca_jl2005bcd
  gspca_kinect gspca_konica gspca_m5602 gspca_main gspca_mars gspca_mr97310a gspca_nw80x
  gspca_ov519 gspca_ov534 gspca_ov534_9 gspca_pac207 gspca_pac7302 gspca_pac7311 gspca_se401
  gspca_sn9c2028 gspca_sn9c20x gspca_sonixb gspca_sonixj gspca_spca1528 gspca_spca500
  gspca_spca501 gspca_spca505 gspca_spca506 gspca_spca508 gspca_spca561 gspca_sq905 gspca_sq905c
  gspca_sq930x gspca_stk014 gspca_stk1135 gspca_stv0680 gspca_stv06xx gspca_sunplus gspca_t613
  gspca_topro gspca_touptek gspca_tv8532 gspca_vc032x gspca_vicam gspca_xirlink_cit gspca_zc3xx
  nfc dsbr100 radio-keene radio-ma901 radio-maxiradio radio-mr800 radio-shark shark2
  radio-si470x-common radio-si470x-i2c radio-si470x-usb radio-tea5764 saa7706h
)
# secureblue framebuffer kara listesi
readonly SB_FB_BLACKLIST=(cyber2000fb cyblafb gx1fb hgafb lxfb matroxfb_base neofb pm2fb s1d13xxxfb sisfb vesafb vfb vt8623fb udlfb)

# ------------------------------- Durum ---------------------------------------
MODE=install
STAGE=live
SELF=$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || printf '%s' "$0")
WARN_FILE=/root/$WARN_NAME
DISK="" P1="" P2="" LUKS_UUID=""
DISK_READY=0
ENABLE_32BIT=0 PTRACE_SCOPE=3 DISABLE_XWAYLAND=1 ENROLL_SB=0 INCLUDE_UNSTABLE=0
GPU_AMD=0 GPU_INTEL=0 GPU_NVIDIA=0 CPU_VENDOR=unknown
CREATE_ADMIN=0 USE_HMALLOC=1 USE_AAD=1 INSTALL_FLATPAK=0
HAS_NVIDIA=0 HAS_AMDGPU=0 HAS_INTELGPU=0 HAS_TPM=0 SB_STATE="?" SETUP_MODE="?"
BOOT_DISK=""
CANDIDATES=()
LOADED_BLACKLISTED=()
USER_PW="" ADMIN_PW="" ROOT_PW="" REPLY_PW=""
SB_ENROLLED=0 DKMS_OK=0 SIGN_OK=0 HM_OK=0 AAD_OK=0

# ------------------------------- Cikti ---------------------------------------
say()  { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
ok()   { printf '    [OK] %s\n' "$*"; }
warn() {
  printf '    [UYARI] %s\n' "$*" >&2
  printf '%s\n' "$*" >> "$WARN_FILE" 2>/dev/null || true
}
die()  { printf '\n[HATA] %s\n' "$*" >&2; exit 1; }

on_err() {
  local code=$1 line=$2 cmd=$3
  printf '\n[HATA] (%s) satir %s, cikis kodu %s:\n    %s\n' "$STAGE" "$line" "$code" "$cmd" >&2
  if [[ $STAGE == live ]]; then
    printf 'Ayrintili log: %s\n' "$LIVE_LOG" >&2
    if [[ $DISK_READY == 1 ]]; then
      printf 'Disk hazir. Sorunu giderip diski SILMEDEN devam etmek icin:\n    bash %s --resume\n' "$SELF" >&2
    fi
  fi
  exit "$code"
}
trap 'on_err $? $LINENO "$BASH_COMMAND"' ERR
trap 'printf "\n[HATA] Durduruldu (Ctrl+C).\n" >&2; exit 130' INT

usage() {
  cat <<'EOF'
Kullanim:
  bash arch-hardened-install.sh --dry-run   Kontrol + rapor, hicbir seyi degistirmez
  bash arch-hardened-install.sh             Kurulum (secilen diski TAMAMEN siler)
  bash arch-hardened-install.sh --resume    Yarida kalan kurulumu diski silmeden surdurur
EOF
}

# ------------------------------- Yardimcilar ---------------------------------
need_root() { [[ $EUID -eq 0 ]] || die "root olarak calistir."; }
need_tty()  { [[ -t 0 ]] || die "Interaktif bir terminalden calistir (girdi yonlendirmesi olmadan)."; }

ask_yn() {  # $1 soru, $2 varsayilan: e | h
  local q=$1 def=${2:-h} ans hint
  if [[ $def == e ]]; then hint="[E/h]"; else hint="[e/H]"; fi
  while true; do
    printf '%s %s ' "$q" "$hint"
    IFS= read -r ans </dev/tty || die "Girdi okunamadi."
    ans=${ans,,}
    if [[ -z $ans ]]; then ans=$def; fi
    case $ans in
      e|evet|y|yes) return 0 ;;
      h|hayir|n|no) return 1 ;;
    esac
    info "Lutfen e (evet) ya da h (hayir) yaz."
  done
}

is_ascii() { local LC_ALL=C re='^[ -~]*$'; [[ $1 =~ $re ]]; }

ask_password() {  # $1 etiket -> REPLY_PW
  local label=$1 p1 p2
  while true; do
    printf '%s parolasi: ' "$label"
    IFS= read -r -s p1 </dev/tty || die "Girdi okunamadi."
    printf '\n%s parolasi (tekrar): ' "$label"
    IFS= read -r -s p2 </dev/tty || die "Girdi okunamadi."
    printf '\n'
    if [[ $p1 != "$p2" ]]; then info "Parolalar eslesmedi, tekrar dene."; continue; fi
    if (( ${#p1} < 8 )); then info "En az 8 karakter olmali."; continue; fi
    if [[ $p1 == *:* ]]; then info "':' karakteri kullanma."; continue; fi
    if ! is_ascii "$p1"; then
      if ! ask_yn "Parolada Turkce/ASCII disi karakter var; giris ekraninda sorun cikarabilir. Yine de kullanilsin mi?" h; then
        continue
      fi
    fi
    REPLY_PW=$p1
    return 0
  done
}

efi_u8() {  # EFI global degiskeninin degeri (0/1) ya da "?"
  local f=/sys/firmware/efi/efivars/$1-$EFI_GUID
  if [[ -r $f ]]; then od -An -t u1 -j4 -N1 "$f" | tr -d ' \n'; else printf '?'; fi
}

part_path() {
  if [[ $1 =~ [0-9]$ ]]; then printf '%sp%s' "$1" "$2"; else printf '%s%s' "$1" "$2"; fi
}

in_list() {
  local x=$1 y; shift
  for y in "$@"; do
    if [[ $x == "$y" ]]; then return 0; fi
  done
  return 1
}

yesno() { if [[ $1 == 1 ]]; then printf 'evet'; else printf 'hayir'; fi; }

retry() {  # retry <deneme> <komut...>
  local n=$1 i; shift
  for ((i = 1; i <= n; i++)); do
    if "$@"; then return 0; fi
    warn "Deneme $i/$n basarisiz: $*"
    if (( i < n )); then sleep 5; fi
  done
  return 1
}

net_ok() {  # herhangi bir HTTP yaniti gelirse baglanti var demektir (bot korumasi 403 verse bile)
  local u code
  for u in https://geo.mirror.pkgbuild.com/ https://archlinux.org/; do
    code=$(curl -sS --max-time 15 -o /dev/null -w '%{http_code}' "$u" 2>/dev/null || true)
    if [[ $code =~ ^[1-5][0-9][0-9]$ ]]; then return 0; fi
  done
  return 1
}

reread_parts() {
  partprobe "$1" 2>/dev/null || blockdev --rereadpt "$1" 2>/dev/null || true
  udevadm settle 2>/dev/null || true
}

nvme_current_lbaf() {  # kullanimdaki LBA format numarasi; bulunamazsa bos
  local out line re='LBA Format[[:space:]]+([0-9]+)[[:space:]]*:.*\(in use\)'
  out=$(nvme id-ns -H "$1" 2>/dev/null || true)
  while IFS= read -r line; do
    if [[ $line =~ $re ]]; then printf '%s' "${BASH_REMATCH[1]}"; return 0; fi
  done <<<"$out"
  return 0
}

build_pkg_list() {  # secimlere gore PKGS ve PKGS_32BIT
  PKGS=("${BASE_PKGS[@]}")
  case $CPU_VENDOR in
    amd) PKGS+=(amd-ucode) ;;
    intel) PKGS+=(intel-ucode) ;;
    *) PKGS+=(amd-ucode intel-ucode) ;;
  esac
  PKGS_32BIT=(lib32-mesa)
  if (( GPU_AMD )); then PKGS+=(vulkan-radeon); PKGS_32BIT+=(lib32-vulkan-radeon); fi
  if (( GPU_INTEL )); then PKGS+=(vulkan-intel intel-media-driver); PKGS_32BIT+=(lib32-vulkan-intel); fi
  if (( GPU_NVIDIA )); then
    PKGS+=(nvidia-open-dkms nvidia-utils)
    PKGS_32BIT+=(lib32-nvidia-utils)
    # Hibrit (iGPU + NVIDIA) icin prime-run
    if (( GPU_AMD || GPU_INTEL )); then PKGS+=(nvidia-prime); fi
  fi
  # Flatpak + KDE'nin Flatpak izin modulu (Bazaar ilk giriste Flathub'dan kurulur)
  if (( INSTALL_FLATPAK )); then PKGS+=(flatpak flatpak-kcm); fi
}

gpu_summary() {
  local s=()
  if (( GPU_AMD )); then s+=("AMD (mesa, vulkan-radeon)"); fi
  if (( GPU_INTEL )); then s+=("Intel (mesa, vulkan-intel, intel-media-driver)"); fi
  if (( GPU_NVIDIA )); then s+=("NVIDIA (nvidia-open-dkms)"); fi
  if (( ${#s[@]} == 0 )); then s=("sadece mesa (ozel surucu yok)"); fi
  local out="" x
  for x in "${s[@]}"; do out+="${out:+ + }$x"; done
  printf '%s' "$out"
}

# =============================================================================
#                              CANLI ORTAM ASAMASI
# =============================================================================

setup_logging() {
  touch "$LIVE_LOG"
  chmod 600 "$LIVE_LOG"
  : > "$WARN_FILE"
  exec > >(tee -a "$LIVE_LOG") 2>&1
  printf '\n----- %s  mod: %s -----\n' "$(date -u '+%F %T UTC')" "$MODE"
}

preflight() {
  say "On kontroller"
  if [[ ! -d /run/archiso ]]; then
    if [[ $MODE == dry ]]; then warn "Arch ISO canli ortami gibi gorunmuyor (/run/archiso yok)."
    else die "Bu betik Arch ISO canli ortaminda calistirilmali."; fi
  fi
  command -v pacstrap >/dev/null 2>&1 || die "pacstrap bulunamadi (Arch ISO'dan calistir)."

  local plat
  plat=$(cat /sys/firmware/efi/fw_platform_size 2>/dev/null || true)
  [[ $plat == 64 ]] || die "64-bit UEFI modunda acilmamis (fw_platform_size='$plat'). BIOS'ta UEFI acilisi sec."
  ok "UEFI 64-bit"

  if net_ok; then
    ok "Internet baglantisi var"
  elif [[ $MODE == dry ]]; then
    warn "Internet baglantisi yok (kurulum icin gerekli)."
  else
    die "Internet baglantisi yok. Baglantiyi kurup tekrar calistir."
  fi

  local i synced=no tries=30
  if [[ $MODE == dry ]]; then tries=1; fi
  for ((i = 0; i < tries; i++)); do
    synced=$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo no)
    if [[ $synced == yes ]]; then break; fi
    sleep 2
  done
  if [[ $synced == yes ]]; then ok "Saat senkron ($(date -u '+%F %T') UTC)"
  else warn "Saat NTP ile senkronize degil; paket imza ve TLS hatalari olabilir."; fi

  local ac=0 f
  for f in /sys/class/power_supply/*/online; do
    if [[ -r $f && $(<"$f") == 1 ]]; then ac=1; fi
  done
  if (( ac )); then ok "Sarj cihazi bagli"
  else warn "Sarj cihazi bagli gorunmuyor; kurulum uzun surebilir, sarja tak."; fi

  SB_STATE=$(efi_u8 SecureBoot)
  SETUP_MODE=$(efi_u8 SetupMode)
  info "Secure Boot: $SB_STATE (1=acik)   Setup mode: $SETUP_MODE (1=anahtar yuklenebilir)"
  if [[ -e /sys/class/tpm/tpm0 ]]; then HAS_TPM=1; ok "TPM var"; else info "TPM bulunamadi (TPM+PIN adimi yapilamaz)"; fi

  local vendor
  vendor=$(awk -F': *' '/^vendor_id/ {print $2; exit}' /proc/cpuinfo 2>/dev/null || true)
  case $vendor in
    AuthenticAMD) CPU_VENDOR=amd; ok "Islemci: AMD (amd-ucode)" ;;
    GenuineIntel) CPU_VENDOR=intel; ok "Islemci: Intel (intel-ucode)" ;;
    *) CPU_VENDOR=unknown; warn "Islemci ureticisi anlasilamadi ('$vendor'); iki mikrokod paketi de kurulacak." ;;
  esac

  local gpus
  gpus=$(lspci -nn 2>/dev/null | grep -E '\[03(00|02|80)\]' || true)
  if [[ $gpus == *"[10de:"* ]]; then HAS_NVIDIA=1; fi
  if [[ $gpus == *"[1002:"* ]]; then HAS_AMDGPU=1; fi
  if [[ $gpus == *"[8086:"* ]]; then HAS_INTELGPU=1; fi
  if [[ -n $gpus ]]; then printf '%s\n' "$gpus" | sed 's/^/    GPU: /'; else info "Ekran karti listelenemedi (lspci)."; fi
  info "Gorunen ekran kartlari: AMD=$(yesno "$HAS_AMDGPU") Intel=$(yesno "$HAS_INTELGPU") NVIDIA=$(yesno "$HAS_NVIDIA")"
  info "(BIOS'ta kapali olan kart gorunmez; suruculer secimlerde ayrica sorulur.)"
  GPU_AMD=$HAS_AMDGPU GPU_INTEL=$HAS_INTELGPU GPU_NVIDIA=$HAS_NVIDIA

  local src pk
  src=$(findmnt -no SOURCE /run/archiso/bootmnt 2>/dev/null || true)
  if [[ -n $src ]]; then
    pk=$(lsblk -no PKNAME "$src" 2>/dev/null | head -n1 || true)
    if [[ -n $pk ]]; then BOOT_DISK=/dev/$pk; fi
  fi
  CANDIDATES=()
  local name type
  while read -r name type; do
    if [[ $type != disk ]]; then continue; fi
    if [[ $name == /dev/zram* || $name == /dev/loop* || $name == "$BOOT_DISK" ]]; then continue; fi
    CANDIDATES+=("$name")
  done < <(lsblk -dpno NAME,TYPE)
  (( ${#CANDIDATES[@]} )) || die "Kurulabilecek disk bulunamadi."
  info "Kurulabilecek diskler:"
  lsblk -dpo NAME,SIZE,TRAN,MODEL "${CANDIDATES[@]}" | sed 's/^/      /'
  if [[ -n $BOOT_DISK ]]; then info "(Canli USB $BOOT_DISK listeden cikarildi.)"; fi

  check_loaded_vs_blacklist
  info "RAM: $(free -h | awk '/^Mem:/{print $2}')"
}

check_loaded_vs_blacklist() {
  local -A bl=()
  local m skip=(squashfs udf cdrom sr_mod isofs loop overlay bluetooth btusb joydev)
  for m in "${SB_BLACKLIST_MODULES[@]}"; do bl[${m//-/_}]=1; done
  LOADED_BLACKLISTED=()
  while read -r m _; do
    m=${m//-/_}
    if [[ -z ${bl[$m]:-} ]]; then continue; fi
    if in_list "$m" "${skip[@]}"; then continue; fi
    LOADED_BLACKLISTED+=("$m")
  done < <(lsmod | tail -n +2)
  if (( ${#LOADED_BLACKLISTED[@]} )); then
    warn "Su an bu laptopta yuklu olup kara listede olan moduller: ${LOADED_BLACKLISTED[*]}"
  else
    ok "Kara liste bu laptopta su an kullanilan bir surucuyu kapatmiyor"
  fi
}

dry_report() {
  say "DRY-RUN raporu (hicbir sey degistirilmedi)"
  local d lb
  for d in "${CANDIDATES[@]}"; do
    if [[ $d == /dev/nvme* ]] && command -v nvme >/dev/null 2>&1; then
      lb=$(nvme_current_lbaf "$d")
      if [[ -n $lb ]]; then info "$d: NVMe guvenli silme kullanilabilir (LBA format $lb)"; fi
    fi
  done
  build_pkg_list
  info "Kurulum su sirayla yapilir:"
  info "  1) Sorular: ekran karti suruculeri, 32-bit destek,"
  info "     hardened_malloc, apparmor.d, Flatpak + Bazaar, ayri yonetici hesabi, deneysel parametreler, Secure Boot"
  info "  2) Disk secimi ve parolalar (kullanici, [admin], root), 'EVET' onayi"
  info "  3) Disk: guvenli silme, 1 GiB EFI + LUKS2 (ext4), LUKS parolasi"
  info "  4) ${#PKGS[@]} paket (gorunen donanima gore; istege bagli 32-bit: ${PKGS_32BIT[*]})"
  info "     Ekran karti (varsayilan): $(gpu_summary)"
  info "  5) Sertlestirme (secureblue), KDE, yay ile AUR'dan hardened_malloc + apparmor.d (internet gerekir),"
  info "     sbctl imzalama, systemd-boot, UKI'lar"
  info "Normal UKI parametreleri: ${KARGS_STABLE[*]} [+ ${KARGS_UNSTABLE[*]}] quiet loglevel=0"
  info "Rescue UKI (guvenli mod): sadece LUKS ve root; AppArmor ve hardened_malloc kapali"
  if [[ $SETUP_MODE == 1 ]]; then info "Secure Boot: setup mode acik, anahtarlar kurulum sirasinda yuklenebilir"
  else info "Secure Boot: setup mode kapali; anahtarlar uretilip imzalanir, yukleme sonra (sudo secureboot-enroll)"; fi
  info "Gercek kurulum icin: bash $SELF"
}

blacklist_prompt() {
  if (( ${#LOADED_BLACKLISTED[@]} == 0 )); then return 0; fi
  info "Bu moduller kurulan sistemde yuklenemeyecek; ilgili donanim calismayabilir."
  info "Sonradan /etc/modprobe.d/60-secureblue-blacklist.conf'ta satirin basina # koyarak acabilirsin."
  ask_yn "Yine de devam edilsin mi?" e || die "Iptal edildi."
}

ask_gpu() {  # $1 sonuc degiskeni, $2 ad, $3 gorundu mu (0/1)
  local -n _res=$1
  local def=h
  if [[ $3 == 1 ]]; then def=e; fi
  if ask_yn "$2 ekran karti suruculeri kurulsun mu? (su an gorunuyor: $(yesno "$3"))" "$def"; then
    _res=1
  else
    _res=0
  fi
}

ask_choices() {
  say "Secimler"
  info "Ekran kartlari: BIOS'ta kapali olan kart (ornegin hibrit laptoptaki NVIDIA) gorunmez,"
  info "ama surucusunu simdi kurabilirsin. Gereksiz surucu zarar vermez, sadece yer kaplar."
  ask_gpu GPU_AMD AMD "$HAS_AMDGPU"
  ask_gpu GPU_INTEL Intel "$HAS_INTELGPU"
  info "NVIDIA icin nvidia-open-dkms kurulur (Turing / GTX 16 / RTX 20 ve sonrasi)."
  ask_gpu GPU_NVIDIA NVIDIA "$HAS_NVIDIA"
  if (( GPU_AMD + GPU_INTEL + GPU_NVIDIA == 0 )); then
    warn "Hicbir ekran karti surucusu secilmedi; sadece temel mesa kurulacak (yavas yazilim cizimi olabilir)."
  fi

  if ask_yn "Steam veya Wine kullanacak misin? (32-bit program destegi: multilib + 32-bit suruculer)" h; then
    ENABLE_32BIT=1
  else
    ENABLE_32BIT=0
  fi

  PTRACE_SCOPE=2

  # XWayland her zaman kapali (secureblue varsayilani); sorulmaz.
  DISABLE_XWAYLAND=1
  if (( ENABLE_32BIT )); then
    info "XWayland kapali kurulur. Steam ve Wine'in cogu X11 kullanir: kullanmadan once"
    info "'sudo xwayland-toggle' ile acip oturumu yeniden baslat."
  fi

  info "hardened_malloc: GrapheneOS'un sertlestirilmis bellek ayiricisi. secureblue gibi tum"
  info "programlar icin acilir (/etc/ld.so.preload). Biraz daha fazla RAM/CPU kullanir; bozulan"
  info "bir program 'with-standard-malloc <program>' ile normal ayiriciyla calistirilabilir."
  if (( ENABLE_32BIT )); then
    info "Not: hardened_malloc 64-bit; 32-bit programlar 'cannot be preloaded' uyarisi yazar (zararsiz)."
  fi
  if ask_yn "hardened_malloc kurulsun ve acilsin mi?" e; then USE_HMALLOC=1; else USE_HMALLOC=0; fi

  info "apparmor.d: 1500+ AppArmor profili (servisler, masaustu, KDE). 'complain' modunda kurulur:"
  info "engellemez, sadece kaydeder. Bir hafta kullanip loglara (sudo aa-log) baktiktan sonra"
  info "'sudo apparmor-mode enforce' ile engelleme moduna gecebilirsin."
  if ask_yn "apparmor.d kurulsun mu?" e; then USE_AAD=1; else USE_AAD=0; fi

  info "Flatpak + Bazaar: uygulamalari sandbox icinde Flathub'dan kurmak icin. Flathub sadece"
  info "dogrulanmis uygulamalarla eklenir (secureblue gibi); Bazaar (uygulama magazasi) ilk giriste kurulur."
  info "Kurmasan da hardened_malloc'un Flatpak ayari hazirlanir; sonradan kurarsan uygulanir."
  if ask_yn "Flatpak ve Bazaar kurulsun mu?" h; then INSTALL_FLATPAK=1; else INSTALL_FLATPAK=0; fi

  info "Ayri yonetici hesabi (secureblue onerisi): '$NEW_USER' wheel grubunda olmaz, sudo yapamaz."
  info "Yonetici isleri '$ADMIN_USER' hesabiyla yapilir (su - $ADMIN_USER, ya da KDE sorunca $ADMIN_USER parolasi)."
  info "Faydasi: '$NEW_USER' oturumu ele gecirilse bile root'a gecmek icin $ADMIN_USER parolasi gerekir."
  if ask_yn "Ayri '$ADMIN_USER' yonetici hesabi olusturulsun mu?" h; then CREATE_ADMIN=1; else CREATE_ADMIN=0; fi

  info "Deneysel parametreler (secureblue 'unstable'): ${KARGS_UNSTABLE[*]}"
  info "Bazi cihazlarda acilisi bozabilir. oops=panic: cekirdek hatasinda sistem yeniden baslar."
  if (( GPU_NVIDIA )); then
    info "mem_encrypt=on NVIDIA surucusuyle sorun cikarabilir."
  fi
  info "Bozarlarsa acilis menusunden 'Arch Linux (rescue)' ile acip kaldirabilirsin."
  if ask_yn "Deneysel parametreler eklensin mi?" h; then INCLUDE_UNSTABLE=1; else INCLUDE_UNSTABLE=0; fi

  ENROLL_SB=0
  if [[ $SETUP_MODE == 1 ]]; then
    info "Firmware setup mode'da: Secure Boot anahtarlarin simdi yuklenebilir."
    info "Microsoft sertifikalari da eklenir: harici ekran kartlarinin option ROM'u bunlarla imzali."
    if ask_yn "Anahtarlar kurulum sirasinda yuklensin mi?" e; then ENROLL_SB=1; fi
  else
    info "Setup mode kapali: anahtarlar uretilip her sey imzalanacak, yukleme sonra (sudo secureboot-enroll)."
  fi
}

save_choices() {
  {
    printf 'ENABLE_32BIT=%q\n' "$ENABLE_32BIT"
    printf 'PTRACE_SCOPE=%q\n' "$PTRACE_SCOPE"
    printf 'DISABLE_XWAYLAND=%q\n' "$DISABLE_XWAYLAND"
    printf 'INCLUDE_UNSTABLE=%q\n' "$INCLUDE_UNSTABLE"
    printf 'ENROLL_SB=%q\n' "$ENROLL_SB"
    printf 'GPU_AMD=%q\n' "$GPU_AMD"
    printf 'GPU_INTEL=%q\n' "$GPU_INTEL"
    printf 'GPU_NVIDIA=%q\n' "$GPU_NVIDIA"
    printf 'USE_HMALLOC=%q\n' "$USE_HMALLOC"
    printf 'USE_AAD=%q\n' "$USE_AAD"
    printf 'CREATE_ADMIN=%q\n' "$CREATE_ADMIN"
    printf 'INSTALL_FLATPAK=%q\n' "$INSTALL_FLATPAK"
  } > "$CHOICES_FILE"
  chmod 600 "$CHOICES_FILE"
}

load_choices() {
  [[ -r $CHOICES_FILE ]] || return 1
  say "Onceki secimler"
  sed 's/^/      /' "$CHOICES_FILE"
  if ask_yn "Bu secimler kullanilsin mi?" e; then
    # shellcheck source=/dev/null
    source "$CHOICES_FILE"
    if [[ $ENROLL_SB == 1 && $SETUP_MODE != 1 ]]; then ENROLL_SB=0; fi
    return 0
  fi
  return 1
}

select_disk() {
  say "Disk secimi"
  lsblk -dpo NAME,SIZE,TRAN,MODEL "${CANDIDATES[@]}" | sed 's/^/      /'
  local d
  while true; do
    printf 'Kurulacak disk (orn. /dev/nvme0n1): '
    IFS= read -r d </dev/tty || die "Girdi okunamadi."
    if [[ $d != /dev/* ]]; then d=/dev/$d; fi
    if in_list "$d" "${CANDIDATES[@]}"; then break; fi
    info "'$d' listede yok, tekrar dene."
  done
  DISK=$d
  P1=$(part_path "$DISK" 1)
  P2=$(part_path "$DISK" 2)
}

ask_passwords() {
  say "Parolalar"
  info "Klavye duzeni Turkce Q. Parolalar ekranda gorunmez ve log'a yazilmaz."
  ask_password "Kullanici ($NEW_USER)"
  USER_PW=$REPLY_PW
  if (( CREATE_ADMIN )); then
    info "$ADMIN_USER parolasi $NEW_USER parolasindan FARKLI olmali (yoksa ayri hesabin anlami kalmaz)."
    while true; do
      ask_password "Yonetici ($ADMIN_USER)"
      if [[ $REPLY_PW != "$USER_PW" ]]; then break; fi
      info "$NEW_USER ile ayni olamaz, farkli bir parola sec."
    done
    ADMIN_PW=$REPLY_PW
  fi
  ask_password "root (acil durum kabugu icin)"
  ROOT_PW=$REPLY_PW
  REPLY_PW=""
}

confirm_wipe() {
  say "SON ONAY"
  lsblk -po NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS "$DISK" | sed 's/^/      /'
  info "Disk          : $DISK (TAMAMEN silinecek, geri alinamaz)"
  info "Bolumler      : $P1 = 1 GiB EFI,  $P2 = geri kalani LUKS2 + ext4"
  if (( CREATE_ADMIN )); then
    info "Kullanici     : $NEW_USER@$NEW_HOSTNAME (wheel DEGIL) + yonetici $ADMIN_USER (wheel, sudo)"
  else
    info "Kullanici     : $NEW_USER@$NEW_HOSTNAME (wheel, sudo)"
  fi
  info "Islemci       : $CPU_VENDOR"
  info "Ekran kartlari: $(gpu_summary)"
  info "32-bit destek : $(yesno "$ENABLE_32BIT")"
  info "ptrace_scope  : $PTRACE_SCOPE"
  info "XWayland      : $(if (( DISABLE_XWAYLAND )); then echo kapali; else echo acik; fi)"
  info "hardened_mall.: $(yesno "$USE_HMALLOC")"
  info "apparmor.d    : $(yesno "$USE_AAD") (complain modu)"
  info "Flatpak+Bazaar: $(yesno "$INSTALL_FLATPAK") (Flathub: sadece dogrulanmis)"
  info "Deneysel param: $(yesno "$INCLUDE_UNSTABLE")"
  info "Secure Boot   : $(if (( ENROLL_SB )); then echo 'anahtarlar simdi yuklenecek'; else echo 'imzalanacak, yukleme sonra'; fi)"
  info "DNS           : Quad9 (DNS-over-TLS + DNSSEC)"
  local a
  printf "Devam etmek icin buyuk harflerle EVET yaz: "
  IFS= read -r a </dev/tty || die "Girdi okunamadi."
  [[ $a == "EVET" ]] || die "Onay verilmedi; hicbir sey degistirilmedi."
}

release_disk() {
  local d=$1 p t
  umount -R "$TARGET" 2>/dev/null || true
  cryptsetup close "$MAPPER" 2>/dev/null || true
  while read -r p t; do
    if [[ $t == crypt ]]; then cryptsetup close "$p" 2>/dev/null || true; fi
  done < <(lsblk -lnpo NAME,TYPE "$d" 2>/dev/null)
  while read -r p; do
    swapoff "$p" 2>/dev/null || true
    umount "$p" 2>/dev/null || true
  done < <(lsblk -lnpo NAME "$d" 2>/dev/null | tail -n +2)
  local mnts
  mnts=$(lsblk -no MOUNTPOINTS "$d" 2>/dev/null | tr -d '[:space:]' || true)
  [[ -z $mnts ]] || die "$d uzerinde hala bagli bolum var: $mnts"
}

wipe_disk() {
  local d=$1 wiped=0 lbaf=""
  if [[ $d == /dev/nvme* ]] && command -v nvme >/dev/null 2>&1; then
    lbaf=$(nvme_current_lbaf "$d")
    if [[ -n $lbaf ]]; then
      info "NVMe guvenli silme (nvme format --ses=1, LBA format $lbaf korunuyor)..."
      if nvme format "$d" --lbaf="$lbaf" --ses=1 --force; then
        wiped=1
        ok "nvme format tamam"
      else
        warn "nvme format basarisiz; blkdiscard ile devam ediliyor."
      fi
      udevadm settle 2>/dev/null || true
      sleep 2
    fi
  fi
  if (( wiped == 0 )); then
    if blkdiscard -f "$d"; then
      wiped=1
      ok "blkdiscard (tum disk TRIM) tamam"
    else
      warn "blkdiscard basarisiz; sadece bolum tablosu ve imzalar silinecek."
    fi
  fi
  wipefs -af "$d" >/dev/null 2>&1 || true
  sgdisk --zap-all "$d" >/dev/null 2>&1 || true
  reread_parts "$d"
}

partition_disk() {
  info "Bolumleme: 1 GiB EFI + geri kalani LUKS2"
  sgdisk -o "$DISK" >/dev/null
  sgdisk -n1:0:"$ESP_SIZE" -t1:ef00 -c1:EFI "$DISK" >/dev/null
  sgdisk -n2:0:0 -t2:8309 -c2:cryptroot "$DISK" >/dev/null
  reread_parts "$DISK"
  local i
  for ((i = 0; i < 20; i++)); do
    if [[ -b $P1 && -b $P2 ]]; then break; fi
    sleep 0.5
  done
  [[ -b $P1 && -b $P2 ]] || die "Bolumler olusmadi ($P1, $P2)."
  sgdisk -p "$DISK" | sed 's/^/      /'
}

setup_luks() {
  say "LUKS2 sifreleme"
  info "Disk parolasi iki kez sorulacak, sonra diski acmak icin bir kez daha."
  info "Klavye Turkce Q. Turkce karakter KULLANMA (acilistaki klavye farkli olursa giremezsin)."
  wipefs -af "$P2" >/dev/null 2>&1 || true
  local i
  for ((i = 1; i <= 3; i++)); do
    if cryptsetup luksFormat --type luks2 --batch-mode --verify-passphrase --label cryptroot "$P2"; then break; fi
    if (( i == 3 )); then die "LUKS olusturulamadi."; fi
    info "Tekrar deneniyor..."
  done
  for ((i = 1; i <= 3; i++)); do
    if cryptsetup open "$P2" "$MAPPER"; then break; fi
    if (( i == 3 )); then die "LUKS acilamadi."; fi
  done
  LUKS_UUID=$(blkid -s UUID -o value "$P2")
  [[ -n $LUKS_UUID ]] || die "LUKS UUID okunamadi."
  ok "LUKS2 hazir (UUID $LUKS_UUID)"
}

prepare_disk() {
  say "Disk hazirlaniyor: $DISK"
  release_disk "$DISK"
  wipe_disk "$DISK"
  partition_disk
  setup_luks
  wipefs -af "$P1" >/dev/null 2>&1 || true
  mkfs.fat -F 32 -n EFI "$P1" >/dev/null
  mkfs.ext4 -q -F -L archroot "/dev/mapper/$MAPPER"
  mount "/dev/mapper/$MAPPER" "$TARGET"
  mount --mkdir -o fmask=0077,dmask=0077 "$P1" "$TARGET/efi"
  DISK_READY=1
  ok "Dosya sistemleri hazir ve $TARGET altina baglandi"
}

resume_disk() {
  say "Mevcut kurulum aciliyor (resume)"
  [[ -b $P1 && -b $P2 ]] || die "$P1 / $P2 bulunamadi."
  cryptsetup isLuks "$P2" || die "$P2 LUKS degil; --resume kullanilamaz."
  local i
  if [[ ! -e /dev/mapper/$MAPPER ]]; then
    for ((i = 1; i <= 3; i++)); do
      if cryptsetup open "$P2" "$MAPPER"; then break; fi
      if (( i == 3 )); then die "LUKS acilamadi."; fi
    done
  fi
  if ! mountpoint -q "$TARGET"; then mount "/dev/mapper/$MAPPER" "$TARGET"; fi
  if ! mountpoint -q "$TARGET/efi"; then mount --mkdir -o fmask=0077,dmask=0077 "$P1" "$TARGET/efi"; fi
  LUKS_UUID=$(blkid -s UUID -o value "$P2")
  DISK_READY=1
  ok "$TARGET bagli"
}

validate_packages() {
  local p missing=() keep=()
  for p in "${PKGS[@]}"; do
    if pacman -Si -- "$p" >/dev/null 2>&1; then keep+=("$p"); else missing+=("$p"); fi
  done
  if (( ${#missing[@]} )); then
    warn "Depoda bulunamayan paketler: ${missing[*]}"
    ask_yn "Bu paketler olmadan devam edilsin mi?" h || die "Iptal edildi."
    PKGS=("${keep[@]}")
  else
    ok "Paket listesi dogrulandi (${#PKGS[@]} paket)"
  fi
}

install_packages() {
  say "Paketler (yaklasik 2-3 GB indirme; NVIDIA modulu derlenecegi icin biraz surer)"
  retry 3 pacman -Sy --noconfirm --needed archlinux-keyring || die "archlinux-keyring guncellenemedi."
  if [[ -x $TARGET/usr/bin/pacman ]] && arch-chroot "$TARGET" pacman -Q "${PKGS[@]}" >/dev/null 2>&1; then
    ok "Paketler zaten kurulu (resume)"
    return 0
  fi
  validate_packages
  local i kflag=()
  for ((i = 1; i <= 3; i++)); do
    kflag=(-K)
    if [[ -d $TARGET/etc/pacman.d/gnupg ]]; then kflag=(); fi
    if pacstrap "${kflag[@]}" "$TARGET" "${PKGS[@]}"; then
      ok "pacstrap tamam"
      return 0
    fi
    warn "pacstrap denemesi $i/3 basarisiz."
    if (( i < 3 )); then sleep 10; fi
  done
  die "Paketler kurulamadi. Interneti kontrol edip su komutla devam et: bash $SELF --resume"
}

configure_fstab() {
  say "fstab"
  genfstab -U "$TARGET" > "$TARGET/etc/fstab"
  # privsec: /efi icin nodev,nosuid,noexec
  awk 'BEGIN { OFS = "\t" } $2 == "/efi" && $4 !~ /noexec/ { $4 = $4 ",nodev,nosuid,noexec" } { print }' \
    "$TARGET/etc/fstab" > "$TARGET/etc/fstab.new"
  mv "$TARGET/etc/fstab.new" "$TARGET/etc/fstab"
  cat >> "$TARGET/etc/fstab" <<'EOF'

# Sertlestirme (privsec): /home ve /var icin nodev,nosuid
# (noexec bilerek yok: /var'da Flatpak ve AUR derlemeleri, /home'da kendi programlarin bozulur)
/home	/home	none	bind,nodev,nosuid	0 0
/var	/var	none	bind,nodev,nosuid	0 0
EOF
  sed 's/^/      /' "$TARGET/etc/fstab"
}

write_env() {
  {
    printf 'ENABLE_32BIT=%q\n' "$ENABLE_32BIT"
    printf 'PTRACE_SCOPE=%q\n' "$PTRACE_SCOPE"
    printf 'DISABLE_XWAYLAND=%q\n' "$DISABLE_XWAYLAND"
    printf 'INCLUDE_UNSTABLE=%q\n' "$INCLUDE_UNSTABLE"
    printf 'ENROLL_SB=%q\n' "$ENROLL_SB"
    printf 'LUKS_UUID=%q\n' "$LUKS_UUID"
    printf 'HAS_NVIDIA=%q\n' "$HAS_NVIDIA"
    printf 'HAS_TPM=%q\n' "$HAS_TPM"
    printf 'CPU_VENDOR=%q\n' "$CPU_VENDOR"
    printf 'GPU_AMD=%q\n' "$GPU_AMD"
    printf 'GPU_INTEL=%q\n' "$GPU_INTEL"
    printf 'GPU_NVIDIA=%q\n' "$GPU_NVIDIA"
    printf 'USE_HMALLOC=%q\n' "$USE_HMALLOC"
    printf 'USE_AAD=%q\n' "$USE_AAD"
    printf 'CREATE_ADMIN=%q\n' "$CREATE_ADMIN"
    printf 'INSTALL_FLATPAK=%q\n' "$INSTALL_FLATPAK"
  } > "$TARGET$ENV_IN_TARGET"
  chmod 600 "$TARGET$ENV_IN_TARGET"
}

run_chroot_stage() {
  say "Sistem yapilandiriliyor (chroot)"
  install -Dm700 "$SELF" "$TARGET$SCRIPT_IN_TARGET"
  write_env
  : > "$TARGET/root/$WARN_NAME"
  arch-chroot "$TARGET" /bin/bash "$SCRIPT_IN_TARGET" --chroot-stage
  say "Parolalar ayarlaniyor"
  {
    printf 'root:%s\n%s:%s\n' "$ROOT_PW" "$NEW_USER" "$USER_PW"
    if (( CREATE_ADMIN )); then printf '%s:%s\n' "$ADMIN_USER" "$ADMIN_PW"; fi
  } | arch-chroot "$TARGET" chpasswd
  ROOT_PW=""
  USER_PW=""
  ADMIN_PW=""
  ok "Parolalar ayarlandi"
}

safe_umount() {
  if umount -R "$TARGET" 2>/dev/null; then
    cryptsetup close "$MAPPER" 2>/dev/null || warn "LUKS kapatilamadi (yeniden baslatinca kapanir)."
    return 0
  fi
  # pacman-key'in biraktigi gpg-agent/dirmngr /mnt'i mesgul tutabilir
  gpgconf --homedir "$TARGET/etc/pacman.d/gnupg" --kill all 2>/dev/null || true
  sleep 2
  if umount -R "$TARGET" 2>/dev/null; then
    cryptsetup close "$MAPPER" 2>/dev/null || warn "LUKS kapatilamadi (yeniden baslatinca kapanir)."
    return 0
  fi
  warn "$TARGET mesgul; tembel (lazy) ayirma yapildi. Yeniden baslatmak guvenli."
  umount -R -l "$TARGET" 2>/dev/null || true
}

finalize() {
  say "Son adimlar"
  ln -sf ../run/systemd/resolve/stub-resolv.conf "$TARGET/etc/resolv.conf"
  rm -f "$TARGET$ENV_IN_TARGET"
  if [[ -r $TARGET$RESULT_IN_TARGET ]]; then
    # shellcheck source=/dev/null
    source "$TARGET$RESULT_IN_TARGET"
  fi
  local all_warn
  all_warn=$(cat "$WARN_FILE" "$TARGET/root/$WARN_NAME" 2>/dev/null || true)
  install -Dm600 "$LIVE_LOG" "$TARGET/var/log/arch-install.log"
  sync
  safe_umount
  DISK_READY=0

  say "KURULUM TAMAM"
  if [[ -n $all_warn ]]; then
    info "Uyarilar (ayrinti: /var/log/arch-install.log):"
    printf '%s\n' "$all_warn" | sed 's/^/      - /'
  fi
  info "Sonraki adimlar:"
  info "  1) 'reboot' yaz, USB'yi cikar."
  if (( USE_AAD && AAD_OK )); then
    info "  2) Acilista LUKS parolani gir. ILK acilis birkac dakika surebilir (apparmor.d profilleri"
    info "     derlenip onbellege yaziliyor), sonra '$NEW_USER' ile giris yap."
  else
    info "  2) Acilista LUKS parolani gir, sonra '$NEW_USER' ile giris yap."
  fi
  if (( SB_ENROLLED && ! SIGN_OK )); then
    info "  3) DIKKAT: imzasiz EFI dosyasi var. Secure Boot'u ACMA; once acilip 'sudo sbctl verify' ile duzelt."
  elif (( SB_ENROLLED )); then
    info "  3) Acilmadan once BIOS'a gir (F10): Secure Boot'u AC, BIOS yonetici parolasi koy."
  else
    info "  3) Sistemin acildigini gordukten sonra Secure Boot:"
    info "     BIOS (F10) > 'Clear Secure Boot Keys' > Arch'ta: sudo secureboot-enroll > BIOS'ta Secure Boot'u ac"
  fi
  info "  4) Notlar ve kontrol komutlari: /home/$NEW_USER/KURULUM-NOTLARI.txt"
  info "Acilmazsa: acilis menusunde 'Arch Linux (rescue)' sec (ok tuslari)."
  info "Rescue guvenli moddur: sade parametreler, AppArmor ve hardened_malloc kapali."
  if (( USE_HMALLOC && ! HM_OK )); then
    info "hardened_malloc ACILMADI (uyarilara bak). Acilistan sonra: yay -S hardened_malloc; sudo hardened-malloc-toggle ac"
  fi
  if (( USE_AAD && ! AAD_OK )); then
    info "apparmor.d KURULAMADI (uyarilara bak). Acilistan sonra: yay -S apparmor.d"
  fi
}

main_live() {
  need_tty
  setup_logging
  say "Arch Linux sertlestirilmis kurulum v$SCRIPT_VERSION (mod: $MODE)"
  if [[ $MODE != dry ]]; then
    loadkeys "$CONSOLE_KEYMAP" 2>/dev/null || warn "loadkeys $CONSOLE_KEYMAP basarisiz"
  fi
  preflight
  if [[ $MODE == dry ]]; then dry_report; return 0; fi
  blacklist_prompt
  if [[ $MODE == resume ]] && load_choices; then
    info "Onceki secimler yuklendi."
  else
    ask_choices
  fi
  save_choices
  build_pkg_list
  select_disk
  ask_passwords
  if [[ $MODE == install ]]; then
    confirm_wipe
    prepare_disk
  else
    resume_disk
  fi
  install_packages
  configure_fstab
  run_chroot_stage
  finalize
}

# =============================================================================
#                                 CHROOT ASAMASI
# =============================================================================

c_base_config() {
  say "Saat, dil, klavye, hostname"
  ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime
  hwclock --systohc || warn "hwclock --systohc basarisiz"
  local l
  for l in "${LOCALES[@]}"; do sed -i "s|^#[[:space:]]*${l}|${l}|" /etc/locale.gen; done
  locale-gen >/dev/null
  printf 'LANG=%s\n' "$MAIN_LANG" > /etc/locale.conf
  printf 'KEYMAP=%s\n' "$CONSOLE_KEYMAP" > /etc/vconsole.conf
  printf '%s\n' "$NEW_HOSTNAME" > /etc/hostname
  install -d /etc/X11/xorg.conf.d
  cat > /etc/X11/xorg.conf.d/00-keyboard.conf <<EOF
# Giris ekrani (Plasma Login, kwin --locale1) ve X11 uygulamalari icin klavye duzeni
Section "InputClass"
        Identifier "system-keyboard"
        MatchIsKeyboard "on"
        Option "XkbLayout" "$XKB_LAYOUT"
EndSection
EOF
  install -d /etc/skel/.config
  printf '[Layout]\nLayoutList=%s\nUse=true\n' "$XKB_LAYOUT" > /etc/skel/.config/kxkbrc
  printf '%s\n' "$GENERIC_MACHINE_ID" > /etc/machine-id
  ok "Temel ayarlar"
}

c_user() {
  say "Kullanici(lar) ve sudo"
  if (( CREATE_ADMIN )); then
    if ! id -u "$ADMIN_USER" >/dev/null 2>&1; then
      useradd -m -G wheel -s /bin/bash "$ADMIN_USER"
    fi
    if ! id -u "$NEW_USER" >/dev/null 2>&1; then
      useradd -m -s /bin/bash "$NEW_USER"
    fi
    gpasswd -d "$NEW_USER" wheel >/dev/null 2>&1 || true
  elif ! id -u "$NEW_USER" >/dev/null 2>&1; then
    useradd -m -G wheel -s /bin/bash "$NEW_USER"
  fi
  install -d -m 750 /etc/sudoers.d
  printf '%%wheel ALL=(ALL:ALL) ALL\n' > /etc/sudoers.d/10-wheel
  chmod 440 /etc/sudoers.d/10-wheel
  visudo -cf /etc/sudoers.d/10-wheel >/dev/null
  if (( CREATE_ADMIN )); then
    ok "'$NEW_USER' (gunluk, wheel degil) ve '$ADMIN_USER' (wheel, sudo)"
  else
    ok "'$NEW_USER' kullanicisi (wheel grubu, sudo)"
  fi
}

c_pacman_conf() {
  say "pacman ayarlari"
  sed -i 's/^#Color$/Color/' /etc/pacman.conf
  sed -i 's/^#ParallelDownloads.*/ParallelDownloads = 5/' /etc/pacman.conf
  if ! grep -q 'krunner_appstream' /etc/pacman.conf; then
    sed -i -e '/^\[options\]/a # secureblue: KRunner AppStream eklentisi kurulmasin' \
           -e '/^\[options\]/a NoExtract = usr/lib/qt6/plugins/kf6/krunner/krunner_appstream.so' /etc/pacman.conf
  fi
  rm -f /usr/lib/qt6/plugins/kf6/krunner/krunner_appstream.so
  ok "pacman.conf"
}

c_initramfs_config() {
  say "mkinitcpio ve cekirdek parametreleri"
  install -d /etc/mkinitcpio.conf.d /etc/mkinitcpio.d /etc/kernel
  local mods=()
  if (( GPU_AMD )); then mods+=("'amdgpu?'"); fi
  if (( GPU_INTEL )); then mods+=("'i915?'" "'xe?'"); fi
  cat > /etc/mkinitcpio.conf.d/10-hardened.conf <<EOF
# arch-hardened-install.sh
# Secilen iGPU icin erken KMS ('?' = modul yoksa hata verme).
# NVIDIA/nouveau initramfs'e girmesin diye 'kms' hook'u yok (Arch Wiki: NVIDIA).
MODULES=(${mods[*]})
HOOKS=(base systemd keyboard autodetect microcode modconf sd-vconsole block sd-encrypt filesystems fsck)
EOF
  local base nv="" hard
  base="rd.luks.name=$LUKS_UUID=$MAPPER root=/dev/mapper/$MAPPER rw"
  if (( GPU_NVIDIA )); then
    nv="modprobe.blacklist=nouveau,nova_core,nova_drm"
  fi
  hard="${KARGS_STABLE[*]}"
  if (( INCLUDE_UNSTABLE )); then hard+=" ${KARGS_UNSTABLE[*]}"; fi
  if (( ENABLE_32BIT == 0 )); then hard+=" ia32_emulation=0"; fi
  # secureblue (nvidia): nvidia-drm.modeset=1 nvidia-drm.fbdev=1
  if (( GPU_NVIDIA )); then hard+=" nvidia-drm.modeset=1 nvidia-drm.fbdev=1"; fi
  printf '%s lsm=landlock,lockdown,yama,integrity,apparmor,bpf%s %s quiet loglevel=0\n' \
    "$base" "${nv:+ $nv}" "$hard" > /etc/kernel/cmdline
  # Rescue = guvenli mod: sertlestirme parametreleri yok, AppArmor kapali (apparmor.d bir servisi
  # bozarsa diye), hardened_malloc kapali (etc-ld.so.preload.mount bu parametreye bakar).
  printf '%s lsm=landlock,lockdown,yama,integrity,bpf%s hardened_malloc=off\n' \
    "$base" "${nv:+ $nv}" > /etc/kernel/cmdline-rescue
  sed 's/^PRETTY_NAME=.*/PRETTY_NAME="Arch Linux (rescue)"/' /usr/lib/os-release > /etc/kernel/os-release-rescue
  cat > /etc/mkinitcpio.d/linux-hardened.preset <<'EOF'
# arch-hardened-install.sh: imzali UKI'lar (normal + sade parametreli rescue)
ALL_kver="/boot/vmlinuz-linux-hardened"
PRESETS=('default' 'fallback')
default_uki="/efi/EFI/Linux/arch-linux-hardened.efi"
fallback_uki="/efi/EFI/Linux/arch-linux-hardened-rescue.efi"
fallback_options="-S autodetect --cmdline /etc/kernel/cmdline-rescue --osrelease /etc/kernel/os-release-rescue"
EOF
  info "Normal : $(cat /etc/kernel/cmdline)"
  info "Rescue : $(cat /etc/kernel/cmdline-rescue)"
  ok "mkinitcpio yapilandirmasi"
}

c_sysctl() {
  say "sysctl (secureblue)"
  install -d /etc/sysctl.d /etc/udev/rules.d /etc/systemd/system/bluetooth.service.d
  # secureblue: files/system/usr/lib/sysctl.d/55-hardening.conf (degistirilmeden)
  cat > /etc/sysctl.d/55-hardening.conf <<'__SYSCTL_EOF__'
# SPDX-FileCopyrightText: Copyright 2025-2026 The Secureblue Authors
#
# SPDX-License-Identifier: Apache-2.0

# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.tcp_syncookies = 1

# https://docs.kernel.org/networking/ip-sysctl.html
# https://datatracker.ietf.org/doc/html/rfc1337
net.ipv4.tcp_rfc1337 = 1

# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.icmp_echo_ignore_broadcasts = 1

# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.icmp_ignore_bogus_error_responses = 1

# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.icmp_echo_ignore_all = 1
net.ipv6.icmp.echo_ignore_all = 1

# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.tcp_timestamps = 0

# Enable IP spoofing protection, turn on source route verification
# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1

# Disable ICMP Redirect Acceptance
# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.conf.*.send_redirects = 0
net.ipv4.conf.*.accept_redirects = 0
net.ipv6.conf.*.accept_redirects = 0

# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.conf.*.shared_media = 0

# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.conf.*.arp_filter = 1

# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.conf.*.arp_ignore = 2

# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.conf.all.drop_gratuitous_arp = 1

# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.conf.*.accept_source_route = 0
net.ipv6.conf.*.accept_source_route = 0

# Enable ipv6 privacy extension
# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv6.conf.all.use_tempaddr = 2
net.ipv6.conf.default.use_tempaddr = 2

# Enable Log Spoofed Packets, Source Routed Packets, Redirect Packets
# https://docs.kernel.org/networking/ip-sysctl.html
net.ipv4.conf.all.log_martians = 1
net.ipv4.conf.default.log_martians = 1

# https://docs.kernel.org/admin-guide/sysctl/net.html#bpf-jit-harden
net.core.bpf_jit_harden = 2

# https://www.kernel.org/doc/html/latest/admin-guide/LSM/Yama.html
#
# Note: in addition to restricting ptrace using Yama, secureblue also restricts
# ptrace access using SELinux. In particular, `ujust set-ptrace` offers three
# possible states for ptrace access (independent of the value of `ptrace_scope`):
# * enabled: no additional ptrace restrictions beyond those set by Yama.
# * container-only: ptrace is only available to processes in the container domain.
# * disabled: all processes are denied ptrace access.
kernel.yama.ptrace_scope = 1

# https://docs.kernel.org/admin-guide/sysctl/kernel.html#unprivileged-bpf-disabled
kernel.unprivileged_bpf_disabled = 1

# https://docs.kernel.org/admin-guide/sysrq.html
kernel.sysrq = 0

# https://docs.kernel.org/admin-guide/sysctl/kernel.html#perf-event-paranoid
kernel.perf_event_paranoid = 3

# https://docs.kernel.org/admin-guide/sysctl/kernel.html#kptr-restrict
kernel.kptr_restrict = 2

# https://docs.kernel.org/admin-guide/sysctl/kernel.html#dmesg-restrict
kernel.dmesg_restrict = 1

# https://docs.kernel.org/admin-guide/sysctl/kernel.html#oops-limit
kernel.oops_limit=100

# https://docs.kernel.org/admin-guide/sysctl/kernel.html#warn-limit
kernel.warn_limit=100

# https://docs.kernel.org/admin-guide/sysctl/kernel.html#panic
kernel.panic=-1

# https://docs.kernel.org/admin-guide/binfmt-misc.html
fs.binfmt_misc.status = 0

# https://docs.kernel.org/admin-guide/sysctl/fs.html#suid-dumpable
fs.suid_dumpable = 0

# https://docs.kernel.org/admin-guide/sysctl/fs.html#protected-regular
fs.protected_regular = 2

# https://docs.kernel.org/admin-guide/sysctl/fs.html#protected-fifos
fs.protected_fifos = 2

# https://docs.kernel.org/admin-guide/sysctl/fs.html#protected-hardlinks
# Default in Fedora, including for runtime audit
fs.protected_hardlinks = 1

# https://docs.kernel.org/admin-guide/sysctl/fs.html#protected-symlinks
# Default in Fedora, including for runtime audit
fs.protected_symlinks = 1

# https://lkml.org/lkml/2019/4/15/890
dev.tty.ldisc_autoload = 0

# Restrict userfaultfd to CAP_SYS_PTRACE
# https://docs.kernel.org/admin-guide/sysctl/vm.html#unprivileged-userfaultfd
vm.unprivileged_userfaultfd = 0

# Prevent kernel info leaks in console during boot.
# https://docs.kernel.org/admin-guide/sysctl/kernel.html#printk
kernel.printk = 3 3 3 3

# Disables kexec which can be used to replace the running kernel.
# https://docs.kernel.org/admin-guide/sysctl/kernel.html#kexec-load-disabled
kernel.kexec_load_disabled = 1

# Disable core dump
# https://docs.kernel.org/admin-guide/sysctl/kernel.html#core-pattern
kernel.core_pattern = |/bin/false

# Disable io_uring
# https://lore.kernel.org/lkml/20230629132711.1712536-1-matteorizzo@google.com/T/
# https://security.googleblog.com/2023/06/learnings-from-kctf-vrps-42-linux.html
# https://docs.kernel.org/admin-guide/sysctl/kernel.html#io-uring-disabled
kernel.io_uring_disabled = 2

# Improve ASLR effectiveness for mmap.
# https://docs.kernel.org/admin-guide/sysctl/vm.html#mmap-rnd-bits
vm.mmap_rnd_bits = 32
vm.mmap_rnd_compat_bits = 16

# https://docs.kernel.org/admin-guide/sysctl/kernel.html#randomize-va-space
# Default in Fedora, including for runtime audit
kernel.randomize_va_space = 2

# https://docs.kernel.org/admin-guide/sysctl/vm.html#mmap-min-addr
# https://docs.kernel.org/admin-guide/sysctl/vm.html#max-map-count
# Default in Fedora, including for runtime audit
vm.mmap_min_addr = 65536
vm.max_map_count = 1048576

# Networking code with a CVE history, not used in desktop/home server use cases
# but leaving it in config rather than compiling it out of the kernel on the
# offchance a user needs it for something
net.mptcp.enabled = 0

# https://docs.kernel.org/admin-guide/sysctl/crypto.html#af-alg-restrict
crypto.af_alg_restrict = 2
__SYSCTL_EOF__
  cat > /etc/sysctl.d/99-zz-local.conf <<EOF
# arch-hardened-install.sh: 55-hardening.conf'tan SONRA okunur ve onu ezer.
# secureblue ptrace'i ayrica SELinux ile kisitliyor; Arch'ta o yok. 1 = gdb/strace calisir,
# 2 = sadece root (sudo gdb / sudo strace), 3 = ptrace tamamen kapali.
kernel.yama.ptrace_scope = $PTRACE_SCOPE
# linux-hardened yetkisiz user namespace'leri kapatir. Flatpak/bubblewrap ve tarayici
# sandbox'lari bunlara ihtiyac duyar (secureblue bunu SELinux ile alan bazinda kisitliyor).
kernel.unprivileged_userns_clone = 1
# Laptop yonlendirici degil: IP yonlendirme kapali (VM/konteyner aglari gerekirse 1 yap)
net.ipv4.ip_forward = 0
net.ipv6.conf.all.forwarding = 0
EOF
  cat > /etc/udev/rules.d/99-secureblue.rules <<'EOF'
# secureblue: binfmt_misc modulu sonradan yuklenirse de kapali kalsin
ACTION=="add", SUBSYSTEM=="module", DEVPATH=="/module/binfmt_misc", RUN+="/usr/bin/sysctl -w fs.binfmt_misc.status=0"
EOF
  # secureblue: AF_ALG normalde tamamen kapali (crypto.af_alg_restrict=2); bluetoothd
  # eslestirme icin ihtiyac duydugundan sadece o calisirken kisitli moda (1) alinir.
  cat > /etc/systemd/system/bluetooth.service.d/40-secureblue-af-alg.conf <<'EOF'
[Service]
ExecStartPre=+/usr/bin/sysctl -w crypto.af_alg_restrict=1
ExecStopPost=+/usr/bin/sysctl -q --pattern af_alg_restrict --system
EOF
  ok "sysctl (secureblue 55-hardening.conf, ptrace_scope=$PTRACE_SCOPE)"
}

c_modprobe() {
  say "Cekirdek modulu kara listesi (secureblue)"
  local allow=(bluetooth btusb) m
  install -d /etc/modprobe.d
  if (( ENABLE_32BIT )); then allow+=(joydev); fi
  {
    printf '# secureblue modul kara listesi (commit 06cb4c4). "install X /bin/false" = modul yuklenemez.\n'
    printf '# Bir modulu acmak icin satirin basina # koy ve yeniden baslat.\n'
    printf '# Bu kurulumda izin verilenler: %s\n' "${allow[*]}"
    for m in "${SB_BLACKLIST_MODULES[@]}"; do
      if in_list "$m" "${allow[@]}"; then
        printf '# install %s /bin/false   (izinli)\n' "$m"
      else
        printf 'install %s /bin/false\n' "$m"
      fi
    done
  } > /etc/modprobe.d/60-secureblue-blacklist.conf
  {
    printf '# secureblue: eski framebuffer suruculeri\n'
    for m in "${SB_FB_BLACKLIST[@]}"; do printf 'blacklist %s\n' "$m"; done
  } > /etc/modprobe.d/60-secureblue-framebuffer.conf
  if (( GPU_NVIDIA )); then
    cat > /etc/modprobe.d/nvidia-drm.conf <<'EOF'
# secureblue (nvidia): DRM kernel modesetting ve fbdev
options nvidia_drm modeset=1 fbdev=1
EOF
  fi
  ok "${#SB_BLACKLIST_MODULES[@]} modul kapali (izinli: ${allow[*]})"
}

c_system_hardening() {
  say "Core dump, umask, zram, chrony (NTS), Bluetooth, fwupd"
  install -d /etc/systemd/coredump.conf.d /etc/systemd/system.conf.d /etc/systemd/user.conf.d /etc/security/limits.d
  printf '[Coredump]\nStorage=none\nProcessSizeMax=0\n' > /etc/systemd/coredump.conf.d/60-disable.conf
  printf '[Manager]\nDumpCore=no\n' > /etc/systemd/system.conf.d/60-disable-coredump.conf
  printf '[Manager]\nDumpCore=no\n' > /etc/systemd/user.conf.d/60-disable-coredump.conf
  printf '* hard core 0\n* soft core 0\n' > /etc/security/limits.d/60-disable-coredump.conf

  if grep -q '^UMASK' /etc/login.defs; then
    sed -i 's/^UMASK.*/UMASK\t\t077/' /etc/login.defs
  else
    printf 'UMASK\t\t077\n' >> /etc/login.defs
  fi
  install -d /etc/profile.d
  printf '# privsec: umask 077\numask 077\n' > /etc/profile.d/umask.sh

  printf '[zram0]\nzram-size = min(ram, 8192)\ncompression-algorithm = zstd\n' > /etc/systemd/zram-generator.conf

  cat > /etc/chrony.conf <<'__CHRONY_EOF__'
# SPDX-FileCopyrightText: Copyright (C) 2014-2025 GrapheneOS
# SPDX-FileCopyrightText: Copyright 2025-2026 The Secureblue Authors
#
# SPDX-License-Identifier: MIT

# https://tf.nist.gov/tf-cgi/servers.cgi
server 129.6.15.27 iburst
server time.cloudflare.com iburst nts
server ntppool1.time.nl iburst nts
server nts.netnod.se iburst nts
server ptbtime1.ptb.de iburst nts
server time.dfm.dk iburst nts
server time.cifelli.xyz iburst nts

minsources 3

authselectmode prefer

# EF
dscp 46

driftfile /var/lib/chrony/drift
dumpdir /var/lib/chrony
ntsdumpdir /var/lib/chrony

leapseclist /usr/share/zoneinfo/leap-seconds.list
makestep 1.0 3

rtconutc
rtcsync

cmdport 0

noclientlog
__CHRONY_EOF__
  install -d /etc/sysconfig
  printf '# Command-line options for chronyd (privsec: seccomp filtresi)\nOPTIONS="-F 1"\n' > /etc/sysconfig/chronyd

  local f=/etc/bluetooth/main.conf
  if [[ -f $f ]]; then
    if grep -qE '^[[:space:]]*#?[[:space:]]*AutoEnable[[:space:]]*=' "$f"; then
      sed -i -E 's/^[[:space:]]*#?[[:space:]]*AutoEnable[[:space:]]*=.*/AutoEnable=false/' "$f"
    elif grep -q '^\[Policy\]' "$f"; then
      sed -i '/^\[Policy\]/a AutoEnable=false' "$f"
    else
      printf '\n[Policy]\nAutoEnable=false\n' >> "$f"
    fi
  fi

  f=/etc/fwupd/fwupd.conf
  install -d /etc/fwupd
  touch "$f"
  if grep -q '^\[fwupd\]' "$f"; then
    if grep -q '^P2pPolicy' "$f"; then sed -i 's/^P2pPolicy=.*/P2pPolicy=nothing/' "$f"
    else sed -i '/^\[fwupd\]/a P2pPolicy=nothing' "$f"; fi
  else
    printf '[fwupd]\nP2pPolicy=nothing\n' >> "$f"
  fi
  if ! grep -q '^\[uefi_capsule\]' "$f"; then
    printf '\n[uefi_capsule]\nDisableShimForSecureBoot=true\n' >> "$f"
  elif ! grep -q '^DisableShimForSecureBoot' "$f"; then
    sed -i '/^\[uefi_capsule\]/a DisableShimForSecureBoot=true' "$f"
  fi
  chmod 640 "$f"

  # secureblue: faillock (50 hatali denemede 24 saat kilit, root dahil). Arch'in system-auth'u
  # pam_faillock'u zaten kullanir; bu dosya sadece degerleri belirler.
  install -d /etc/security
  cat > /etc/security/faillock.conf <<'EOF'
# secureblue (files/system/etc/security/faillock.conf)
# Kilidi acmak icin (root): faillock --user <kullanici> --reset
audit
deny = 50
unlock_time = 86400
even_deny_root
EOF
  # secureblue: parola kalitesi. Sadece 'passwd' komutunda uygulanir.
  cat > /etc/security/pwquality.conf <<'EOF'
# secureblue (files/system/etc/security/pwquality.conf)
minlen = 8
dcredit = -1
ucredit = -1
lcredit = -1
ocredit = -1
dictcheck = 1
usercheck = 1
usersubstr = 5
enforcing = 1
enforce_for_root
EOF
  f=/etc/pam.d/passwd
  if [[ -f /usr/lib/security/pam_pwquality.so && -f $f ]] && ! grep -q pam_pwquality "$f"; then
    local tmp
    tmp=$(mktemp)
    awk '!done && /^[[:space:]]*-?password[[:space:]]/ {
           print "password\trequired\tpam_pwquality.so retry=3"; done = 1 }
         { print }' "$f" > "$tmp"
    if grep -q pam_pwquality "$tmp"; then
      cat "$tmp" > "$f"
    else
      warn "pam_pwquality /etc/pam.d/passwd'e eklenemedi."
    fi
    rm -f "$tmp"
  elif [[ ! -f /usr/lib/security/pam_pwquality.so ]]; then
    warn "pam_pwquality.so bulunamadi; parola kalitesi kurali uygulanmadi."
  fi

  # secureblue: polkit kimlik dogrulama soketi icin baglanti siniri
  install -d /etc/systemd/system/polkit-agent-helper.socket.d
  printf '# secureblue\n[Socket]\nMaxConnectionsPerSource=16\n' \
    > /etc/systemd/system/polkit-agent-helper.socket.d/40-secureblue.conf
  # secureblue: avahi sadece gerektiginde calissin (kuruluysa)
  install -d /etc/systemd/system/avahi-daemon.service.d /etc/systemd/system/avahi-daemon.socket.d
  printf '# secureblue\n[Unit]\nStopWhenUnneeded=true\n' > /etc/systemd/system/avahi-daemon.service.d/40-secureblue.conf
  printf '# secureblue\n[Unit]\nStopWhenUnneeded=true\n' > /etc/systemd/system/avahi-daemon.socket.d/40-secureblue.conf
  ok "Sistem sertlestirme dosyalari (coredump, umask, zram, chrony, faillock, pwquality, polkit)"
}

c_network() {
  say "Ag gizliligi ve DNS (Quad9: DNS-over-TLS + DNSSEC)"
  install -d /etc/NetworkManager/conf.d /etc/systemd/resolved.conf.d
  cat > /etc/NetworkManager/conf.d/00-macrandomize.conf <<'EOF'
# privsec: MAC adresi rastgelelestirme
[device]
wifi.scan-rand-mac-address=yes

[connection]
wifi.cloned-mac-address=random
ethernet.cloned-mac-address=random
EOF
  cat > /etc/NetworkManager/conf.d/20-dns-hostname-ipv6.conf <<'EOF'
[main]
# DNS'i systemd-resolved'in global ayari (Quad9) belirler; agdan gelen DNS kullanilmaz.
# Giris sayfasi olan aglar icin:  sudo dns-mode ag   /   geri donmek icin:  sudo dns-mode quad9
dns=none
systemd-resolved=false
# DHCP sunucusu hostname'i degistiremesin
hostname-mode=none

[connection]
# secureblue: IPv6 gizlilik uzantilari
ipv6.ip6-privacy=2
EOF
  cat > /etc/systemd/resolved.conf.d/10-quad9-dot.conf <<'EOF'
[Resolve]
DNS=9.9.9.9#dns.quad9.net 149.112.112.112#dns.quad9.net 2620:fe::fe#dns.quad9.net 2620:fe::9#dns.quad9.net
FallbackDNS=
Domains=~.
DNSOverTLS=yes
DNSSEC=yes
LLMNR=no
MulticastDNS=no
EOF
  # secureblue: NetworkManager servisi sandbox'ta (files/system/usr/lib/systemd/system/
  # NetworkManager.service.d/40-sandbox.conf ve 40-killmode.conf, degistirilmeden).
  # Ag calismazsa: bu iki dosyayi sil, 'systemctl daemon-reload', NetworkManager'i yeniden baslat.
  install -d /etc/systemd/system/NetworkManager.service.d
  cat > /etc/systemd/system/NetworkManager.service.d/40-sandbox.conf <<'EOF'
# secureblue (commit 06cb4c4)
[Service]
CapabilityBoundingSet=~CAP_AUDIT_WRITE CAP_BPF CAP_DAC_OVERRIDE CAP_SYS_CHROOT CAP_SYS_MODULE
CapabilityBoundingSet=CAP_DAC_READ_SEARCH
DeviceAllow=/dev/net/tun
DevicePolicy=closed
InaccessiblePaths=/run/user/
LockPersonality=true
MemoryDenyWriteExecute=true
PrivateTmp=disconnected
ProtectClock=true
ProtectControlGroups=true
ProtectHome=read-only
ProtectHostname=private
ProtectKernelLogs=true
ProtectKernelModules=true
ProtectKernelTunables=true
ProtectProc=invisible
ProtectSystem=strict
ReadWritePaths=/proc/sys/net/ /var/lib/NetworkManager/ /etc/NetworkManager/
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK AF_PACKET
RestrictNamespaces=true
RestrictRealtime=true
RestrictSUIDSGID=true
SystemCallArchitectures=native
SystemCallFilter=@system-service @privileged
SystemCallFilter=~@clock @module @mount @obsolete @swap @reboot @raw-io @module
SystemCallFilter=~@resources @memlock @aio @keyring open_by_handle_at
UMask=077
EOF
  printf '# secureblue\n[Service]\nKillMode=control-group\n' \
    > /etc/systemd/system/NetworkManager.service.d/40-killmode.conf
  ok "NetworkManager (MAC rastgele, sandbox) + systemd-resolved (Quad9)"
}

c_kde_secureblue() {
  say "KDE Plasma ayarlari (secureblue kinoite)"
  install -d /etc/xdg
  cat > /etc/xdg/kdeglobals <<'EOF'
[KDE Action Restrictions][$i]
ghns=false
EOF
  printf '[General]\nonly basic indexing=true\n' > /etc/xdg/baloofilerc
  printf '# secureblue: kucuk resim (thumbnail) uretimi kapali\n[PreviewSettings]\nPlugins=\n' > /etc/xdg/dolphinrc
  cat > /etc/xdg/ksplashrc <<'EOF'
# secureblue: acilis animasyonu kapali (XWayland kapaliyken bozuluyor)
[KSplash][$i]
Engine=none
Theme=None
EOF
  printf '[Xwayland]\nXwaylandEavesdrops=None\n' > /etc/xdg/kwinrc

  local s
  for s in plasma-ksmserver plasma-xembedsniproxy; do
    install -d "/etc/systemd/user/$s.service.d"
    cat > "/etc/systemd/user/$s.service.d/40-secureblue.conf" <<'EOF'
[Service]
# secureblue: XWayland kapaliysa bu servisi baslatma
ExecCondition=/usr/bin/bash -c 'systemctl --user show --property=ExecStart plasma-kwin_wayland.service | grep -q -e "--xwayland"'
EOF
  done

  local xw=/etc/systemd/user/plasma-kwin_wayland.service.d/override.conf
  if (( DISABLE_XWAYLAND )); then
    install -d "$(dirname "$xw")"
    printf '[Service]\nExecStart=\nExecStart=/usr/bin/kwin_wayland_wrapper\n' > "$xw"
    ok "XWayland kapali (acmak icin: sudo xwayland-toggle)"
  else
    rm -f "$xw"
    ok "XWayland acik"
  fi

  local p rm_list=()
  for p in "${SB_REMOVE_PKGS[@]}"; do
    if pacman -Q "$p" >/dev/null 2>&1; then rm_list+=("$p"); fi
  done
  if (( ${#rm_list[@]} )); then
    pacman -Rns --noconfirm "${rm_list[@]}" || warn "Kaldirilamadi: ${rm_list[*]}"
  fi
  ok "KDE ayarlari"
}

c_multilib() {
  if (( ENABLE_32BIT == 0 )); then return 0; fi
  say "32-bit destek (multilib)"
  sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' /etc/pacman.conf
  retry 3 pacman -Syu --noconfirm --needed "${PKGS_32BIT[@]}" || warn "32-bit paketler kurulamadi."
  ok "multilib"
}

c_nvidia() {
  if (( GPU_NVIDIA == 0 )); then return 0; fi
  say "NVIDIA (nvidia-open-dkms)"
  local kver st
  kver=$(find /usr/lib/modules -mindepth 1 -maxdepth 1 -name '*-hardened' -printf '%f\n' 2>/dev/null | sort -V | tail -n1 || true)
  if [[ -z $kver ]]; then warn "linux-hardened modul dizini bulunamadi."; return 0; fi
  st=$(dkms status 2>/dev/null || true)
  if [[ $(grep -F "$kver" <<<"$st" || true) != *installed* ]]; then
    warn "nvidia DKMS modulu $kver icin derlenmemis, tekrar deneniyor..."
    dkms autoinstall -k "$kver" || true
    st=$(dkms status 2>/dev/null || true)
  fi
  if [[ $(grep -F "$kver" <<<"$st" || true) == *installed* ]]; then
    DKMS_OK=1
    ok "nvidia modulu derlendi ($kver)"
  else
    DKMS_OK=0
    warn "nvidia modulu derlenemedi; sistem diger ekran karti ile calisir. Acilistan sonra: sudo dkms status"
  fi
}

BUILD_TOOLS_OK=0
BUILD_INSTALLED=()
# sudoers.d dosyalari ada gore sirayla okunur ve son eslesen kural gecerlidir: 10-wheel'den
# sonra gelsin diye 'zz-'
readonly SUDO_TMP=/etc/sudoers.d/zz-arch-install-build
# apparmor.d surum imzasini atan anahtar (AUR PKGBUILD'deki validpgpkeys, https://pujol.io/keys)
readonly AAD_PGP=06A26D531D56C42D66805049C5469996F0DF68EC

c_build_tools() {
  if (( USE_HMALLOC == 0 && USE_AAD == 0 )); then return 0; fi
  say "AUR araclari (base-devel, git, yay)"
  # base-devel ve git kalir (sonradan 'yay -Syu' ile AUR guncellemeleri icin); go gecici
  if ! retry 3 pacman -S --noconfirm --needed base-devel git; then
    warn "base-devel/git kurulamadi; AUR paketleri (hardened_malloc, apparmor.d) atlanacak."
    return 0
  fi
  if ! pacman -Qq go >/dev/null 2>&1; then
    if ! retry 3 pacman -S --noconfirm --needed --asdeps go; then
      warn "go kurulamadi; AUR paketleri atlanacak."
      return 0
    fi
    BUILD_INSTALLED+=(go)
  fi
  install -d -m 755 "$BUILD_ROOT"
  # yay, pacman'i sudo ile calistirir; kurulum boyunca parolasiz izin (c_cleanup_build siler)
  install -d -m 750 /etc/sudoers.d
  printf '%s ALL=(ALL:ALL) NOPASSWD: ALL\n' "$NEW_USER" > "$SUDO_TMP"
  chmod 440 "$SUDO_TMP"
  visudo -cf "$SUDO_TMP" >/dev/null || { rm -f "$SUDO_TMP"; warn "gecici sudo kurali gecersiz"; return 0; }
  if ! command -v yay >/dev/null 2>&1; then
    local d=$BUILD_ROOT/yay
    rm -rf "$d"
    if ! retry 3 git clone --depth 1 https://aur.archlinux.org/yay.git "$d"; then
      warn "AUR'a ulasilamadi (yay); AUR paketleri atlanacak. Sonradan: notlar, bolum 'AUR'."
      return 0
    fi
    if ! retry 2 pkg_build "$d"; then
      warn "yay derlenemedi; AUR paketleri atlanacak."
      return 0
    fi
  fi
  BUILD_TOOLS_OK=1
  ok "yay hazir${BUILD_INSTALLED[*]:+ (gecici: ${BUILD_INSTALLED[*]})}"
}

pkg_build() {  # $1 PKGBUILD dizini: makepkg'i NEW_USER olarak calistirir, paketleri kurar
  local dir=$1 pkgs=()
  chown -R "$NEW_USER:$NEW_USER" "$dir"
  # shellcheck disable=SC2016
  if ! runuser -u "$NEW_USER" -- env -i HOME="$dir" PATH=/usr/bin LANG=C.UTF-8 \
       bash -c 'cd "$1" && makepkg --noconfirm --nocheck --cleanbuild --force' _ "$dir"; then
    return 1
  fi
  mapfile -t pkgs < <(find "$dir" -maxdepth 1 -name '*.pkg.tar.zst' ! -name '*-debug-*' | sort)
  if (( ${#pkgs[@]} == 0 )); then return 1; fi
  pacman -U --noconfirm "${pkgs[@]}"
}

yay_install() {  # AUR paketlerini NEW_USER olarak yay ile derleyip kurar
  install -d -m 755 "$BUILD_ROOT/yay-build"
  chown "$NEW_USER:$NEW_USER" "$BUILD_ROOT/yay-build"
  runuser -u "$NEW_USER" -- env -i HOME="/home/$NEW_USER" PATH=/usr/bin LANG=C.UTF-8 \
    yay -S --noconfirm --needed --removemake --cleanafter \
      --answerclean None --answerdiff None --answeredit None --answerupgrade None \
      --builddir "$BUILD_ROOT/yay-build" --mflags --nocheck "$@"
}

c_hardened_malloc() {
  if (( USE_HMALLOC == 0 )); then return 0; fi
  say "hardened_malloc (AUR, bu bilgisayarda derlenir)"
  if (( BUILD_TOOLS_OK == 0 )); then warn "yay yok; hardened_malloc atlandi."; return 0; fi
  if pacman -Q hardened_malloc >/dev/null 2>&1 || retry 2 yay_install hardened_malloc; then
    ok "hardened_malloc kuruldu ($(pacman -Q hardened_malloc 2>/dev/null | cut -d' ' -f2))"
  else
    warn "hardened_malloc kurulamadi; normal bellek ayiricisi kullanilacak."
    return 0
  fi
  # no_rlimit_as: secureblue'daki kutuphanenin karsiligi (AUR'da yok): kucuk yerel paket
  if pacman -Q no_rlimit_as >/dev/null 2>&1; then return 0; fi
  local d=$BUILD_ROOT/no_rlimit_as
  rm -rf "$d"
  install -d -m 755 "$d"
  cat > "$d/no_rlimit_as.c" <<'__NRA_EOF__'
/* no_rlimit_as: ignore attempts to lower RLIMIT_AS (address-space limit).
 * hardened_malloc reserves large virtual regions up front, so programs that
 * set RLIMIT_AS (for example GTK 4 image loaders) abort under it.
 * Every other resource is passed through unchanged. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stddef.h>
#include <sys/resource.h>
#include <sys/types.h>

typedef int (*setrlimit_fn)(__rlimit_resource_t, const struct rlimit *);
typedef int (*setrlimit64_fn)(__rlimit_resource_t, const struct rlimit64 *);
typedef int (*prlimit_fn)(pid_t, __rlimit_resource_t, const struct rlimit *, struct rlimit *);
typedef int (*prlimit64_fn)(pid_t, __rlimit_resource_t, const struct rlimit64 *, struct rlimit64 *);

int setrlimit(__rlimit_resource_t resource, const struct rlimit *rlim)
{
    static setrlimit_fn real;
    if (resource == RLIMIT_AS)
        return 0;
    if (!real)
        real = (setrlimit_fn)dlsym(RTLD_NEXT, "setrlimit");
    return real(resource, rlim);
}

int setrlimit64(__rlimit_resource_t resource, const struct rlimit64 *rlim)
{
    static setrlimit64_fn real;
    if (resource == RLIMIT_AS)
        return 0;
    if (!real)
        real = (setrlimit64_fn)dlsym(RTLD_NEXT, "setrlimit64");
    return real(resource, rlim);
}

int prlimit(pid_t pid, __rlimit_resource_t resource,
            const struct rlimit *new_limit, struct rlimit *old_limit)
{
    static prlimit_fn real;
    if (resource == RLIMIT_AS)
        new_limit = NULL;
    if (!real)
        real = (prlimit_fn)dlsym(RTLD_NEXT, "prlimit");
    return real(pid, resource, new_limit, old_limit);
}

int prlimit64(pid_t pid, __rlimit_resource_t resource,
              const struct rlimit64 *new_limit, struct rlimit64 *old_limit)
{
    static prlimit64_fn real;
    if (resource == RLIMIT_AS)
        new_limit = NULL;
    if (!real)
        real = (prlimit64_fn)dlsym(RTLD_NEXT, "prlimit64");
    return real(pid, resource, new_limit, old_limit);
}
__NRA_EOF__
  cat > "$d/PKGBUILD" <<'__NRA_PKGBUILD_EOF__'
# arch-hardened-install.sh tarafindan uretildi
pkgname=no_rlimit_as
pkgver=1.0
pkgrel=1
pkgdesc="Ignore RLIMIT_AS changes so programs keep working with hardened_malloc"
arch=('x86_64')
license=('0BSD')
depends=('glibc')
options=('!debug' '!lto')
source=('no_rlimit_as.c')
sha256sums=('SKIP')

build() {
  cd "$srcdir"
  # shellcheck disable=SC2086
  ${CC:-gcc} $CFLAGS -fPIC -shared $LDFLAGS -o libno_rlimit_as.so no_rlimit_as.c
}

package() {
  install -Dm755 "$srcdir/libno_rlimit_as.so" "$pkgdir/usr/lib/libno_rlimit_as.so"
}
__NRA_PKGBUILD_EOF__
  if retry 2 pkg_build "$d"; then
    ok "no_rlimit_as kuruldu"
  else
    warn "no_rlimit_as derlenemedi; hardened_malloc acilmayacak."
  fi
}

write_aa_modes() {  # $1 yes|no : profiller kurulunca cekirdege yuklensin mi
  local mode=complain
  if [[ -f /etc/apparmor/modes ]] && grep -q '^default enforce' /etc/apparmor/modes; then mode=enforce; fi
  install -d /etc/apparmor
  cat > /etc/apparmor/modes <<EOF
# apparmor.d modlari (arch-hardened-install.sh). Degistirmek icin: sudo apparmor-mode enforce|complain
default $mode
include default
reload $1
fsp no
EOF
}

c_apparmor_d() {
  if (( USE_AAD == 0 )); then return 0; fi
  say "apparmor.d (AUR, bu bilgisayarda derlenir, complain modu)"
  if (( BUILD_TOOLS_OK == 0 )); then warn "yay yok; apparmor.d atlandi."; return 0; fi
  # apparmor.d gereksinimleri: onbellek + erken politika yukleme
  local pc=/etc/apparmor/parser.conf l ks
  install -d /etc/apparmor /etc/apparmor/earlypolicy
  touch "$pc"
  for l in 'write-cache' 'cache-loc /etc/apparmor/earlypolicy/' 'Optimize=compress-fast'; do
    if ! grep -qxF "$l" "$pc"; then printf '%s\n' "$l" >> "$pc"; fi
  done
  # chroot'ta profiller cekirdege yuklenemez: kurulum boyunca reload kapali
  write_aa_modes no
  if ! pacman -Q apparmor.d >/dev/null 2>&1; then
    # Surum imzasini dogrulamak icin yazarin anahtari (parmak izi sabit)
    for ks in hkps://keys.openpgp.org hkps://keyserver.ubuntu.com; do
      if runuser -u "$NEW_USER" -- env -i HOME="/home/$NEW_USER" PATH=/usr/bin \
           gpg --batch --keyserver "$ks" --recv-keys "$AAD_PGP" >/dev/null 2>&1; then
        break
      fi
    done
    if ! retry 2 yay_install apparmor.d; then
      warn "apparmor.d kurulamadi; sadece Arch'in kendi AppArmor profilleri kullanilacak."
      return 0
    fi
  fi
  if command -v aa-install >/dev/null 2>&1; then
    aa-install --install --complain --no-reload || warn "aa-install hata verdi; acilistan sonra: sudo aa-install --install"
  else
    warn "aa-install bulunamadi."
  fi
  AAD_OK=1
  ok "apparmor.d kuruldu ($(pacman -Q apparmor.d | cut -d' ' -f2), $(find /etc/apparmor.d -maxdepth 1 -type f | wc -l) profil dosyasi, complain modu)"
}

sbctl_run() {  # sbctl'nin Landlock sandbox'i chroot'ta sorun cikarirsa sandbox'siz tekrar dene
  if sbctl "$@"; then return 0; fi
  warn "sbctl $1 basarisiz; Landlock olmadan tekrar deneniyor."
  sbctl --disable-landlock "$@"
}

c_secureboot_sign() {
  say "Secure Boot anahtarlari ve imzalama (sbctl)"
  if [[ -f /var/lib/sbctl/keys/db/db.key || -f /usr/share/secureboot/keys/db/db.key ]]; then
    ok "sbctl anahtarlari zaten var"
  else
    sbctl_run create-keys
  fi
  sbctl_run sign -s -o /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed /usr/lib/systemd/boot/efi/systemd-bootx64.efi
  if [[ -f /usr/lib/fwupd/efi/fwupdx64.efi ]]; then
    sbctl_run sign -s -o /usr/lib/fwupd/efi/fwupdx64.efi.signed /usr/lib/fwupd/efi/fwupdx64.efi
  fi
  ok "systemd-boot ve fwupd imzalandi"
}

c_bootloader() {
  say "systemd-boot"
  if ! bootctl --esp-path=/efi install; then
    warn "bootctl install basarisiz; EFI degiskeni yazmadan deneniyor."
    bootctl --esp-path=/efi --no-variables install || bootctl --esp-path=/efi update || die "systemd-boot kurulamadi."
  fi
  if [[ ! -f /efi/EFI/BOOT/BOOTX64.EFI ]]; then
    install -Dm644 /usr/lib/systemd/boot/efi/systemd-bootx64.efi.signed /efi/EFI/BOOT/BOOTX64.EFI
  fi
  install -d /efi/loader
  cat > /efi/loader/loader.conf <<'EOF'
default arch-linux-hardened.efi
timeout 3
editor no
EOF
  ok "systemd-boot (HP icin yedek yol EFI/BOOT/BOOTX64.EFI de hazir)"
}

c_build_ukis() {
  say "UKI'lar olusturuluyor (mkinitcpio)"
  install -d /efi/EFI/Linux
  rm -f /boot/initramfs-linux-hardened*.img
  mkinitcpio -P
  [[ -f /efi/EFI/Linux/arch-linux-hardened.efi ]] || die "Normal UKI olusmadi."
  if [[ ! -f /efi/EFI/Linux/arch-linux-hardened-rescue.efi ]]; then warn "Rescue UKI olusmadi."; fi
  df -h /efi | sed 's/^/      /'

  local out f unsigned=()
  out=$(SBCTL_UNICODE=0 sbctl verify 2>&1 || true)
  printf '%s\n' "$out" | sed 's/^/      /'
  while read -r f; do
    if [[ -n $f ]]; then unsigned+=("$f"); fi
  done < <(grep -i 'not signed' <<<"$out" | grep -oE '/[^ ]+\.(efi|EFI)' || true)
  for f in "${unsigned[@]}"; do
    sbctl_run sign -s "$f" || warn "$f imzalanamadi"
  done
  if (( ${#unsigned[@]} )); then out=$(SBCTL_UNICODE=0 sbctl verify 2>&1 || true); fi
  if grep -qi 'not signed' <<<"$out"; then
    SIGN_OK=0
    warn "Imzasiz EFI dosyasi var! Secure Boot'u acmadan once kontrol et: sudo sbctl verify"
  else
    SIGN_OK=1
    ok "Tum EFI dosyalari imzali"
  fi
}

c_enroll_sb() {
  SB_ENROLLED=0
  if (( ENROLL_SB == 0 )); then return 0; fi
  say "Secure Boot anahtarlari firmware'e yukleniyor"
  if [[ $(efi_u8 SetupMode) != 1 ]]; then
    warn "Firmware setup mode'da degil; yukleme atlandi (sonra: sudo secureboot-enroll)."
    return 0
  fi
  local help args=(--microsoft)
  help=$(sbctl enroll-keys --help 2>&1 || true)
  if [[ $help == *--ignore-immutable* ]]; then args+=(--ignore-immutable); fi
  if sbctl_run enroll-keys "${args[@]}"; then
    SB_ENROLLED=1
    ok "Anahtarlar yuklendi (kendi anahtarlarin + Microsoft sertifikalari)"
  else
    warn "Anahtarlar yuklenemedi. Acilistan sonra: sudo secureboot-enroll"
  fi
}

c_firewall() {
  say "Guvenlik duvari (firewalld, privsec: drop bolgesi)"
  firewall-offline-cmd --set-default-zone=drop >/dev/null || warn "Varsayilan bolge ayarlanamadi."
  firewall-offline-cmd --zone=drop --add-protocol=ipv6-icmp >/dev/null 2>&1 || true
  firewall-offline-cmd --zone=drop --add-service=dhcpv6-client >/dev/null 2>&1 || true
  if firewall-offline-cmd --lockdown-on >/dev/null 2>&1; then
    ok "firewalld lockdown acik"
  else
    info "firewalld lockdown bu surumde yok (kaldirilmis); atlandi. Ayar degisikligi zaten yonetici parolasi ister."
  fi
  local z
  z=$(firewall-offline-cmd --get-default-zone 2>/dev/null || true)
  if [[ $z == drop ]]; then ok "Varsayilan bolge: drop"; else warn "Varsayilan bolge drop degil: '$z'"; fi
}

c_services() {
  say "Servisler"
  local s
  for s in NetworkManager.service systemd-resolved.service chronyd.service apparmor.service \
           firewalld.service bluetooth.service plasmalogin.service systemd-boot-update.service \
           power-profiles-daemon.service; do
    if systemctl enable "$s" >/dev/null 2>&1; then ok "$s"; else warn "$s etkinlestirilemedi"; fi
  done
  systemctl disable systemd-timesyncd.service >/dev/null 2>&1 || true
  for s in geoclue.service passim.service; do
    systemctl mask "$s" >/dev/null 2>&1 || true
  done
  # secureblue preset'lerinde kapali olan servisler: kuruluysa kapat (bluetooth ve resolved
  # bilerek acik: Bluetooth isteniyor, DNS-over-TLS resolved ile yapiliyor).
  for s in avahi-daemon.service avahi-daemon.socket cups.service cups.socket cups.path \
           cups-browsed.service ModemManager.service sshd.service sshd.socket \
           systemd-homed.service systemd-homed-activate.service sssd.service \
           iscsid.service iscsid.socket rpcbind.service rpcbind.socket nfs-server.service \
           docker.service docker.socket thermald.service low-memory-monitor.service \
           uresourced.service alsa-state.service; do
    if systemctl cat "$s" >/dev/null 2>&1; then
      systemctl disable "$s" >/dev/null 2>&1 || true
    fi
  done
  # nvidia-suspend vb. sadece kart gorunuyorsa: kart yokken askiya almayi bozabilir
  if (( GPU_NVIDIA && HAS_NVIDIA )); then
    for s in nvidia-suspend.service nvidia-hibernate.service nvidia-resume.service; do
      systemctl enable "$s" >/dev/null 2>&1 || warn "$s etkinlestirilemedi"
    done
  fi
}

c_helpers() {
  say "Yardimci komutlar (/usr/local/sbin)"
  install -d /usr/local/sbin

  cat > /usr/local/sbin/secureboot-enroll <<'EOF'
#!/usr/bin/env bash
# Secure Boot anahtarlarini (sbctl) firmware'e yukler. (arch-hardened-install.sh)
set -euo pipefail
GUID=8be4df61-93ca-11d2-aa0d-00e098032b8c
u8() { local f=/sys/firmware/efi/efivars/$1-$GUID; if [[ -r $f ]]; then od -An -t u1 -j4 -N1 "$f" | tr -d ' \n'; else printf '?'; fi; }
if [[ $EUID -ne 0 ]]; then exec sudo "$0" "$@"; fi
if [[ $(u8 SetupMode) != 1 ]]; then
  cat <<'MSG'
Firmware setup mode'da degil, anahtar yuklenemez.
  1) Yeniden baslat, BIOS'a gir (F10).
  2) Secure Boot ayarlarinda "Clear Secure Boot Keys" sec (HP onay kodu isteyebilir).
  3) Arch'i ac ve bu komutu tekrar calistir: sudo secureboot-enroll
MSG
  exit 1
fi
help=$(sbctl enroll-keys --help 2>&1 || true)
args=(--microsoft)
if [[ $help == *--ignore-immutable* ]]; then args+=(--ignore-immutable); fi
# NVIDIA kartinin option ROM'u Microsoft UEFI CA ile imzali. Microsoft sertifikalari
# olmadan dGPU acikken ekran gelmeyebilir; bu yuzden --microsoft.
sbctl enroll-keys "${args[@]}"
SBCTL_UNICODE=0 sbctl verify || true
cat <<'MSG'

Anahtarlar yuklendi. Simdi:
  1) Yeniden baslat, BIOS'ta (F10) Secure Boot'u AC.
  2) BIOS yonetici (administrator) parolasi koy.
  3) Acilinca kontrol et: sudo sbctl status   ->   Secure Boot: Enabled
Sorun olursa: BIOS'ta Secure Boot'u kapat ya da fabrika anahtarlarini geri yukle.
MSG
EOF

  cat > /usr/local/sbin/tpm-pin-enroll <<'EOF'
#!/usr/bin/env bash
# LUKS anahtarini TPM2 + PIN'e baglar (PCR 0+7). Secure Boot acildiktan SONRA calistir.
set -euo pipefail
GUID=8be4df61-93ca-11d2-aa0d-00e098032b8c
u8() { local f=/sys/firmware/efi/efivars/$1-$GUID; if [[ -r $f ]]; then od -An -t u1 -j4 -N1 "$f" | tr -d ' \n'; else printf '?'; fi; }
if [[ $EUID -ne 0 ]]; then exec sudo "$0" "$@"; fi
[[ -e /sys/class/tpm/tpm0 ]] || { echo "TPM bulunamadi."; exit 1; }
[[ $(u8 SecureBoot) == 1 ]] || { echo "Once Secure Boot'u acmalisin (sudo secureboot-enroll)."; exit 1; }
uuid=$(sed -n 's/.*rd\.luks\.name=\([^=]*\)=.*/\1/p' /etc/kernel/cmdline | head -n1)
dev=/dev/disk/by-uuid/$uuid
[[ -b $dev ]] || { echo "LUKS bolumu bulunamadi ($dev)."; exit 1; }
echo "1) KURTARMA ANAHTARI olusturulacak. Ekranda cikani kagida yaz ve sakla."
systemd-cryptenroll --recovery-key "$dev"
echo "2) TPM + PIN kaydi (PCR 0+7). Once mevcut LUKS parolan, sonra yeni PIN sorulacak."
systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=0+7 --tpm2-with-pin=yes "$dev"
if ! grep -q 'rd.luks.options=tpm2-device=auto' /etc/kernel/cmdline; then
  sed -i 's/$/ rd.luks.options=tpm2-device=auto/' /etc/kernel/cmdline
fi
mkinitcpio -P
echo "Tamam. Acilista PIN sorulacak. BIOS guncellemesinden sonra PIN reddedilirse"
echo "LUKS parolanla ac ve bu komutu tekrar calistir."
EOF

  cat > /usr/local/sbin/dns-mode <<'EOF'
#!/usr/bin/env bash
# Kullanim:
#   sudo dns-mode ag     -> gecici olarak bagli agin DNS'ini kullan (giris sayfasi olan Wi-Fi'lar icin)
#   sudo dns-mode quad9  -> Quad9'a (DNS-over-TLS + DNSSEC) geri don
#   dns-mode durum       -> resolvectl status
set -euo pipefail
cmd=${1:-durum}
mapfile -t devs < <(nmcli -t -f DEVICE,STATE device status | awk -F: '$2 ~ /^connected/ && $1 != "lo" {print $1}')
case $cmd in
  ag)
    if [[ $EUID -ne 0 ]]; then exec sudo "$0" "$@"; fi
    for d in "${devs[@]}"; do
      mapfile -t srv < <(nmcli -g IP4.DNS,IP6.DNS device show "$d" | tr '|' '\n' | sed 's/^ *//; s/ *$//' | grep -v '^$' || true)
      if (( ${#srv[@]} == 0 )); then continue; fi
      resolvectl dns "$d" "${srv[@]}"
      resolvectl dnsovertls "$d" no
      resolvectl dnssec "$d" allow-downgrade
      resolvectl domain "$d" '~.'
      resolvectl default-route "$d" yes
      echo "$d: agin DNS'i kullaniliyor (${srv[*]})"
    done
    echo "Giris yaptiktan sonra geri don: sudo dns-mode quad9"
    ;;
  quad9)
    if [[ $EUID -ne 0 ]]; then exec sudo "$0" "$@"; fi
    for d in "${devs[@]}"; do resolvectl revert "$d"; done
    echo "Quad9 (DNS-over-TLS + DNSSEC) aktif."
    ;;
  durum|status) resolvectl status ;;
  *) echo "Kullanim: dns-mode ag | quad9 | durum"; exit 1 ;;
esac
EOF

  cat > /usr/local/sbin/xwayland-toggle <<'EOF'
#!/usr/bin/env bash
# XWayland'i acar/kapatir (secureblue'daki ujust set-xwayland'in karsiligi).
set -euo pipefail
if [[ $EUID -ne 0 ]]; then exec sudo "$0" "$@"; fi
f=/etc/systemd/user/plasma-kwin_wayland.service.d/override.conf
if [[ -f $f ]]; then
  rm -f "$f"
  echo "XWayland ACILDI. Oturumu kapatip tekrar ac."
else
  install -d "$(dirname "$f")"
  printf '[Service]\nExecStart=\nExecStart=/usr/bin/kwin_wayland_wrapper\n' > "$f"
  echo "XWayland KAPATILDI. Oturumu kapatip tekrar ac."
fi
EOF
  cat > /usr/local/sbin/hardened-malloc-toggle <<'EOF'
#!/usr/bin/env bash
# hardened_malloc'u tum sistem icin acar/kapatir (/etc/ld.so.preload). Degisiklik yeni
# baslayan programlarda gecerli olur; tamamen gecmesi icin yeniden baslat.
#   sudo hardened-malloc-toggle ac | kapat      hardened-malloc-toggle durum
set -euo pipefail
f=/etc/ld.so.preload
cmd=${1:-durum}
case $cmd in
  ac|on)
    if [[ $EUID -ne 0 ]]; then exec sudo "$0" "$@"; fi
    [[ -f /usr/lib/libhardened_malloc.so ]] || { echo "hardened_malloc kurulu degil."; exit 1; }
    [[ -f /usr/lib/libno_rlimit_as.so ]] || { echo "no_rlimit_as kurulu degil."; exit 1; }
    printf '/usr/lib/libhardened_malloc.so /usr/lib/libno_rlimit_as.so\n' > "$f"
    chmod 644 "$f"
    echo "hardened_malloc ACIK. Yeniden baslatman onerilir."
    ;;
  kapat|off)
    if [[ $EUID -ne 0 ]]; then exec sudo "$0" "$@"; fi
    rm -f "$f"
    echo "hardened_malloc KAPALI. Yeniden baslatman onerilir."
    ;;
  durum|status)
    if [[ -s $f ]]; then echo "ld.so.preload: $(cat "$f")"; else echo "ld.so.preload yok: hardened_malloc kapali."; fi
    if grep -q libhardened_malloc /proc/self/maps; then echo "Bu kabuk hardened_malloc kullaniyor."; fi
    ;;
  *) echo "Kullanim: hardened-malloc-toggle ac | kapat | durum"; exit 1 ;;
esac
EOF

  cat > /usr/local/sbin/apparmor-mode <<'EOF'
#!/usr/bin/env bash
# apparmor.d profillerinin modunu degistirir.
#   sudo apparmor-mode enforce    engelle (once 'sudo aa-log' ile loglara bak)
#   sudo apparmor-mode complain   sadece kaydet
#   sudo apparmor-mode durum
set -euo pipefail
if [[ $EUID -ne 0 ]]; then exec sudo "$0" "$@"; fi
m=/etc/apparmor/modes
command -v aa-install >/dev/null || { echo "apparmor.d kurulu degil (aa-install yok)."; exit 1; }
case ${1:-durum} in
  enforce|complain)
    if [[ -f $m ]] && grep -q '^default ' "$m"; then
      sed -i "s/^default .*/default $1/" "$m"
    else
      printf 'default %s\n' "$1" >> "$m"
    fi
    aa-install --install "--$1"
    echo "apparmor.d: $1. Sorun olursa: sudo apparmor-mode complain"
    ;;
  durum|status)
    aa-install --status || true
    aa-status 2>/dev/null | grep -E 'profiles are (loaded|in enforce mode|in complain mode)' || true
    ;;
  *) echo "Kullanim: apparmor-mode enforce | complain | durum"; exit 1 ;;
esac
EOF

  # secureblue'nun with-standard-malloc'u; SELinux (runcon) kisimlari cikarildi.
  install -d /usr/local/bin
  cat > /usr/local/bin/with-standard-malloc <<'EOF'
#!/usr/bin/bash -p
# Bir programi hardened_malloc yerine normal bellek ayiricisiyla calistirir:
#   with-standard-malloc <program> [argumanlar]
# Kaynak: secureblue (Apache-2.0), SELinux/runcon kisimlari cikarildi (arch-hardened-install.sh).
set -euo pipefail

unset BASH_ENV LD_PRELOAD
readonly original_path="${PATH:-/usr/local/bin:/usr/bin}"
export PATH='/usr/bin'

usage() {
    echo 'Kullanim: with-standard-malloc PROGRAM [ARGUMANLAR...]'
    echo 'PROGRAM hardened_malloc yerine normal bellek ayiricisiyla calisir.'
    exit
}

case "${1-}" in
'' | --help) usage ;;
--) shift ;;
*) ;;
esac

if [[ ! -f /etc/ld.so.preload ]]; then
    # shellcheck disable=SC2016
    exec env PATH="${original_path}" /usr/bin/bash -p -c 'exec -- "$0" "$@"' "$@"
fi

# root icin sadece mount namespace yeterli.
if [[ "$(id -u)" == 0 ]]; then
    # shellcheck disable=SC2016
    inner_script='
    /usr/bin/mount --bind /dev/null /etc/ld.so.preload && \
    exec /usr/bin/bash -p -c '"'"'exec -- "$0" "$@"'"'"' "$0" "$@"
    '
    exec unshare --mount \
        -- env PATH="${original_path}" /usr/bin/bash -p -c "${inner_script}" "$@"
fi

# Normal kullanici: yeni mount + user namespace; /etc/ld.so.preload'in ustune /dev/null
# baglanir, tum yetkiler birakilir, program calistirilir.
subids=()
if grep -q "^$(id -un):" /etc/subuid 2>/dev/null && [[ -x /usr/bin/newuidmap ]]; then
    subids=(--map-subids)
fi

# shellcheck disable=SC2016
inner_script='
/usr/bin/mount --bind /dev/null /etc/ld.so.preload && \
exec /usr/bin/capsh --iab= --noamb \
    -- -p -c '"'"'exec -- "$0" "$@"'"'"' "$0" "$@"
'

exec unshare \
    --mount --propagation=shared \
    --user --map-current-user "${subids[@]}" --keep-caps \
    -- env PATH="${original_path}" /usr/bin/bash -p -c "${inner_script}" "$@"
EOF
  cat > /usr/local/bin/flatpak-hardened-malloc <<'EOF'
#!/usr/bin/env bash
# Flatpak uygulamalarinda hardened_malloc (secureblue 'harden-flatpak' karsiligi). Kendi kullanicinla calistir.
#   flatpak-hardened-malloc ac [UYGULAMA]       herkes icin ya da tek uygulama icin ac
#   flatpak-hardened-malloc kapat [UYGULAMA]    bozulan bir uygulama icin (ya da herkes icin) kapat
#   flatpak-hardened-malloc durum [UYGULAMA]    ayarlari goster
#   flatpak-hardened-malloc kontrol UYGULAMA    uygulamanin icinde gercekten yuklu mu
set -euo pipefail
lib=/run/host/usr/lib/libhardened_malloc.so
g="${XDG_DATA_HOME:-$HOME/.local/share}/flatpak/overrides/global"
if [[ $EUID -eq 0 ]]; then echo "Bunu kendi kullanicinla calistir (sudo olmadan)."; exit 1; fi
command -v flatpak >/dev/null || { echo "Flatpak kurulu degil."; exit 1; }
cmd=${1:-durum}
app=${2:-}
case $cmd in
  ac|on)
    [[ -f /usr/lib/libhardened_malloc.so ]] || { echo "hardened_malloc kurulu degil."; exit 1; }
    if [[ -n $app ]]; then
      flatpak override --user --filesystem=host-os:ro --env=LD_PRELOAD="$lib" "$app"
    else
      flatpak override --user --filesystem=host-os:ro --env=LD_PRELOAD="$lib"
    fi
    echo "hardened_malloc acildi${app:+ ($app)}. Uygulamayi yeniden baslat."
    ;;
  kapat|off)
    if [[ -n $app ]]; then
      flatpak override --user --unset-env=LD_PRELOAD "$app"
    elif [[ -f $g ]]; then
      sed -i '/^LD_PRELOAD=/d' "$g"
    fi
    echo "hardened_malloc kapatildi${app:+ ($app)}. Uygulamayi yeniden baslat."
    ;;
  durum|status)
    if [[ -n $app ]]; then flatpak override --user --show "$app"; else flatpak override --user --show; fi
    ;;
  kontrol|check)
    [[ -n $app ]] || { echo "Kullanim: flatpak-hardened-malloc kontrol UYGULAMA"; exit 1; }
    if flatpak run --command=sh "$app" -c 'grep -q libhardened_malloc /proc/self/maps'; then
      echo "$app: hardened_malloc YUKLU"
    else
      echo "$app: hardened_malloc yuklu DEGIL (runtime eski olabilir ya da kapatilmis)"
    fi
    ;;
  *) echo "Kullanim: flatpak-hardened-malloc ac|kapat|durum [UYGULAMA] | kontrol UYGULAMA"; exit 1 ;;
esac
EOF
  chmod 755 /usr/local/sbin/secureboot-enroll /usr/local/sbin/tpm-pin-enroll /usr/local/sbin/dns-mode \
    /usr/local/sbin/xwayland-toggle /usr/local/sbin/hardened-malloc-toggle /usr/local/sbin/apparmor-mode \
    /usr/local/bin/with-standard-malloc /usr/local/bin/flatpak-hardened-malloc
  ok "secureboot-enroll, tpm-pin-enroll, dns-mode, xwayland-toggle, hardened-malloc-toggle, apparmor-mode, with-standard-malloc, flatpak-hardened-malloc"
}

HM_PRELOAD="/usr/lib/libhardened_malloc.so /usr/lib/libno_rlimit_as.so"

hm_try() {  # $1 LD_PRELOAD (bos = yok), $2 kabuk komutu
  local envs=(QT_QPA_PLATFORM=offscreen)
  if [[ -n $1 ]]; then envs+=("LD_PRELOAD=$1"); fi
  env "${envs[@]}" timeout 60 bash -c "$2" >/dev/null 2>&1 </dev/null
}

c_hmalloc_enable() {
  if (( USE_HMALLOC == 0 )); then return 0; fi
  say "hardened_malloc etkinlestiriliyor"
  local f
  for f in $HM_PRELOAD; do
    if [[ ! -f $f ]]; then warn "$f yok; hardened_malloc acilmadi."; return 0; fi
  done
  # Once normal, sonra hardened_malloc ile calistir: normalde calisip onunla bozulan varsa acma.
  local tests=(
    'true' 'bash -c :' 'pacman -V' 'systemctl --version' '/usr/lib/systemd/systemd --version'
    'NetworkManager --version' 'cryptsetup --version' 'apparmor_parser --version' 'sudo -V'
    'python3 -c pass' 'gpg --version' 'kwin_wayland --version' 'plasmashell --version'
    'konsole --version' 'dolphin --version' 'kate --version'
    'ulimit -v 4000000; true'
  )
  local t first bad=() n=0
  for t in "${tests[@]}"; do
    first=${t%% *}
    if [[ $first != ulimit ]] && ! command -v "$first" >/dev/null 2>&1; then continue; fi
    if ! hm_try "" "$t"; then continue; fi
    n=$((n + 1))
    if ! hm_try "$HM_PRELOAD" "$t"; then bad+=("$t"); fi
  done
  if (( ${#bad[@]} )); then
    warn "hardened_malloc ile calismayan program(lar): ${bad[*]}. ACILMADI; denemek icin: sudo hardened-malloc-toggle ac"
    return 0
  fi
  printf '%s\n' "$HM_PRELOAD" > /etc/ld.so.preload
  chmod 644 /etc/ld.so.preload
  # Rescue (guvenli mod) acilisinda hardened_malloc=off parametresi varsa ld.so.preload'i gizle
  local unit
  unit=$(systemd-escape -p --suffix=mount /etc/ld.so.preload)
  cat > "/etc/systemd/system/$unit" <<'EOF'
# arch-hardened-install.sh: cekirdek parametresi hardened_malloc=off ise (rescue UKI)
# /etc/ld.so.preload'in ustune bos dosya baglanir, hardened_malloc devre disi kalir.
[Unit]
Description=Disable hardened_malloc preload (hardened_malloc=off)
DefaultDependencies=no
ConditionKernelCommandLine=hardened_malloc=off
ConditionPathExists=/etc/ld.so.preload
Before=local-fs.target

[Mount]
What=/dev/null
Where=/etc/ld.so.preload
Type=none
Options=bind

[Install]
WantedBy=local-fs.target
EOF
  systemctl enable "$unit" >/dev/null 2>&1 || warn "$unit etkinlestirilemedi"
  HM_OK=1
  ok "hardened_malloc acik ($n program test edildi)"
}

readonly FLATPAK_HM_LIB=/run/host/usr/lib/libhardened_malloc.so

flatpak_override_file() {  # $1 dosya: genel Flatpak ayari ('flatpak override --user' ile ayni bicim)
  local f=$1
  {
    if (( HM_OK )); then
      printf '[Context]\nfilesystems=host-os:ro;\n\n'
    fi
    printf '[Environment]\n'
    if (( HM_OK )); then printf 'LD_PRELOAD=%s\n' "$FLATPAK_HM_LIB"; fi
    printf 'ELECTRON_OZONE_PLATFORM_HINT=auto\n'
  } > "$f"
  chmod 644 "$f"
}

c_flatpak() {
  say "Flatpak ayari (secureblue 'harden-flatpak' karsiligi)"
  # Flatpak kurulu olmasa da hazirlanir; sonradan kurulursa uygulanir.
  # host-os:ro = uygulama ana sistemin /usr'ini salt okunur gorur (hardened_malloc orada).
  # ELECTRON_OZONE_PLATFORM_HINT=auto = Electron uygulamalari Wayland kullanir (XWayland kapali).
  local u d
  for u in "$NEW_USER" "$ADMIN_USER"; do
    if [[ $u == "$ADMIN_USER" ]] && (( CREATE_ADMIN == 0 )); then continue; fi
    d=/home/$u/.local/share/flatpak/overrides
    runuser -u "$u" -- mkdir -p "$d"
    flatpak_override_file "$d/global"
    chown "$u:$u" "$d/global"
  done
  install -d /etc/skel/.local/share/flatpak/overrides
  flatpak_override_file /etc/skel/.local/share/flatpak/overrides/global
  if (( HM_OK )); then
    ok "Flatpak uygulamalarinda hardened_malloc acik (ayar: ~/.local/share/flatpak/overrides/global)"
  else
    info "hardened_malloc acik olmadigi icin Flatpak ayarina eklenmedi (sonra: flatpak-hardened-malloc ac)"
  fi

  if (( INSTALL_FLATPAK == 0 )); then return 0; fi
  # Ilk giriste (secureblue gibi, kullanici duzeyinde): Flathub sadece dogrulanmis + Bazaar
  install -d /usr/local/libexec /etc/systemd/user
  cat > /usr/local/libexec/arch-flatpak-setup <<'EOF'
#!/bin/bash
# Ilk giriste bir kez: Flathub (sadece dogrulanmis uygulamalar) + Bazaar, kullanici kurulumu.
# Basarisiz olursa (internet yoksa) systemd tekrar dener.
set -euo pipefail
stamp="${XDG_CONFIG_HOME:-$HOME/.config}/arch-flatpak-setup.stamp"
command -v flatpak >/dev/null || exit 0
note() { if command -v notify-send >/dev/null; then notify-send -a Flatpak -i system-software-install "$1" || true; fi; }
note "Flathub ve Bazaar kuruluyor, lutfen bekle..."
flatpak remote-add --user --if-not-exists --subset=verified flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak install --user -y --noninteractive flathub io.github.kolunmi.Bazaar
mkdir -p "$(dirname "$stamp")"
touch "$stamp"
note "Flatpak hazir: uygulamalari Bazaar ile kurabilirsin."
EOF
  chmod 755 /usr/local/libexec/arch-flatpak-setup
  cat > /etc/systemd/user/arch-flatpak-setup.service <<'EOF'
# arch-hardened-install.sh (secureblue-flatpak-setup.service karsiligi)
[Unit]
Description=Flathub (sadece dogrulanmis) ve Bazaar kurulumu (ilk giris)
ConditionUser=!@system
ConditionPathExists=!%E/arch-flatpak-setup.stamp

[Service]
Type=oneshot
ExecStart=/usr/local/libexec/arch-flatpak-setup
Restart=on-failure
RestartSec=30s
RestartMaxDelaySec=1800s
RestartSteps=10
EOF
  cat > /etc/systemd/user/arch-flatpak-setup.timer <<'EOF'
[Unit]
Description=Flathub ve Bazaar kurulumu (ilk giris)
ConditionUser=!@system

[Timer]
OnStartupSec=5s

[Install]
WantedBy=timers.target
EOF
  systemctl --global enable arch-flatpak-setup.timer >/dev/null 2>&1 || warn "arch-flatpak-setup.timer etkinlestirilemedi"
  ok "Ilk giriste Flathub (sadece dogrulanmis) ve Bazaar kurulacak"
}

c_cleanup_build() {
  rm -f "$SUDO_TMP"
  if (( AAD_OK )); then write_aa_modes yes; fi
  local p orphans=() rm_list=()
  if (( ${#BUILD_INSTALLED[@]} )); then
    mapfile -t orphans < <(pacman -Qdtq 2>/dev/null || true)
    for p in "${BUILD_INSTALLED[@]}"; do
      if in_list "$p" "${orphans[@]}"; then rm_list+=("$p"); fi
    done
    if (( ${#rm_list[@]} )); then pacman -Rns --noconfirm "${rm_list[@]}" >/dev/null 2>&1 || true; fi
  fi
  rm -rf "$BUILD_ROOT"
}

c_notes() {
  local n=/home/$NEW_USER/KURULUM-NOTLARI.txt k=0
  sec() { k=$((k + 1)); printf '\n%d) %s\n' "$k" "$1"; }
  {
    printf 'ARCH SERTLESTIRILMIS KURULUM - NOTLAR (%s)\n' "$(date '+%F')"
    printf '==========================================================\n'
    printf 'Ekran karti: %s\n' "$(gpu_summary)"
    printf 'Secure Boot anahtarlari yuklendi=%s, tum EFI dosyalari imzali=%s\n' \
      "$(yesno "$SB_ENROLLED")" "$(yesno "$SIGN_OK")"
    printf 'hardened_malloc acik=%s, apparmor.d kurulu=%s' "$(yesno "$HM_OK")" "$(yesno "$AAD_OK")"
    if (( GPU_NVIDIA )); then printf ', NVIDIA modulu derlendi=%s' "$(yesno "$DKMS_OK")"; fi
    printf '\n'

    sec "ILK ACILISTA KONTROL (Konsole)"
    cat <<'EOF'
   sudo sbctl status                 Secure Boot durumu
   sudo aa-status | head -3          AppArmor yuklu mu
   hardened-malloc-toggle durum      hardened_malloc acik mi
   umask                             0077 olmali
   sudo chronyc -N authdata          NTS sutunlari dolu olmali (guvenli saat)
   resolvectl status                 DNS: Quad9, DNSOverTLS, DNSSEC
   zramctl                           zram swap
   sudo firewall-cmd --get-default-zone   drop olmali
EOF
    if (( CREATE_ADMIN )); then
      sec "YONETICI HESABI ($ADMIN_USER)"
      cat <<EOF
   '$NEW_USER' wheel grubunda degil, sudo yapamaz. Yonetici isleri icin:
     su - $ADMIN_USER          (sonra sudo ...; en guvenlisi ayri TTY: Ctrl+Alt+F3)
   KDE yetki sorarsa $ADMIN_USER parolasini gir.
   AUR paketleri (yay) $ADMIN_USER hesabiyla kurulur/guncellenir.
EOF
    fi
    sec "SECURE BOOT (anahtarlar yuklenmediyse)"
    cat <<'EOF'
   a) Yeniden baslat, BIOS (F10) > Secure Boot > "Clear Secure Boot Keys"
   b) Arch'i ac:  sudo secureboot-enroll
   c) Yeniden baslat, BIOS'ta Secure Boot'u AC ve BIOS yonetici parolasi koy.
   Microsoft sertifikalari bilerek ekleniyor: harici ekran kartlarinin option ROM'u
   bunlarla imzali; eklenmezse kart acikken ekran gelmeyebilir.
EOF
    sec "TPM + PIN (istege bagli, Secure Boot acildiktan SONRA)"
    cat <<'EOF'
   sudo tpm-pin-enroll
   Once kurtarma anahtari uretir. BIOS guncellemesinden sonra PIN reddedilirse
   LUKS parolanla ac ve komutu tekrar calistir.
EOF
    sec "SISTEM ACILMAZSA"
    cat <<'EOF'
   Acilis menusunde "Arch Linux (rescue)" sec (menu 3 saniye gorunur, ok tuslari).
   Rescue = guvenli mod: sertlestirme parametreleri yok, AppArmor ve hardened_malloc kapali.
   Sonra sorunlu parametreyi sil:
     sudo nano /etc/kernel/cmdline
     sudo mkinitcpio -P
   Ilk supheliler: (deneysel acildiysa) amd_iommu=force_isolation, efi=disable_early_pci_dma,
   mem_encrypt=on, oops=panic; sonra slab_debug=FZ, pti=on.
   apparmor.d bir servisi bozduysa: sudo apparmor-mode complain (ya da aa-install --uninstall)
   hardened_malloc bir seyi bozduysa: sudo hardened-malloc-toggle kapat
EOF
    if (( GPU_NVIDIA )); then
      sec "NVIDIA (nvidia-open-dkms)"
      cat <<'EOF'
   - nvidia-open, Turing (GTX 16 / RTX 20) ve sonrasini destekler.
   - Kart BIOS'ta kapaliysa, acinca (hibrit mod):
       nvidia-smi                  kart gorunuyor mu
       prime-run <program>         programi NVIDIA ile calistir (hibritte)
       sudo systemctl enable nvidia-suspend.service nvidia-hibernate.service nvidia-resume.service
   - Cekirdek guncellemelerinde modul yeniden derlenir. Kontrol: sudo dkms status
EOF
    fi
    if (( USE_HMALLOC )); then
      sec "HARDENED_MALLOC"
      cat <<'EOF'
   Tum programlar icin acik (/etc/ld.so.preload). Bir program cokerse:
     with-standard-malloc <program>       o programi normal ayiriciyla calistir
     sudo hardened-malloc-toggle kapat    tamamen kapat (ac: ... ac)
   Steam/Wine gibi 32-bit programlar "cannot be preloaded" uyarisi yazar: zararsiz.
EOF
    fi
    if (( USE_AAD )); then
      sec "APPARMOR.D (complain modu: engellemez, sadece kaydeder)"
      cat <<'EOF'
   sudo apparmor-mode durum       profil durumu
   sudo aa-log                    ihlal kayitlari
   Bir-iki hafta normal kullanip aa-log'da kritik bir sey yoksa:
     sudo apparmor-mode enforce   engelleme moduna gec
   Sorun cikarsa: sudo apparmor-mode complain
   Not: giris ekrani (Plasma Login Manager) apparmor.d'nin destekledikleri arasinda degil.
EOF
    fi
    sec "FLATPAK"
    if (( INSTALL_FLATPAK )); then
      cat <<'EOF'
   Ilk giriste Flathub (sadece dogrulanmis uygulamalar) ve Bazaar (uygulama magazasi) kurulur;
   bitince bildirim gelir. Internet yoksa arka planda tekrar dener.
EOF
    else
      cat <<'EOF'
   Flatpak kurulmadi. Istersen:
     sudo pacman -S flatpak flatpak-kcm
     flatpak remote-add --user --if-not-exists --subset=verified flathub https://dl.flathub.org/repo/flathub.flatpakrepo
     flatpak install --user flathub io.github.kolunmi.Bazaar
EOF
    fi
    cat <<'EOF'
   hardened_malloc Flatpak uygulamalarinda da acik (secureblue gibi; ayar onceden hazir):
     flatpak-hardened-malloc kontrol <uygulama-id>   uygulamada yuklu mu
     flatpak-hardened-malloc kapat <uygulama-id>     bozulan bir uygulama icin kapat
   Uygulamanin runtime'i ana sistemden eskiyse kutuphane yuklenmez: uygulama yine calisir,
   sadece uyari yazar ve korumasiz kalir.
   Izinler: Sistem Ayarlari > Flatpak izinleri.
   Dogrulanmamis uygulamalari da gormek icin: flatpak remote-modify --user --subset= flathub
   (geri: flatpak remote-modify --user --subset=verified flathub)
EOF
    sec "AUR (yay)"
    cat <<'EOF'
   hardened_malloc ve apparmor.d AUR'dan bu bilgisayarda derlendi; guncellemek icin:
     yay -Syu         (yay degisiklikleri gosterir; PKGBUILD farklarini okumadan onaylama)
   Kurulumda derlenemediyse sonradan:
     yay -S hardened_malloc apparmor.d && sudo hardened-malloc-toggle ac
EOF
    sec "GIRIS SAYFASI OLAN WI-FI (kafe, otel, bazi kampus aglari)"
    cat <<'EOF'
   sudo dns-mode ag       gecici olarak agin DNS'i (giris yap)
   sudo dns-mode quad9    Quad9'a geri don
EOF
    sec "XWAYLAND (X11 uygulamalari)"
    printf '   sudo xwayland-toggle   ac/kapat, sonra oturumu kapatip ac\n'
    sec "SONRADAN DEGISTIRMEK ISTERSEN"
    printf '   - 32-bit (Steam/Wine): /etc/kernel/cmdline'"'"'dan ia32_emulation=0'"'"'i sil,\n'
    printf '     /etc/pacman.conf'"'"'ta [multilib]'"'"'i ac, sudo pacman -Syu %s,\n' "${PKGS_32BIT[*]}"
    printf '     sudo mkinitcpio -P, XWayland'"'"'i ac.\n'
    cat <<'EOF'
   - ptrace (gdb/strace): /etc/sysctl.d/99-zz-local.conf 2 = sadece root (sudo gdb / sudo strace)
   - Kapali cekirdek modulleri: /etc/modprobe.d/60-secureblue-blacklist.conf
     (acmak icin satirin basina # koy, yeniden baslat)
   - Hatali parola kilidi (50 deneme, 24 saat): su ile root olup  faillock --user <ad> --reset
   - NetworkManager sandbox'i ag sorunu cikarirsa:
       sudo rm /etc/systemd/system/NetworkManager.service.d/40-sandbox.conf
       sudo systemctl daemon-reload && sudo systemctl restart NetworkManager
   - Dolphin kucuk resimleri kapali: /etc/xdg/dolphinrc
   - KDE "Get New Stuff" kapali: /etc/xdg/kdeglobals
EOF
    sec "DIGER"
    cat <<'EOF'
   - Tarayici kurulmadi; istedigini kur (ornek: sudo pacman -S firefox).
   - Bilgisayar ping'e cevap vermez (secureblue sysctl: icmp_echo_ignore_all).
   - pti=on ve slab_debug=FZ guvenlik icin biraz performans harcar (secureblue varsayilani).
   - umask 077 yuzunden sudo ile /etc altinda olusturdugun YENI dosyalari sadece
     root okuyabilir. Bir servis okuyamazsa: sudo chmod 644 <dosya>
   - Firmware guncelleme: fwupdmgr refresh && fwupdmgr update
   - Kurulum logu: /var/log/arch-install.log
EOF
  } > "$n"
  chown "$NEW_USER:$NEW_USER" "$n"
  chmod 600 "$n"
  cp "$n" /root/KURULUM-NOTLARI.txt
  if (( CREATE_ADMIN )); then
    install -m 600 -o "$ADMIN_USER" -g "$ADMIN_USER" "$n" "/home/$ADMIN_USER/KURULUM-NOTLARI.txt"
  fi
}

c_write_result() {
  {
    printf 'SB_ENROLLED=%q\n' "$SB_ENROLLED"
    printf 'DKMS_OK=%q\n' "$DKMS_OK"
    printf 'SIGN_OK=%q\n' "$SIGN_OK"
    printf 'HM_OK=%q\n' "$HM_OK"
    printf 'AAD_OK=%q\n' "$AAD_OK"
  } > "$RESULT_IN_TARGET"
}

main_chroot() {
  STAGE=chroot
  WARN_FILE=/root/$WARN_NAME
  [[ -r $ENV_IN_TARGET ]] || die "$ENV_IN_TARGET bulunamadi."
  # shellcheck source=/dev/null
  source "$ENV_IN_TARGET"
  build_pkg_list
  c_base_config
  c_user
  c_pacman_conf
  c_initramfs_config
  c_sysctl
  c_modprobe
  c_system_hardening
  c_network
  c_kde_secureblue
  c_multilib
  c_build_tools
  c_hardened_malloc
  c_apparmor_d
  c_nvidia
  c_secureboot_sign
  c_bootloader
  c_build_ukis
  c_enroll_sb
  c_firewall
  c_services
  c_helpers
  c_hmalloc_enable
  c_flatpak
  c_cleanup_build
  c_notes
  c_write_result
  ok "chroot asamasi tamam"
}

# =============================================================================
main() {
  case "${1:-}" in
    "") MODE=install ;;
    --dry-run) MODE=dry ;;
    --resume) MODE=resume ;;
    --chroot-stage) MODE=chroot ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 1 ;;
  esac
  need_root
  if [[ $MODE == chroot ]]; then
    main_chroot
  else
    main_live
  fi
}

main "$@"
