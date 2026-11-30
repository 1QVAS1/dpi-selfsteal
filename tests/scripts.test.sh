#!/usr/bin/env bash
# Тест логики scripts/cron.sh и scripts/renew-certs.sh без настоящих crontab/docker.
# Подставляет заглушки crontab, flock и docker в конец PATH (системные бинарники, если есть, —
# в начале PATH, поэтому на сервере с настоящим crontab тест НЕ запускайте: используйте его
# на машине разработчика или в CI-контейнере без cron).
#
#   bash tests/scripts.test.sh
set -Euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
unset INSTALL_DIR  # тест работает с копией проекта, а не с каталогом установки
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SHIMS="$TMP/bin"; mkdir -p "$SHIMS"

if command -v crontab >/dev/null 2>&1 && [[ "$(command -v crontab)" != "$SHIMS/crontab" ]]; then
  echo "SKIP: в системе есть настоящий crontab ($(command -v crontab)); тест изменил бы его." >&2
  exit 0
fi

export FAKE_CRONTAB="$TMP/crontab.txt"
cat >"$SHIMS/crontab" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  -l) [[ -f "$FAKE_CRONTAB" ]] && cat "$FAKE_CRONTAB" || { echo "no crontab for user" >&2; exit 1; } ;;
  -)  cat >"$FAKE_CRONTAB" ;;
  -r) rm -f "$FAKE_CRONTAB" ;;
  *)  exit 2 ;;
esac
EOF
cat >"$SHIMS/flock" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
# docker: имитирует compose; состояние сертификата задаётся FAKE_CERT_STATE
cat >"$SHIMS/docker" <<'EOF'
#!/usr/bin/env bash
echo "docker $*" >>"$FAKE_DOCKER_LOG"
[[ "$1 $2" == "compose version" ]] && { echo "Docker Compose version v2.99.0"; exit 0; }
args="$*"
if [[ "$args" == *"--entrypoint sh certbot -c"* ]]; then
  if [[ "$args" == *"renewal"* ]]; then echo "$FAKE_CERT_STATE"; exit 0; fi
  if [[ "$args" == *"sha256sum"* ]]; then
    n="$(cat "$FAKE_FP_COUNTER" 2>/dev/null || echo 0)"; echo $((n+1)) >"$FAKE_FP_COUNTER"
    if [[ "${FAKE_RENEWED:-0}" == 1 && $n -ge 1 ]]; then echo "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"; else echo "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"; fi
    exit 0
  fi
