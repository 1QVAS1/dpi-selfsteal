#!/usr/bin/env bash
# Выбор сайта, который отдаёт nginx. Сайты лежат в sites/<имя>/, выбранный задаётся
# переменной SITE в .env (по умолчанию all-garden).
#
#   scripts/site.sh list               доступные сайты (* — выбранный)
#   scripts/site.sh current            имя выбранного сайта
#   scripts/site.sh use ИМЯ            выбрать сайт и пересоздать nginx, если он запущен
#   scripts/site.sh use ИМЯ --no-apply только записать SITE в .env
#
# Работает в обоих режимах (обычном и REALITY): docker compose берёт COMPOSE_FILE из .env.
# Сертификат и подписки (subs/) при смене сайта не меняются.
set -Eeuo pipefail

# shellcheck source=scripts/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

usage() { sed -n '2,11p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

cmd_list() {
  local cur s found=0
  cur="$(current_site)"
  while IFS= read -r s; do
    found=1
    if [[ "$s" == "$cur" ]]; then printf '* %s\n' "$s"; else printf '  %s\n' "$s"; fi
  done < <(list_sites)
  [[ $found -eq 1 ]] || die "в $SITES_DIR нет ни одного сайта (каталогов с index.html)"
  [[ -f "$SITES_DIR/$cur/index.html" ]] || printf 'Внимание: выбранный сайт %s не найден\n' "$cur" >&2
}

cmd_current() { current_site; printf '\n'; }

cmd_use() {
  local name="${1:-}" apply=1
  [[ -n "$name" ]] || die "укажите имя сайта: scripts/site.sh use ИМЯ (список: scripts/site.sh list)"
  shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --no-apply) apply=0 ;;
      *) die "неизвестная опция: $1" ;;
    esac
    shift
  done
  check_site "$name"
  [[ -f "$PROJECT_DIR/.env" ]] || die "нет файла .env — выполните: cp .env.example .env и заполните DOMAIN и LETSENCRYPT_EMAIL"

  local prev
  prev="$(current_site)"
  env_set SITE "$name"
  if [[ "$prev" == "$name" ]]; then
    echo "Сайт: $name (без изменений)"
  else
    echo "Сайт: $prev → $name"
  fi

  [[ $apply -eq 1 ]] || { echo "SITE записан в .env; nginx не пересоздавался (--no-apply)"; return 0; }
  require_compose
  if web_running; then
    # смена тома требует пересоздания контейнера; compose сам видит изменение конфигурации
    dc up -d web
    echo "nginx пересоздан, сайт $name доступен"
  else
    echo "nginx не запущен; сайт $name будет отдаваться после: docker compose up -d"
  fi
}

case "${1:-}" in
  list)    cmd_list ;;
  current) cmd_current ;;
  use)     shift; cmd_use "$@" ;;
  -h|--help|help|"") usage ;;
  *) usage >&2; exit 2 ;;
esac
