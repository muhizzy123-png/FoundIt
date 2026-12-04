"""Lambda handler for the FoundIt API (Lambda Function URL + DynamoDB).

Routes (payload format 2.0 from a Function URL):
    GET    /health        connectivity check (Lambda -> DynamoDB)
    POST   /items         create an item  (returns a one-time ownerToken)
    GET    /items         list items (optional ?status= and ?type=)
    GET    /items/{id}    get one item
    PUT    /items/{id}    partial update   (needs X-Owner-Token)
    DELETE /items/{id}    delete           (needs X-Owner-Token)
    GET    /moderator     check an admin key (200 valid, 401 missing, 403 wrong)

Authorization model
    Reading is public. Whoever creates an item receives an ownerToken ONCE in the
    POST response; only its SHA-256 hash is stored. PUT and DELETE require that token
    in the X-Owner-Token header. If the ADMIN_KEY environment variable is set, a request
    carrying the same value in X-Admin-Key may modify or delete any item (moderation).
    The token hash is never returned by any endpoint.

Expiry (failsafe for lost tokens)
    Every item gets an expiresAt timestamp (epoch seconds) TTL_DAYS days ahead (default 90,
    0 disables). Creating or updating an item pushes it forward. DynamoDB's TTL feature deletes
    expired items in the background (usually within a couple of days), so the API also hides
    items that are past expiresAt. expiresAt is internal and never returned.
"""
import base64
import hashlib
import hmac
import json
import os
import secrets
import time
import uuid
from datetime import datetime, timezone

import boto3
from botocore.exceptions import ClientError

TABLE_NAME = os.environ.get("TABLE_NAME", "LostFoundItems")
ADMIN_KEY = os.environ.get("ADMIN_KEY", "")
table = boto3.resource("dynamodb").Table(TABLE_NAME)


def _ttl_days():
    try:
        return max(0, int(os.environ.get("TTL_DAYS", "90")))
    except ValueError:
        return 90


TTL_DAYS = _ttl_days()  # 0 turns expiry off

TYPES = {"lost", "found"}
STATUSES = {"open", "claimed"}
MAX_BODY_BYTES = 10_000
HIDDEN_FIELDS = {"ownerTokenHash", "expiresAt"}

# field -> (max length, required on create)
FIELDS = {
    "title": (100, True),
    "type": (None, True),
    "location": (200, True),
    "contact": (100, True),
    "description": (500, False),
    "status": (None, False),
}
UPDATABLE = set(FIELDS)  # itemId, createdAt, updatedAt and the token are server-controlled


class ApiError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status
        self.message = message


def respond(status, body):
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body),
    }


def utc_now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


def valid_id(value):
    try:
        return str(uuid.UUID(value)) == value.lower()
    except (ValueError, AttributeError):
        return False


def public(item):
    """An item as returned to clients: never includes the owner token hash."""
    return {k: v for k, v in item.items() if k not in HIDDEN_FIELDS}


# --- expiry ----------------------------------------------------------------------------------

def new_expiry():
    """expiresAt value for an item touched now, or None when expiry is disabled."""
    return int(time.time()) + TTL_DAYS * 86400 if TTL_DAYS else None


def is_expired(item):
    """True once expiresAt has passed (DynamoDB may take a while to delete the item itself)."""
    expires = item.get("expiresAt")
    return expires is not None and int(expires) <= time.time()


# --- authorization ----------------------------------------------------------------------------

def hash_token(token):
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def header(event, name):
    # Function URLs lowercase header names.
    return ((event.get("headers") or {}).get(name.lower()) or "").strip()


def safe_equal(a, b):
    return hmac.compare_digest(a.encode("utf-8"), b.encode("utf-8"))


def authorize(event, item):
    """Allow the request if it carries the admin key or the item's owner token."""
    admin = header(event, "x-admin-key")
    if ADMIN_KEY and admin and safe_equal(admin, ADMIN_KEY):
        return
    token = header(event, "x-owner-token")
    if not token:
        raise ApiError(401, "owner token required (X-Owner-Token header)")
    stored = item.get("ownerTokenHash", "")
    if not stored or not safe_equal(hash_token(token), stored):
        raise ApiError(403, "invalid owner token")


def check_moderator(event):
    """Lets a client verify an admin key without needing any item to exist."""
    admin = header(event, "x-admin-key")
    if not admin:
        raise ApiError(401, "admin key required (X-Admin-Key header)")
    if not ADMIN_KEY or not safe_equal(admin, ADMIN_KEY):
        raise ApiError(403, "invalid admin key")
    return respond(200, {"moderator": True})


def load_item(item_id):
    """Fetch an item or raise 404 (an invalid id is treated as not found)."""
    item = table.get_item(Key={"itemId": item_id}).get("Item") if valid_id(item_id) else None
    if not item or is_expired(item):
        raise ApiError(404, "item not found")
    return item


# --- input handling ---------------------------------------------------------------------------

def parse_body(event):
    raw = event.get("body")
    if not raw:
        raise ApiError(400, "request body is required")
    if event.get("isBase64Encoded"):
        raw = base64.b64decode(raw).decode("utf-8", errors="replace")
    if len(raw.encode("utf-8")) > MAX_BODY_BYTES:
        raise ApiError(413, "request body too large")
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        raise ApiError(400, "request body must be valid JSON")
    if not isinstance(data, dict):
        raise ApiError(400, "request body must be a JSON object")
    return data


