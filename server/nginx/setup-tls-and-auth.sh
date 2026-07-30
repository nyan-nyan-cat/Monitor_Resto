#!/usr/bin/env bash
# Генерирует самоподписанный TLS-сертификат и .htpasswd для Basic Auth
# на push-эндпоинты (/api/v1/write и /loki/api/v1/push).
#
# Использование:
#   ./setup-tls-and-auth.sh <IP_или_домен_сервера> <alloy_username> <alloy_password>
#
# Если у вас есть реальный домен и вы предпочитаете Let's Encrypt -
# просто положите свои fullchain.pem/privkey.pem в ./certs/ вместо
# самоподписанного сертификата (например, через certbot) и пропустите
# генерацию сертификата ниже.

set -euo pipefail

SERVER_ADDR="${1:?Укажите IP или домен сервера первым аргументом}"
ALLOY_USER="${2:?Укажите имя пользователя для push-авторизации вторым аргументом}"
ALLOY_PASS="${3:?Укажите пароль для push-авторизации третьим аргументом}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CERTS_DIR="$SCRIPT_DIR/certs"
AUTH_DIR="$SCRIPT_DIR/auth"
mkdir -p "$CERTS_DIR" "$AUTH_DIR"

echo "[1/2] Генерация самоподписанного TLS-сертификата для $SERVER_ADDR ..."
openssl req -x509 -nodes -days 3650 \
  -newkey rsa:2048 \
  -keyout "$CERTS_DIR/privkey.pem" \
  -out "$CERTS_DIR/fullchain.pem" \
  -subj "/CN=$SERVER_ADDR" \
  -addext "subjectAltName=DNS:$SERVER_ADDR,IP:$SERVER_ADDR"

echo "[2/2] Генерация .htpasswd для пользователя '$ALLOY_USER' ..."
docker run --rm httpd:2.4-alpine htpasswd -Bbn "$ALLOY_USER" "$ALLOY_PASS" > "$AUTH_DIR/.htpasswd"

echo ""
echo "Готово."
echo "  Сертификат: $CERTS_DIR/fullchain.pem / privkey.pem (самоподписанный, действителен 10 лет)"
echo "  Учётные данные push-авторизации: $AUTH_DIR/.htpasswd"
echo ""
echo "ВАЖНО: так как сертификат самоподписанный, на кассах в Install-Monitoring.ps1"
echo "нужно будет ответить 'Да' на вопрос про самоподписанный сертификат TLS."