fi
[[ "$args" == *"certbot renew"* ]] && { [[ "${FAKE_RENEW_FAIL:-0}" == 1 ]] && { echo "renew failed" >&2; exit 1; }; exit 0; }
[[ "$args" == *"ps --status running -q web"* ]] && { echo "abc123"; exit 0; }
[[ "$args" == *"exec -T web nginx"* ]] && exit 0
exit 0
EOF
chmod +x "$SHIMS"/*
export PATH="$PATH:$SHIMS"
export FAKE_DOCKER_LOG="$TMP/docker.log"
export FAKE_FP_COUNTER="$TMP/fp"

# копия проекта, чтобы не трогать настоящие logs/ и .env
PROJ="$TMP/proj"; mkdir -p "$PROJ"
cp -r "$ROOT/scripts" "$PROJ/"
# два тестовых сайта: каталоги sites/<имя>/ с index.html (настоящие сайты копировать незачем)
for s in all-garden chokepoint; do mkdir -p "$PROJ/sites/$s/css"; echo "<p>$s</p>" >"$PROJ/sites/$s/index.html"; done
mkdir -p "$PROJ/sites/chokepoint/about"   # каталог сайта, которого нет в списке типовых путей reality.sh
mkdir -p "$PROJ/sites/empty-dir"   # без index.html — сайтом не считается
chmod +x "$PROJ/scripts/"*.sh

pass=0; failn=0
ok()   { echo "  ok   $*"; pass=$((pass+1)); }
bad()  { echo "  FAIL $*"; failn=$((failn+1)); }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

echo "cron.sh"
"$PROJ/scripts/cron.sh" install >/dev/null
"$PROJ/scripts/cron.sh" install >/dev/null
check "install дважды → одна запись" test "$(grep -c '# site-renew' "$FAKE_CRONTAB")" -eq 1
check "расписание: дважды в сутки, минута 0–59" grep -Eq "^([0-9]|[1-5][0-9]) 3,15 \* \* \* '.*/scripts/renew-certs.sh' >/dev/null 2>&1 # site-renew$" "$FAKE_CRONTAB"
printf '0 1 * * * /bin/true # чужая задача\n' >>"$FAKE_CRONTAB"
"$PROJ/scripts/cron.sh" status >"$TMP/st"; grep -q "Расписание: установлено" "$TMP/st" && ok "status видит запись" || bad "status видит запись"
"$PROJ/scripts/cron.sh" remove >/dev/null
check "remove удаляет запись" bash -c "! grep -q site-renew '$FAKE_CRONTAB'"
check "remove не трогает чужие задачи" grep -q "чужая задача" "$FAKE_CRONTAB"
"$PROJ/scripts/cron.sh" remove >"$TMP/st"; grep -q "не найдена" "$TMP/st" && ok "повторный remove безопасен" || bad "повторный remove безопасен"
# старая установка: метка chokepoint-renew и прежний путь → install заменяет, минута сохраняется
printf "41 3,15 * * * '/root/old-dir/scripts/renew-certs.sh' >/dev/null 2>&1 # chokepoint-renew
" >>"$FAKE_CRONTAB"
"$PROJ/scripts/cron.sh" install >"$TMP/st"
check "install после переезда: старая запись заменена" bash -c "! grep -q 'old-dir\|chokepoint-renew' '$FAKE_CRONTAB'"
check "install после переезда: новый путь, минута сохранена" grep -Eq "^41 3,15 \* \* \* '$PROJ/scripts/renew-certs.sh' .*# site-renew$" "$FAKE_CRONTAB"
check "install после переезда: одна запись" test "$(grep -c 'renew-certs.sh' "$FAKE_CRONTAB")" -eq 1
check "install после переезда: чужие задачи на месте" grep -q "чужая задача" "$FAKE_CRONTAB"
"$PROJ/scripts/cron.sh" remove >/dev/null
# INSTALL_DIR задаёт каталог явно; неверный каталог — понятная ошибка
INSTALL_DIR="$TMP/nowhere" "$PROJ/scripts/cron.sh" status >"$TMP/st" 2>&1; rc=$?
check "INSTALL_DIR без docker-compose.yml: ошибка ($rc)" bash -c "[[ $rc -ne 0 ]] && grep -q 'INSTALL_DIR' '$TMP/st'"

echo "renew-certs.sh"
# 1) нет .env
"$PROJ/scripts/renew-certs.sh" >"$TMP/out" 2>&1; rc=$?
check "без .env: ненулевой код ($rc)" test $rc -ne 0
check "без .env: понятное сообщение" grep -q "нет файла .env" "$TMP/out"
check "лог пишется в logs/renew.log" test -s "$PROJ/logs/renew.log"

printf 'DOMAIN=test.example\nLETSENCRYPT_EMAIL=a@test.example\n' >"$PROJ/.env"
# 2) локальный режим: сертификата LE нет
: >"$FAKE_DOCKER_LOG"
FAKE_CERT_STATE=none "$PROJ/scripts/renew-certs.sh" >"$TMP/out" 2>&1; rc=$?
check "нет сертификата LE: код 3 ($rc)" test $rc -eq 3
check "нет сертификата LE: сообщение про init-letsencrypt.sh" grep -q "init-letsencrypt.sh" "$TMP/out"
check "нет сертификата LE: nginx не трогали" bash -c "! grep -q 'nginx' '$FAKE_DOCKER_LOG'"