def validate(data, creating):
    """Return a cleaned dict of fields; raise ApiError(400) with every problem found."""
    errors = []
    unknown = sorted(set(data) - UPDATABLE)
    if unknown:
        errors.append("unknown or read-only field(s): " + ", ".join(unknown))

    clean = {}
    for name, (max_len, required) in FIELDS.items():
        if name not in data:
            if creating and required:
                errors.append(f"{name} is required")
            continue
        value = data[name]
        if not isinstance(value, str):
            errors.append(f"{name} must be a string")
            continue
        value = value.strip()
        if name != "description" and not value:
            errors.append(f"{name} must not be empty")
            continue
        if max_len and len(value) > max_len:
            errors.append(f"{name} must be at most {max_len} characters")
            continue
        if name == "type" and value not in TYPES:
            errors.append("type must be one of: " + ", ".join(sorted(TYPES)))
            continue
        if name == "status" and value not in STATUSES:
            errors.append("status must be one of: " + ", ".join(sorted(STATUSES)))
            continue
        clean[name] = value

    if not creating and not clean and not errors:
        errors.append("no updatable fields provided")
    if errors:
        raise ApiError(400, "; ".join(errors))
    return clean


# --- operations -------------------------------------------------------------------------------

def health():
    try:
        table.load()
        return respond(200, {"status": "ok", "table": TABLE_NAME})
    except Exception as err:  # noqa: BLE001 - report any connectivity problem
        print(f"health check failed: {err!r}")
        return respond(500, {"status": "error"})


def create_item(event):
    fields = validate(parse_body(event), creating=True)
    now = utc_now()
    token = secrets.token_urlsafe(32)
    item = {
        "itemId": str(uuid.uuid4()),
        "description": "",
        "status": "open",
        **fields,
        "createdAt": now,
        "updatedAt": now,
        "ownerTokenHash": hash_token(token),
    }
    expires = new_expiry()
    if expires is not None:
        item["expiresAt"] = expires
    table.put_item(Item=item, ConditionExpression="attribute_not_exists(itemId)")
    # The token is shown exactly once, here. Only its hash is stored.
    return respond(201, {**public(item), "ownerToken": token})


def list_items(event):
    params = event.get("queryStringParameters") or {}
    status, type_ = params.get("status"), params.get("type")
    if status is not None and status not in STATUSES:
        raise ApiError(400, "status must be one of: " + ", ".join(sorted(STATUSES)))
    if type_ is not None and type_ not in TYPES:
        raise ApiError(400, "type must be one of: " + ", ".join(sorted(TYPES)))

    items, kwargs = [], {}
    while True:
        page = table.scan(**kwargs)
        items.extend(page.get("Items", []))
        if "LastEvaluatedKey" not in page:
            break
        kwargs["ExclusiveStartKey"] = page["LastEvaluatedKey"]

    items = [i for i in items if not is_expired(i)]
    if status:
        items = [i for i in items if i.get("status") == status]
    if type_:
        items = [i for i in items if i.get("type") == type_]
    items.sort(key=lambda i: i.get("createdAt", ""), reverse=True)
    return respond(200, {"count": len(items), "items": [public(i) for i in items]})


def get_item(item_id):
    return respond(200, public(load_item(item_id)))


def update_item(item_id, event):
    item = load_item(item_id)
    authorize(event, item)
    fields = validate(parse_body(event), creating=False)
    fields["updatedAt"] = utc_now()
    expires = new_expiry()
    if expires is not None:
        fields["expiresAt"] = expires  # activity keeps a report alive
    names = {f"#{k}": k for k in fields}
    values = {f":{k}": v for k, v in fields.items()}
    expression = "SET " + ", ".join(f"#{k} = :{k}" for k in fields)
    try:
        result = table.update_item(
            Key={"itemId": item_id},
            UpdateExpression=expression,
            ExpressionAttributeNames=names,
            ExpressionAttributeValues=values,
            ConditionExpression="attribute_exists(itemId)",
            ReturnValues="ALL_NEW",
        )
    except ClientError as err:
        if err.response["Error"]["Code"] == "ConditionalCheckFailedException":
            raise ApiError(404, "item not found") from err
        raise
    return respond(200, public(result["Attributes"]))


def delete_item(item_id, event):
    item = load_item(item_id)
    authorize(event, item)
    try:
        table.delete_item(Key={"itemId": item_id}, ConditionExpression="attribute_exists(itemId)")
    except ClientError as err:
        if err.response["Error"]["Code"] == "ConditionalCheckFailedException":
            raise ApiError(404, "item not found") from err
        raise
    return respond(200, {"deleted": item_id})


# --- routing ----------------------------------------------------------------------------------

def route(event):
    http = event.get("requestContext", {}).get("http", {})
    method = http.get("method", "")
    path = (event.get("rawPath") or "/").rstrip("/") or "/"
    parts = [p for p in path.split("/") if p]

    if parts == ["health"]:
        if method != "GET":
            raise ApiError(405, "method not allowed")
        return health()

    if parts == ["moderator"]:
        if method != "GET":
            raise ApiError(405, "method not allowed")
        return check_moderator(event)

    if parts == ["items"]:
        if method == "POST":
            return create_item(event)
        if method == "GET":
            return list_items(event)
        raise ApiError(405, "method not allowed")

    if len(parts) == 2 and parts[0] == "items":
        item_id = parts[1]
        if method == "GET":
            return get_item(item_id)
        if method == "PUT":
            return update_item(item_id, event)
        if method == "DELETE":
            return delete_item(item_id, event)
        raise ApiError(405, "method not allowed")

    raise ApiError(404, "not found")


def lambda_handler(event, context):
    try:
        return route(event)
    except ApiError as err:
        return respond(err.status, {"error": err.message})
    except Exception as err:  # noqa: BLE001 - never leak internals to a public endpoint
        print(f"unhandled error: {err!r}")
        return respond(500, {"error": "internal server error"})
