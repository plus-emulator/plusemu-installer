#!/usr/bin/env bash
# shellcheck disable=SC2034 # the overrides are read by the sourced install.sh functions
set -Eeuo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 's=$?; if ((s)); then tail -n 5 "$tmp/output" "$tmp/out" "$tmp/err" >&4 2> /dev/null; fi; rm -rf "$tmp"' EXIT
# shellcheck disable=SC1090
source <(sed '/^main "\$@"$/d' "$ROOT/install.sh")
exec 4>&1 3>"$tmp/terminal"
exec >"$tmp/output" 2>&1
MANAGER_USER=$(id -un)
MANAGER_DIR=$tmp/manager
MANAGER_SYSTEM_COMMAND=$tmp/sbin/plus-manager-system
MANAGER_NGINX_SITES=$tmp/nginx/plus-manager/sites.conf
MANAGER_NGINX_INCLUDE=$tmp/nginx/conf.d/plus-manager-sites.conf
MANAGER_SUDOERS=$tmp/sudoers.d/plus-manager
UFW=$tmp/bin/ufw
UNIT_DIR=$tmp/systemd
working=$MANAGER_DIR/storage/app/nginx/sites.conf
published=$MANAGER_NGINX_SITES
mkdir -p "$tmp/bin" "$tmp/sbin" "$UNIT_DIR" "${working%/*}" "${published%/*}"
: >"$published"
for name in systemctl journalctl nginx ufw; do
    cat >"$tmp/bin/$name" <<STUB
#!/usr/bin/env bash
echo "$name \$*" >>"$tmp/calls"
if [ "$name" = nginx ]; then
    cp "$published" "$tmp/seen-by-nginx"
    if [ -e "$tmp/nginx-fails" ]; then echo 'nginx: [emerg] stub rejects this configuration' >&2; exit 1; fi
fi
exit "\${STUB_STATUS:-0}"
STUB
    chmod +x "$tmp/bin/$name"
done

run() { # run <args...>: runs the helper with the stub programs; sets status, and keeps stdout, stderr and the stub calls
    status=0
    : >"$tmp/calls"
    PATH=$tmp/bin:$PATH "$MANAGER_SYSTEM_COMMAND" "$@" >"$tmp/out" 2>"$tmp/err" || status=$?
}
calls() { cat "$tmp/calls"; }
said() { cat "$tmp/out" "$tmp/err"; }
nothing_called() { [ ! -s "$tmp/calls" ]; }

if ! declare -F write_manager_system_command >/dev/null; then
    echo 'install.sh has no write_manager_system_command to write the Manager system helper' >&4; exit 1
fi
write_manager_system_command
if [ ! -x "$MANAGER_SYSTEM_COMMAND" ] || [ "$(stat -c %a "$MANAGER_SYSTEM_COMMAND")" != 755 ]; then
    echo 'The Manager system helper must be a program with mode 755' >&4; exit 1
fi

for args in '' 'reboot' 'nginx bogus'; do
    read -ra words <<<"$args"
    run "${words[@]}"
    if [ "$status" != 2 ] || [ "$(wc -l <"$tmp/err")" != 1 ] || [ -s "$tmp/out" ] || ! nothing_called; then
        echo "The helper must refuse '$args' with exit code 2 and one usage line on stderr" >&4; exit 1
    fi
done

for service in plusemu nginx mariadb "php$PHP-fpm"; do
    for verb in start restart; do
        run service "$verb" "$service"
        if [ "$status" != 0 ] || [ "$(calls)" != "systemctl $verb $service" ]; then
            echo "The helper did not $verb $service with systemctl" >&4; exit 1
        fi
    done
    run service logs "$service"
    if [ "$status" != 0 ] || [ "$(calls)" != "journalctl -u $service -n 200 --no-pager" ]; then
        echo "The helper did not show the last 200 log lines of $service" >&4; exit 1
    fi
done
for code in 0 3; do
    STUB_STATUS=$code run service status plusemu
    if [ "$status" != "$code" ] || [ "$(calls)" != 'systemctl is-active plusemu' ]; then
        echo "The helper must pass the exit code $code of systemctl is-active through" >&4; exit 1
    fi
done
for service in plusemu "php$PHP-fpm"; do
    run service stop "$service"
    if [ "$status" != 0 ] || [ "$(calls)" != "systemctl stop $service" ]; then
        echo "The helper did not stop $service" >&4; exit 1
    fi
done
for service in nginx mariadb; do
    run service stop "$service"
    if [ "$status" != 1 ] || [ ! -s "$tmp/err" ] || ! nothing_called; then
        echo "The helper stopped $service, which must keep running" >&4; exit 1
    fi
done
for args in 'start sshd' 'restart plus-manager' 'stop plusemu-camera' 'start atom-nuxt' 'enable plusemu' 'kill plusemu'; do
    read -ra words <<<"$args"
    run service "${words[@]}"
    if [ "$status" != 1 ] || ! nothing_called; then
        echo "The helper did not refuse 'service $args' with exit code 1" >&4; exit 1
    fi
