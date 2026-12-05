#!/usr/bin/env bash
set -Eeuo pipefail

# 可按团队环境修改这些默认值，运行时仍会逐项询问。
DEFAULT_DEPLOY_DIR="/opt/tsuite-deploy"
DEFAULT_FRAPPE_DOCKER_REPO="https://github.com/transinfosh/frappe_docker.git"
DEFAULT_FRAPPE_DOCKER_REF="main"
DEFAULT_REGISTRY="${TSUITE_IMAGE_REGISTRY:-registry.trinfo.net}"
DEFAULT_IMAGE="$DEFAULT_REGISTRY/transinfosh/project_management:0.0.25"
POSTGRES_IMAGE="${TSUITE_POSTGRES_IMAGE:-$DEFAULT_REGISTRY/library/postgres:15.17}"
REDIS_IMAGE="${TSUITE_REDIS_IMAGE:-$DEFAULT_REGISTRY/library/redis:8.6-alpine}"
DEFAULT_APPS="project_management"
DEFAULT_SITE_NAME="project.localhost"
DEFAULT_DB_MODE="container"
DEFAULT_DB_PORT="5432"
DEFAULT_DB_ADMIN_USER="frappe_admin"
DEFAULT_BIND_ADDRESS="127.0.0.1"
DEFAULT_HTTP_PORT="8080"
DEFAULT_DOCKER_SUBNET="172.30.0.0/24"
DEFAULT_HTTP_PROXY="${HTTP_PROXY:-${http_proxy:-}}"
DEFAULT_HTTPS_PROXY="${HTTPS_PROXY:-${https_proxy:-$DEFAULT_HTTP_PROXY}}"
DEFAULT_NO_PROXY="${NO_PROXY:-${no_proxy:-localhost,127.0.0.1,::1,host.docker.internal,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,db,redis-cache,redis-queue,configurator,backend,frontend,websocket,queue-short,queue-long,scheduler}}"
DEFAULT_NO_PROXY="$DEFAULT_NO_PROXY,$DEFAULT_REGISTRY"
LEGACY_DEPLOY_DIR="/opt/tsuie-deploy"
LEGACY_APT_PROXY_FILE="/etc/apt/apt.conf.d/90-tsuie-deploy-proxy"
LEGACY_DOCKER_PROXY_FILE="/etc/systemd/system/docker.service.d/tsuie-deploy-proxy.conf"

SCRIPT_NAME="$(basename "$0")"
DRY_RUN=false
ASSUME_YES=false
SITE_CREATED=false
TARGET_DEPLOY_DIR=""
EXISTING_DEPLOYMENT=false
PREVIOUS_IMAGE=""
PREVIOUS_FRAPPE_DOCKER_COMMIT=""
ROLLBACK_IMAGE_IDS=()
ROLLBACK_DIR=""
DB_PASSWORD_CHANGED=false
SITE_NAME=""
ADOPT_EXISTING_SITE=false
ADOPT_SOURCE_COMPOSE=""
ADOPT_SOURCE_VOLUME=""
ADOPT_TARGET_VOLUME=""
ADOPT_DB_HOST=""
ADOPT_NETWORK_NAME=""
ADOPT_SOURCE_STOPPED=false
ADOPT_SOURCE_PROJECT=""
SAVED_IMAGE=""
SAVED_APPS=""
SAVED_SITE_NAME=""
SAVED_BIND_ADDRESS=""
SAVED_HTTP_PORT=""
SAVED_FRAPPE_DOCKER_REPO=""
SAVED_FRAPPE_DOCKER_REF=""
SAVED_DOCKER_SUBNET=""
SAVED_DB_MODE=""
SAVED_DB_PORT=""
SAVED_DB_ADMIN_USER=""
SAVED_ADOPT_SOURCE_COMPOSE=""
SAVED_ADOPT_SOURCE_VOLUME=""
SAVED_ADOPT_TARGET_VOLUME=""
SAVED_ADOPT_DB_HOST=""
SAVED_ADOPT_NETWORK_NAME=""

log() {
	printf '\n\033[1;34m==>\033[0m %s\n' "$*"
}

warn() {
	printf '\033[1;33m警告:\033[0m %s\n' "$*" >&2
}

print_failure_hint() {
	if [[ -n "$ROLLBACK_DIR" ]]; then
		warn "升级未完成，旧配置快照保存在 $ROLLBACK_DIR"
		printf '恢复旧配置后重新运行部署脚本：\n' >&2
		printf '  cp -a %q/.env %q/.env\n' "$ROLLBACK_DIR" "$DEPLOY_DIR" >&2
		printf '  cp -a %q/compose.generated.yaml %q/compose.generated.yaml\n' \
			"$ROLLBACK_DIR" "$DEPLOY_DIR" >&2
		printf '  cp -a %q/deployment.state %q/deployment.state\n' "$ROLLBACK_DIR" "$DEPLOY_DIR" >&2
		if [[ -f "$ROLLBACK_DIR/compose.proxy.yaml" ]]; then
			printf '  cp -a %q/compose.proxy.yaml %q/compose.proxy.yaml\n' \
				"$ROLLBACK_DIR" "$DEPLOY_DIR" >&2
		else
			printf '  rm -f %q/compose.proxy.yaml\n' "$DEPLOY_DIR" >&2
		fi
		printf "  git -C %q/frappe_docker checkout --detach \"\$(cat %q/frappe_docker.commit)\"\n" \
			"$DEPLOY_DIR" "$ROLLBACK_DIR" >&2
		printf '数据库备份不会自动恢复，请确认迁移影响后再决定是否恢复数据库。\n' >&2
	fi
	if "$ADOPT_SOURCE_STOPPED"; then
		printf '旧部署已停止；如需恢复旧容器：\n' >&2
		if [[ -n "$ADOPT_SOURCE_PROJECT" ]]; then
			printf '  docker compose -p %q -f %q up -d\n' \
				"$ADOPT_SOURCE_PROJECT" "$ADOPT_SOURCE_COMPOSE" >&2
		else
			printf '  docker compose -f %q up -d\n' "$ADOPT_SOURCE_COMPOSE" >&2
		fi
	fi
}

die() {
	printf '\033[1;31m错误:\033[0m %s\n' "$*" >&2
	print_failure_hint
	exit 1
}

on_error() {
	local exit_code=$?
	trap - ERR
	print_failure_hint
	exit "$exit_code"
}

run() {
	if "$DRY_RUN"; then
		printf '[dry-run]'
		printf ' %q' "$@"
		printf '\n'
		return 0
	fi
	"$@"
}

migrate_legacy_deployment() {
	local legacy_command="/usr/local/sbin/tsuie-deploy"
	local canonical_command="/usr/local/sbin/tsuite-deploy"
	local moved_docker_proxy=false

	if [[ -e "$LEGACY_DEPLOY_DIR" && -e "$DEFAULT_DEPLOY_DIR" ]]; then
		die "旧部署目录和新部署目录同时存在，请先人工确认：$LEGACY_DEPLOY_DIR、$DEFAULT_DEPLOY_DIR"
	fi
	if [[ -e "$LEGACY_DEPLOY_DIR" ]]; then
		log "迁移旧部署目录到 $DEFAULT_DEPLOY_DIR"
		run mv "$LEGACY_DEPLOY_DIR" "$DEFAULT_DEPLOY_DIR"
	fi

	if [[ -e "$LEGACY_APT_PROXY_FILE" && -e "/etc/apt/apt.conf.d/90-tsuite-deploy-proxy" ]]; then
		die "旧版和新版 APT 代理配置同时存在，请先人工确认"
	fi
	[[ ! -e "$LEGACY_APT_PROXY_FILE" ]] ||
		run mv "$LEGACY_APT_PROXY_FILE" "/etc/apt/apt.conf.d/90-tsuite-deploy-proxy"

	if [[ -e "$LEGACY_DOCKER_PROXY_FILE" && -e "/etc/systemd/system/docker.service.d/tsuite-deploy-proxy.conf" ]]; then
		die "旧版和新版 Docker 代理配置同时存在，请先人工确认"
	fi
	if [[ -e "$LEGACY_DOCKER_PROXY_FILE" ]]; then
		run mv "$LEGACY_DOCKER_PROXY_FILE" "/etc/systemd/system/docker.service.d/tsuite-deploy-proxy.conf"
		moved_docker_proxy=true
	fi

	if "$moved_docker_proxy" && ! "$DRY_RUN"; then
		systemctl daemon-reload
		systemctl restart docker
	fi

	if [[ -e "$legacy_command" && ! -e "$canonical_command" ]]; then
		warn "旧命令将由安装器迁移为 $canonical_command；本次仍可继续执行。"
	fi
}

usage() {
	cat <<EOF
用法: $SCRIPT_NAME [选项]

交互式安装或升级单机 Frappe Docker 环境。

选项:
  --dry-run     只生成配置并显示系统命令，不安装软件或启动容器
		--yes         对最终部署确认使用默认答案
		--adopt-existing-site
		              接管已有 frappe_docker 站点；运行时输入旧 Compose、volume 与数据库地址
  --help        显示帮助

也可通过修改脚本顶部的 DEFAULT_* 值调整团队默认配置。
EOF
}

prompt() {
	local variable_name="$1"
	local message="$2"
	local default_value="${3:-}"
	local value

	if [[ -n "$default_value" ]]; then
		read -r -p "$message [$default_value]: " value
		value="${value:-$default_value}"
	else
		read -r -p "$message: " value
	fi
	printf -v "$variable_name" '%s' "$value"
}

prompt_secret() {
	local variable_name="$1"
	local message="$2"
	local default_value="${3:-}"
	local value

	if [[ -n "$default_value" ]]; then
		read -r -s -p "$message（留空使用默认值）: " value
		value="${value:-$default_value}"
	else
		read -r -s -p "$message: " value
	fi
	printf '\n'
	printf -v "$variable_name" '%s' "$value"
}

database_password_is_valid() {
	local value="$1"
	[[ -n "$value" && "$value" =~ ^[a-zA-Z0-9._~!@%^+=-]+$ ]]
}

prompt_database_password() {
	local variable_name="$1"
	local message="$2"
	local default_value="${3:-}"
	local candidate

	while true; do
		prompt_secret candidate "$message" "$default_value"
		if database_password_is_valid "$candidate"; then
			printf -v "$variable_name" '%s' "$candidate"
			return
		fi
		warn "密码不能为空；可使用字母、数字以及 . _ ~ ! @ % ^ + = -，请重新输入"
	done
}