# 3) сертификат не изменился → без reload
: >"$FAKE_DOCKER_LOG"; rm -f "$FAKE_FP_COUNTER"
FAKE_CERT_STATE=production "$PROJ/scripts/renew-certs.sh" >"$TMP/out" 2>&1; rc=$?
check "без изменений: код 0 ($rc)" test $rc -eq 0
check "без изменений: reload не вызывался" bash -c "! grep -q 'nginx -s reload' '$FAKE_DOCKER_LOG'"
check "команда renew с нужными аргументами" grep -q "compose --profile certbot run --rm -T certbot renew --webroot -w /var/www/certbot --quiet" "$FAKE_DOCKER_LOG"

# 4) сертификат обновился → reload
: >"$FAKE_DOCKER_LOG"; rm -f "$FAKE_FP_COUNTER"
FAKE_CERT_STATE=production FAKE_RENEWED=1 "$PROJ/scripts/renew-certs.sh" >"$TMP/out" 2>&1; rc=$?
check "обновлён: код 0 ($rc)" test $rc -eq 0
check "обновлён: nginx -s reload вызван" grep -q "exec -T web nginx -s reload" "$FAKE_DOCKER_LOG"

# 5) флаги
: >"$FAKE_DOCKER_LOG"; rm -f "$FAKE_FP_COUNTER"
FAKE_CERT_STATE=production "$PROJ/scripts/renew-certs.sh" --dry-run >/dev/null 2>&1
check "--dry-run прокидывается" grep -q "renew .*--dry-run" "$FAKE_DOCKER_LOG"
: >"$FAKE_DOCKER_LOG"; rm -f "$FAKE_FP_COUNTER"
FAKE_CERT_STATE=production "$PROJ/scripts/renew-certs.sh" --force >/dev/null 2>&1
check "--force → --force-renewal" grep -q "renew .*--force-renewal" "$FAKE_DOCKER_LOG"

# 6) ошибка certbot → ненулевой код
FAKE_CERT_STATE=production FAKE_RENEW_FAIL=1 "$PROJ/scripts/renew-certs.sh" >/dev/null 2>&1; rc=$?
check "ошибка certbot: ненулевой код ($rc)" test $rc -ne 0

# 7) работа с минимальным PATH cron и из другого каталога
(cd / && env -i HOME="$HOME" PATH="/usr/bin:/bin:$SHIMS" FAKE_DOCKER_LOG="$FAKE_DOCKER_LOG" FAKE_FP_COUNTER="$FAKE_FP_COUNTER" FAKE_CERT_STATE=production \
  "$PROJ/scripts/renew-certs.sh" >/dev/null 2>&1); rc=$?
check "минимальный PATH, запуск из /: код 0 ($rc)" test $rc -eq 0
check "в логе есть дата" grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}' "$PROJ/logs/renew.log"

