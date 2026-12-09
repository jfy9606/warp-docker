#!/usr/bin/env python3
"""Consume DHCPv6-PD state and maintain the Compose GUA /64 in .env."""
from __future__ import annotations
import argparse, ipaddress, os, re, shlex, subprocess, sys
from pathlib import Path

KEY="WARP_DOCKER_IPV6_SUBNET"
ACTIVE={"bound","updated","rebound"}
LOST={"unbound","stopped"}

def read_env(path):
    values={}
    if path.exists():
        for line in path.read_text().splitlines():
            line=line.strip()
            if not line or line.startswith("#") or "=" not in line: continue
            k,v=line.split("=",1); values[k.strip()]=v.strip().strip("'").strip('"')
    return values

def write_env(path,key,value):
    lines=path.read_text().splitlines() if path.exists() else []
    out=[]; done=False
    for line in lines:
        if re.match(rf"^\s*(?:export\s+)?{re.escape(key)}\s*=",line):
            if not done: out.append(f"{key}={value}"); done=True
        else: out.append(line)
    if not done: out.append(f"{key}={value}")
    path.write_text("\n".join(out)+"\n")

def parse_lifetime(s,default):
    if s.lower()=="infinity": return 2**63-1
    try: return int(s)
    except ValueError: return default

def select_prefix(raw,index):
    items=[]
    for entry in raw.split():
        fields=entry.split(",")
        try: net=ipaddress.IPv6Network(fields[0],strict=False)
        except ValueError: continue
        if not net.network_address.is_global or net.prefixlen>64: continue
        valid=parse_lifetime(fields[2],1) if len(fields)>2 else 1
        if valid<=0: continue
        excluded=[]
        for field in fields[3:]:
            if field.startswith("excluded="):
                try: excluded.append(ipaddress.IPv6Network(field.split("=",1)[1],strict=False))
                except ValueError: pass
        items.append((net,excluded))
    for net,excluded in sorted(items,key=lambda x:x[0].prefixlen):
        count=1 << (64-net.prefixlen)
        if index>=count: continue
        child=ipaddress.IPv6Network((int(net.network_address)+(index<<64),64))
        if not any(child.overlaps(x) for x in excluded): return str(child)
    return ""

def main():
    p=argparse.ArgumentParser()
    p.add_argument("state",choices=sorted(ACTIVE|LOST))
    p.add_argument("--project-dir",type=Path,default=Path(__file__).resolve().parents[1])
    p.add_argument("--no-redeploy",action="store_true")
    a=p.parse_args()
    root=a.project_dir.resolve(); envfile=root/".env"; cfg=read_env(envfile)
    mode=os.getenv("WARP_DOCKER_IPV6_MODE",cfg.get("WARP_DOCKER_IPV6_MODE","auto")).lower()
    if mode=="manual": print("[ipv6-pd] manual mode; no changes"); return 0
    if mode!="auto": print("[ipv6-pd] mode must be auto or manual",file=sys.stderr); return 2
    old=cfg.get(KEY,"")
    if a.state in ACTIVE:
        try: index=int(os.getenv("WARP_DOCKER_IPV6_SUBNET_INDEX",cfg.get("WARP_DOCKER_IPV6_SUBNET_INDEX","0")))
        except ValueError: print("[ipv6-pd] invalid subnet index",file=sys.stderr); return 2
        if index<0: return 2
        new=select_prefix(os.getenv("PREFIXES",""),index)
        if not new: print("[ipv6-pd] no usable delegated GUA prefix; SLAAC address is not a routed prefix")
    else: new=""
    if new==old: print(f"[ipv6-pd] unchanged: {new or 'IPv4-only'}"); return 0
    write_env(envfile,KEY,new)
    if a.no_redeploy or cfg.get("WARP_DOCKER_IPV6_AUTO_REDEPLOY","1")!="1":
        print(f"[ipv6-pd] .env updated: {new or 'IPv4-only'}; redeploy manually"); return 0
    network=cfg.get("WARP_DOCKER_IPV6_NETWORK","warp-docker-ipv6")
    files=shlex.split(cfg.get("WARP_DOCKER_COMPOSE_FILE","docker-compose.yml"))
    base=["docker","compose","--project-directory",str(root),"--env-file",str(envfile)]
    for f in files: base += ["-f",str((root/f).resolve())]
    overlay=root/"docker-compose.ipv6.yml"
    try:
        subprocess.run(base+["down","--remove-orphans"],cwd=root,check=True)
        subprocess.run(["docker","network","rm",network],cwd=root,check=False,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        if new:
            gwmode=cfg.get("WARP_DOCKER_IPV6_GATEWAY_MODE","routed")
            subprocess.run(["docker","network","create","--driver","bridge","--ipv6","--subnet",new,
                "--opt",f"com.docker.network.bridge.gateway_mode_ipv6={gwmode}",network],cwd=root,check=True)
            subprocess.run(base+["-f",str(overlay),"up","-d","--remove-orphans"],cwd=root,check=True)
        else:
            subprocess.run(base+["up","-d","--remove-orphans"],cwd=root,check=True)
    except (OSError,subprocess.CalledProcessError) as e:
        print(f"[ipv6-pd] redeploy failed: {e}; .env contains {new or 'no IPv6 prefix'}",file=sys.stderr)
        return 1
    return 0
if __name__=="__main__": raise SystemExit(main())