confirm() {
	local message="$1"
	local default_answer="${2:-no}"
	local answer
	local hint="[y/N]"

	if [[ "$default_answer" == "yes" ]]; then
		hint="[Y/n]"
	fi
	read -r -p "$message $hint: " answer
	answer="${answer,,}"
	if [[ -z "$answer" ]]; then
		[[ "$default_answer" == "yes" ]]
	else
		[[ "$answer" == "y" || "$answer" == "yes" ]]
	fi
}

random_secret() {
	od -An -N18 -tx1 /dev/urandom | tr -d ' \n'
}

validate_private_subnet() {
	local subnet="$1"
	local address="${subnet%/*}"
	local prefix="${subnet##*/}"
	local first second third fourth
	[[ "$subnet" == */* && "$prefix" =~ ^[0-9]+$ ]] || return 1
	prefix=$((10#$prefix))
	((prefix >= 8 && prefix <= 30)) || return 1
	IFS=. read -r first second third fourth <<<"$address"
	local octet
	for octet in "$first" "$second" "$third" "$fourth"; do
		[[ "$octet" =~ ^[0-9]+$ ]] && ((10#$octet <= 255)) || return 1
	done
	first=$((10#$first))
	second=$((10#$second))
	third=$((10#$third))
	fourth=$((10#$fourth))

	local address_number=$(((first << 24) | (second << 16) | (third << 8) | fourth))
	local host_mask=$(((1 << (32 - prefix)) - 1))
	(( (address_number & host_mask) == 0 )) || return 1
	((first == 10)) ||
		((first == 172 && second >= 16 && second <= 31)) ||
		((first == 192 && second == 168))
}

read_config_value() {
	local file="$1"
	local key="$2"
	[[ -f "$file" ]] || return 0
	awk -F= -v key="$key" '$1 == key {print substr($0, index($0, "=") + 1); exit}' "$file"
}

read_apt_proxy_value() {
	local protocol="$1"
	local proxy_file
	for proxy_file in \
		"/etc/apt/apt.conf.d/90-tsuite-deploy-proxy" \
		"/etc/apt/apt.conf.d/90-tsuie-deploy-proxy"; do
		[[ -f "$proxy_file" ]] || continue
		sed -n "s/^Acquire::${protocol}::Proxy \"\\(.*\\)\";$/\\1/p" "$proxy_file"
		return
	done
}

read_docker_no_proxy_value() {
	local proxy_file
	for proxy_file in \
		"/etc/systemd/system/docker.service.d/tsuite-deploy-proxy.conf" \
		"/etc/systemd/system/docker.service.d/tsuie-deploy-proxy.conf"; do
		[[ -f "$proxy_file" ]] || continue
		sed -n 's/^Environment="NO_PROXY=\(.*\)"$/\1/p' "$proxy_file"
		return
	done
}

load_existing_deployment() {
	local state_file="$DEPLOY_DIR/deployment.state"
	local env_file="$DEPLOY_DIR/.env"
	[[ -f "$state_file" && -f "$env_file" ]] || return 0

	EXISTING_DEPLOYMENT=true
	PREVIOUS_IMAGE="$(read_config_value "$state_file" STATE_IMAGE)"
	PREVIOUS_FRAPPE_DOCKER_COMMIT="$(read_config_value "$state_file" STATE_FRAPPE_DOCKER_COMMIT)"
	EXISTING_SITE_NAME="$(read_config_value "$state_file" STATE_SITE_NAME)"
	EXISTING_DB_MODE="$(read_config_value "$state_file" STATE_DB_MODE)"
	EXISTING_DB_PORT="$(read_config_value "$state_file" STATE_DB_PORT)"
	EXISTING_DB_ADMIN_USER="$(read_config_value "$state_file" STATE_DB_ADMIN_USER)"
	EXISTING_BIND_ADDRESS="$(read_config_value "$state_file" STATE_BIND_ADDRESS)"
	EXISTING_HTTP_PORT="$(read_config_value "$state_file" STATE_HTTP_PORT)"
	EXISTING_DOCKER_SUBNET="$(read_config_value "$state_file" STATE_DOCKER_SUBNET)"
	EXISTING_APPS="$(read_config_value "$state_file" STATE_APPS)"
	EXISTING_ADOPT_SOURCE_COMPOSE="$(read_config_value "$state_file" STATE_ADOPT_SOURCE_COMPOSE)"
	EXISTING_ADOPT_SOURCE_VOLUME="$(read_config_value "$state_file" STATE_ADOPT_SOURCE_VOLUME)"
	EXISTING_ADOPT_TARGET_VOLUME="$(read_config_value "$state_file" STATE_ADOPT_TARGET_VOLUME)"
	EXISTING_ADOPT_DB_HOST="$(read_config_value "$state_file" STATE_ADOPT_DB_HOST)"
	EXISTING_ADOPT_NETWORK_NAME="$(read_config_value "$state_file" STATE_ADOPT_NETWORK_NAME)"
	EXISTING_DB_PASSWORD="$(read_config_value "$env_file" DB_PASSWORD)"

	log "检测到已有部署，将保留原密码和基础设施版本作为默认值"
}

load_saved_deployment_inputs() {
	local input_file="$DEPLOY_DIR/deployment.inputs"
	[[ -f "$input_file" ]] || return 0

	SAVED_IMAGE="$(read_config_value "$input_file" INPUT_IMAGE)"
	SAVED_APPS="$(read_config_value "$input_file" INPUT_APPS)"
	SAVED_SITE_NAME="$(read_config_value "$input_file" INPUT_SITE_NAME)"
	SAVED_BIND_ADDRESS="$(read_config_value "$input_file" INPUT_BIND_ADDRESS)"
	SAVED_HTTP_PORT="$(read_config_value "$input_file" INPUT_HTTP_PORT)"
	SAVED_FRAPPE_DOCKER_REPO="$(read_config_value "$input_file" INPUT_FRAPPE_DOCKER_REPO)"
	SAVED_FRAPPE_DOCKER_REF="$(read_config_value "$input_file" INPUT_FRAPPE_DOCKER_REF)"
	SAVED_DOCKER_SUBNET="$(read_config_value "$input_file" INPUT_DOCKER_SUBNET)"
	SAVED_DB_MODE="$(read_config_value "$input_file" INPUT_DB_MODE)"
	SAVED_DB_PORT="$(read_config_value "$input_file" INPUT_DB_PORT)"
	SAVED_DB_ADMIN_USER="$(read_config_value "$input_file" INPUT_DB_ADMIN_USER)"
	SAVED_ADOPT_SOURCE_COMPOSE="$(read_config_value "$input_file" INPUT_ADOPT_SOURCE_COMPOSE)"
	SAVED_ADOPT_SOURCE_VOLUME="$(read_config_value "$input_file" INPUT_ADOPT_SOURCE_VOLUME)"
	SAVED_ADOPT_TARGET_VOLUME="$(read_config_value "$input_file" INPUT_ADOPT_TARGET_VOLUME)"
	SAVED_ADOPT_DB_HOST="$(read_config_value "$input_file" INPUT_ADOPT_DB_HOST)"
	SAVED_ADOPT_NETWORK_NAME="$(read_config_value "$input_file" INPUT_ADOPT_NETWORK_NAME)"

	log "检测到上次确认的部署输入，将作为默认值复用"
}

require_ubuntu() {
	[[ -r /etc/os-release ]] || die "无法识别操作系统"
	# shellcheck disable=SC1091
	. /etc/os-release
	[[ "${ID:-}" == "ubuntu" ]] || die "当前仅支持 Ubuntu，检测到: ${ID:-unknown}"
	case "${VERSION_ID:-}" in
		22.04 | 24.04 | 25.10 | 26.04) ;;
		*) warn "Ubuntu ${VERSION_ID:-unknown} 未在当前脚本的验证范围内" ;;
	esac
}

require_root() {
	if [[ "$EUID" -eq 0 || "$DRY_RUN" == true ]]; then
		return
	fi
	die "请使用 sudo 运行：sudo bash $SCRIPT_NAME"
}

validate_inputs() {
	[[ "$DEPLOY_DIR" == /* ]] || die "部署目录必须是绝对路径"
	[[ "$IMAGE" =~ ^[a-zA-Z0-9._:/-]+(:[a-zA-Z0-9._-]+)?$ ]] || die "镜像名称格式无效"
	[[ "$IMAGE" != *@* ]] || die "暂不支持 digest 格式，请使用镜像标签"
	[[ "$FRAPPE_DOCKER_REPO" =~ ^(https://|ssh://|git@)[^[:space:]]+$ ]] ||
		die "frappe_docker 仓库地址格式无效"
	[[ "$FRAPPE_DOCKER_REF" =~ ^[a-zA-Z0-9][a-zA-Z0-9._/-]*$ ]] ||
		die "frappe_docker 分支、标签或提交格式无效"
	[[ "$SITE_NAME" =~ ^[a-zA-Z0-9.-]+$ ]] || die "站点名称只能包含字母、数字、点和连字符"
	if [[ ! "$HTTP_PORT" =~ ^[0-9]+$ ]] || ((HTTP_PORT < 1 || HTTP_PORT > 65535)); then
		die "HTTP 端口无效"
	fi
	if [[ ! "$DB_PORT" =~ ^[0-9]+$ ]] || ((DB_PORT < 1 || DB_PORT > 65535)); then
		die "PostgreSQL 端口无效"
	fi
	[[ "$DB_MODE" == "container" || "$DB_MODE" == "local" || "$DB_MODE" == "adopt" ]] || die "数据库模式无效"
	if [[ "$DB_MODE" != "adopt" ]]; then
		[[ "$DB_ADMIN_USER" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || die "数据库管理员用户名格式无效"
	fi
	validate_private_subnet "$DOCKER_SUBNET" || die "Docker 子网格式无效，必须是规范的私有 IPv4 子网"

	local app
	for app in "${APP_LIST[@]}"; do
		[[ "$app" =~ ^[a-zA-Z0-9_]+$ ]] || die "应用名格式无效: $app"
	done

	if [[ "$DB_MODE" == "local" && "$DOCKER_SUBNET" != 172.* ]]; then
		warn "本机 PostgreSQL 模式建议使用 172.16.0.0/12 内的 Docker 子网"
	fi
	if [[ "$DB_MODE" == "adopt" ]]; then
		[[ -n "$ADOPT_DB_HOST" ]] || die "接管模式必须指定现有数据库地址"
		[[ "$ADOPT_TARGET_VOLUME" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] ||
			die "接管后的 sites volume 名称无效"
		[[ "$ADOPT_NETWORK_NAME" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] ||
			die "旧 Docker 网络名称无效"
	fi
	if "$ADOPT_EXISTING_SITE"; then
		[[ -f "$ADOPT_SOURCE_COMPOSE" ]] || die "旧 Compose 文件不存在: $ADOPT_SOURCE_COMPOSE"
		[[ "$ADOPT_SOURCE_VOLUME" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] ||
			die "旧 sites volume 名称无效"
		[[ "$ADOPT_TARGET_VOLUME" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] ||
			die "新 sites volume 名称无效"
		[[ "$ADOPT_SOURCE_VOLUME" != "$ADOPT_TARGET_VOLUME" ]] ||
			die "新旧 sites volume 不能相同"
	fi
}

preferred_image() {
	case "$1" in
		ghcr.io/transinfosh/*) printf '%s/%s' "$DEFAULT_REGISTRY" "${1#ghcr.io/}" ;;
		postgres:* | postgres@* | redis:* | redis@* | alpine:* | alpine@*) printf '%s/library/%s' "$DEFAULT_REGISTRY" "$1" ;;
		docker.m.daocloud.io/library/*) printf '%s/library/%s' "$DEFAULT_REGISTRY" "${1#docker.m.daocloud.io/library/}" ;;
		docker.io/library/*) printf '%s/library/%s' "$DEFAULT_REGISTRY" "${1#docker.io/library/}" ;;
		*) printf '%s' "$1" ;;
	esac
}

load_dependency_images() {
	"$EXISTING_DEPLOYMENT" || return 0
	[[ -f "$DEPLOY_DIR/frappe_docker/compose.yaml" ]] || return 0
	STATE_DB_MODE="${EXISTING_DB_MODE:-container}"
	compose_args_from_state "$DEPLOY_DIR"
	local service dependency_image running_image pinned_dependency
	local dependencies
	dependencies="$(docker compose "${COMPOSE_ARGS[@]}" config --format json | python3 -c '
import json,sys
services=json.load(sys.stdin)["services"]
for name in ("db", "redis-cache"):
    if name in services:
        print(name, services[name]["image"])
')" || die "无法读取现有数据库和 Redis 镜像；保留现场配置并停止"
	while read -r service dependency_image; do
		running_image="$(docker compose "${COMPOSE_ARGS[@]}" images -q "$service")" ||
			die "无法读取既有 $service 镜像，换源已停止"
		if [[ -n "$running_image" ]]; then
			pinned_dependency="$(docker image inspect "$running_image" --format '{{json .RepoDigests}}' | python3 -c '
import json,sys
references=json.load(sys.stdin) or []
source=sys.argv[1].split("@",1)[0]
if ":" in source.rsplit("/",1)[-1]:
    source=source.rsplit(":",1)[0]
if references:
    print(source+"@"+references[0].rsplit("@",1)[1])
' "$dependency_image")" || die "无法读取既有 $service 的固定摘要"
			dependency_image="${pinned_dependency:-$dependency_image}"
		fi
		case "$service" in
			db) POSTGRES_IMAGE="${TSUITE_POSTGRES_IMAGE:-$(preferred_image "$dependency_image")}" ;;
			redis-cache) REDIS_IMAGE="${TSUITE_REDIS_IMAGE:-$(preferred_image "$dependency_image")}" ;;
		esac
	done <<<"$dependencies"
}

split_image() {
	local last_segment="${IMAGE##*/}"
	if [[ "$last_segment" == *:* ]]; then
		IMAGE_REPOSITORY="${IMAGE%:*}"
		IMAGE_TAG="${IMAGE##*:}"
	else
		IMAGE_REPOSITORY="$IMAGE"
		IMAGE_TAG="latest"
	fi
}

parse_apps() {
	local normalized="${APPS_INPUT//,/ }"
	read -r -a APP_LIST <<<"$normalized"
	((${#APP_LIST[@]} > 0)) || die "至少需要指定一个应用"
}

collect_proxy_settings() {
	local proxy_default="no"
	local http_proxy_default="$DEFAULT_HTTP_PROXY"
	local https_proxy_default="$DEFAULT_HTTPS_PROXY"
	local no_proxy_default="$DEFAULT_NO_PROXY"
	if [[ -z "$http_proxy_default" ]]; then
		http_proxy_default="$(read_apt_proxy_value http)"
	fi
	if [[ -z "$https_proxy_default" ]]; then
		https_proxy_default="$(read_apt_proxy_value https)"
	fi
	if [[ "$no_proxy_default" == "$DEFAULT_NO_PROXY" ]]; then
		no_proxy_default="$(read_docker_no_proxy_value)"
		no_proxy_default="${no_proxy_default:-$DEFAULT_NO_PROXY}"
	fi
	if [[ -n "$http_proxy_default$https_proxy_default" ]]; then
		proxy_default="yes"
	fi

	PROXY_ENABLED=false
	if confirm "是否为 APT、Docker 拉取和 Frappe 应用配置代理？" "$proxy_default"; then
		PROXY_ENABLED=true
		prompt HTTP_PROXY_VALUE "HTTP 代理地址" "$http_proxy_default"
		prompt HTTPS_PROXY_VALUE "HTTPS 代理地址" "$https_proxy_default"
		prompt NO_PROXY_VALUE "不使用代理的地址（逗号分隔）" "$no_proxy_default"
		[[ -n "$HTTP_PROXY_VALUE$HTTPS_PROXY_VALUE" ]] || die "启用代理时至少需要填写一个代理地址"

		printf '\n代理将应用到：APT、Docker daemon、Frappe 后端、队列、调度器和 WebSocket。\n'
		printf 'HTTP_PROXY=%s\nHTTPS_PROXY=%s\nNO_PROXY=%s\n' \
			"$HTTP_PROXY_VALUE" "$HTTPS_PROXY_VALUE" "$NO_PROXY_VALUE"
		confirm "确认应用上述代理设置？" "yes" || die "已取消代理配置"
	else
		HTTP_PROXY_VALUE=""
		HTTPS_PROXY_VALUE=""
		NO_PROXY_VALUE="$no_proxy_default"
	fi
	NO_PROXY_VALUE="$NO_PROXY_VALUE,$DEFAULT_REGISTRY"
	export NO_PROXY="$NO_PROXY_VALUE" no_proxy="$NO_PROXY_VALUE"
}

collect_deployment_settings() {
	local db_choice
	local db_choice_default="1"
	local generated_db_password
	local generated_admin_password
	local image_default
	local frappe_docker_ref_default

	prompt DEPLOY_DIR "部署目录" "$DEFAULT_DEPLOY_DIR"
	load_existing_deployment
	load_saved_deployment_inputs
	image_default="$(preferred_image "${SAVED_IMAGE:-${PREVIOUS_IMAGE:-$DEFAULT_IMAGE}}")"
	frappe_docker_ref_default="${SAVED_FRAPPE_DOCKER_REF:-${PREVIOUS_FRAPPE_DOCKER_COMMIT:-$DEFAULT_FRAPPE_DOCKER_REF}}"

	prompt IMAGE "应用镜像（修改标签即可升级）" "$image_default"
	prompt APPS_INPUT "需要安装的应用，多个应用用逗号分隔" "${SAVED_APPS:-${EXISTING_APPS:-$DEFAULT_APPS}}"
	prompt SITE_NAME "Frappe 站点名称（通常使用域名）" "${SAVED_SITE_NAME:-${EXISTING_SITE_NAME:-$DEFAULT_SITE_NAME}}"
	prompt BIND_ADDRESS "HTTP 监听地址；使用 0.0.0.0 可直接对外开放" \
		"${SAVED_BIND_ADDRESS:-${EXISTING_BIND_ADDRESS:-$DEFAULT_BIND_ADDRESS}}"
	prompt HTTP_PORT "HTTP 端口" "${SAVED_HTTP_PORT:-${EXISTING_HTTP_PORT:-$DEFAULT_HTTP_PORT}}"
	prompt FRAPPE_DOCKER_REPO "frappe_docker 仓库地址" "${SAVED_FRAPPE_DOCKER_REPO:-$DEFAULT_FRAPPE_DOCKER_REPO}"
	prompt FRAPPE_DOCKER_REF "frappe_docker 分支、标签或提交" "$frappe_docker_ref_default"
	prompt DOCKER_SUBNET "部署专用 Docker 子网" "${SAVED_DOCKER_SUBNET:-${EXISTING_DOCKER_SUBNET:-$DEFAULT_DOCKER_SUBNET}}"

	if "$ADOPT_EXISTING_SITE"; then
		prompt ADOPT_SOURCE_COMPOSE "旧 frappe_docker Compose 文件" "${EXISTING_ADOPT_SOURCE_COMPOSE:-${SAVED_ADOPT_SOURCE_COMPOSE:-}}"
		prompt ADOPT_SOURCE_VOLUME "旧 sites Docker volume" "${EXISTING_ADOPT_SOURCE_VOLUME:-${SAVED_ADOPT_SOURCE_VOLUME:-}}"
		prompt ADOPT_TARGET_VOLUME "新 sites Docker volume" \
			"${EXISTING_ADOPT_TARGET_VOLUME:-${SAVED_ADOPT_TARGET_VOLUME:-tsuite-${SITE_NAME//./-}-sites}}"
		prompt ADOPT_DB_HOST "现有 PostgreSQL 地址" "${EXISTING_ADOPT_DB_HOST:-${SAVED_ADOPT_DB_HOST:-}}"
		prompt ADOPT_NETWORK_NAME "复用的旧 Docker 网络" "${EXISTING_ADOPT_NETWORK_NAME:-${SAVED_ADOPT_NETWORK_NAME:-}}"
		DB_MODE="adopt"
		DB_PORT="5432"
		DB_ADMIN_USER=""
		DB_PASSWORD=""
		ADMIN_PASSWORD=""
		parse_apps
		split_image
		return
	fi

	if "$EXISTING_DEPLOYMENT" && [[ "$EXISTING_DB_MODE" =~ ^(container|local|adopt)$ ]]; then
		DB_MODE="$EXISTING_DB_MODE"
		log "复用已有 PostgreSQL 部署方式：$DB_MODE"
		if [[ "$DB_MODE" == "adopt" ]]; then
			ADOPT_SOURCE_COMPOSE="${EXISTING_ADOPT_SOURCE_COMPOSE:-${SAVED_ADOPT_SOURCE_COMPOSE:-}}"
			ADOPT_SOURCE_VOLUME="${EXISTING_ADOPT_SOURCE_VOLUME:-${SAVED_ADOPT_SOURCE_VOLUME:-}}"
			ADOPT_TARGET_VOLUME="${EXISTING_ADOPT_TARGET_VOLUME:-${SAVED_ADOPT_TARGET_VOLUME:-}}"
			ADOPT_DB_HOST="${EXISTING_ADOPT_DB_HOST:-${SAVED_ADOPT_DB_HOST:-}}"
			ADOPT_NETWORK_NAME="${EXISTING_ADOPT_NETWORK_NAME:-${SAVED_ADOPT_NETWORK_NAME:-}}"
			DB_PORT="${EXISTING_DB_PORT:-$DEFAULT_DB_PORT}"
			DB_ADMIN_USER=""
			DB_PASSWORD=""
			ADMIN_PASSWORD=""
			parse_apps
			split_image
			return
		fi
	else
		printf '\nPostgreSQL 部署方式：\n'
		printf '  1) PostgreSQL 容器（推荐，迁移和备份更简单）\n'
		printf '  2) 安装在 Ubuntu 本机\n'
		if [[ "${SAVED_DB_MODE:-${EXISTING_DB_MODE:-$DEFAULT_DB_MODE}}" == "local" ]]; then
			db_choice_default="2"
		fi
		read -r -p "请选择 [$db_choice_default]: " db_choice
		case "${db_choice:-$db_choice_default}" in
			1) DB_MODE="container" ;;
			2) DB_MODE="local" ;;
			*) die "数据库选项无效" ;;
		esac
	fi

	prompt DB_PORT "PostgreSQL 端口" "${SAVED_DB_PORT:-${EXISTING_DB_PORT:-$DEFAULT_DB_PORT}}"
	if [[ "$DB_MODE" == "local" ]]; then
		prompt DB_ADMIN_USER "用于创建站点数据库的 PostgreSQL 管理用户" \
			"${SAVED_DB_ADMIN_USER:-${EXISTING_DB_ADMIN_USER:-$DEFAULT_DB_ADMIN_USER}}"
	else
		DB_ADMIN_USER="postgres"
	fi

	generated_db_password="$(random_secret)"
	generated_admin_password="$(random_secret)"
	if database_password_is_valid "${EXISTING_DB_PASSWORD:-}"; then
		DB_PASSWORD="$EXISTING_DB_PASSWORD"
		if confirm "是否修改 PostgreSQL 管理密码？" "no"; then
			prompt_database_password DB_PASSWORD "新的 PostgreSQL 管理密码"
			DB_PASSWORD_CHANGED=true
		fi
	else
		if [[ -n "${EXISTING_DB_PASSWORD:-}" ]]; then
			warn "已有 PostgreSQL 管理密码包含不兼容字符，需要重新输入"
		fi
		prompt_database_password DB_PASSWORD "PostgreSQL 管理密码" "$generated_db_password"
	fi
	if "$EXISTING_DEPLOYMENT"; then
		ADMIN_PASSWORD="$generated_admin_password"
	else
		prompt_secret ADMIN_PASSWORD "Frappe Administrator 初始密码" "$generated_admin_password"
	fi

	parse_apps
	split_image
}

write_deployment_inputs() {
	local input_file="$DEPLOY_DIR/deployment.inputs"
	local apps_csv
	"$DRY_RUN" && return 0
	apps_csv="$(IFS=,; printf '%s' "${APP_LIST[*]}")"
	run install -d -m 0750 "$DEPLOY_DIR"
	{
		printf 'INPUT_IMAGE=%s\n' "$IMAGE"
		printf 'INPUT_APPS=%s\n' "$apps_csv"
		printf 'INPUT_SITE_NAME=%s\n' "$SITE_NAME"
		printf 'INPUT_BIND_ADDRESS=%s\n' "$BIND_ADDRESS"
		printf 'INPUT_HTTP_PORT=%s\n' "$HTTP_PORT"
		printf 'INPUT_FRAPPE_DOCKER_REPO=%s\n' "$FRAPPE_DOCKER_REPO"
		printf 'INPUT_FRAPPE_DOCKER_REF=%s\n' "$FRAPPE_DOCKER_REF"
		printf 'INPUT_DOCKER_SUBNET=%s\n' "$DOCKER_SUBNET"
		printf 'INPUT_DB_MODE=%s\n' "$DB_MODE"
		printf 'INPUT_DB_PORT=%s\n' "$DB_PORT"
		printf 'INPUT_DB_ADMIN_USER=%s\n' "$DB_ADMIN_USER"
		if [[ "$DB_MODE" == "adopt" ]]; then
			printf 'INPUT_ADOPT_SOURCE_COMPOSE=%s\n' "$ADOPT_SOURCE_COMPOSE"
			printf 'INPUT_ADOPT_SOURCE_VOLUME=%s\n' "$ADOPT_SOURCE_VOLUME"
			printf 'INPUT_ADOPT_TARGET_VOLUME=%s\n' "$ADOPT_TARGET_VOLUME"
			printf 'INPUT_ADOPT_DB_HOST=%s\n' "$ADOPT_DB_HOST"
			printf 'INPUT_ADOPT_NETWORK_NAME=%s\n' "$ADOPT_NETWORK_NAME"
		fi
	} >"$input_file"
	chmod 600 "$input_file"
}

prepare_dry_run_workspace() {
	TARGET_DEPLOY_DIR="$DEPLOY_DIR"
	"$DRY_RUN" || return 0
	DEPLOY_DIR="$(mktemp -d /tmp/tsuite-deploy-dry-run.XXXXXX)"
	log "dry-run 配置文件将写入 $DEPLOY_DIR"
}

show_summary() {
	printf '\n即将执行以下部署：\n'
	printf '  部署目录: %s\n' "$DEPLOY_DIR"
	printf '  镜像: %s:%s\n' "$IMAGE_REPOSITORY" "$IMAGE_TAG"
	printf '  应用: %s\n' "${APP_LIST[*]}"
	printf '  站点: %s\n' "$SITE_NAME"
	printf '  访问地址: http://%s:%s（Host: %s）\n' "$BIND_ADDRESS" "$HTTP_PORT" "$SITE_NAME"
	printf '  PostgreSQL: %s\n' "$DB_MODE"
	printf '  Docker 子网: %s\n' "$DOCKER_SUBNET"
	printf '  代理: %s\n' "$PROXY_ENABLED"
	printf '  frappe_docker: %s @ %s\n' "$FRAPPE_DOCKER_REPO" "$FRAPPE_DOCKER_REF"
	if "$EXISTING_DEPLOYMENT"; then
		printf '  当前镜像: %s\n' "${PREVIOUS_IMAGE:-未知}"
		if [[ "$PREVIOUS_IMAGE" != "$IMAGE_REPOSITORY:$IMAGE_TAG" ]]; then
			printf '  操作类型: 镜像升级\n'
		else
			printf '  操作类型: 使用同一镜像重新部署\n'
		fi
	fi

	if [[ "$BIND_ADDRESS" == "0.0.0.0" ]]; then
		warn "Docker 发布端口可能绕过 UFW；请使用云防火墙或 DOCKER-USER 链限制访问"
	fi
	if ! "$ASSUME_YES"; then
		confirm "确认开始部署？" "yes" || die "用户取消部署"
	fi
}

apply_apt_proxy() {
	local proxy_file="/etc/apt/apt.conf.d/90-tsuite-deploy-proxy"
	if ! "$PROXY_ENABLED"; then
		run rm -f "$proxy_file"
		return
	fi
	export HTTP_PROXY="$HTTP_PROXY_VALUE"
	export HTTPS_PROXY="$HTTPS_PROXY_VALUE"
	export NO_PROXY="$NO_PROXY_VALUE"
	export http_proxy="$HTTP_PROXY_VALUE"
	export https_proxy="$HTTPS_PROXY_VALUE"
	export no_proxy="$NO_PROXY_VALUE"

	if "$DRY_RUN"; then
		printf '[dry-run] 写入 %s\n' "$proxy_file"
		return
	fi
	{
		[[ -z "$HTTP_PROXY_VALUE" ]] || printf 'Acquire::http::Proxy "%s";\n' "$HTTP_PROXY_VALUE"
		[[ -z "$HTTPS_PROXY_VALUE" ]] || printf 'Acquire::https::Proxy "%s";\n' "$HTTPS_PROXY_VALUE"
	} >"$proxy_file"
	chmod 600 "$proxy_file"
}

systemd_escape() {
	local value="$1"
	value="${value//\\/\\\\}"
	value="${value//\"/\\\"}"
	value="${value//%/%%}"
	printf '%s' "$value"
}

apply_docker_proxy() {
	local dropin_dir="/etc/systemd/system/docker.service.d"
	local dropin="$dropin_dir/tsuite-deploy-proxy.conf"
	if ! "$PROXY_ENABLED"; then
		if [[ -f "$dropin" ]]; then
			run rm -f "$dropin"
			run systemctl daemon-reload
			run systemctl restart docker
		fi
		return
	fi
	if "$DRY_RUN"; then
		printf '[dry-run] 写入 %s 并重启 Docker\n' "$dropin"
		return
	fi
	install -d -m 0755 "$dropin_dir"
	local desired_dropin
	desired_dropin="$(mktemp /tmp/tsuite-deploy-docker-proxy.XXXXXX)"
	{
		printf '[Service]\n'
		[[ -z "$HTTP_PROXY_VALUE" ]] ||
			printf 'Environment="HTTP_PROXY=%s"\n' "$(systemd_escape "$HTTP_PROXY_VALUE")"
		[[ -z "$HTTPS_PROXY_VALUE" ]] ||
			printf 'Environment="HTTPS_PROXY=%s"\n' "$(systemd_escape "$HTTPS_PROXY_VALUE")"
		printf 'Environment="NO_PROXY=%s"\n' "$(systemd_escape "$NO_PROXY_VALUE")"
	} >"$desired_dropin"
	if [[ -f "$dropin" ]] && cmp -s "$desired_dropin" "$dropin"; then
		rm -f "$desired_dropin"
		log "Docker 代理配置未变化，无需重启 Docker"
		return
	fi
	install -m 0600 "$desired_dropin" "$dropin"
	rm -f "$desired_dropin"
	systemctl daemon-reload
	systemctl restart docker
}

install_base_packages() {
	log "检查基础软件"
	run apt-get update
	run apt-get install -y ca-certificates curl git jq openssl python3 tar
}

configure_docker_repository() {
	run install -m 0755 -d /etc/apt/keyrings
	if "$DRY_RUN"; then
		printf '[dry-run] 下载 Docker 官方 GPG 密钥并配置 apt 仓库\n'
		return
	fi
	curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
	chmod a+r /etc/apt/keyrings/docker.asc
	# shellcheck disable=SC1091
	. /etc/os-release
	cat >/etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: ${UBUNTU_CODENAME:-$VERSION_CODENAME}
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF
}

install_docker() {
	if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
		log "Docker 和 Compose 已安装"
		run systemctl enable --now docker
		return
	fi

	log "安装 Docker Engine 和 Compose 插件"
	configure_docker_repository
	run apt-get update
	run apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
	run systemctl enable --now docker
}

check_capacity() {
	local memory_mb
	local free_gb
	local capacity_path="${DEPLOY_DIR%/*}"
	[[ -n "$capacity_path" ]] || capacity_path="/"
	while [[ ! -d "$capacity_path" && "$capacity_path" != "/" ]]; do
		capacity_path="${capacity_path%/*}"
		[[ -n "$capacity_path" ]] || capacity_path="/"
	done
	memory_mb="$(awk '/MemTotal/ {print int($2 / 1024)}' /proc/meminfo)"
	free_gb="$(df -Pk "$capacity_path" 2>/dev/null | awk 'NR==2 {print int($4 / 1024 / 1024)}')"
	((memory_mb >= 2048)) || warn "内存少于 2 GB，构建索引或迁移时可能失败"
	[[ -z "$free_gb" || "$free_gb" -ge 10 ]] || warn "部署磁盘可用空间少于 10 GB"
	case "$(uname -m)" in
		x86_64 | amd64) ;;
		*) warn "当前架构为 $(uname -m)，请确认应用镜像包含对应平台" ;;
	esac
}

