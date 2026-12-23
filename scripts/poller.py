# Runs inside the 'poller' pod. Watches /tmp/target, a line "<id> <host> <path>".
# When the id changes it polls http://traefik/<path> with Host: <host> every 5 ms and appends
# "<id>,<epoch_ns>" to /tmp/log at the first HTTP 200. Epoch ns is the same kernel clock as the host.
import time, urllib.request, urllib.error, sys
TRAEFIK = sys.argv[1]   # e.g. traefik.traefik.svc.cluster.local
last = None
while True:
    try:
        tid, host, path = open('/tmp/target').read().split()
    except (FileNotFoundError, ValueError):
        time.sleep(0.005); continue
    if tid == last:
        time.sleep(0.005); continue
    last = tid
    deadline = time.time() + 60
    while time.time() < deadline:
        try:
            req = urllib.request.Request(f'http://{TRAEFIK}{path}', headers={'Host': host})
            with urllib.request.urlopen(req, timeout=1) as r:
                if r.status == 200:
                    with open('/tmp/log', 'a') as f: f.write(f'{tid},{time.time_ns()}\n')
                    break
        except (urllib.error.URLError, urllib.error.HTTPError, OSError):
            pass
        time.sleep(0.005)
