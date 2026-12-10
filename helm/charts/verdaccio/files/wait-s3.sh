set -eu
mkdir -p /tmp/.aws
printf '[default]\ns3 =\n  addressing_style = path\n' > /tmp/.aws/config
export HOME=/tmp
export AWS_CONFIG_FILE=/tmp/.aws/config
export AWS_EC2_METADATA_DISABLED=true

deadline=$(($(date +%s) + 300))

aws_s3() {
  aws s3api "$@" --endpoint-url "$AWS_S3_ENDPOINT" --cli-connect-timeout 2 --cli-read-timeout 5
}

budget_left() {
  now=$(date +%s)
  if [ "$now" -ge "$deadline" ]; then
    echo "wait-s3: 5-minute budget exhausted" >&2
    return 1
  fi
  return 0
}

# Loop head-bucket until HTTP 200 or the budget is gone.
while budget_left; do
  set +e
  aws_s3 head-bucket --bucket "$AWS_S3_BUCKET" >/tmp/wait-s3-hb.out 2>/tmp/wait-s3-hb.err
  rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    break
  fi
  sleep 2
done
budget_left
set +e
aws_s3 head-bucket --bucket "$AWS_S3_BUCKET" >/tmp/wait-s3-hb.out 2>/tmp/wait-s3-hb.err
hb_rc=$?
set -e
if [ "$hb_rc" -ne 0 ]; then
  echo "wait-s3: head-bucket failed after budget" >&2
  cat /tmp/wait-s3-hb.err >&2
  exit 1
fi

prefix_has_objects() {
  prefix=$1
  # Keep set +e for the whole function: `return 1` under set -e aborts the script.
  count=$(aws_s3 list-objects-v2 --bucket "$AWS_S3_BUCKET" --prefix "$prefix" --max-keys 2 --query 'KeyCount' --output text 2>/tmp/wait-s3-list.err)
  lrc=$?
  if [ "$lrc" -ne 0 ]; then
    echo "wait-s3: list-objects-v2 $prefix failed" >&2
    cat /tmp/wait-s3-list.err >&2
    return 2
  fi
  if [ -z "$count" ] || [ "$count" = "None" ] || [ "$count" = "0" ]; then
    return 1
  fi
  return 0
}

# head-object key verdaccio/verdaccio-s3-db.json
while budget_left; do
  set +e
  aws_s3 head-object --bucket "$AWS_S3_BUCKET" --key verdaccio/verdaccio-s3-db.json >/tmp/wait-s3-ho.json 2>/tmp/wait-s3-ho.err
  rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    cl=$(aws_s3 head-object --bucket "$AWS_S3_BUCKET" --key verdaccio/verdaccio-s3-db.json --query 'ContentLength' --output text)
    if [ "$cl" = "0" ]; then
      echo "wait-s3: verdaccio-s3-db.json ContentLength is 0; fail closed" >&2
      exit 1
    fi
    ts=$(date +%s)
    aws_s3 copy-object --copy-source "$AWS_S3_BUCKET/verdaccio/verdaccio-s3-db.json" --bucket "$AWS_S3_BUCKET" --key "verdaccio-backup/verdaccio-s3-db.${ts}.json" >/dev/null
    echo "wait-s3: backed up db.json to verdaccio-backup/verdaccio-s3-db.${ts}.json"
    exit 0
  fi
  if [ "$rc" -eq 254 ] && grep -q '(404)' /tmp/wait-s3-ho.err; then
    set +e
    prefix_has_objects "verdaccio/"
    p1=$?
    prefix_has_objects "verdaccio-backup/"
    p2=$?
    set -e
    if [ "$p1" -eq 2 ] || [ "$p2" -eq 2 ]; then
      sleep 2
      continue
    fi
    if [ "$p1" -eq 0 ] || [ "$p2" -eq 0 ]; then
      echo "wait-s3: db.json 404 but verdaccio/ or verdaccio-backup/ has objects; fail closed" >&2
      exit 1
    fi
    echo "wait-s3: first boot (both prefixes empty); seeding empty db.json"
    # Plugin 12.1.3 _createData GetObject treats Garage 404 as uncaught
    # NotFound (not NoSuchKey) and Node 24 exits. Seed a valid empty db
    # so init() reads it. secret is 32 chars (Verdaccio 7). Never print it.
    seed=$(dd if=/dev/urandom bs=16 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')
    printf '{"list":[],"secret":"%s","tokens":[]}\n' "$seed" >/tmp/wait-s3-db.json
    # If-None-Match: * — do not overwrite if another writer created the key
    # between HEAD/LIST and PUT (TOCTOU). Failure is fail-closed.
    if ! aws_s3 put-object --bucket "$AWS_S3_BUCKET" --key verdaccio/verdaccio-s3-db.json \
      --body /tmp/wait-s3-db.json --if-none-match '*' >/tmp/wait-s3-put.out 2>/tmp/wait-s3-put.err; then
      echo "wait-s3: seed put-object failed (If-None-Match); not overwriting" >&2
      cat /tmp/wait-s3-put.err >&2
      rm -f /tmp/wait-s3-db.json
      exit 1
    fi
    rm -f /tmp/wait-s3-db.json
    exit 0
  fi
  # 254 without (404), or 255, or anything else: retry, then CrashLoopBackOff
  sleep 2
done

echo "wait-s3: head-object did not succeed within budget" >&2
cat /tmp/wait-s3-ho.err >&2 || true
exit 1
