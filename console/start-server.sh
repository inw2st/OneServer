#!/usr/bin/env bash
# Keep stdin open between console connections; exec preserves systemd's Java PID.
set -euo pipefail
umask 077

runtime_dir=${RUNTIME_DIRECTORY:-/run/minecraft}
fifo="$runtime_dir/console.in"
[[ -d $runtime_dir && ! -L $runtime_dir ]] || { echo '콘솔 실행 폴더가 없습니다.' >&2; exit 1; }
if [[ -e $fifo || -L $fifo ]]; then
    [[ -p $fifo && ! -L $fifo ]] || { echo '콘솔 입력 경로가 FIFO가 아닙니다.' >&2; exit 1; }
else
    mkfifo -m 600 -- "$fifo"
fi
chmod 600 -- "$fifo"
# Opening both ends avoids blocking at startup or EOF when a console disconnects.
exec 0<>"$fifo"
exec "$@"