compose_args_from_state() {
	local root="$1"
	COMPOSE_ARGS=(--env-file "$root/.env" -p frappe -f "$root/frappe_docker/compose.yaml")
	COMPOSE_ARGS+=(-f "$root/frappe_docker/overrides/compose.redis.yaml")
	if [[ "${STATE_DB_MODE:-container}" == "container" ]]; then
		COMPOSE_ARGS+=(-f "$root/frappe_docker/overrides/compose.postgres.yaml")
	fi
	COMPOSE_ARGS+=(-f "$root/compose.generated.yaml")
	if [[ -f "$root/compose.proxy.yaml" ]]; then
		COMPOSE_ARGS+=(-f "$root/compose.proxy.yaml")
	fi
}

backup_existing_site() {
	"$DRY_RUN" && return 0
	"$EXISTING_DEPLOYMENT" || return 0
	[[ -f "$DEPLOY_DIR/frappe_docker/compose.yaml" ]] || return 0

	STATE_DB_MODE="${EXISTING_DB_MODE:-container}"
	compose_args_from_state "$DEPLOY_DIR"
	if docker compose "${COMPOSE_ARGS[@]}" ps --status running backend --quiet 2>/dev/null |
		grep -q .; then
		if ! docker compose "${COMPOSE_ARGS[@]}" exec -T backend \
			test -f "/home/frappe/frappe-bench/sites/${EXISTING_SITE_NAME:-$SITE_NAME}/site_config.json"; then
			return
		fi
		log "升级前备份站点 ${EXISTING_SITE_NAME:-$SITE_NAME}"
		backup_running_site "${EXISTING_SITE_NAME:-$SITE_NAME}"
	else
		if [[ "$STATE_DB_MODE" == "adopt" ]]; then
			local stopped_backend_id
			stopped_backend_id="$(docker ps -aq \
				--filter 'label=com.docker.compose.project=frappe' \
				--filter 'label=com.docker.compose.service=backend' | sed -n '1p')"
			[[ -n "$stopped_backend_id" ]] ||
				die "接管模式的 backend 已停止且找不到既有容器，无法安全完成升级前备份"
			log "临时启动既有 backend 容器以探测 PostgreSQL 版本并备份"
			docker start "$stopped_backend_id" >/dev/null
			if ! (backup_running_site "${EXISTING_SITE_NAME:-$SITE_NAME}"); then
				docker stop "$stopped_backend_id" >/dev/null 2>&1 || true
				die "临时启动 backend 后备份失败"
			fi
			docker stop "$stopped_backend_id" >/dev/null
			return
		fi
		log "后端当前未运行，使用一次性容器备份站点 ${EXISTING_SITE_NAME:-$SITE_NAME}"
		run docker compose "${COMPOSE_ARGS[@]}" run --rm backend \
			bench --site "${EXISTING_SITE_NAME:-$SITE_NAME}" backup --with-files
	fi
}

