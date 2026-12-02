# Handler behind the account-wide uptime-check monitor provider (uptime-check-monitor-provider-block.ts).
# One deployment per AWS account serves every UptimeCheckMonitorBlock in every repository of that
# account, so a fix made here reaches all monitors without being ported anywhere.
#
# Registers (upserts) an HTTP monitor in the central Kuvasz instance through its REST API
# (https://api-docs.kuvasz-uptime.dev):
#   Create/Update -> POST or PATCH /api/v2/http-monitors (idempotent, matched by name)
#   Delete        -> DELETE /api/v2/http-monitors/{id}
import json
import os
import urllib.error
import urllib.request

import boto3

ssm = boto3.client("ssm")

MONITORS_PATH = "/api/v2/http-monitors"

# Every consumer passes its complete property set: a shared handler that fills gaps with defaults
# applies one consumer's intent to another's monitor and reports success.
REQUIRED_PROPERTIES = (
    "MonitorName",
    "MonitorUrl",
    "UptimeCheckInterval",
    "SslCheckEnabled",
    "FailureCountThreshold",
    "SslExpiryThreshold",
    "Integrations",
)


def on_event(event, context):
    request_type = event["RequestType"]
    props = event["ResourceProperties"]
    name = props.get("MonitorName")
    if not name:
        raise ValueError("Missing required resource property: MonitorName")
    print(f"Request of type '{request_type}' received for monitor '{name}'")

    # Derive an id only for a brand-new resource. On Update and Delete, CloudFormation tells us the id
    # it already has on record and we hand that same one back: returning a *different* id from an
    # Update is how you tell CloudFormation the resource was replaced, and it cleans a replacement up
    # by sending a Delete for the superseded id, carrying the OLD properties. delete_monitor() resolves
    # the monitor by name, so that Delete would remove the monitor the Update had just upserted.
    physical_resource_id = event.get("PhysicalResourceId") or f"kuvasz-monitor-{name}"

    # Monitoring must never block the deploy or teardown of the stack it watches: a failed custom
    # resource rolls back the whole stack update, or leaves a deletion in DELETE_FAILED.
    if request_type in ("Create", "Update"):
        missing = [key for key in REQUIRED_PROPERTIES if props.get(key) in (None, "")]
        if missing:
            raise ValueError(f"Missing required resource properties: {', '.join(missing)}")
        api_key = get_api_key()
        try:
            return upsert_monitor(api_key, props, physical_resource_id)
        except OSError as error:
            # An HTTP 4xx (bad API key, invalid payload) is a fault on our side that a retry won't
            # fix, so it still fails the deploy.
            if isinstance(error, urllib.error.HTTPError) and error.code < 500:
                raise
            # CloudFormation re-invokes only on a property diff, so the monitor stays unregistered
            # until the next change to its props (or a bump of ReregisterTrigger).
            print(f"WARNING: Kuvasz unavailable ({error}), monitor '{name}' NOT registered")
            return {"PhysicalResourceId": physical_resource_id}

    if request_type == "Delete":
        try:
            delete_monitor(get_api_key(), name)
        except Exception as error:
            # A monitor left behind shows up as DOWN in Kuvasz once its endpoint is gone and can be
            # removed there by hand.
            print(f"WARNING: monitor '{name}' NOT deleted ({error!r})")
        return {"PhysicalResourceId": physical_resource_id}

    raise ValueError(f"Unexpected request type '{request_type}'")


def upsert_monitor(api_key, props, physical_resource_id):
    name = props["MonitorName"]
    # CloudFormation hands every scalar property over as a string.
    payload = {
        "name": name,
        "url": props["MonitorUrl"],
        "uptimeCheckInterval": int(props["UptimeCheckInterval"]),
        "sslCheckEnabled": str(props["SslCheckEnabled"]).lower() == "true",
        # Always sent, unlike the optional fields below: an empty list has to overwrite any
        # assignment a monitor still carries, otherwise a monitor meant to be silent keeps alerting.
        "integrations": props["Integrations"],
        "failureCountThreshold": int(props["FailureCountThreshold"]),
        "sslExpiryThreshold": int(props["SslExpiryThreshold"]),
    }
    if "ExpectedStatusCodes" in props:
        payload["expectedStatusCodes"] = [int(code) for code in props["ExpectedStatusCodes"]]
    if "FollowRedirects" in props:
        payload["followRedirects"] = str(props["FollowRedirects"]).lower() == "true"
    if "ExpectedKeyword" in props:
        payload["expectedKeyword"] = props["ExpectedKeyword"]

    existing_id = find_monitor_id_by_name(api_key, name)
    if existing_id is None:
        _, created = request("POST", MONITORS_PATH, api_key, payload)
        monitor_id = created["id"]
        print(f"Created monitor '{name}' with id {monitor_id}")
    else:
        request("PATCH", f"{MONITORS_PATH}/{existing_id}", api_key, payload)
        monitor_id = existing_id
        print(f"Updated monitor '{name}' with id {monitor_id}")

    return {
        "PhysicalResourceId": physical_resource_id,
        "Data": {"MonitorId": str(monitor_id)},
    }


def delete_monitor(api_key, name):
    existing_id = find_monitor_id_by_name(api_key, name)
    if existing_id is None:
        print(f"Monitor '{name}' not found, nothing to delete")
        return
    try:
        request("DELETE", f"{MONITORS_PATH}/{existing_id}", api_key)
        print(f"Deleted monitor '{name}' with id {existing_id}")
    except urllib.error.HTTPError as error:
        if error.code == 404:
            print(f"Monitor '{name}' already gone")
        else:
            raise


def find_monitor_id_by_name(api_key, name):
    _, monitors = request("GET", MONITORS_PATH, api_key)
    for monitor in monitors or []:
        if monitor.get("name") == name:
            return monitor.get("id")
    return None


def get_api_key():
    parameter_name = os.environ["API_KEY_PARAMETER_NAME"]
    response = ssm.get_parameter(Name=parameter_name, WithDecryption=True)
    return response["Parameter"]["Value"]


def request(method, path, api_key, body=None):
    url = os.environ["KUVASZ_BASE_URL"].rstrip("/") + path
    data = json.dumps(body).encode("utf-8") if body is not None else None
    http_request = urllib.request.Request(url=url, data=data, method=method)
    http_request.add_header("X-API-KEY", api_key)
    http_request.add_header("Content-Type", "application/json")
    try:
        # Each invocation makes two requests, and both must fit into the Lambda's 30s timeout:
        # running out of time fails the custom resource, bypassing the tolerance in on_event().
        with urllib.request.urlopen(http_request, timeout=10) as response:
            raw = response.read().decode("utf-8")
            return response.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as error:
        error_body = error.read().decode("utf-8", errors="replace")
        print(f"HTTP {error.code} from {method} {path}: {error_body}")
        raise