done

for args in '' 'start'; do
    read -ra words <<<"$args"
    run service "${words[@]}"
    if [ "$status" = 0 ] || ! nothing_called; then echo "The helper did not refuse 'service $args'" >&4; exit 1; fi
done

touch "$UNIT_DIR/plusemu-camera.service" "$UNIT_DIR/atom-rust.service"
write_manager_system_command
for service in plusemu-camera atom-rust atom-nuxt; do
    run service restart "$service"
    if [ "$status" != 0 ] || [ "$(calls)" != "systemctl restart $service" ]; then
        echo "The helper does not allow $service when its unit exists" >&4; exit 1
    fi
done

run nginx reload
if [ "$status" != 0 ] || [ "$(calls)" != 'systemctl reload nginx' ]; then
    echo 'The helper did not reload nginx' >&4; exit 1
fi

accepted() { # accepted <text>: nginx test publishes the working copy and asks nginx to check it
    printf '%s' "$1" >"$working"
    run nginx test
    if [ "$status" != 0 ] || ! cmp -s "$working" "$published" || ! grep -qx 'nginx -t' "$tmp/calls" ||
        ! cmp -s "$working" "$tmp/seen-by-nginx"; then
        echo "nginx test did not publish a valid working copy: $2" >&4; exit 1
    fi
    if [ "$(ls -A "${published%/*}")" != sites.conf ]; then
        echo 'nginx test left other files next to the published copy' >&4; exit 1
    fi
}
rejected() { # rejected <line> <text> <case>: nginx test refuses the text at that line and keeps the published copy
    cp "$published" "$tmp/before"
    printf '%s' "$2" >"$working"
    run nginx test
    if [ "$status" != 1 ] || ! cmp -s "$tmp/before" "$published" || grep -q '^nginx ' "$tmp/calls"; then
        echo "nginx test accepted $3" >&4; exit 1
    fi
    if [ -n "$1" ] && ! said | grep -q "^line $1: "; then
        echo "nginx test did not name line $1 for $3" >&4; exit 1
    fi
    if ! said | grep -Eq '^line [0-9]+: .'; then
        echo "nginx test gave no line and reason for $3" >&4; exit 1
    fi
    if said | grep -qi leak; then
        echo "nginx test printed file content for $3" >&4; exit 1
    fi
    if [ "$(ls -A "${published%/*}")" != sites.conf ]; then
        echo "nginx test left other files next to the published copy for $3" >&4; exit 1
    fi
}

accepted '' 'an empty file'
site() { # the block that Plus Manager's add_site appends
    cat <<EOF

server {
    listen 80;
    server_name $1;
    server_tokens off;

    location / {
        proxy_pass http://127.0.0.1:$2;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$http_connection;
    }
}
EOF
}
accepted "$(site hotel.example.com 3000)" 'one Manager site'
two_sites="$(site hotel.example.com 3000)
$(site shop.example.com 3001)
"
accepted "$two_sites" 'two Manager sites'
accepted $'# Sites from Plus Manager, "quoted" and {braced}; leak\n\n\tserver {\n\t\tlisten\t80;\n  \t# a comment; leak\n\t\tlocation / {\n\t\t\treturn 301 https://example.com$request_uri;\n\t\t}  \n\t}\n' 'comments, blank lines, tabs and spaces'

rejected 3 $'server {\n    listen 80;\n    access_log /var/log/leak.log;\n}\n' 'access_log'
rejected 2 $'server {\n    include /etc/leak/*.conf;\n}\n' 'include'
rejected 3 $'server {\n    location / {\n        root /leak;\n    }\n}\n' 'root'
rejected 2 $'server {\n    ssl_certificate_key /etc/leak.key;\n}\n' 'ssl_certificate_key'
rejected 2 $'server {\n    client_body_temp_path /root/leak;\n}\n' 'a temp path'
rejected 2 $'server {\n    add_header X-Test "leak";\n}\n' 'a double quote'
rejected 2 $'server {\n    add_header X-Test \'leak\';\n}\n' 'a single quote'
rejected 2 $'server {\n    return 200 leak\\x;\n}\n' 'a backslash'
rejected 2 $'server {\n    return 200 leak\x01;\n}\n' 'a control character'
rejected 2 $'server {\n    return 200 leak#more;\n}\n' 'a # inside the arguments'
rejected 2 $'server {\n    listen 80; server_name leak;\n}\n' 'two statements on one line'
rejected 2 $'server {\n    listen ;\n}\n' 'a directive without arguments'
rejected 2 $'server {\n    listen unix:/etc/leak.sock;\n}\n' 'a listen on a Unix socket'
rejected 2 $'server {\n    listen 80 bind unix:/etc/leak.sock;\n}\n' 'a Unix socket after other listen arguments'
rejected 2 $'server {\n    evil-leak on;\n}\n' 'a directive name with other characters'
rejected 1 $'server_name leak;\n' 'a directive at depth 0'
rejected 1 $'location /leak {\n}\n' 'a location at depth 0'
rejected 2 $'server {\n    server {\n    }\n}\n' 'a server inside a server'
rejected 3 $'server {\n}\n}\n' 'a closing brace at depth 0'
rejected 2 $'server {\n} leak\n' 'text after a closing brace'
rejected '' $'server {\n    server_name leak;\n' 'a block that is never closed'
rejected '' $'server {\n    location / {\n        proxy_pass http://leak;\n}\n' 'unbalanced braces'

printf 'server {\n    listen 80;\n}\n' >"$published"
cp "$published" "$tmp/before"
if [ "$(stat -c %U /etc/passwd)" = "$MANAGER_USER" ]; then echo 'Run this test as a user that does not own /etc/passwd' >&4; exit 1; fi
ln -sf /etc/passwd "$working"
run nginx test
if [ "$status" = 0 ] || ! cmp -s "$tmp/before" "$published" || grep -q '^nginx ' "$tmp/calls"; then
    echo 'nginx test accepted a link to a file of another user' >&4; exit 1
fi
if said | grep -Fq "$(head -n 1 /etc/passwd)"; then
    echo 'nginx test printed the content of a file it refused' >&4; exit 1
fi
foreign=''
for file in /etc/*; do
    if [ -f "$file" ] && [ ! -L "$file" ] && [ -r "$file" ] && [ "$(stat -c %U "$file")" != "$MANAGER_USER" ] &&
        [ "$(stat -c %s "$file")" -le 262144 ] && ! grep -qvE '^[[:blank:]]*(#.*)?$' "$file"; then
        foreign=$file
        break
    fi
done
if [ -z "$foreign" ]; then
    echo 'Skipped the link to a valid file of another user: /etc has no such file here' >&4
else
    ln -sf "$foreign" "$working"
    run nginx test
    if [ "$status" = 0 ] || ! cmp -s "$tmp/before" "$published" || grep -q '^nginx ' "$tmp/calls"; then
        echo "nginx test published a link to $foreign, which another user owns" >&4; exit 1
    fi
fi
rm "$working"
mkdir "$working"
run nginx test
if [ "$status" = 0 ] || ! cmp -s "$tmp/before" "$published"; then echo 'nginx test accepted a folder' >&4; exit 1; fi
rmdir "$working"
run nginx test
if [ "$status" = 0 ] || ! cmp -s "$tmp/before" "$published"; then echo 'nginx test accepted a missing working copy' >&4; exit 1; fi

{ head -c 262143 /dev/zero | tr '\0' '#'; echo; } >"$working"
accepted "$(cat "$working")"$'\n' 'a file of exactly 256 KiB'
{ head -c 262144 /dev/zero | tr '\0' '#'; echo; } >"$working"
cp "$published" "$tmp/before"
run nginx test
if [ "$status" = 0 ] || ! cmp -s "$tmp/before" "$published" || grep -q '^nginx ' "$tmp/calls"; then
    echo 'nginx test accepted a file larger than 256 KiB' >&4; exit 1
fi

printf 'server {\n    listen 80;\n}\n' >"$published"
cp "$published" "$tmp/before"
site hotel.example.com 3000 >"$working"
touch "$tmp/nginx-fails"
run nginx test
rm "$tmp/nginx-fails"
if [ "$status" != 1 ] || ! cmp -s "$tmp/before" "$published"; then
    echo 'nginx test did not put the previous configuration back after nginx -t failed' >&4; exit 1
fi
if ! cmp -s "$working" "$tmp/seen-by-nginx" || ! said | grep -q 'stub rejects this configuration'; then
    echo 'nginx test did not show what nginx -t said about the new configuration' >&4; exit 1
fi
if [ "$(ls -A "${published%/*}")" != sites.conf ]; then echo 'A failed nginx test left files behind' >&4; exit 1; fi

for args in 'status' 'status verbose' 'show added' 'allow 8443/tcp' 'allow proto tcp from 192.0.2.4 to any port 3306' \
    'deny 25/tcp' 'reject 23/tcp' 'limit 2222/tcp' 'delete allow 8443/tcp' 'prepend deny from 192.0.2.9' 'disable' '--force enable'; do
    read -ra words <<<"$args"
    run firewall "${words[@]}"
    if [ "$status" != 0 ] || [ "$(calls)" != "ufw $args" ]; then
        echo "The helper did not run ufw $args" >&4; exit 1
    fi
done
STUB_STATUS=4 run firewall status
if [ "$status" != 4 ]; then echo 'The helper must pass the exit code of ufw through' >&4; exit 1; fi
for args in '' 'reset' 'default deny incoming' 'route allow in on eth0' 'app list' 'logging off' 'enable' '--force' '--force reset' '--force disable' 'reload'; do
    read -ra words <<<"$args"
    run firewall "${words[@]}"
    if [ "$status" != 1 ] || ! nothing_called; then
        echo "The helper did not refuse 'firewall $args' with exit code 1" >&4; exit 1
    fi
done

echo 'Manager system helper passed' >&4
