#!/usr/bin/env bash
# Amplía las réplicas conservando los registros y los offsets existentes.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FILE="${1:-$ROOT/docker-compose.yml}"
COMPOSE=(docker compose -p nexotech-ep3 -f "$FILE")
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
"${COMPOSE[@]}" exec -T kafka1 kafka-topics --bootstrap-server kafka1:29092 --describe > "$TEMP/topics.txt"
python3 - "$TEMP/topics.txt" "$TEMP/replicas.json" <<'PY'
import json,re,sys
from pathlib import Path
partitions=[]
for line in Path(sys.argv[1]).read_text().splitlines():
    match=re.search(r'Topic:\s+(\S+)\s+Partition:\s+(\d+)\s+Leader:\s+(-?\d+)\s+Replicas:\s+([\d,]+)',line)
    if not match:
        continue
    topic,number,leader,replicas=match.groups()
    if len(replicas.split(',')) == 3:
        continue
    first=int(replicas.split(',')[0])
    if first not in (1,2,3):
        raise SystemExit('Asignación de brokers inesperada')
    ordered=[first]+[n for n in (1,2,3) if n!=first]
    partitions.append({'topic':topic,'partition':int(number),'replicas':ordered})
Path(sys.argv[2]).write_text(json.dumps({'version':1,'partitions':partitions}))
print('Particiones que requieren ampliación:',len(partitions))
PY
if python3 - "$TEMP/replicas.json" <<'PY'
import json,sys
sys.exit(0 if json.load(open(sys.argv[1]))['partitions'] else 1)
PY
then
  chmod 644 "$TEMP/replicas.json"
  "${COMPOSE[@]}" cp "$TEMP/replicas.json" kafka1:/tmp/nexotech-replicas.json
  "${COMPOSE[@]}" exec -T kafka1 kafka-reassign-partitions --bootstrap-server kafka1:29092 \
    --reassignment-json-file /tmp/nexotech-replicas.json --execute
  completed=false
  for attempt in $(seq 1 40); do
    "${COMPOSE[@]}" exec -T kafka1 kafka-reassign-partitions --bootstrap-server kafka1:29092 \
      --reassignment-json-file /tmp/nexotech-replicas.json --verify > "$TEMP/status.txt"
    if ! grep -Eq 'still in progress|not started|failed' "$TEMP/status.txt"; then
      completed=true
      break
    fi
    sleep 3
  done
  cat "$TEMP/status.txt"
  [[ "$completed" == true ]] || { echo 'La reasignación sigue pendiente'; exit 1; }
fi
for topic in nexotech.review-created nexotech.order-confirmed; do
  "${COMPOSE[@]}" exec -T kafka1 kafka-topics --bootstrap-server kafka1:29092 --describe --topic "$topic"
done
