#!/usr/bin/env python3
"""End-to-end check without a printer: simulated app + command line tool + MCP over stdio and HTTP."""
import base64, json, os, socket, subprocess, sys, tempfile, time, urllib.error, urllib.request

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
bins = subprocess.check_output(["swift", "build", "--show-bin-path"], cwd=root, text=True).strip()
home = tempfile.mkdtemp(prefix="lb", dir="/tmp")
env = {**os.environ, "LABELLINK_HOME": home, "LABELLINK_SIMULATE": "1"}
cli = bins + "/labellink-cli"
procs = []

def run(*a, ok=True, **k):
    r = subprocess.run([cli, *a], env=env, text=True, capture_output=True, timeout=40, **k)
    assert (r.returncode == 0) == ok, (a, r.stdout, r.stderr)
    return (r.stdout + r.stderr).strip()

def meta(**p):
    return {**p, "_meta": {"io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": {}}}

try:
    procs.append(subprocess.Popen([bins + "/LabelLinkApp", "--background"], env=env, stderr=subprocess.DEVNULL))
    for _ in range(100):
        if os.path.exists(home + "/service.sock"): break
        time.sleep(0.05)
    assert "12 mm" in run("status")
    assert "printed 3" in run("print", "A", "B", "C", "--cut", "end")
    stream = open(home + "/simulated.bin", "rb").read()
    assert stream.count(b"\x1b\x7b\x07\x4c") == 3, "three pages in one job"
    assert stream.count(b"\x1b\x7b\x07\x7b") == 1, "one job start"
    assert b"\x1b\x7b\x07\x43\x00\x00\x01\x01" in stream, "cut at the end"
    before = open(home + "/simulated.bin", "rb").read().count(b"\x1b\x7b\x07\x4c")
    assert "printed 4" in run("print", "1", "2", "3", "4", "--cut", "strip")
    assert open(home + "/simulated.bin", "rb").read().count(b"\x1b\x7b\x07\x4c") == before + 1, "a strip is one page"
    assert "Simulated" in run("probe") and "ST:00" in run("probe")
    # Holding: the next print continues the same job, and feed ends it.
    starts = lambda: open(home + "/simulated.bin", "rb").read().count(b"\x1b\x7b\x07\x7b")
    before = starts()
    assert "waiting in the printer" in run("print", "H1", "--hold")
    assert "waiting inside" in run("status")
    run("print", "H2", "--hold")
    assert starts() == before + 1, "second print joins the open job"
    assert "waiting" not in run("feed")
    assert "24 mm tape, but 12 mm" in run("print", "x", "--tape", "24", ok=False)
    assert "Row 1" in run("print", "{{nope}}", "--set", "a=1", ok=False)
    png = home + "/p.png"
    assert "10 label(s)" in run("preview", "Bin {{n}}", "--sequence", "001:10", "-o", png)
    assert open(png, "rb").read(4) == b"\x89PNG"
    open(home + "/t.json", "w").write('{"elements":[{"type":"qr","data":"{{code}}"},{"type":"text","text":"{{name}}"}]}')
    run("template", "save", "Bins", home + "/t.json")
    open(home + "/l.csv", "w").write("code,name\n1,Bolts\n2,Nuts\n")
    assert "printed 2" in run("print", "--template", "Bins", "--csv", home + "/l.csv")

    # MCP, old handshake and new stateless style, over stdio.
    msgs = [
        {"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}}},
        {"method": "notifications/initialized"},
        {"id": 2, "method": "tools/list"},
        {"id": 3, "method": "tools/call", "params": {"name": "preview_labels", "arguments": {"texts": ["One", "Two"]}}},
        {"id": 4, "method": "tools/call", "params": {"name": "print_labels", "arguments": {"template": "Bins", "rows": [{"code": "7", "name": "Seven"}]}}},
        {"id": 5, "method": "server/discover", "params": meta()},
        {"id": 6, "method": "tools/list", "params": {"_meta": {"io.modelcontextprotocol/protocolVersion": "1900-01-01"}}},
        {"id": 7, "method": "tools/call", "params": {"name": "print_labels", "arguments": {"texts": []}}},
        {"id": 8, "method": "nope"},
        {"id": 9, "method": "tools/call", "params": meta(name="printer_status", arguments={})},
    ]
    out = run("mcp", input="".join(json.dumps({"jsonrpc": "2.0", **m}) + "\n" for m in msgs))
    r = {m["id"]: m for m in map(json.loads, out.splitlines())}
    assert len(r) == 9
    assert r[1]["result"]["protocolVersion"] == "2025-06-18"
    assert len(r[2]["result"]["tools"]) == 11
    image = r[3]["result"]["content"][1]
    assert image["mimeType"] == "image/png" and base64.b64decode(image["data"])[:4] == b"\x89PNG"
    assert "printed 1" in r[4]["result"]["content"][0]["text"]
    assert r[5]["result"]["resultType"] == "complete" and "2026-07-28" in r[5]["result"]["supportedVersions"]
    assert r[6]["error"]["code"] == -32022 and r[7]["result"]["isError"] and r[8]["error"]["code"] == -32601
    assert r[9]["result"]["resultType"] == "complete"

    # Sets, files and ready-made designs.
    lst_file = home + "/spices.txt"
    open(lst_file, "w").write("Salt\nPepper\n")
    def call(i, **a): return {"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": "preview_labels", "arguments": a}}
    out = run("mcp", input="".join(json.dumps(m) + "\n" for m in [call(1, range="Bin 1-3", template="Numbered"), call(2, file=lst_file), call(3, range="nonsense"), call(4, texts=["TV", "Lamp"], cable_mm=6), call(5, texts=["TV"], shape="wrap", cable_mm=4)]))
    r = {m["id"]: m["result"] for m in map(json.loads, out.splitlines())}
    assert r[1]["content"][0]["text"].startswith("3 label") and r[2]["content"][0]["text"].startswith("2 label") and r[3]["isError"], r
    assert r[4]["content"][0]["text"].startswith("2 label") and not r[5].get("isError"), r

    # Kept labels: printed ones are in the list, saved ones too, and both print again by name.
    def tool(tool_name, **a):
        o = json.loads(run("mcp", input=json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": tool_name, "arguments": a}}) + "\n"))["result"]
        return o["content"][0]["text"], o.get("isError", False)
    assert "Seven" in tool("list_labels")[0]
    text, bad = tool("save_labels", name="Drawers", design={"elements": [{"type": "text", "text": "{{Name}}"}]}, rows=[{"Name": "Pliers"}, {"Name": "Clamps"}])
    assert not bad and "2 labels" in text, text
    assert "Never printed" in tool("list_labels", search="clamps")[0]
    assert "printed 2" in tool("print_labels", kept="drawers")[0]
    time.sleep(1)
    kept = tool("list_labels", search="clamps")[0]
    assert "\n" not in kept and "Printed" in kept, kept
    assert "Drawers" in run("labels") and "2 label(s)" in run("preview", "--kept", "Drawers", "-o", png)
    assert tool("print_labels", kept="nothing like it")[1]
    assert os.stat(home + "/Labels").st_mode & 0o77 == 0

    # HTTP: needs the token, refuses foreign origins and local files.
    s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close()
    procs.append(subprocess.Popen([cli, "mcp", "--http", "--port", str(port)], env=env, stdout=subprocess.DEVNULL))
    def post(path, body, **h):
        q = urllib.request.Request(f"http://127.0.0.1:{port}{path}", json.dumps({"jsonrpc": "2.0", "id": 1, **body}).encode(),
                                   {"Content-Type": "application/json", **{k.replace("_", "-"): v for k, v in h.items()}})
        try:
            with urllib.request.urlopen(q, timeout=20) as f: return f.status, json.loads(f.read() or b"null")
        except urllib.error.HTTPError as e: return e.code, json.loads(e.read() or b"null")
    for _ in range(100):
        try: socket.create_connection(("127.0.0.1", port), 1).close(); break
        except OSError: time.sleep(0.05)
    token = open(home + "/http-token").read()
    assert os.stat(home + "/http-token").st_mode & 0o77 == 0 and os.stat(home + "/service.sock").st_mode & 0o77 == 0
    lst = {"method": "tools/list"}
    assert post("/mcp", lst)[0] == 401 and post("/mcp/wrong", lst)[0] == 404
    assert post("/mcp/" + token, lst, Origin="https://evil.example")[0] == 403
    assert post("/mcp/" + token, lst)[0] == 200 and post("/mcp", lst, Authorization="Bearer " + token)[0] == 200
    new = {"method": "tools/call", "params": meta(name="printer_status", arguments={})}
    assert post("/mcp/" + token, new)[0] == 400, "modern requests need matching headers"
    code, body = post("/mcp/" + token, new, MCP_Protocol_Version="2026-07-28", Mcp_Method="tools/call", Mcp_Name="printer_status")
    assert code == 200 and "12 mm" in body["result"]["content"][0]["text"]
    img = {"method": "tools/call", "params": {"name": "preview_labels", "arguments": {"labels": [{"elements": [{"type": "image", "path": "/etc/hosts"}]}]}}}
    assert "aren't allowed" in post("/mcp/" + token, img)[1]["result"]["content"][0]["text"]
    print("smoke test passed")
finally:
    for p in procs: p.terminate()
