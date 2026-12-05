#!/bin/sh
# apply-patches.sh <patches-dir>
#
# Накладывает серии из patches/ на исходники Xray в текущем каталоге, в
# порядке, в каком их пишет regen-patches.sh. Нужен go: uTLS берётся копией
# модуля из кэша (go mod download до этого). Им пользуются Dockerfile-release
# и проверка патчей в воркфлоу, так что сборка и проверка накладывают одно и
# то же.
#
# Каждая серия включается своей переменной окружения: required (по
# умолчанию) — серия обязана лечь, иначе выход с ошибкой; off — без неё.
#
# git apply --3way: патчи пишутся на апстрим-main (alpha), и один и тот же
# патч должен лечь и на последний релиз. Ханк, который апстрим уже забрал,
# сливается как есть. git add перед каждой серией: --3way сверяет файлы с
# индексом. HEAD остаётся коммитом апстрима, и в core.build уходит его хэш.
# Хуки проверяются отдельно: патч может лечь, но не туда.
set -eu
dir=$1

enabled() {
  case "$2" in
    off) echo "$1: off"; return 1 ;;
    required) return 0 ;;
    *) echo "$1 must be required or off, got '$2'" >&2; exit 1 ;;
  esac
}

apply() {
  git add -A -f .
  for p in "$dir/$1"/*.patch; do
    git apply --3way "$p" \
      || { echo "patches/$1/$(basename "$p") no longer applies" >&2; exit 1; }
  done
}

# uTLS: Firefox 156, Edge 157, равномерное перемешивание Chrome из crypto/rand,
# "randomized" всегда с X25519MLKEM768.
if enabled UTLS "${UTLS:-required}"; then
  mkdir -p third_party
  cp -r "$(go list -m -f '{{.Dir}}' github.com/refraction-networking/utls)" third_party/utls
  chmod -R u+w third_party/utls
  apply utls
  go mod edit -replace github.com/refraction-networking/utls=./third_party/utls
  grep -q 'HelloFirefox_Auto = HelloFirefox_156' third_party/utls/u_common.go \
    && grep -q 'crand.Int(crand.Reader, big.NewInt(int64(i+1)))' third_party/utls/u_parrots.go \
    && grep -q 'HelloEdge_Auto = HelloEdge_157' third_party/utls/u_common.go \
    && grep -q 'func FixRandomizedHello' transport/internet/tls/tls.go \
    || { echo "uTLS hooks are missing after patching" >&2; exit 1; }
  echo "uTLS: included"
fi

# Снифферы: STUN, discordrtc, BitTorrent (DHT, UDP- и HTTP-трекеры, LSD, uTP),
# ClientHello в нескольких записях, кэш сниффинга не растёт за свой предел.
if enabled SNIFF "${SNIFF:-required}"; then
  apply sniff
  grep -q 'stun.SniffSTUN' app/dispatcher/sniffer.go \
    && grep -q 'bittorrent.SniffDHT' app/dispatcher/sniffer.go \
    && grep -q 'discord.SniffIPDiscovery' app/dispatcher/sniffer.go \
    && grep -q 'sniffHTTPOrTracker' app/dispatcher/sniffer.go \
    || { echo "Sniffer hooks are missing after patching" >&2; exit 1; }
  echo "Sniffers: included"
fi

# Half-close TCP и закрытия: FIN доходит до цели и до приложения сразу,
# сокет закрывается при ошибке рукопожатия TLS/REALITY и HTTPUpgrade,
# рукопожатие клиента XHTTP ограничено 10 с.
if enabled HALF_CLOSE "${HALF_CLOSE:-required}"; then
  apply close
  grep -q 'proxy.CloseWriteRAW(conn)' proxy/freedom/freedom.go \
    && grep -q 'proxy.NewHalfClosingWriter(conn)' proxy/socks/server.go \
    && grep -q 'uConn.Close()' transport/internet/reality/reality.go \
    && grep -q 'context.WithTimeout(ctxInner, handshakeTimeout)' transport/internet/splithttp/dialer.go \
    || { echo "Half-close hooks are missing after patching" >&2; exit 1; }
  echo "TCP half-close: included"
fi

# Запасное TCP-подключение через 250 мс к IP-адресу прокси-сервера.
if enabled BACKUP_CONNECT "${BACKUP_CONNECT:-required}"; then
  apply connect
  grep -q 'return systemDial(ctx, src, dest, sockopt, outboundName)' transport/internet/dialer.go \
    && grep -q 'outboundName == "freedom"' transport/internet/dialer.go \
    && grep -q 'func connectWithBackup' transport/internet/dial_backup.go \
    || { echo "Backup connect hooks are missing after patching" >&2; exit 1; }
  echo "Backup connect: included"
fi
