# NGINX Ingress Controller Deployment

[![test](https://github.com/Abdelrhman2371999/NGINX-Ingress-Controller-Deployment/actions/workflows/test.yml/badge.svg)](https://github.com/Abdelrhman2371999/NGINX-Ingress-Controller-Deployment/actions/workflows/test.yml)

F5 NGINX Ingress Controller (open source edition, v5.8.2) on Kubernetes, with per-IP rate and connection limits, TLS, a hardened pod spec, and a demo app to test it all against.

Maintained by Abdelrhman H. Musaa.

## Architecture

```mermaid
flowchart LR
  C[Client] -->|80 / 443| N[nginx-ingress DaemonSet<br/>hostPort on each node]
  N -->|VirtualServer + Policies| S[demo-app Service]
  S --> P1[demo-app pod]
  S --> P2[demo-app pod]
  M[Prometheus] -->|9113| N
```

| Path | Limit per client IP | Burst | Over the limit |
|---|---|---|---|
| `/` | 10 requests/second | 20 | 429 |
| `/api` | 100 requests/minute | 20 | 429 |
| `/auth` | 5 requests/second | 5 | 429 |
| all | 100 concurrent requests | – | 429 |

Each controller pod counts separately, so a client whose traffic is spread over N nodes can reach N times these limits.

## Quick start

You need a cluster with ports 80 and 443 free on the nodes, `kubectl` and `openssl`. The controller runs on every schedulable Linux node.

```bash
# 1. Custom resource definitions
kubectl apply --server-side -f https://raw.githubusercontent.com/nginx/kubernetes-ingress/v5.8.2/deploy/crds.yaml
kubectl wait --for=condition=Established crd/virtualservers.k8s.nginx.org crd/policies.k8s.nginx.org

# 2. Controller
kubectl apply -k manifests/controller

# 3. Self-signed certificate for the demo host
kubectl apply -f manifests/demo/namespace.yaml
openssl req -x509 -nodes -days 365 -newkey rsa:2048 -keyout tls.key -out tls.crt \
  -subj "/CN=demo.example.com" -addext "subjectAltName=DNS:demo.example.com"
kubectl -n demo create secret tls demo-tls --key tls.key --cert tls.crt

# 4. Demo app, policies and route
kubectl apply -k manifests/demo

# 5. Test
bash test-ingress.sh <node-ip>
```

One request by hand:

```bash
curl -k --resolve demo.example.com:443:<node-ip> https://demo.example.com/api
```

`test-ingress.sh` checks the rollout, health endpoint, HTTPS redirect, routes, response headers, and that every path returns 429 under load. It exits non-zero on any failure.

## Layout

```
manifests/controller/   namespace, RBAC, IngressClass, ConfigMap, DaemonSet
manifests/demo/         echo app, Policies, VirtualServer, NetworkPolicy
test-ingress.sh         end-to-end checks
.github/                CI: shellcheck, then deploy to kind and run the checks
```

## Security

- Non-root, read-only root filesystem, all capabilities dropped except `NET_BIND_SERVICE`, `RuntimeDefault` seccomp.
- No `hostNetwork`. Ports 80 and 443 use `hostPort`.
- NGINX snippets stay disabled (the controller default), so users who can create routes cannot inject raw NGINX config.
- RBAC follows upstream, minus integrations this repo does not use. The controller can still read Secrets in all namespaces. To narrow that, set `-watch-namespace` and replace the ClusterRole with Roles.
- The demo namespace enforces the `restricted` Pod Security level.
- TLS 1.2 and 1.3 only, HTTP redirected to HTTPS, HSTS on.

**Behind a load balancer**, every client appears to share the load balancer's IP, and therefore one rate limit, until you enable the `real-ip` settings in `manifests/controller/configmap.yaml`. Trust only the load balancer's own addresses.

**Rate limits are not full DDoS protection.** They slow down abusive clients at layer 7. Volumetric or widely distributed attacks need upstream scrubbing or a CDN.

Before production: use a trusted certificate, tune the limits to real traffic, set up monitoring, and load test.

## Operations

```bash
# Controller state and logs
kubectl -n nginx-ingress get pods -o wide
kubectl -n nginx-ingress logs daemonset/nginx-ingress --tail=50

# Was the config accepted? Invalid policies and routes are explained here.
kubectl -n demo describe virtualserver demo
kubectl -n demo describe policies

# Metrics
kubectl -n nginx-ingress port-forward daemonset/nginx-ingress 9113
curl http://localhost:9113/metrics
```

| Symptom | Check |
|---|---|
| Connection refused on 80/443 | Is a controller pod on that node, and is something else using the port? |
| 404 | The `Host` header must be `demo.example.com` |
| 502 | `kubectl -n demo get endpointslices`, then the NetworkPolicy |
| 500 on every route | A referenced Policy is missing or invalid; see `describe virtualserver` |
| TLS handshake fails | Does the `demo-tls` secret exist in the `demo` namespace? |

Remove everything:

```bash
kubectl delete -k manifests/demo
kubectl delete -k manifests/controller
```

## Moving from version 1

Version 1 used the community `ingress-nginx` controller, which was [retired in March 2026](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/) and no longer gets security fixes. The two controllers use different annotations and ConfigMap keys.

| Version 1 (`ingress-nginx`) | Now (F5 NGINX Ingress Controller) |
|---|---|
| `limit_req_zone` in `http-snippet` | `Policy` with `rateLimit` |
| `limit_conn` in `server-snippet` | `Policy` with `connectionLimit` |
| `Ingress` with annotations | `VirtualServer` |
| `add_header` in `configuration-snippet` | `responseHeaders` on each route |
| `/nginx_status` | Prometheus metrics on port 9113 |
| `hostNetwork: true` | `hostPort` |

Both versions bind ports 80 and 443, so remove version 1 from a node before deploying this one. Gzip and wildcard CORS were not carried over.

## References

- [F5 NGINX Ingress Controller documentation](https://docs.nginx.com/nginx-ingress-controller/)
- [Source and releases](https://github.com/nginx/kubernetes-ingress)
