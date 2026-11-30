#!/bin/bash
# mdraid.sh - помощник Zabbix agent (v1) для мониторинга Linux software RAID (mdadm / md).
#
# Данные берутся из sysfs (/sys/block/mdX/md/*) и /proc/mdstat, поэтому
# root/sudo не нужны - скрипт работает от пользователя zabbix.
#
# Использование:
#   mdraid.sh discovery                       - LLD: список массивов
#   mdraid.sh members                         - LLD: список дисков-участников
#   mdraid.sh count                           - количество массивов
#   mdraid.sh array  <mdX> <метрика>          - метрика массива
#   mdraid.sh member <mdX> <dev-xxx> <метрика>- метрика диска массива

export LC_ALL=C
SYS="${MDRAID_SYSFS:-/sys/block}"
MDSTAT="${MDRAID_MDSTAT:-/proc/mdstat}"

unsupported() { echo "ZBX_NOTSUPPORTED"; exit 0; }

# rd <файл> <значение_по_умолчанию> - прочитать первую строку файла
rd() {
    local v
    if [ -r "$1" ] && read -r v < "$1" 2>/dev/null; then
        echo "$v"
    else
        echo "$2"
    fi
}

valid_md()  { [[ "$1" =~ ^md[0-9]+$ ]] && [ -d "$SYS/$1/md" ]; }
valid_dev() { [[ "$2" =~ ^dev-[A-Za-z0-9._-]+$ ]] && [ -d "$SYS/$1/md/$2" ]; }

# count_members <mdX> <токен состояния> - сколько дисков с данным флагом
count_members() {
    local md=$1 tok=$2 n=0 d s
    for d in "$SYS/$md"/md/dev-*; do
        [ -d "$d" ] || continue
        s=$(rd "$d/state" "")
        [[ ",$s," == *",$tok,"* ]] && n=$((n + 1))
    done
    echo "$n"
}

# Итоговый статус: 0 - OK, 1 - идёт sync/check, 2 - деградирован, 3 - неактивен/отказ
md_status() {
    local md=$1 base="$SYS/$1/md" st deg act
    st=$(rd "$base/array_state" inactive)
    case "$st" in inactive|broken|"") echo 3; return ;; esac
    deg=$(rd "$base/degraded" 0)
    if [[ "$deg" =~ ^[0-9]+$ ]] && [ "$deg" -gt 0 ]; then echo 2; return; fi
    if [ "$(count_members "$md" faulty)" -gt 0 ]; then echo 2; return; fi
    act=$(rd "$base/sync_action" idle)
    case "$act" in
        resync|recover|reshape|check|repair) echo 1 ;;
        *) echo 0 ;;
    esac
}

# Строка вида [UU] / [U_] из /proc/mdstat
md_mdstat() {
    local r
    r=$(awk -v d="$1" '
        $1 == d { f = 1; next }
        f && NF == 0 { exit }
        f { for (i = 1; i <= NF; i++) if ($i ~ /^\[[U_]+\]$/) { print $i; exit } }
    ' "$MDSTAT" 2>/dev/null)
    echo "${r:-n/a}"
}

discovery() {
    local out='{"data":[' first=1 p md
    for p in "$SYS"/md*; do
        md=${p##*/}
        valid_md "$md" || continue
        [ $first -eq 1 ] || out+=","
        first=0
        out+="{\"{#MDNAME}\":\"$md\",\"{#MDLEVEL}\":\"$(rd "$p/md/level" unknown)\"}"
    done
    echo "$out]}"
}

members() {
    local out='{"data":[' first=1 p md d dev
    for p in "$SYS"/md*; do
        md=${p##*/}
        valid_md "$md" || continue
        for d in "$p"/md/dev-*; do
            [ -d "$d" ] || continue
            dev=${d##*/}
            [ $first -eq 1 ] || out+=","
            first=0
            out+="{\"{#MDNAME}\":\"$md\",\"{#MDDEV}\":\"$dev\",\"{#MDDISK}\":\"${dev#dev-}\"}"
        done
    done
    echo "$out]}"
}

count() {
    local n=0 p
    for p in "$SYS"/md*; do
        valid_md "${p##*/}" && n=$((n + 1))
    done
    echo "$n"
}

array_metric() {
    local md=$1 m=$2 base="$SYS/$1/md" v
    valid_md "$md" || unsupported
    case "$m" in
        status)        md_status "$md" ;;
        array_state)   rd "$base/array_state" unknown ;;
        level)         rd "$base/level" unknown ;;
        raid_disks)    rd "$base/raid_disks" 0 ;;
        degraded)      rd "$base/degraded" 0 ;;
        active_disks)  count_members "$md" in_sync ;;
        spare_disks)   count_members "$md" spare ;;
        failed_disks)  count_members "$md" faulty ;;
        sync_action)   rd "$base/sync_action" idle ;;
        mismatch_cnt)  rd "$base/mismatch_cnt" 0 ;;
        mdstat)        md_mdstat "$md" ;;
        size)
            v=$(rd "$SYS/$md/size" 0)
            [[ "$v" =~ ^[0-9]+$ ]] || v=0
            echo $((v * 512))
            ;;
        sync_speed)
            v=$(rd "$base/sync_speed" 0)
            [[ "$v" =~ ^[0-9]+$ ]] || v=0
            echo "$v"
            ;;
        sync_progress)
            v=$(rd "$base/sync_completed" none)
            if [[ "$v" =~ ^([0-9]+)\ /\ ([0-9]+)$ ]] && [ "${BASH_REMATCH[2]}" -gt 0 ]; then
                awk -v a="${BASH_REMATCH[1]}" -v b="${BASH_REMATCH[2]}" 'BEGIN { printf "%.2f\n", a * 100 / b }'
            elif [ "$v" = "delayed" ]; then
                echo 0
            else
                echo 100
            fi
            ;;
        *) unsupported ;;
    esac
}

member_metric() {
    local md=$1 dev=$2 m=$3 f
    valid_md "$md" && valid_dev "$md" "$dev" || unsupported
    f="$SYS/$md/md/$dev"
    case "$m" in
        state)  rd "$f/state" unknown ;;
        errors) rd "$f/errors" 0 ;;
        slot)   rd "$f/slot" none ;;
        *) unsupported ;;
    esac
}

case "$1" in
    discovery) discovery ;;
    members)   members ;;
    count)     count ;;
    array)     [ $# -eq 3 ] || unsupported; array_metric "$2" "$3" ;;
    member)    [ $# -eq 4 ] || unsupported; member_metric "$2" "$3" "$4" ;;
    *)         unsupported ;;
esac
