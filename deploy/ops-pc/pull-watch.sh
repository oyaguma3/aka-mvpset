#!/bin/sh
# 毎朝の取得（pull.sh）が動いていなければ Slack に知らせる（docs/deployment.md §11）。entrypoint.sh が 1 分ごとに呼ぶ。
# pull.sh は成否によらず /data/last-pull に時刻を書くので、古ければ「動いていない」（crontab の入れ忘れなど）。
# 知らせは 1 日に 1 回。  pull-watch.sh <この時刻より前の取得がなければ、ここから数える時刻（秒）>
set -u
limit=${PULL_STALE_SEC:-93600} # 26 時間
now=$(date +%s)
last=$(cat /data/last-pull 2> /dev/null || echo "${1:-$now}")
[ $((now - last)) -gt "$limit" ] || exit 0
told=$(cat /data/last-pull-alert 2> /dev/null || echo 0)
[ $((now - told)) -gt 86400 ] || exit 0
echo "$now" > /data/last-pull-alert
/usr/local/bin/notify.sh "毎朝の取得が $(((now - last) / 3600)) 時間動いていません（crontab と pull.log を見る）"
