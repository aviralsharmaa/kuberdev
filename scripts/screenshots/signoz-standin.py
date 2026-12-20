#!/usr/bin/env python3
"""A stand-in for SigNoz's POST /api/v5/query_range, for screenshots and tests of the dashboards.

It listens on 127.0.0.1 only and answers from the pinned, anonymous answers in
src/dashboards/fixtures/, chosen by the shape of the query. A filter that holds FORCE403,
FORCESLOW, FORCEEMPTY or FORCE400 makes it refuse, stall, answer nothing or say an error.

    signoz-standin.py PORT    (prints "ready" when it listens)
"""
import json, os, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
FX = os.path.join(HERE, "..", "..", "src", "dashboards", "fixtures")


def fx(name):
    with open(os.path.join(FX, name)) as f:
        return f.read()


def pick(body):
    qs = body["compositeQuery"]["queries"]
    spec = qs[0]["spec"]
    rt = body.get("requestType")
    text = json.dumps(body)
    if rt == "raw":
        return "logs_raw.json"
    if rt == "time_series":
        if spec.get("signal") == "traces":
            return "traces_timeseries.json"
        if spec.get("signal") == "metrics":
            return "metrics_timeseries.json"
        if any(g.get("name") == "elb_status_code" for g in spec.get("groupBy", [])):
            return "alb_status_timeseries.json"
        return "logs_timeseries.json"
    if len(qs) == 2:
        return "scalar_two.json"
    groups = len(spec.get("groupBy", []))
    return {0: "scalar_one.json", 1: "logs_scalar.json"}.get(groups, "scalar_ops.json")


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, text):
        data = text.encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.reply(200, '{"status":"ok"}')

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(n)
        if not self.headers.get("SIGNOZ-API-KEY"):
            return self.reply(401, '{"status":"error"}')
        body = json.loads(raw)
        text = raw.decode()
        if "FORCE403" in text:
            return self.reply(403, '{"status":"error","error":{"message":"forbidden"}}')
        if "FORCESLOW" in text:
            time.sleep(30)
        if "FORCE400" in text:
            return self.reply(400, '{"status":"error","error":{"code":"invalid_input","message":"key `nope.field` not found in the logs fields"}}')
        if "FORCEEMPTY" in text:
            return self.reply(200, '{"status":"success","data":{"type":"scalar","meta":{},"data":{"results":[{"queryName":"A","columns":[],"data":[]}]}}}')
        self.reply(200, fx(pick(body)))


if __name__ == "__main__":
    srv = HTTPServer(("127.0.0.1", int(sys.argv[1])), H)
    print("ready", flush=True)
    srv.serve_forever()
