"""A tiny item store behind an API Gateway HTTP API.

Routes (payload format 2.0):

    PUT  /items/{id}   body: {"name": "...", ...}   -> stores the item
    GET  /items/{id}                                -> returns the item
    GET  /health                                    -> liveness probe

Only the Python standard library plus boto3 is used. boto3 ships with the
Lambda Python managed runtime, so the deployment package stays empty of
dependencies and `archive_file` can zip the source directly.
"""

import json
import logging
import os
import time

import boto3
from botocore.exceptions import ClientError

LOG = logging.getLogger()
LOG.setLevel(os.environ.get("LOG_LEVEL", "INFO"))

# Module scope: created once per execution environment, reused by every warm
# invocation. Doing this inside the handler would pay the cost on every call.
TABLE_NAME = os.environ["TABLE_NAME"]
TABLE = boto3.resource("dynamodb").Table(TABLE_NAME)

# Items expire after this many seconds so the lab table cleans up after itself.
TTL_SECONDS = int(os.environ.get("TTL_SECONDS", "86400"))


def _response(status, body):
    return {
        "statusCode": status,
        "headers": {"content-type": "application/json"},
        "body": json.dumps(body),
    }


def _put_item(item_id, raw_body):
    try:
        payload = json.loads(raw_body or "{}")
    except json.JSONDecodeError:
        return _response(400, {"error": "body must be valid JSON"})

    if not isinstance(payload, dict):
        return _response(400, {"error": "body must be a JSON object"})

    item = dict(payload)
    item["id"] = item_id
    item["updated_at"] = int(time.time())
    item["expires_at"] = int(time.time()) + TTL_SECONDS

    TABLE.put_item(Item=item)
    LOG.info("stored item %s", item_id)
    return _response(200, {"stored": item})


def _get_item(item_id):
    result = TABLE.get_item(Key={"id": item_id})
    item = result.get("Item")

    if item is None:
        return _response(404, {"error": "not found", "id": item_id})

    # DynamoDB returns numbers as Decimal, which json cannot serialise.
    return _response(200, {"item": json.loads(json.dumps(item, default=str))})


def handler(event, context):
    route_key = event.get("routeKey", "")
    path_params = event.get("pathParameters") or {}
    item_id = path_params.get("id", "")

    LOG.debug("event: %s", json.dumps(event))

    try:
        if route_key == "GET /health":
            return _response(200, {"status": "ok", "table": TABLE_NAME})

        if not item_id:
            return _response(400, {"error": "missing item id"})

        if route_key == "PUT /items/{id}":
            return _put_item(item_id, event.get("body"))

        if route_key == "GET /items/{id}":
            return _get_item(item_id)

        return _response(404, {"error": "no such route", "routeKey": route_key})

    except ClientError as exc:
        LOG.exception("DynamoDB call failed")
        code = exc.response.get("Error", {}).get("Code", "UnknownError")
        return _response(500, {"error": "storage failure", "code": code})