echo "reality.sh"
ENVF="$PROJ/.env"
envv() { grep -E "^$1=" "$ENVF" | tail -n 1 | cut -d= -f2-; }
"$PROJ/scripts/reality.sh" enable --no-apply >"$TMP/out" 2>&1; rc=$?
check "enable --no-apply: код 0 ($rc)" test $rc -eq 0
check "enable: COMPOSE_FILE подключает override" test "$(envv COMPOSE_FILE)" = "docker-compose.yml:docker-compose.reality.yml"
check "enable: target по умолчанию 127.0.0.1:9443" test "$(envv REALITY_TARGET_LISTEN)" = "127.0.0.1:9443"
check "enable: случайный путь XHTTP вида /media/<hex>/" bash -c "[[ '$(envv XHTTP_PATH)' =~ ^/media/[0-9a-f]{10}/$ ]]"
check "enable: пути подписки сгенерированы и различаются" bash -c "[[ -n '$(envv SUB_PATH)' && '$(envv SUB_PATH)' != '$(envv SUB_JSON_PATH)' ]]"
check "enable: DOMAIN и почта не тронуты" grep -q '^DOMAIN=test.example$' "$ENVF"
check "enable: подсказка для 3x-ui (Target и SNI)" bash -c "grep -q 'Dest / Target .* 127.0.0.1:9443' '$TMP/out' && grep -q 'SNI / Server Names .* test.example' '$TMP/out'"
xp1="$(envv XHTTP_PATH)"; sp1="$(envv SUB_PATH)"
"$PROJ/scripts/reality.sh" enable --no-apply >/dev/null 2>&1
check "повторный enable: пути не меняются" bash -c "[[ '$(envv XHTTP_PATH)' == '$xp1' && '$(envv SUB_PATH)' == '$sp1' ]]"
check "повторный enable: без дублей в .env" test "$(grep -c '^XHTTP_PATH=' "$ENVF")" -eq 1
"$PROJ/scripts/reality.sh" enable --no-apply --no-xhttp --sub-path /mysub/ >/dev/null 2>&1
check "enable --no-xhttp --sub-path: значения применены" bash -c "[[ '$(envv XHTTP_ENABLED)' == off && '$(envv SUB_PATH)' == /mysub/ ]]"
"$PROJ/scripts/reality.sh" enable --no-apply --sub-json-path /mysubj/ >/dev/null 2>&1
check "повторный enable без --xhttp не включает XHTTP обратно" test "$(envv XHTTP_ENABLED)" = "off"
"$PROJ/scripts/reality.sh" enable --no-apply --xhttp >/dev/null 2>&1
check "enable --xhttp включает XHTTP" test "$(envv XHTTP_ENABLED)" = "on"
"$PROJ/scripts/reality.sh" panel >"$TMP/out" 2>&1
check "panel: XMUX — Max Concurrency 16-32 по умолчанию" grep -q "Max Concurrency 16-32" "$TMP/out"
check "panel: XMUX — Max Connections 1 как альтернатива" grep -q "Max Connections 1" "$TMP/out"
check "panel: Padding Bytes 100-1000" grep -q "Padding Bytes .* 100-1000" "$TMP/out"
check "panel: externalProxy с fingerprint firefox" grep -q '"fingerprint": "firefox"' "$TMP/out"
check "panel: блок externalProxy с доменом" grep -q '"externalProxy"' "$TMP/out"
check "panel: externalProxy forceTls/dest/sni" grep -q '"forceTls": "tls", "dest": "test.example", "port": 443, .*"sni": "test.example"' "$TMP/out"
check "panel: привязка клиента через Linked Inbounds" grep -q "Linked Inbounds" "$TMP/out"
xpe="$(envv XHTTP_PATH)"; xpe="${xpe//\//%2F}"
check "panel: ручная ссылка с закодированным путём и alpn=h2" grep -q "vless://UUID@test.example:443?type=xhttp&path=$xpe&mode=auto&security=tls&sni=test.example&alpn=h2&fp=firefox" "$TMP/out"
for bad in "--xhttp-path /assets/v3/" "--xhttp-path nopath" "--sub-path /" "--target 127.0.0.1:443" "--sub-path /x/ --sub-json-path /x/"; do
  # shellcheck disable=SC2086
  "$PROJ/scripts/reality.sh" enable --no-apply $bad >/dev/null 2>&1; rc=$?
  check "отказ для: $bad ($rc)" test $rc -ne 0
done
check "после отказов .env не испорчен" test "$(envv SUB_PATH)" = "/mysub/"
"$PROJ/scripts/reality.sh" status >"$TMP/out" 2>&1
check "status: режим reality" grep -q "Режим: reality" "$TMP/out"
"$PROJ/scripts/reality.sh" disable --no-apply >/dev/null 2>&1
check "disable: COMPOSE_FILE удалён" bash -c "! grep -q '^COMPOSE_FILE=' '$ENVF'"
check "disable: параметры сохранены для повторного включения" test "$(envv SUB_PATH)" = "/mysub/"
"$PROJ/scripts/reality.sh" status >"$TMP/out" 2>&1
check "status: режим standard" grep -q "Режим: standard" "$TMP/out"

