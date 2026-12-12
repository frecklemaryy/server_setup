#!/usr/bin/env bash
set -euo pipefail

env_params_ready() {
  [[ -n "${NEW_USER:-}" && -n "${NEW_USER_PASSWORD:-}" && -n "${HOST_LOCATION:-}" && -n "${SSH_AUTH_KEY:-}" && -n "${SSH_PASSPHRASE:-}" && -n "${ALLOWED_IP:-}" && -n "${MASTERVPS_SYNC_KEY:-}" ]]
}

if [[ -f .env && -r .env ]]; then
  source .env
fi

if ! env_params_ready; then
  if [[ -f /tmp/.server_setup_env ]]; then
    cp /tmp/.server_setup_env /root/server_setup/.env && rm /tmp/.server_setup_env
    source .env
  fi
fi

if env_params_ready; then
  echo ""
  echo "Загружены параметры из .env"
  echo ""
  echo "NEW_USER: $NEW_USER"
  echo "HOST_LOCATION: $HOST_LOCATION"
  echo "SSH_AUTH_KEY: $SSH_AUTH_KEY"
  echo "SSH_PASSPHRASE: $SSH_PASSPHRASE"
  echo "ALLOWED_IP: $ALLOWED_IP"
  echo "MASTERVPS_SYNC_KEY: $MASTERVPS_SYNC_KEY"
  echo ""

else
  echo ""
  echo "Переменные среды не загружены: NEW_USER or NEW_USER_PASSWORD or HOST_LOCATION or SSH_AUTH_KEY or SSH_PASSPHRASE or ALLOWED_IP or MASTERVPS_SYNC_KEY is NULL"
  echo "Отредактируйте файл: .env"
  echo "Подробнее: см README.md или cat env_markup"
  echo ""
  exit 1

fi

# Обновление пакетов. На новом VPS ничего не спрашивать и оставлять уже стоящие конфиги.
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a
export APT_LISTCHANGES_FRONTEND=none
export UCF_FORCE_CONFFOLD=1
apt update && apt upgrade -y \
  -o Dpkg::Options::="--force-confdef" \
  -o Dpkg::Options::="--force-confold" && apt autoremove -y
apt install file vim ufw cron git socat nginx vnstat iftop -y \
  -o Dpkg::Options::="--force-confdef" \
  -o Dpkg::Options::="--force-confold"

