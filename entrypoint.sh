#!/usr/local/bin/bash

# ----------------- VARS ----------------- #
#MODE= # `ARCHIVE`, `DB_POSTGRES`
#SERVICE_NAME=
#BACKUP_PATH=
#BUCKET_NAME=
#BACKUP_PATH_EXCLUDE= # optional, comma-separated exclusion patterns

#POSTGRES_USERNAME=
#POSTGRES_PASSWORD=
#POSTGRES_HOSTNAME=

#S3_ENDPOINT= # optional

# either of this
#NTFY_TOPIC_URL
#DISCORD_WEBHOOK_URL

# set filename
current_date=$(date +%Y-%m-%d)

backup_bucket="${BUCKET_NAME:-backup}"
backup_prefix="s3://$backup_bucket/$current_date"

# backup
if [ "$MODE" = "ARCHIVE" ]; then
	filename="$SERVICE_NAME-$current_date.tar.gz"

	# ref: https://stackoverflow.com/a/42985721
	tar_args=()
	if [ -n "${BACKUP_PATH_EXCLUDE:-}" ]; then
		IFS=',' read -r -a exclude_patterns <<<"$BACKUP_PATH_EXCLUDE"
		for pattern in "${exclude_patterns[@]}"; do
			if [ -n "$pattern" ]; then
				tar_args+=(--exclude "$pattern")
			fi
		done
	fi
	tar_args+=(
		-czf - "$BACKUP_PATH"
	)
	upload_stdin=1

elif [ "$MODE" = "DB_POSTGRES" ]; then
	filename="$SERVICE_NAME-sqldump-$current_date.bin"
	pg_dump_args=(
		-Fc
		-c
		-U "$POSTGRES_USERNAME"
		--host "$POSTGRES_HOSTNAME"
	)
	upload_stdin=1

else
	echo "$MODE is not supported"
fi

# upload
aws_args=()
if [ -v S3_ENDPOINT ]; then
	aws_args+=(--endpoint-url "$S3_ENDPOINT")
fi
if [ "${upload_stdin:-0}" = "1" ]; then
	if [ "$MODE" = "ARCHIVE" ]; then
		tar "${tar_args[@]}" | aws s3 cp "${aws_args[@]}" - "$backup_prefix/$filename"
	elif [ "$MODE" = "DB_POSTGRES" ]; then
		PGPASSWORD="$POSTGRES_PASSWORD" pg_dump "${pg_dump_args[@]}" | aws s3 cp "${aws_args[@]}" - "$backup_prefix/$filename"
	fi
else
	aws s3 cp "${aws_args[@]}" "$filename" "$backup_prefix/$filename"
fi

upload_status=$?

# notify
if [ "$upload_status" -ne 0 ]; then
	notify_message="Backup upload failed for $SERVICE_NAME"
elif ! backup_size=$(aws s3api head-object "${aws_args[@]}" \
	--bucket "$backup_bucket" --key "$current_date/$filename" \
	--query ContentLength --output text); then
	notify_message="Could not verify backup size for $SERVICE_NAME"
elif [ "$backup_size" = "0" ]; then
	notify_message="Backup file is empty for $SERVICE_NAME: $filename"
else
	notify_message="Successfully backup $SERVICE_NAME"
fi

if [ -v NTFY_TOPIC_URL ]; then
	curl -d "$notify_message" "$NTFY_TOPIC_URL"
elif [ -v DISCORD_WEBHOOK_URL ]; then
	curl -i \
		-H "Accept: application/json" \
		-H "Content-Type:application/json" \
		-X POST --data "{\"content\": \"$notify_message\"}" \
		"$DISCORD_WEBHOOK_URL"
else
	echo "Cannot send a notification since no notification backend has been configured."
fi
