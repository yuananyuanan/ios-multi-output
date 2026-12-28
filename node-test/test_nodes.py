#!/usr/bin/env python3
"""Daily node tester: exit IP/country/IP-type, latency, speed, AI/video reachability.
Cloud-VM measured; latency/speed are NOT the user's local values.
Writes node-meta.json + report-YYYYMMDD.md, uploads meta to KV node-meta:v1.
"""
import base64, collections, concurrent.futures, json, os, re, statistics
import subprocess, sys, time, urllib.parse
from datetime import datetime, timezone, timedelta

import requests
import yaml

BASE = os.path.dirname(os.path.abspath(__file__))
MIHOMO = os.environ.get("MIHOMO_BIN", os.path.join(BASE, "mihomo"))
CST = timezone(timedelta(hours=8))
UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0 Safari/537.36"
AI_SITES = [("ChatGPT", "https://chatgpt.com/"), ("Claude", "https://claude.ai/"),
            ("Gemini", "https://gemini.google.com/")]
VIDEO_SITES = [("YouTube", "https://www.youtube.com/"), ("Netflix", "https://www.netflix.com/"),
               ("Disney+", "https://www.disneyplus.com/")]

FLAG = lambda cc: "".join(chr(0x1F1E6 + ord(c) - 65) for c in cc) if cc and len(cc) == 2 else "🏳️"
CN_NAME = {"US": "美国", "JP": "日本", "KR": "韩国", "SG": "新加坡", "HK": "香港", "TW": "台湾",
           "GB": "英国", "DE": "德国", "FR": "法国", "NL": "荷兰", "CA": "加拿大", "AU": "澳大利亚",
           "IN": "印度", "BR": "巴西", "CH": "瑞士", "SE": "瑞典", "PL": "波兰", "ES": "西班牙",
           "IT": "意大利", "MX": "墨西哥", "ZA": "南非", "AE": "阿联酋", "TR": "土耳其", "VN": "越南",
           "TH": "泰国", "MY": "马来西亚", "ID": "印尼", "PH": "菲律宾", "CN": "中国", "RU": "俄罗斯"}


def fetch_merged():
    sub = os.environ["SUB_URL"]
    r = requests.get(sub, headers={"User-Agent": "Shadowrocket/2.2"}, timeout=60)
    dec = base64.b64decode(r.text).decode(errors="ignore")
    return [l.strip() for l in dec.splitlines() if "://" in l]


def fetch_warp_yaml():
    # Optional: merged SUB_URL links already carry full masque/wg credentials,
    # so the tester works with only the SUB_URL secret.
    warp = os.environ.get("WARP_SUB_URL", "").strip()
    if not warp:
        print("WARP_SUB_URL not set; deriving masque/wg configs from SUB_URL links", file=sys.stderr)
        return []
    try:
        r = requests.get(warp, headers={"User-Agent": "clash.meta"}, timeout=60)
        return yaml.safe_load(r.text)["proxies"]
    except Exception as e:
        print(f"WARP yaml fetch failed ({e}); falling back to SUB_URL links", file=sys.stderr)
        return []


def masque_from_link(u, q):
    g = lambda k, d="": q.get(k, [d])[0]
    if not (g("privateKey") and g("publicKey")): return None
    return {"type": "masque", "server": u.hostname, "port": u.port or 443,
            "network": g("network", "h3"), "uri": g("uri", "https://cloudflareaccess.com"),
            "sni": g("sni"), "private-key": g("privateKey"), "public-key": g("publicKey"),
            "ip": g("ip", "172.16.0.2"), "congestion-controller": g("cc", "bbr"),
            "mtu": int(g("mtu", "1280")), "udp": True, "remote-dns-resolve": True,
            "dns": [d for d in g("dns", "1.1.1.1").split(",") if d]}