# Автозагрузка Crontab
( crontab -l 2>/dev/null | sed '/^# MYJOBS-BEGIN$/,/^# MYJOBS-END$/d' || true
  cat <<'CRON'
# MYJOBS-BEGIN
0 0,12 * * * reboot
59 23 * * * truncate -s 0 /var/log/syslog && rm /var/log/*.gz && rm /var/log/*.1
59 23 * * * journalctl --vacuum-time=1d
# MYJOBS-END
CRON
) | crontab -

# Настройка hostname
hostnamectl set-hostname ${HOST_LOCATION}

# Настройка timezone
timedatectl set-timezone "Europe/Moscow"

# Настройка journalctl
journalctl --vacuum-time=1d

echo "Регистрация нового пользователя"
cp -a /etc/passwd "/etc/passwd.bak.$(date +%Y%m%d)"
useradd -m -s /bin/bash -c "${HOST_LOCATION}" -G sudo "${NEW_USER}"
printf '%s:%s\n' "${NEW_USER}" "${NEW_USER_PASSWORD}" | chpasswd
unset NEW_USER_PASSWORD
rm -f .env
usermod -s /usr/sbin/nologin root
echo "Пользователь ${NEW_USER} создан."
echo ""
echo "Профили пользователей: root, ${NEW_USER} на vps в /etc/passwd:"
getent passwd "${NEW_USER}"
id "${NEW_USER}"
getent passwd root

# Выбор редактора: VIM
new_user_bashrc="/home/${NEW_USER}/.bashrc"
echo "export EDITOR=vim" >> $new_user_bashrc && echo "export VISUAL=vim" >> $new_user_bashrc

# Копирование monitoring/ -> /home/{NEW_USER}/
cp -r monitoring/ /home/${NEW_USER}/
chown -R ${NEW_USER}:${NEW_USER} /home/${NEW_USER}/monitoring

# vnstat для съёма статуса с master vps: /home/USER/monitoring/vnstat.txt
systemctl enable --now vnstat
vnstat_file="/home/${NEW_USER}/monitoring/vnstat.txt"
vnstat_report="/home/${NEW_USER}/monitoring/vnstat_report.sh"
"$vnstat_report" "$vnstat_file" || true
if [[ -f "$vnstat_file" ]]; then
  chown "${NEW_USER}:${NEW_USER}" "$vnstat_file"
fi
(
  crontab -l 2>/dev/null | sed '/^# VNSTAT-BEGIN$/,/^# VNSTAT-END$/d' || true
  cat <<CRON
# VNSTAT-BEGIN
55 * * * * ${vnstat_report} ${vnstat_file} && chown ${NEW_USER}:${NEW_USER} ${vnstat_file}
# VNSTAT-END
CRON
) | crontab -

# Настройка ssh
cp -a "/etc/ssh/sshd_config" "/etc/ssh/sshd_config.bak.$(date +%Y%m%d)"
cp "data/sshd_config" "/etc/ssh/sshd_config"
# Локаль клиента (macOS шлёт UTF-8 или en_US.UTF-8) не принимать. На сервере оставить C.UTF-8.
printf 'LANG=C.UTF-8\n' > /etc/default/locale
for sshd_conf in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf; do
  [[ -f "$sshd_conf" ]] || continue
  sed -i 's/^[[:space:]]*AcceptEnv/#AcceptEnv/' "$sshd_conf"
done
systemctl restart ssh
echo "auth required pam_listfile.so onerr=succeed item=user sense=deny file=/etc/ssh/deniedusers" >> /etc/pam.d/login
echo "root" > "/etc/ssh/deniedusers" && chmod 600 "/etc/ssh/deniedusers"

# Настройка ufw: для каждого IP из ALLOWED_IP разрешены все порты
for allowed_ip in $ALLOWED_IP; do
  ufw allow from "$allowed_ip" comment "from Server_Setup ALLOWED_IP"
done
ufw --force enable

# Настройка sysctl
if [[ -f /etc/sysctl.conf ]]; then
  cp "/etc/sysctl.conf" "/etc/sysctl.conf.back.$(date +%Y%m%d%H%M%S)"
fi
cp "data/sysctl.conf" "/etc/sysctl.conf"
echo "sudo sysctl -p:"
echo ""
sysctl -p

# Выбор редактора по умолчанию: /usr/bin/vim.basic, без интерактивного меню
update-alternatives --set editor /usr/bin/vim.basic

# Настройка SSH_AUTH_KEY пользователя NEW_USER
new_user_ssh="/home/${NEW_USER}/.ssh"
mkdir -p $new_user_ssh
chown -R ${NEW_USER}:${NEW_USER} $new_user_ssh
chmod 700 $new_user_ssh
echo "${SSH_AUTH_KEY}" > "${new_user_ssh}/authorized_keys"
echo "${MASTERVPS_SYNC_KEY}" >> "${new_user_ssh}/authorized_keys"
chmod 600 "${new_user_ssh}/authorized_keys"

# Настройка доступа к github.com
echo "Настройка доступа к github.com."
echo "Регистрация id_ed25519.pub"
echo ""
rm -f "${new_user_ssh}/id_ed25519" "${new_user_ssh}/id_ed25519.pub"
ssh-keygen -t ed25519 -N "${SSH_PASSPHRASE}" -C "${HOST_LOCATION}" -f "${new_user_ssh}/id_ed25519"
chmod 700 $new_user_ssh && chmod 600 "${new_user_ssh}/id_ed25519" && chmod 644 "${new_user_ssh}/id_ed25519.pub"
chown -R ${NEW_USER}:${NEW_USER} /home/${NEW_USER}/.ssh

echo ""
echo "Вставьте этот SSH-ключ в https://github.com/settings/keys"
echo "cat ${new_user_ssh}/id_ed25519.pub:"
cat "${new_user_ssh}/id_ed25519.pub"
echo ""
echo "cat /etc/ssh/sshd_config"
cat /etc/ssh/sshd_config
echo ""
echo "ufw status"
ufw status
echo ""

# Переключение пользователя на NEW_USER
echo "Протестируйте шелл пользователя USER:${NEW_USER} и запуск основных программ

su ${NEW_USER}
cd ~
sudo ls

ssh -T git@github.com

Затем, перезагрузите систему:
sudo reboot
"

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
rm -f /tmp/.server_setup_env "${project_dir}/.server_setup_env"
