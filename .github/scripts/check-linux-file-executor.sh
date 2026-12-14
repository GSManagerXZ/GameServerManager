#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

assets=${1:?请指定包含最终签名包的目录}
shopt -s nullglob
plugins=("$assets"/gsm-plugin-file.manager-*-linux-x86_64.tar.gz)
if ((${#plugins[@]} != 1)); then
    echo '验包失败：必须恰有一个 Linux x86_64 文件管理更新包，未发布任何制品。' >&2
    exit 1
fi

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
for archive in "$assets/gsmanager-linux-x86_64.tar.gz" "${plugins[0]}"; do
    executor="$scratch/${archive##*/}.elf"
    # 只将归档中对应的载荷写到私有临时文件，不执行制品，也不解开整个归档。
    if ! tar -xzOf "$archive" bin/gsm-file-executor > "$executor" ||
        ! header=$(readelf -hW "$executor") ||
        ! segments=$(readelf -lW "$executor") ||
        ! dynamic=$(readelf -dW "$executor"); then
        printf '验包失败：%s 中的文件执行器缺失或不是可读取的 ELF，未发布制品。\n' "$archive" >&2
        exit 1
    fi
    # 静态 PIE 可有 DYNAMIC 段，但隔离根无法提供 ELF 解释器或共享库。
    if ! grep -Eq 'Class:[[:space:]]+ELF64$' <<< "$header" ||
        ! grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64$' <<< "$header" ||
        ! grep -Eq '^[[:space:]]+LOAD[[:space:]]' <<< "$segments" ||
        grep -Eq '^[[:space:]]+INTERP[[:space:]]' <<< "$segments" ||
        grep -Fq '(NEEDED)' <<< "$dynamic"; then
        printf '验包失败：%s 的文件执行器必须是无需 ELF 解释器和共享库的 Linux x86_64 可执行文件；请检查 musl 链接后重打包。\n' "$archive" >&2
        exit 1
    fi
    printf '已验包：%s 的文件执行器不依赖动态加载器或共享库。\n' "$archive"
done
if ! cmp -s "$scratch/gsmanager-linux-x86_64.tar.gz.elf" "$executor"; then
    echo '验包失败：Linux 完整包和文件管理更新包的执行器载荷不一致，未发布制品。' >&2
    exit 1
fi