def wg_from_link(u, q):
    g = lambda k, d="": q.get(k, [d])[0]
    if not (g("privateKey") and g("publicKey")): return None
    peer = {"server": u.hostname, "port": u.port or 2408, "public-key": g("publicKey"),
            "allowed-ips": ["0.0.0.0/0"],
            "persistent-keepalive": int(g("keepalive", "25"))}
    if g("reserved"):
        peer["reserved"] = [int(x) for x in g("reserved").split(",") if x.strip()]
    proxy = {"type": "wireguard", "private-key": g("privateKey"), "ip": g("ip", "172.16.0.2"),
             "peers": [peer], "mtu": int(g("mtu", "1280")), "udp": True,
             "remote-dns-resolve": True,
             "dns": [d for d in g("dns", "1.1.1.1").split(",") if d]}
    if g("obfsParam"):
        try:
            ob = json.loads(g("obfsParam"))
            conv = lambda v: True if str(v).lower() == "true" else False if str(v).lower() == "false" else int(v) if str(v).lstrip("-").isdigit() else v
            proxy["amnezia-wg-option"] = {k: conv(v) for k, v in ob.items()}
        except Exception:
            pass
    return proxy


def link_key(link):
    u = urllib.parse.urlparse(link)
    return f"{u.scheme}://{(u.hostname or '').lower()}:{u.port}"


def build_proxies(links, warp_proxies):
    """Return list of dicts {key, scheme, orig_name, mihomo_proxy}."""
    masque_by = {(p["server"], p["port"]): p for p in warp_proxies if p["type"] == "masque"}
    wg_by = {}
    for p in warp_proxies:
        if p["type"] == "wireguard":
            for peer in p.get("peers", []):
                if peer.get("server") and peer.get("port"):
                    wg_by[(peer["server"], int(peer["port"]))] = p
    out, unmatched = [], []
    for link in links:
        u = urllib.parse.urlparse(link)
        name = urllib.parse.unquote(u.fragment or "")
        q = urllib.parse.parse_qs(u.query)
        proxy = None
        if u.scheme == "masque":
            src = masque_by.get((u.hostname, u.port))
            proxy = dict(src) if src else masque_from_link(u, q)
        elif u.scheme == "wg":
            src = wg_by.get((u.hostname, u.port))
            proxy = dict(src) if src else wg_from_link(u, q)
        elif u.scheme == "vless":
            proxy = {"type": "vless", "server": u.hostname, "port": u.port,
                     "uuid": urllib.parse.unquote(u.username or ""), "network": q.get("type", ["ws"])[0],
                     "tls": q.get("security", [""])[0] in ("tls", "reality"), "udp": True,
                     "servername": q.get("sni", [""])[0], "client-fingerprint": q.get("fp", ["chrome"])[0],
                     "ws-opts": {"path": q.get("path", ["/"])[0],
                                 "headers": {"Host": q.get("host", [""])[0]}}}
            if q.get("ech"):
                proxy["ech-opts"] = {"enable": True, "query-server-name": q["ech"][0].split("+")[0]}
        elif u.scheme == "http":
            proxy = {"type": "http", "server": u.hostname, "port": u.port,
                     "username": urllib.parse.unquote(u.username or ""),
                     "password": urllib.parse.unquote(u.password or "")}
        if proxy is None:
            unmatched.append(link_key(link)); continue
        out.append({"key": link_key(link), "scheme": u.scheme, "orig_name": name, "proxy": proxy})
    return out, unmatched


def curl_via(port, url, timeout=15, max_bytes=None):
    """Return (http_code, seconds, bytes, body_text_head)."""
    cmd = ["curl", "-s", "-o", "-", "-w", "\n__META__%{http_code} %{time_total} %{size_download}",
           "--socks5-hostname", f"127.0.0.1:{port}", "--max-time", str(timeout),
           "-A", UA, url]
    if max_bytes:
        cmd[4:4] = ["--max-filesize", str(max_bytes)]
    try:
        p = subprocess.run(cmd, capture_output=True, timeout=timeout + 10)
        raw = p.stdout
        idx = raw.rfind(b"\n__META__")
        if idx < 0: return 0, None, 0, ""
        meta = raw[idx + 9:].decode(errors="ignore").split()
        body = raw[:idx]
        return int(meta[0]), float(meta[1]), int(float(meta[2])), body[:4000].decode(errors="ignore")
    except Exception:
        return 0, None, 0, ""


def ip_type(info):
    if not info: return "未知"
    org = f"{info.get('isp','')} {info.get('org','')} {info.get('as','')}".lower()
    if info.get("mobile"): return "移动"
    if info.get("hosting"): return "机房"
    if any(k in org for k in ["cloudflare", "amazon", "google", "microsoft", "azure", "ovh",
                              "hetzner", "digitalocean", "vultr", "linode", "oracle", "alibaba",
                              "tencent", "hosting", "datacenter", "data center", "server"]):
        return "机房"
    if info.get("proxy"): return "代理"
    return "住宅"