backup_running_site() {
	local site_name="$1" site_config db_type db_name db_user db_password db_host db_port
	local server_version_num server_major pg_dump_version pg_dump_major
	site_config="$(docker compose "${COMPOSE_ARGS[@]}" exec -T backend cat "/home/frappe/frappe-bench/sites/$site_name/site_config.json")"
	db_type="$(jq -r '.db_type // "postgres"' <<<"$site_config")"
	if [[ "$db_type" != "postgres" ]]; then
		run docker compose "${COMPOSE_ARGS[@]}" exec -T backend bench --site "$site_name" backup --with-files
		return
	fi
	db_name="$(jq -er '.db_name' <<<"$site_config")"
	db_user="$(jq -r '.db_user // .db_name' <<<"$site_config")"
	db_password="$(jq -er '.db_password' <<<"$site_config")"
	db_host="$(jq -r '.db_host // "db"' <<<"$site_config")"
	db_port="$(jq -r '.db_port // 5432' <<<"$site_config")"
	server_version_num="$(docker compose "${COMPOSE_ARGS[@]}" exec -T -e "PGPASSWORD=$db_password" backend \
		psql --no-password --tuples-only --no-align --host "$db_host" --port "$db_port" \
			--username "$db_user" --dbname "$db_name" --command 'SHOW server_version_num;')"
	[[ "$server_version_num" =~ ^[0-9]+$ ]] || die "无法读取 PostgreSQL 服务端版本，升级前备份已中止"
	server_major=$((server_version_num / 10000))
	((server_major >= 10)) || die "不支持自动适配 PostgreSQL $server_version_num 的备份客户端"
	pg_dump_version="$(docker compose "${COMPOSE_ARGS[@]}" exec -T backend pg_dump --version)"
	pg_dump_major="$(sed -nE 's/.* ([0-9]+)(\.[0-9]+)?.*/\1/p' <<<"$pg_dump_version")"
	[[ "$pg_dump_major" =~ ^[0-9]+$ ]] || die "无法识别 backend 中 pg_dump 的版本：$pg_dump_version"
	if ((pg_dump_major >= server_major)); then
		run docker compose "${COMPOSE_ARGS[@]}" exec -T backend bench --site "$site_name" backup --with-files
		return
	fi
	pull_image "$DEFAULT_REGISTRY/library/postgres:$server_major"
	warn "backend 的 pg_dump 为 $pg_dump_major，低于 PostgreSQL $server_major；改用 $DEFAULT_REGISTRY/library/postgres:$server_major 客户端备份"
	backup_postgres_with_compatible_client "$site_name" "$db_name" "$db_user" "$db_password" "$db_host" "$db_port" "$server_major"
}