echo "site.sh"
"$PROJ/scripts/site.sh" current >"$TMP/out" 2>&1
check "current: по умолчанию all-garden (SITE в .env нет)" grep -qx "all-garden" "$TMP/out"
"$PROJ/scripts/site.sh" list >"$TMP/out" 2>&1
check "list: оба сайта, выбранный отмечен *" bash -c "grep -qx '\* all-garden' '$TMP/out' && grep -qx '  chokepoint' '$TMP/out'"
check "list: каталог без index.html не считается сайтом" bash -c "! grep -q empty-dir '$TMP/out'"
"$PROJ/scripts/site.sh" use chokepoint --no-apply >/dev/null 2>&1; rc=$?
check "use chokepoint --no-apply: код 0 ($rc)" test $rc -eq 0
check "use: SITE записан в .env" test "$(envv SITE)" = "chokepoint"
"$PROJ/scripts/site.sh" use chokepoint --no-apply >/dev/null 2>&1
check "повторный use: без дублей SITE в .env" test "$(grep -c '^SITE=' "$ENVF")" -eq 1
check "use: остальные переменные .env не тронуты" bash -c "grep -q '^DOMAIN=test.example$' '$ENVF' && grep -q '^SUB_PATH=/mysub/$' '$ENVF'"
"$PROJ/scripts/reality.sh" status >"$TMP/out" 2>&1
check "reality.sh status показывает сайт" grep -q "Сайт: chokepoint" "$TMP/out"
for badsite in nosuch empty-dir "../etc" "Bad"; do
  "$PROJ/scripts/site.sh" use "$badsite" --no-apply >/dev/null 2>&1; rc=$?
  check "use $badsite: отказ ($rc)" test $rc -ne 0
done
check "после отказов SITE не изменился" test "$(envv SITE)" = "chokepoint"
"$PROJ/scripts/reality.sh" enable --no-apply --xhttp-path /css/x/ >/dev/null 2>&1; rc=$?
check "reality: путь в каталоге сайта /css/ отклонён ($rc)" test $rc -ne 0
"$PROJ/scripts/reality.sh" enable --no-apply --xhttp-path /about/x/ >"$TMP/out" 2>&1; rc=$?
check "reality: путь в каталоге /about/ любого сайта отклонён ($rc)" test $rc -ne 0
check "reality: без 'command not found' в выводе" bash -c "! grep -q 'command not found' '$TMP/out'"
"$PROJ/scripts/reality.sh" enable --no-apply --sub-path /0123456789abcdef0123456789abcdef/ >/dev/null 2>&1; rc=$?
check "reality: путь как у статической подписки отклонён ($rc)" test $rc -ne 0
sed -i 's/^SITE=.*/SITE=nosuch/' "$ENVF"
"$PROJ/scripts/reality.sh" status >"$TMP/out" 2>&1; rc=$?
check "несуществующий SITE в .env: скрипты останавливаются с подсказкой ($rc)" bash -c "[[ $rc -ne 0 ]] && grep -q 'не найден' '$TMP/out'"
"$PROJ/scripts/site.sh" use all-garden --no-apply >/dev/null 2>&1
check "use all-garden исправляет SITE" test "$(envv SITE)" = "all-garden"
"$PROJ/scripts/site.sh" use all-garden >"$TMP/out" 2>&1
check "use с применением: пересоздаёт web, если запущен" grep -q "docker compose up -d web" "$FAKE_DOCKER_LOG"

echo
echo "$pass passed, $failn failed"
[[ $failn -eq 0 ]]