_site_cache = {}
def site_checks(port, exit_ip):
    if exit_ip in _site_cache: return _site_cache[exit_ip]
    res = {}
    for label, url in AI_SITES + VIDEO_SITES:
        code, secs, _, _ = curl_via(port, url, timeout=12)
        # 200/301/302/307 = reachable; 403 = blocked by site; 0 = timeout/fail
        res[label] = {"code": code, "ok": code in (200, 301, 302, 303, 307, 308)}
    _site_cache[exit_ip] = res
    return res


def test_one(item):
    port = item["listen_port"]
    r = {"key": item["key"], "scheme": item["scheme"], "orig_name": item["orig_name"],
         "ok": False, "exit_ip": None, "country_code": None, "country": None, "city": None,
         "ip_type": "未知", "isp": None, "proxy_flag": None, "hosting_flag": None, "latency_ms": None, "speed_mbps": None,
         "sites": {}, "ai_ok": None, "video_ok": None, "error": None}
    code, _, _, body = curl_via(port, "http://ip-api.com/json/?fields=status,country,countryCode,city,isp,org,as,proxy,hosting,mobile,query", timeout=15)
    if code == 0:
        time.sleep(3)
        code, _, _, body = curl_via(port, "http://ip-api.com/json/?fields=status,country,countryCode,city,isp,org,as,proxy,hosting,mobile,query", timeout=15)
    try:
        info = json.loads(body)
    except Exception:
        info = None
    if not info or info.get("status") != "success":
        r["error"] = f"exit-ip check failed (http {code})"
        return r
    r.update(ok=True, exit_ip=info.get("query"), country_code=info.get("countryCode"),
             country=CN_NAME.get(info.get("countryCode"), info.get("country")),
             city=info.get("city"), isp=info.get("isp"), ip_type=ip_type(info),
             proxy_flag=bool(info.get("proxy")), hosting_flag=bool(info.get("hosting")))
    times = []
    for _ in range(3):
        code, secs, _, _ = curl_via(port, "https://www.gstatic.com/generate_204", timeout=15)
        if code == 204 and secs: times.append(secs * 1000)
    if times: r["latency_ms"] = round(statistics.median(times))
    code, secs, size, _ = curl_via(port, "https://speed.cloudflare.com/__down?bytes=3000000",
                                   timeout=30, max_bytes=4000000)
    if secs and size > 100000:
        r["speed_mbps"] = round(size * 8 / secs / 1e6, 1)
    r["sites"] = site_checks(port, r["exit_ip"])
    r["ai_ok"] = sum(1 for k, _ in AI_SITES if r["sites"].get(k, {}).get("ok"))
    r["video_ok"] = sum(1 for k, _ in VIDEO_SITES if r["sites"].get(k, {}).get("ok"))
    return r


