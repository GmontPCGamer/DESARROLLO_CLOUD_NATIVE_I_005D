#!/usr/bin/env python3
"""Prueba en EC2 tras cargar env.sh. Conserva y reencola los mensajes inspeccionados."""
import base64
import json
import os
import time
import urllib.parse
import urllib.request
import uuid

base = 'http://' + os.environ['SPRING_RABBITMQ_HOST'] + ':15672/api'
user = os.environ['SPRING_RABBITMQ_USERNAME']
password = os.environ['SPRING_RABBITMQ_PASSWORD']
auth = base64.b64encode((user + ':' + password).encode()).decode()
vhost = urllib.parse.quote(os.environ.get('SPRING_RABBITMQ_VIRTUAL_HOST', '/'), safe='')

def call(path, body=None):
    request = urllib.request.Request(base + path, data=None if body is None else json.dumps(body).encode(),
                                     headers={'Authorization': 'Basic ' + auth, 'Content-Type': 'application/json'})
    with urllib.request.urlopen(request, timeout=10) as response:
        return json.load(response)

for flow, routing in [('notifications', 'notification.user'), ('payments', 'payment.capture'),
                      ('shipments', 'shipment.create')]:
    key = 'eft-dlq-' + uuid.uuid4().hex
    queue = 'nexotech.' + flow + '.dlq'
    exchange = 'nexotech.' + flow + '.exchange'
    published = call('/exchanges/' + vhost + '/' + exchange + '/publish',
                     {'properties': {'content_type': 'application/json', 'delivery_mode': 2, 'message_id': key},
                      'routing_key': routing, 'payload': '{}', 'payload_encoding': 'string'})
    assert published['routed'], flow
    deadline = time.monotonic() + 45
    found = False
    while time.monotonic() < deadline:
        # La inspección reencola todos los mensajes recibidos.
        messages = call('/queues/' + vhost + '/' + queue + '/get',
                        {'count': 100, 'ackmode': 'ack_requeue_true', 'encoding': 'auto', 'truncate': 500})
        record = next((item for item in messages if item['properties'].get('message_id') == key), None)
        if record:
            deaths = record['properties'].get('headers', {}).get('x-death', [])
            assert any(death['reason'] == 'rejected' and death['queue'] == 'nexotech.' + flow for death in deaths)
            found = True
            break
        time.sleep(1)
    assert found, flow + ': el mensaje no llegó a su DLQ'
    print(json.dumps({'flow': flow, 'result': 'PASS', 'messageId': key, 'reason': 'rejected'}))
