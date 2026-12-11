#!/usr/bin/env bash
# HVV Major 数据库每日自动备份
# 用法：/opt/hvv-backend/backup-db.sh
# 由 /etc/cron.d/hvv-backup 每日 04:17 触发（错开整点，避开其他服务的定时任务）
set -euo pipefail

BACKUP_DIR=/opt/hvv-backend/backups/db
KEEP_DAYS=14
CONTAINER=hvv-postgres
DB_USER=postgres
DB_NAME=postgres
STAMP=$(date +%Y%m%d-%H%M%S)
OUT="$BACKUP_DIR/hvv-$STAMP.sql.gz"

mkdir -p "$BACKUP_DIR"

# 逻辑全量备份（含 auth schema 的用户数据）
if docker exec "$CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" --clean --if-exists \
   | gzip -9 > "$OUT.tmp"; then
  mv "$OUT.tmp" "$OUT"
else
  rm -f "$OUT.tmp"
  echo "[backup-db] pg_dump 失败 $(date -Is)" >&2
  exit 1
fi

# 备份完成后立刻校验：解压能过 gzip 完整性检查，且文件非空
if ! gzip -t "$OUT" || [ ! -s "$OUT" ]; then
  echo "[backup-db] 备份文件校验失败：$OUT" >&2
  exit 1
fi

# 清理过期备份
find "$BACKUP_DIR" -maxdepth 1 -name 'hvv-*.sql.gz' -mtime +"$KEEP_DAYS" -delete

echo "[backup-db] 完成 $OUT ($(du -h "$OUT" | cut -f1))，保留 $KEEP_DAYS 天"