backup_postgres_with_compatible_client() {
	local site_name="$1" db_name="$2" db_user="$3" db_password="$4" db_host="$5" db_port="$6" server_major="$7"
	local backend_id backend_network backend_uid backend_gid site_path backup_dir site_slug timestamp backup_database backup_config backup_files backup_private_files
	backend_id="$(docker compose "${COMPOSE_ARGS[@]}" ps --quiet backend)"
	[[ -n "$backend_id" ]] || die "无法确定 backend 容器，升级前备份已中止"
	backend_network="$(docker inspect --format '{{range $name, $_ := .NetworkSettings.Networks}}{{println $name}}{{end}}' "$backend_id" | sed -n '1p')"
	[[ -n "$backend_network" ]] || die "无法确定 backend 所在 Docker 网络，升级前备份已中止"
	backend_uid="$(docker compose "${COMPOSE_ARGS[@]}" exec -T backend id -u)"
	backend_gid="$(docker compose "${COMPOSE_ARGS[@]}" exec -T backend id -g)"
	[[ "$backend_uid" =~ ^[0-9]+$ && "$backend_gid" =~ ^[0-9]+$ ]] || die "无法读取 backend 容器用户，升级前备份已中止"
	site_path="/home/frappe/frappe-bench/sites/$site_name"
	backup_dir="$site_path/private/backups"
	site_slug="${site_name//./_}"
	timestamp="$(date -u +%Y%m%d_%H%M%S)"
	backup_database="$backup_dir/$timestamp-$site_slug-database.sql.gz"
	backup_config="$backup_dir/$timestamp-$site_slug-site_config_backup.json"
	backup_files="$backup_dir/$timestamp-$site_slug-files.tar"
	backup_private_files="$backup_dir/$timestamp-$site_slug-private-files.tar"
	docker compose "${COMPOSE_ARGS[@]}" exec -T -e "BACKUP_DIR=$backup_dir" -e "BACKUP_DATABASE=$backup_database" backend \
		bash -o pipefail -ceu 'mkdir -p "$BACKUP_DIR"; printf "%s\\n" "-- begin frappe metadata" "-- [frappe]" "-- version = compatible-pg-client" "-- branch = N/A" "-- end frappe metadata" "--" | gzip >"$BACKUP_DATABASE"'
	if ! docker run --rm --network "$backend_network" --add-host "host.docker.internal:host-gateway" \
		--volumes-from "$backend_id" --user "$backend_uid:$backend_gid" -e "PGPASSWORD=$db_password" \
		-e "PGHOST=$db_host" -e "PGPORT=$db_port" -e "PGUSER=$db_user" -e "PGDATABASE=$db_name" \
		-e "BACKUP_DATABASE=$backup_database" "$DEFAULT_REGISTRY/library/postgres:$server_major" \
		bash -o pipefail -ceu 'pg_dump --no-password | gzip >>"$BACKUP_DATABASE"'; then
		docker compose "${COMPOSE_ARGS[@]}" exec -T -e "BACKUP_DATABASE=$backup_database" backend bash -ceu 'rm -f "$BACKUP_DATABASE"'
		die "兼容 PostgreSQL 客户端的数据库备份失败，升级已中止"
	fi
	docker compose "${COMPOSE_ARGS[@]}" exec -T -e "BACKUP_CONFIG=$backup_config" -e "BACKUP_FILES=$backup_files" \
		-e "BACKUP_PRIVATE_FILES=$backup_private_files" -e "SITE_PATH=$site_path" backend bash -o pipefail -ceu '
			cp "$SITE_PATH/site_config.json" "$BACKUP_CONFIG"
			tar -cf "$BACKUP_FILES" "$SITE_PATH/public/files"
			tar -cf "$BACKUP_PRIVATE_FILES" "$SITE_PATH/private/files"
		'
}