def main():
    t0 = time.time()
    links = fetch_merged()
    warp_proxies = fetch_warp_yaml()
    items, unmatched = build_proxies(links, warp_proxies)
    # GitHub runner: outbound UDP available -> test WG + MASQUE-H3 directly.
    uniq = {}
    for it in items: uniq.setdefault(it["key"], it)
    test_items = list(uniq.values())
    base_port = 21000
    proxies, listeners = [], []
    for i, it in enumerate(test_items):
        pname = f"n{i}"
        pr = dict(it["proxy"]); pr["name"] = pname
        proxies.append(pr)
        it["listen_port"] = base_port + i
        listeners.append({"name": f"in{i}", "type": "socks", "port": base_port + i,
                          "listen": "127.0.0.1", "proxy": pname, "udp": True})
    cfg = {"mixed-port": 0, "allow-lan": False, "mode": "rule", "log-level": "warning",
           "ipv6": True, "dns": {"enable": True, "enhanced-mode": "fake-ip",
                                 "nameserver": ["https://cloudflare-dns.com/dns-query"]},
           "proxies": proxies, "listeners": listeners, "rules": ["MATCH,DIRECT"]}
    cfg_path = os.path.join(BASE, "mihomo-test.yaml")
    with open(cfg_path, "w") as f: yaml.safe_dump(cfg, f, allow_unicode=True)
    os.chmod(cfg_path, 0o600)
    logf = open(os.path.join(BASE, "mihomo.log"), "w")
    proc = subprocess.Popen([MIHOMO, "-d", BASE, "-f", cfg_path],
                            stdout=logf, stderr=logf)
    try:
        time.sleep(6)
        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
            results = list(ex.map(test_one, test_items))
        for i, r in enumerate(results):
            if not r["ok"]:
                time.sleep(2)
                results[i] = test_one(test_items[i])
    finally:
        proc.terminate()
        try: proc.wait(timeout=10)
        except Exception: proc.kill()
    by_key = {r["key"]: r for r in results}
    h2_ok = [r for r in results if r["scheme"] == "masque-h2" and r["ok"]]
    rep = None
    if h2_ok:
        rep = sorted(h2_ok, key=lambda r: r["latency_ms"] or 99999)[len(h2_ok)//2]
    nodes = {}
    for link in links:
        k = link_key(link)
        u = urllib.parse.urlparse(link)
        name = urllib.parse.unquote(u.fragment or "")
        if k in by_key:
            r = dict(by_key[k]); r["orig_name"] = name; r["inferred"] = False
        elif False:
            pass
        else:
            r = {"key": k, "scheme": u.scheme, "orig_name": name, "ok": False,
                 "exit_ip": None, "country_code": None, "country": None, "city": None,
                 "ip_type": "未知", "isp": None, "proxy_flag": None, "hosting_flag": None, "latency_ms": None, "speed_mbps": None,
                 "sites": {}, "ai_ok": None, "video_ok": None, "inferred": False,
                 "error": "未匹配/未测"}
        nodes[k] = r
    prev = {}
    try:
        prev = json.load(open(os.path.join(BASE, "node-meta.json")))["nodes"]
    except Exception:
        pass
    ok_count = sum(1 for r in nodes.values() if r["ok"])
    tcp_ok = sum(1 for r in results if r["ok"])
    prev_ok = sum(1 for r in prev.values() if r.get("ok"))
    guard = guard_decision(len(results), tcp_ok, ok_count, prev_ok)
    for k, r in nodes.items():
        if guard:
            r["fail_streak"] = prev.get(k, {}).get("fail_streak", 0) or 0
        elif r["ok"]:
            r["fail_streak"] = 0
        else:
            r["fail_streak"] = (prev.get(k, {}).get("fail_streak", 0) or 0) + 1
    meta = {"version": 1, "tested_at": datetime.now(CST).isoformat(timespec="seconds"),
            "source_nodes": len(links), "unique_endpoints": len(test_items),
            "tcp_tested": len(results), "h2_ok": len(h2_ok), "runner": "github-actions",
            "unmatched": unmatched, "nodes": nodes,
            "representative": rep, "guard_triggered": guard}
    report = build_report(meta, time.time() - t0)
    day = datetime.now(CST).strftime("%Y%m%d")
    with open(os.path.join(BASE, f"report-{day}.md"), "w") as f: f.write(report)
    print(report)
    if guard:
        print(f"GUARD_TRIGGERED: {guard}；未写 node-meta.json、未写 KV、fail_streak 未递增",
              file=sys.stderr)
        return
    with open(os.path.join(BASE, "node-meta.json"), "w") as f:
        json.dump(meta, f, ensure_ascii=False, indent=1)
    upload_kv(meta)


def guard_decision(tcp_tested, tcp_ok, ok_count, prev_ok):
    """All-failure guard: return reason string if this run looks like a broken
    test path rather than real node deaths, else None.

    Rationale: nodes span independent providers (Cloudflare WARP, UR vless,
    http). Every directly-tested TCP endpoint failing at once, or ok count
    collapsing to <=10% of yesterday's healthy count, is far more likely a
    tester-side fault (egress/UDP/proxy) than simultaneous real deaths.
    Writing such a run to KV would increment every fail_streak and, after
    2 days, mass-evict healthy nodes from the merged subscription.
    """
    if tcp_tested >= 5 and tcp_ok == 0:
        return f"直测TCP端点{tcp_tested}个全灭，疑似测试路径故障"
    if prev_ok >= 20 and ok_count <= max(2, prev_ok * 0.1):
        return f"通数由昨日{prev_ok}骤降至{ok_count}（≤10%），疑似测试路径故障"
    return None

def slim_meta(meta):
    keep = ["scheme", "orig_name", "ok", "country_code", "country", "city", "ip_type",
            "latency_ms", "speed_mbps", "ai_ok", "video_ok", "inferred", "proxy_flag", "hosting_flag", "fail_streak"]
    return {"version": 1, "tested_at": meta["tested_at"],
            "nodes": {k: {f: r.get(f) for f in keep} for k, r in meta["nodes"].items()}}

def upload_kv(meta):
    token=os.environ.get("CF_API_TOKEN"); acct=os.environ.get("CF_ACCOUNT_ID"); ns=os.environ.get("KV_NAMESPACE_ID")
    if not (token and acct and ns):
        print("KV_UPLOAD skipped (no CF secrets); node-meta.json committed to repo", file=sys.stderr); return
    payload = json.dumps(slim_meta(meta), ensure_ascii=False, separators=(",", ":"))
    r = requests.put(f"https://api.cloudflare.com/client/v4/accounts/{acct}/storage/kv/namespaces/{ns}/values/node-meta%3Av1",
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"}, data=payload.encode(), timeout=60)
    print("KV_UPLOAD", r.status_code, file=sys.stderr)


def build_report(meta, elapsed):
    rs = list(meta["nodes"].values())
    ok = [r for r in rs if r["ok"]]
    lines = [f"# 节点测试报告 {meta['tested_at']}",
             f"样本：合并订阅 {meta['source_nodes']} 节点；GitHub runner 直测端点 {meta.get('tcp_tested',0)} 个（WG/MASQUE-H3 UDP 直测，无推断）；"
             f"通 {len(ok)}，不通/未测 {len(rs)-len(ok)}。耗时 {elapsed/60:.1f} 分钟。",
             "口径：GitHub Actions runner（欧美出口）实测，延迟/速率不是用户本地值；站点连通性按出口 IP 测、"
             "同出口节点共用结果；IP 类型为 ip-api 字段+ASN 启发式推断。", ""]
    if meta.get("guard_triggered"):
        lines.insert(1, f"⚠️ 全失败保护触发：{meta['guard_triggered']}。本轮结果未写 KV、"
                        "未覆盖 node-meta.json、fail_streak 未递增；先查测试路径，勿当节点真死。")
    lines.append("## 国家分布（通的端点）")
    for c, n in collections.Counter(f"{FLAG(r['country_code'])}{r['country']}" for r in ok).most_common():
        lines.append(f"- {c}: {n}")
    lines.append("\n## IP 类型")
    for c, n in collections.Counter(r["ip_type"] for r in ok).most_common():
        lines.append(f"- {c}: {n}")
    lines.append("\n## AI / 视频可用（通的端点）")
    lines.append(f"- AI 三站全通: {sum(1 for r in ok if r['ai_ok']==3)}；至少一站: {sum(1 for r in ok if (r['ai_ok'] or 0)>0)}")
    lines.append(f"- 视频三站全通: {sum(1 for r in ok if r['video_ok']==3)}；至少一站: {sum(1 for r in ok if (r['video_ok'] or 0)>0)}")
    for label, _ in AI_SITES + VIDEO_SITES:
        lines.append(f"- {label}: {sum(1 for r in ok if r['sites'].get(label,{}).get('ok'))}/{len(ok)}")
    lat = sorted([r for r in ok if r["latency_ms"]], key=lambda r: r["latency_ms"])
    if lat:
        lines.append("\n## 延迟（云端测 generate_204 中位数）")
        lines.append("- 最快5: " + "；".join(f"{r['orig_name']} {r['latency_ms']}ms" for r in lat[:5]))
        lines.append("- 最慢5: " + "；".join(f"{r['orig_name']} {r['latency_ms']}ms" for r in lat[-5:]))
    spd = sorted([r for r in ok if r["speed_mbps"]], key=lambda r: -r["speed_mbps"])
    if spd:
        lines.append("\n## 速率（云端测 3MB 下载）")
        lines.append("- 最快5: " + "；".join(f"{r['orig_name']} {r['speed_mbps']}Mbps" for r in spd[:5]))
        lines.append("- 最慢5: " + "；".join(f"{r['orig_name']} {r['speed_mbps']}Mbps" for r in spd[-5:]))
    bad = [r for r in rs if not r["ok"]]
    if bad:
        lines.append("\n## 不通/未测")
        for r in bad: lines.append(f"- {r['orig_name']} ({r['scheme']}): {r['error']}")
    if meta["unmatched"]:
        lines.append(f"\n未匹配到 mihomo 配置的节点: {len(meta['unmatched'])}")
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    main()
