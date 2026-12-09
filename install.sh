#!/bin/bash
# chmod +x install.sh

# Check for sudo permissions
if [ $EUID != 0 ]; then
    echo "Launch the script as sudo"
    sudo "$0" "$@"
    exit $?
fi

echo "-----------------------------------------"

# Extract argument passed to the script
# $1 is the installation path
INSTALLATION_PATH="$1"
echo "Installation path: $INSTALLATION_PATH"

# Get install.sh parent directory
SOURCE="${BASH_SOURCE:-0}"
while [ -h "$SOURCE" ]; do
    DIR="$( cd -P "$( dirname "$SOURCE" )" >/dev/null 2>&1 && pwd )"
    SOURCE="$(readlink "$SOURCE")"
    [[ $SOURCE != /* ]] && SOURCE="$DIR/$SOURCE"
done
DIR="$( cd -P "$( dirname "$SOURCE" )" >/dev/null 2>&1 && pwd )"

# Append to config file /boot/config.txt
CONFIG_FILE="/boot/firmware/config.txt"
echo -e "\n# Deactivate the activity LED\ndtparam=act_led_trigger=none" >> $CONFIG_FILE
echo -e "dtparam=act_led_activelow=on" >> $CONFIG_FILE
echo -e "# Set CPU speed to 600MHz - fixes unstable WiFi issue" >> $CONFIG_FILE
echo -e "arm_freq=600" >> $CONFIG_FILE

# I'm not sure about the config path, so let also modify the legacy one.
CONFIG_FILE="/boot/config.txt"
echo -e "\n# Deactivate the activity LED\ndtparam=act_led_trigger=none" >> $CONFIG_FILE
echo -e "dtparam=act_led_activelow=on" >> $CONFIG_FILE
echo -e "# Set CPU speed to 600MHz - fixes unstable WiFi issue" >> $CONFIG_FILE
echo -e "arm_freq=600" >> $CONFIG_FILE

# Copy to installation path
mkdir -p $INSTALLATION_PATH/NaturewatchCameraServer >/dev/null 2>&1
cp -r $DIR $INSTALLATION_PATH >/dev/null 2>&1

# Keep every package operation in this image build non-interactive, including
# dependency installs and autoremove (not only upgrade/dist-upgrade).
export DEBIAN_FRONTEND=noninteractive
export APT_LISTCHANGES_FRONTEND=none
# ucf handles some package configuration prompts (including initramfs.conf)
# independently of dpkg, so dpkg's --force-confold option does not cover it.
export UCF_FORCE_CONFFOLD=1
apt_get() {
    apt-get -o Dpkg::Options::="--force-confdef" \
        -o Dpkg::Options::="--force-confold" "$@"
}

apt_get clean
apt_get update
apt_get -y -o APT::Get::List-Cleanup=0 upgrade
apt_get -y -o APT::Get::List-Cleanup=0 dist-upgrade

# Finish any packages interrupted by a previous failed installation. Do not
# ignore dpkg errors: failing here is safer than producing a broken image.
dpkg --configure -a --force-confdef --force-confold
apt_get -y -f install

# Install extra packages (with specific versions) to avoid breaking the system:
apt_get install -y python3-picamera2 --no-install-recommends
apt_get install -y git python3-pip python3-venv python3-libcamera libcap-dev ffmpeg python3-flask python3-numpy python3-opencv python3-kms++

# Setup a venv
python3 -m venv --system-site-packages "${INSTALLATION_PATH}/NaturewatchCameraServer/.venv"

# Remove unnecessary packages
apt_get autoremove -y

pushd "$INSTALLATION_PATH"
pushd NaturewatchCameraServer

# Install python dependencies
"${INSTALLATION_PATH}/NaturewatchCameraServer/.venv/bin/pip" install -r requirements.txt

echo "Adding services"
IS_LIVE_SYSTEMD=false
if [ -d /run/systemd/system ] && ! { command -v ischroot >/dev/null 2>&1 && ischroot; }; then
    IS_LIVE_SYSTEMD=true
fi

if [ "$IS_LIVE_SYSTEMD" = true ]; then
    # Allows to reinstall the service on a live system
    systemctl stop python.naturewatch.service >/dev/null 2>&1 || true
    systemctl stop wifisetup.service >/dev/null 2>&1 || true
fi

# Copy service files to /etc/systemd/system and replace ${path} with the installation path root
TEMPLATES="${DIR}/helpers"
sed -e "s|\${path}|${INSTALLATION_PATH}|g" "${TEMPLATES}/python.naturewatch.service" > "/etc/systemd/system/python.naturewatch.service"
sed -e "s|\${path}|${INSTALLATION_PATH}|g" "${TEMPLATES}/wifisetup.service" > "/etc/systemd/system/wifisetup.service"

popd
popd

echo "Enabling and starting services"
chmod 644 /etc/systemd/system/python.naturewatch.service
chmod 644 /etc/systemd/system/wifisetup.service
systemctl enable python.naturewatch.service
systemctl enable wifisetup.service
if [ "$IS_LIVE_SYSTEMD" = true ]; then
    systemctl daemon-reload
    systemctl start python.naturewatch.service
    systemctl start wifisetup.service
fi

# Add Watchdog script to crontab
(crontab -l 2>/dev/null; echo "# Start watchdog script at boot time") | crontab -
(crontab -l 2>/dev/null; echo "@reboot ${TEMPLATES}/watchdog.sh > /dev/null 2>&1") | crontab -