capture_rollback_images() {
	"$DRY_RUN" && return 0
	"$EXISTING_DEPLOYMENT" || return 0

	local containers images image_id
	local -a container_ids
	if containers="$(docker ps -aq --filter 'label=com.docker.compose.project=frappe')" &&
		[[ -n "$containers" ]]; then
		mapfile -t container_ids <<<"$containers"
		if images="$(docker container inspect --format '{{.Image}}' "${container_ids[@]}" | sort -u)" &&
			[[ -n "$images" ]]; then
			while read -r image_id; do
				if [[ ! "$image_id" =~ ^sha256:[a-f0-9]{64}$ ]]; then
					ROLLBACK_IMAGE_IDS=()
					break
				fi
				ROLLBACK_IMAGE_IDS+=("$image_id")
			done <<<"$images"
		fi
	fi
	if ((${#ROLLBACK_IMAGE_IDS[@]} == 0)); then
		warn "Could not capture the previous deployment's image IDs. Post-deployment cleanup will be skipped."
	fi
}

create_upgrade_snapshot() {
	"$DRY_RUN" && return 0
	"$EXISTING_DEPLOYMENT" || return 0

	ROLLBACK_DIR="$DEPLOY_DIR/rollback/$(date -u +%Y%m%dT%H%M%SZ)"
	install -d -m 0700 "$ROLLBACK_DIR"
	local file
	for file in .env compose.generated.yaml compose.proxy.yaml deployment.state; do
		if [[ -f "$DEPLOY_DIR/$file" ]]; then
			cp -a "$DEPLOY_DIR/$file" "$ROLLBACK_DIR/$file"
		fi
	done
	printf '%s\n' "$PREVIOUS_FRAPPE_DOCKER_COMMIT" >"$ROLLBACK_DIR/frappe_docker.commit"
	chmod 600 "$ROLLBACK_DIR/frappe_docker.commit"
	if ((${#ROLLBACK_IMAGE_IDS[@]})); then
		printf '%s\n' "${ROLLBACK_IMAGE_IDS[@]}" >"$ROLLBACK_DIR/image-ids.txt"
	fi
}

download_frappe_docker() {
	local repo_dir="$DEPLOY_DIR/frappe_docker"
	local archive_url
	local archive_file
	local extracted_dir
	local temporary_dir
	log "下载 frappe_docker"
	run install -d -m 0750 "$DEPLOY_DIR"
	if "$DRY_RUN"; then
		printf '[dry-run] git clone/fetch %s，并检出 %s；失败时回退到 GitHub 源码归档\n' \
			"$FRAPPE_DOCKER_REPO" "$FRAPPE_DOCKER_REF"
		return
	fi
	if [[ -d "$repo_dir/.git" ]]; then
		if [[ -n "$(git -C "$repo_dir" status --porcelain)" ]]; then
			die "$repo_dir 存在未提交修改，请先处理后再升级"
		fi
		if [[ "$FRAPPE_DOCKER_REF" =~ ^[a-f0-9]{40}$ ]] &&
			[[ "$(git -C "$repo_dir" rev-parse HEAD)" == "$FRAPPE_DOCKER_REF" ]]; then
			FRAPPE_DOCKER_COMMIT="$FRAPPE_DOCKER_REF"
			log "frappe_docker 已处于目标提交，跳过网络更新"
			return
		fi
		if git -C "$repo_dir" remote set-url origin "$FRAPPE_DOCKER_REPO" &&
			git -C "$repo_dir" fetch --force --tags origin &&
			git -C "$repo_dir" fetch --force origin "$FRAPPE_DOCKER_REF" &&
			git -C "$repo_dir" checkout --detach FETCH_HEAD; then
			FRAPPE_DOCKER_COMMIT="$(git -C "$repo_dir" rev-parse HEAD)"
			return
		fi
	else
		if git clone --filter=blob:none "$FRAPPE_DOCKER_REPO" "$repo_dir" &&
			git -C "$repo_dir" fetch --force origin "$FRAPPE_DOCKER_REF" &&
			git -C "$repo_dir" checkout --detach FETCH_HEAD; then
			FRAPPE_DOCKER_COMMIT="$(git -C "$repo_dir" rev-parse HEAD)"
			return
		fi
	fi

	if [[ ! "$FRAPPE_DOCKER_REPO" =~ ^https://github[.]com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)[.]git$ ]]; then
		die "无法通过 Git 下载 frappe_docker，且仅 GitHub HTTPS 仓库支持源码归档回退"
	fi
	archive_url="https://codeload.github.com/${BASH_REMATCH[1]}/${BASH_REMATCH[2]}/tar.gz/$FRAPPE_DOCKER_REF"
	warn "Git 下载失败，回退到 GitHub 源码归档：$archive_url"
	rm -rf "$repo_dir"
	temporary_dir="$(mktemp -d "$DEPLOY_DIR/.frappe-docker-archive.XXXXXX")"
	archive_file="$temporary_dir/frappe_docker.tar.gz"
	extracted_dir="$temporary_dir/extracted"
	mkdir "$extracted_dir"
	if ! curl --proto '=https' --tlsv1.2 --fail --location --silent --show-error --retry 3 \
		"$archive_url" --output "$archive_file" ||
		! tar -xzf "$archive_file" --strip-components=1 -C "$extracted_dir" ||
		[[ ! -f "$extracted_dir/compose.yaml" ]]; then
		rm -rf "$temporary_dir"
		die "GitHub 源码归档下载或解压失败"
	fi
	mv "$extracted_dir" "$repo_dir"
	rm -rf "$temporary_dir"
	FRAPPE_DOCKER_COMMIT="archive:$FRAPPE_DOCKER_REF"
}

sql_escape_literal() {
	local value="$1"
	printf '%s' "${value//\'/\'\'}"
}

install_local_postgres() {
	[[ "$DB_MODE" == "local" ]] || return 0
	log "安装并配置本机 PostgreSQL"
	run apt-get install -y postgresql postgresql-contrib
	if "$DRY_RUN"; then
		printf '[dry-run] 创建 PostgreSQL 管理角色 %s，监听 Docker 网关并允许子网 %s\n' \
			"$DB_ADMIN_USER" "$DOCKER_SUBNET"
		return
	fi

	local escaped_password
	local hba_file
	escaped_password="$(sql_escape_literal "$DB_PASSWORD")"
	runuser -u postgres -- psql -v ON_ERROR_STOP=1 <<SQL
DO \$\$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '$DB_ADMIN_USER') THEN
        CREATE ROLE "$DB_ADMIN_USER" LOGIN SUPERUSER PASSWORD '$escaped_password';
    ELSE
        ALTER ROLE "$DB_ADMIN_USER" WITH LOGIN SUPERUSER PASSWORD '$escaped_password';
    END IF;
END
\$\$;
ALTER SYSTEM SET listen_addresses = '*';
SQL
	hba_file="$(runuser -u postgres -- psql -Atqc 'SHOW hba_file;')"
	sed -i '/^# BEGIN tsuie_deploy$/,/^# END tsuie_deploy$/d' "$hba_file"
	sed -i '/^# BEGIN tsuite_deploy$/,/^# END tsuite_deploy$/d' "$hba_file"
	{
		printf '\n# BEGIN tsuite_deploy\n'
		printf 'host all all %s scram-sha-256\n' "$DOCKER_SUBNET"
		printf '# END tsuite_deploy\n'
	} >>"$hba_file"
	systemctl restart postgresql
}

find_adopt_source_backend() {
	local container_id
	while IFS= read -r container_id; do
		[[ -n "$container_id" ]] || continue
		if docker exec "$container_id" \
			test -f "/home/frappe/frappe-bench/sites/$SITE_NAME/site_config.json"; then
			printf '%s\n' "$container_id"
			return 0
		fi
	done < <(docker ps --filter 'label=com.docker.compose.service=backend' --format '{{.ID}}')
	return 1
}

backup_adopted_database_with_postgres_client() {
	local backend_container="$1"
	local source_mountpoint
	local site_config
	local db_name
	local db_host
	local db_port
	local db_user
	local db_password
	local backup_name
	local server_version_num
	local server_major

	source_mountpoint="$(docker volume inspect -f '{{ .Mountpoint }}' "$ADOPT_SOURCE_VOLUME")"
	site_config="$source_mountpoint/$SITE_NAME/site_config.json"
	[[ -f "$site_config" ]] || die "旧 sites volume 中缺少站点配置: $SITE_NAME"
	db_name="$(jq -er '.db_name // empty' "$site_config")" || die "无法读取旧站点数据库名"
	db_host="$(jq -r '.db_host // empty' "$site_config")"
	db_host="${db_host:-$ADOPT_DB_HOST}"
	db_port="$(jq -r '.db_port // empty' "$site_config")"
	db_port="${db_port:-5432}"
	db_user="$(jq -er '.db_user // empty' "$site_config")" || die "无法读取旧站点数据库用户"
	db_password="$(jq -er '.db_password // empty' "$site_config")" || die "无法读取旧站点数据库密码"
	backup_name="$(date -u +%Y%m%d_%H%M%S)-${SITE_NAME}-database.sql.gz"
	server_version_num="$(docker exec -e "PGPASSWORD=$db_password" "$backend_container" \
		psql --no-password --tuples-only --no-align --host "$db_host" --port "$db_port" \
			--username "$db_user" --dbname "$db_name" --command 'SHOW server_version_num;')"
	[[ "$server_version_num" =~ ^[0-9]+$ ]] || die "无法读取既有 PostgreSQL 服务端版本"
	server_major=$((server_version_num / 10000))
	((server_major >= 10)) || die "不支持 PostgreSQL $server_version_num 的接管备份"

	warn "旧 backend 的 pg_dump 与数据库版本不兼容，改用 PostgreSQL $server_major 客户端备份数据库"
	pull_image "$DEFAULT_REGISTRY/library/postgres:$server_major"
	docker run --rm --network "$ADOPT_NETWORK_NAME" --add-host "host.docker.internal:host-gateway" \
		-e "PGPASSWORD=$db_password" \
		-v "$ADOPT_SOURCE_VOLUME:/sites" \
		"$DEFAULT_REGISTRY/library/postgres:$server_major" bash -o pipefail -ceu '
			backup_dir="/sites/$1/private/backups"
			mkdir -p "$backup_dir"
			partial="$backup_dir/$6.partial"
			trap '\''rm -f "$partial"'\'' EXIT
			pg_dump --no-password --host "$2" --port "$3" --username "$4" "$5" | gzip > "$partial"
			gzip -t "$partial"
			test -s "$partial"
			mv "$partial" "$backup_dir/$6"
			trap - EXIT
		' _ "$SITE_NAME" "$db_host" "$db_port" "$db_user" "$db_name" "$backup_name"
}

backup_and_clone_adopted_site() {
	"$ADOPT_EXISTING_SITE" || return 0
	log "备份并复制既有站点 $SITE_NAME"
	"$DRY_RUN" && {
		printf '[dry-run] 查找包含站点 %q 的运行中 backend 容器并执行备份\n' "$SITE_NAME"
		printf '[dry-run] 停止旧 Compose，复制 volume %s 到 %s，仅保留 %s\n' \
			"$ADOPT_SOURCE_VOLUME" "$ADOPT_TARGET_VOLUME" "$SITE_NAME"
		return
	}
	local backend_container
	local container_ids=()
	docker volume inspect "$ADOPT_SOURCE_VOLUME" >/dev/null ||
		die "找不到旧 sites volume: $ADOPT_SOURCE_VOLUME"
	docker volume inspect "$ADOPT_TARGET_VOLUME" >/dev/null 2>&1 &&
		die "新 sites volume 已存在，为防止覆盖已中止: $ADOPT_TARGET_VOLUME"
	backend_container="$(find_adopt_source_backend)" ||
		die "找不到包含站点 $SITE_NAME 的运行中旧 backend 容器"
	ADOPT_SOURCE_PROJECT="$(docker inspect --format '{{ index .Config.Labels "com.docker.compose.project" }}' "$backend_container")"
	[[ -n "$ADOPT_SOURCE_PROJECT" ]] ||
		die "旧 backend 容器缺少 Docker Compose 项目标记，无法安全停止旧部署"
	log "备份旧 backend 容器中的站点 $SITE_NAME"
	if ! docker exec "$backend_container" \
		bench --site "$SITE_NAME" backup --with-files; then
		backup_adopted_database_with_postgres_client "$backend_container"
	fi
	mapfile -t container_ids < <(docker ps -aq --filter "label=com.docker.compose.project=$ADOPT_SOURCE_PROJECT")
	((${#container_ids[@]})) || die "找不到旧 Compose 项目 $ADOPT_SOURCE_PROJECT 的容器"
	pull_image "$DEFAULT_REGISTRY/library/alpine:3.20"
	docker stop "${container_ids[@]}"
	ADOPT_SOURCE_STOPPED=true
	docker volume create "$ADOPT_TARGET_VOLUME" >/dev/null
	docker run --rm \
		-v "$ADOPT_SOURCE_VOLUME:/from:ro" \
		-v "$ADOPT_TARGET_VOLUME:/to" \
		"$DEFAULT_REGISTRY/library/alpine:3.20" sh -ec '
			cp -a /from/. /to/
			find /to -mindepth 1 -maxdepth 1 -type d -name "*" \
				! -name "'"$SITE_NAME"'" -exec sh -c "[ -f \"\$1/site_config.json\" ] && rm -rf \"\$1\" || true" _ {} \;
		'
	test -f "$(docker volume inspect -f '{{ .Mountpoint }}' "$ADOPT_TARGET_VOLUME")/$SITE_NAME/site_config.json" ||
		die "复制后的 sites volume 缺少生产站点配置"
}

yaml_quote() {
	python3 -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$1"
}

write_env_file() {
	local env_file="$DEPLOY_DIR/.env"
	{
		printf 'CUSTOM_IMAGE=%s\n' "$IMAGE_REPOSITORY"
		printf 'CUSTOM_TAG=%s\n' "$IMAGE_TAG"
		printf 'POSTGRES_IMAGE=%s\n' "$POSTGRES_IMAGE"
		printf 'REDIS_IMAGE=%s\n' "$REDIS_IMAGE"
		printf 'ERPNEXT_VERSION=\n'
		printf 'PULL_POLICY=missing\n'
		printf 'RESTART_POLICY=unless-stopped\n'
		printf 'DB_PASSWORD=%s\n' "$DB_PASSWORD"
		printf 'HTTP_PUBLISH_PORT=%s\n' "$HTTP_PORT"
	} >"$env_file"
	chmod 600 "$env_file"
}

write_generated_compose() {
	local compose_file="$DEPLOY_DIR/compose.generated.yaml"
	local db_host="db"
	if [[ "$DB_MODE" == "local" ]]; then
		db_host="host.docker.internal"
	elif [[ "$DB_MODE" == "adopt" ]]; then
		db_host="$ADOPT_DB_HOST"
	fi

	{
		cat <<EOF
services:
  redis-cache:
    image: $(yaml_quote "$REDIS_IMAGE")
  redis-queue:
    image: $(yaml_quote "$REDIS_IMAGE")
  configurator:
    environment:
      DB_HOST: $(yaml_quote "$db_host")
      DB_PORT: $(yaml_quote "$DB_PORT")
    extra_hosts:
      - "host.docker.internal:host-gateway"
  backend:
    extra_hosts:
      - "host.docker.internal:host-gateway"
  frontend:
    ports:
      - $(yaml_quote "$BIND_ADDRESS:$HTTP_PORT:8080")
    extra_hosts:
      - "host.docker.internal:host-gateway"
  websocket:
    extra_hosts:
      - "host.docker.internal:host-gateway"
  queue-short:
    extra_hosts:
      - "host.docker.internal:host-gateway"
  queue-long:
    extra_hosts:
      - "host.docker.internal:host-gateway"
  scheduler:
    extra_hosts:
      - "host.docker.internal:host-gateway"

EOF
		if [[ "$DB_MODE" == "container" ]]; then
			printf '  db:\n    image: %s\n\n' "$(yaml_quote "$POSTGRES_IMAGE")"
		fi
		cat <<EOF
networks:
  default:
    ipam:
      config:
        - subnet: $(yaml_quote "$DOCKER_SUBNET")
EOF
		if [[ "$DB_MODE" == "adopt" ]]; then
			cat <<EOF
volumes:
  sites:
    external: true
    name: $(yaml_quote "$ADOPT_TARGET_VOLUME")
EOF
		fi
	} >"$compose_file"
	chmod 640 "$compose_file"
}

write_proxy_compose() {
	local proxy_file="$DEPLOY_DIR/compose.proxy.yaml"
	if ! "$PROXY_ENABLED"; then
		run rm -f "$proxy_file"
		return
	fi
	local combined_no_proxy="$NO_PROXY_VALUE,db,redis-cache,redis-queue,backend,frontend,websocket,$SITE_NAME"
	local service
	{
		printf 'services:\n'
		for service in configurator backend frontend websocket queue-short queue-long scheduler; do
			printf '  %s:\n' "$service"
			printf '    environment:\n'
			printf '      HTTP_PROXY: %s\n' "$(yaml_quote "$HTTP_PROXY_VALUE")"
			printf '      HTTPS_PROXY: %s\n' "$(yaml_quote "$HTTPS_PROXY_VALUE")"
			printf '      NO_PROXY: %s\n' "$(yaml_quote "$combined_no_proxy")"
			printf '      http_proxy: %s\n' "$(yaml_quote "$HTTP_PROXY_VALUE")"
			printf '      https_proxy: %s\n' "$(yaml_quote "$HTTPS_PROXY_VALUE")"
			printf '      no_proxy: %s\n' "$(yaml_quote "$combined_no_proxy")"
		done
	} >"$proxy_file"
	chmod 640 "$proxy_file"
}

write_state() {
	local state_file="$DEPLOY_DIR/deployment.state"
	local apps_csv
	apps_csv="$(IFS=,; printf '%s' "${APP_LIST[*]}")"
	{
		printf 'STATE_DB_MODE=%s\n' "$DB_MODE"
		printf 'STATE_DB_PORT=%s\n' "$DB_PORT"
		printf 'STATE_DB_ADMIN_USER=%s\n' "$DB_ADMIN_USER"
		printf 'STATE_SITE_NAME=%s\n' "$SITE_NAME"
		printf 'STATE_IMAGE=%s\n' "$IMAGE_REPOSITORY:$IMAGE_TAG"
		printf 'STATE_APPS=%s\n' "$apps_csv"
		printf 'STATE_BIND_ADDRESS=%s\n' "$BIND_ADDRESS"
		printf 'STATE_HTTP_PORT=%s\n' "$HTTP_PORT"
		printf 'STATE_DOCKER_SUBNET=%s\n' "$DOCKER_SUBNET"
		printf 'STATE_FRAPPE_DOCKER_COMMIT=%s\n' "${FRAPPE_DOCKER_COMMIT:-dry-run}"
		if [[ "$DB_MODE" == "adopt" ]]; then
			printf 'STATE_ADOPT_SOURCE_COMPOSE=%s\n' "$ADOPT_SOURCE_COMPOSE"
			printf 'STATE_ADOPT_SOURCE_VOLUME=%s\n' "$ADOPT_SOURCE_VOLUME"
			printf 'STATE_ADOPT_TARGET_VOLUME=%s\n' "$ADOPT_TARGET_VOLUME"
			printf 'STATE_ADOPT_DB_HOST=%s\n' "$ADOPT_DB_HOST"
			printf 'STATE_ADOPT_NETWORK_NAME=%s\n' "$ADOPT_NETWORK_NAME"
		fi
	} >"$state_file"
	chmod 600 "$state_file"
}

prepare_compose() {
	STATE_DB_MODE="$DB_MODE"
	compose_args_from_state "$DEPLOY_DIR"
	run docker compose "${COMPOSE_ARGS[@]}" config --quiet
	"$DRY_RUN" && return 0
	local images dependency_image
	images="$(docker compose "${COMPOSE_ARGS[@]}" config --images)" || die "无法读取部署镜像清单"
	[[ -n "$images" ]] || die "部署镜像清单为空"
	log "在重建服务前检查全部镜像"
	while read -r dependency_image; do
		[[ -n "$dependency_image" ]] || continue
		docker manifest inspect "$dependency_image" >/dev/null ||
			die "镜像不可读取：$dependency_image；先同步原版本并检查只读登录"
	done < <(sort -u <<<"$images")
}

pull_image() {
	local requested_image="$1"
	log "拉取应用镜像"
	if run docker pull "$requested_image"; then
		return
	fi
	"$DRY_RUN" && return

	local registry_server="${requested_image%%/*}"
	if [[ "$requested_image" != */* || ( "$registry_server" != *.* && "$registry_server" != *:* && "$registry_server" != localhost ) ]]; then
		registry_server="docker.io"
	fi
	local registry_user registry_token
	local credentials_file="$DEPLOY_DIR/.registry-credentials"
	local username_key=REGISTRY_USERNAME password_key=REGISTRY_PASSWORD
	local username_default=registry-pull
	if [[ "$registry_server" == ghcr.io ]]; then
		credentials_file="$DEPLOY_DIR/.ghcr-credentials"
		username_key=GHCR_USERNAME
		password_key=GHCR_TOKEN
		username_default="${SUDO_USER:-${USER:-}}"
	fi
	if [[ -f "$credentials_file" && ! -L "$credentials_file" && -O "$credentials_file" ]] &&
		[[ "$(stat -c '%a' "$credentials_file")" == "600" ]]; then
		if [[ "$registry_server" == ghcr.io || "$(read_config_value "$credentials_file" REGISTRY_SERVER)" == "$registry_server" ]]; then
			registry_user="$(read_config_value "$credentials_file" "$username_key")"
			registry_token="$(read_config_value "$credentials_file" "$password_key")"
			if [[ -n "$registry_user" && -n "$registry_token" ]]; then
				log "使用已保存的 $registry_server 只读凭据登录"
				if printf '%s' "$registry_token" | docker login "$registry_server" -u "$registry_user" --password-stdin; then
					unset registry_token
					run docker pull "$requested_image" ||
						die "登录成功，但目标镜像不可用；请先同步该版本，不会自动切换上游或升级版本"
					return
				fi
				warn "已保存的镜像仓库凭据登录失败，需要重新输入"
			fi
		fi
	elif [[ -e "$credentials_file" ]]; then
		warn "镜像仓库凭据文件权限或所有者不安全，已忽略"
	fi

	prompt registry_user "$registry_server 只读用户名" "$username_default"
	prompt_secret registry_token "$registry_server 只读密码或 Token"
	[[ -n "$registry_token" ]] || die "镜像仓库凭据不能为空"
	if ! printf '%s' "$registry_token" | docker login "$registry_server" -u "$registry_user" --password-stdin; then
		unset registry_token
		die "$registry_server 登录失败，请检查只读账号"
	fi
	local credentials_temp
	credentials_temp="$(mktemp "$DEPLOY_DIR/.registry-credentials.XXXXXX")"
	{
		printf 'REGISTRY_SERVER=%s\n' "$registry_server"
		printf '%s=%s\n' "$username_key" "$registry_user"
		printf '%s=%s\n' "$password_key" "$registry_token"
	} >"$credentials_temp"
	chmod 600 "$credentials_temp"
	mv "$credentials_temp" "$credentials_file"
	unset registry_token
	run docker pull "$requested_image" ||
		die "目标镜像不可用；请先同步该版本，不会自动切换上游或升级版本"
}

login_and_pull_image() {
	pull_image "$IMAGE_REPOSITORY:$IMAGE_TAG"
}

wait_for_backend() {
	local attempt
	for attempt in $(seq 1 60); do
		if docker compose "${COMPOSE_ARGS[@]}" exec -T backend bench --version >/dev/null 2>&1; then
			return
		fi
		sleep 3
	done
	docker compose "${COMPOSE_ARGS[@]}" ps
	die "后端容器未在预期时间内就绪"
}

site_exists() {
	docker compose "${COMPOSE_ARGS[@]}" exec -T backend \
		test -f "/home/frappe/frappe-bench/sites/$SITE_NAME/site_config.json"
}

update_container_postgres_password() {
	[[ "$DB_MODE" == "container" && "$DB_PASSWORD_CHANGED" == true ]] || return 0
	log "更新 PostgreSQL 容器管理密码"
	docker compose "${COMPOSE_ARGS[@]}" exec -T db \
		psql -U postgres -v ON_ERROR_STOP=1 \
		-c "ALTER ROLE postgres PASSWORD '$DB_PASSWORD';"
}

install_or_upgrade_site() {
	log "启动 Frappe 服务"
	run docker compose "${COMPOSE_ARGS[@]}" up -d
	"$DRY_RUN" && return
	wait_for_backend
	update_container_postgres_password

	if ! site_exists; then
		if [[ "$DB_MODE" == "adopt" ]]; then
			die "接管后的 sites volume 中未找到站点: $SITE_NAME"
		fi
		log "创建站点 $SITE_NAME"
		docker compose "${COMPOSE_ARGS[@]}" exec -T backend \
			bench new-site "$SITE_NAME" \
			--db-type postgres \
			--db-host "$([[ "$DB_MODE" == "local" ]] && printf host.docker.internal || printf db)" \
			--db-port "$DB_PORT" \
			--db-root-username "$DB_ADMIN_USER" \
			--db-root-password "$DB_PASSWORD" \
			--admin-password "$ADMIN_PASSWORD"
		SITE_CREATED=true
	fi

	local installed_apps
	local app
	installed_apps="$(
		docker compose "${COMPOSE_ARGS[@]}" exec -T backend \
			bench --site "$SITE_NAME" list-apps
	)"
	for app in "${APP_LIST[@]}"; do
		if ! grep -Eq "^${app}([[:space:]]|$)" <<<"$installed_apps"; then
			log "安装应用 $app"
			docker compose "${COMPOSE_ARGS[@]}" exec -T backend \
				bench --site "$SITE_NAME" install-app "$app"
		fi
	done

	log "迁移站点"
	docker compose "${COMPOSE_ARGS[@]}" exec -T backend bench --site "$SITE_NAME" migrate
	docker compose "${COMPOSE_ARGS[@]}" exec -T backend \
		bench --site "$SITE_NAME" set-maintenance-mode off
	docker compose "${COMPOSE_ARGS[@]}" exec -T backend bench use "$SITE_NAME"
	docker compose "${COMPOSE_ARGS[@]}" restart backend frontend websocket queue-short queue-long scheduler
}

verify_deployment() {
	"$DRY_RUN" && return
	log "验证部署"
	local attempt
	local probe_host="127.0.0.1"
	if [[ "$BIND_ADDRESS" != "0.0.0.0" && "$BIND_ADDRESS" != "::" ]]; then
		probe_host="$BIND_ADDRESS"
	fi
	for attempt in $(seq 1 30); do
		if curl --noproxy "*" -fsS -H "Host: $SITE_NAME" \
			"http://$probe_host:$HTTP_PORT/api/method/ping" >/dev/null; then
			return
		fi
		if ((attempt < 30)); then
			sleep 2
		fi
	done
	warn "容器已启动，但 HTTP 健康检查未通过"
	return 1
}

prune_old_images() {
	"$DRY_RUN" && return 0
	if "$EXISTING_DEPLOYMENT" && ((${#ROLLBACK_IMAGE_IDS[@]} == 0)); then
		return 0
	fi

	local deploy_script tool
	local -a args=(--prune-builder)
	if ! deploy_script="$(realpath "${BASH_SOURCE[0]}")"; then
		warn "Could not locate the image cleanup tool."
		return 0
	fi
	tool="$deploy_script.prune-old-images.py"
	if [[ ! -x "$tool" ]]; then
		tool="${deploy_script%/*}/../tools/prune-old-images.py"
	fi
	if [[ ! -x "$tool" ]]; then
		warn "Image cleanup tool is unavailable."
		return 0
	fi
	if "$EXISTING_DEPLOYMENT"; then
		args+=(--keep-from-file "$ROLLBACK_DIR/image-ids.txt")
	fi
	if ! "$tool" --dry-run "${args[@]}" || ! "$tool" --apply "${args[@]}"; then
		warn "Post-deployment image cleanup did not complete. Review the cleanup output."
	fi
}

print_result() {
	printf '\n\033[1;32m部署完成\033[0m\n'
	printf '站点: %s\n' "$SITE_NAME"
	printf '镜像: %s:%s\n' "$IMAGE_REPOSITORY" "$IMAGE_TAG"
	printf '访问: http://%s:%s\n' "$BIND_ADDRESS" "$HTTP_PORT"
	printf '部署目录: %s\n' "${TARGET_DEPLOY_DIR:-$DEPLOY_DIR}"
	if "$DRY_RUN"; then
		printf 'dry-run 配置目录: %s\n' "$DEPLOY_DIR"
	else
		printf '状态命令: cd %q &&' "$DEPLOY_DIR"
		printf ' %q' docker compose "${COMPOSE_ARGS[@]}" ps
		printf '\n'
	fi
	if "$SITE_CREATED"; then
		printf 'Administrator 初始密码: %s（请立即保存并在登录后修改）\n' "$ADMIN_PASSWORD"
	fi
	if [[ "$BIND_ADDRESS" == "127.0.0.1" ]]; then
		printf '提示: 当前仅监听本机，请在前面配置 Nginx、Caddy 或云负载均衡并启用 HTTPS。\n'
	fi
}

main() {
	trap on_error ERR
	while (($#)); do
		case "$1" in
			--dry-run) DRY_RUN=true ;;
			--yes) ASSUME_YES=true ;;
			--adopt-existing-site) ADOPT_EXISTING_SITE=true ;;
			--help | -h)
				usage
				exit 0
				;;
			*) die "未知参数: $1" ;;
		esac
		shift
	done

	require_root
	require_ubuntu
	migrate_legacy_deployment
	collect_proxy_settings
	collect_deployment_settings
	validate_inputs
	show_summary
	write_deployment_inputs
	check_capacity
	prepare_dry_run_workspace
	apply_apt_proxy
	install_base_packages
	install_docker
	load_dependency_images
	capture_rollback_images
	backup_existing_site
	create_upgrade_snapshot
	apply_docker_proxy
	login_and_pull_image
	download_frappe_docker
	write_env_file
	write_generated_compose
	write_proxy_compose
	prepare_compose
	backup_and_clone_adopted_site
	install_local_postgres
	install_or_upgrade_site
	verify_deployment
	write_state
	prune_old_images
	print_result
}

main "$@"
